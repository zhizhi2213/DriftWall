import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os
import VideoToolbox

/// Transcodes a WebM video (VP9 / AV1 via native VideoToolbox, or VP8 / fallback via ffmpeg)
/// into a hardware-friendly HEVC `.mov` file that AVFoundation and WallpaperExtensionKit play directly.
nonisolated enum WebMTranscoder {
    @concurrent
    static func transcodeToHEVC(
        source: URL,
        to output: URL,
        progress: (@MainActor @Sendable (Double) -> Void)? = nil,
    ) async throws {
        try Task.checkCancellation()
        let track = try WebMContainer.inspect(source)
        try? FileManager.default.removeItem(at: output)

        if WebMContainer.canNativeDecode(track) {
            do {
                try await transcodeNative(source: source, track: track, to: output, progress: progress)
                return
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: output)
                throw CancellationError()
            } catch {
                try? FileManager.default.removeItem(at: output)
                if let ffmpeg = WebMContainer.ffmpegURL() {
                    let reason = error.localizedDescription
                    await MainActor.run {
                        Log.video.warning("Native WebM decode failed (\(reason)), falling back to ffmpeg")
                    }
                    try await transcodeWithFFmpeg(ffmpeg: ffmpeg, source: source, to: output, progress: progress)
                    return
                }
                throw error
            }
        }

        guard let ffmpeg = WebMContainer.ffmpegURL() else {
            throw WebMError.unsupportedCodec(track.codec.displayName)
        }
        try await transcodeWithFFmpeg(ffmpeg: ffmpeg, source: source, to: output, progress: progress)
    }

    // MARK: - Native VideoToolbox (VP9 / AV1) -> HEVC .mov

    private static func transcodeNative(
        source: URL,
        track: WebMTrackInfo,
        to output: URL,
        progress: (@MainActor @Sendable (Double) -> Void)?,
    ) async throws {
        VideoProbe.registerSupplementalDecoders()
        let frames = try WebMContainer.readFrames(from: source, track: track)
        guard let firstKeyframe = frames.first(where: { $0.isKeyframe && !$0.isInvisible }) ?? frames.first else {
            throw WebMError.noFrames
        }

        let formatDescription = try makeFormatDescription(track: track, firstKeyframe: firstKeyframe.data)
        let is10Bit = (track.color.bitsPerChannel ?? 8) >= 10 || track.isHDR
        let pixelFormat: OSType = is10Bit
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

        let session = try makeDecompressionSession(
            formatDescription: formatDescription,
            pixelFormat: pixelFormat,
        )
        defer {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }

        let width = max(2, track.width & ~1)
        let height = max(2, track.height & ~1)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        let colorProperties = makeColorProperties(track: track)
        var compressionProperties: [String: Any] = [
            AVVideoQualityKey: 0.85,
            AVVideoAllowFrameReorderingKey: true,
        ]
        if is10Bit {
            compressionProperties[kVTCompressionPropertyKey_ProfileLevel as String] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: colorProperties,
            AVVideoCompressionPropertiesKey: compressionProperties,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ],
        )

        guard writer.canAdd(input) else { throw WebMError.decodeFailed("Unable to configure HEVC writer") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? WebMError.decodeFailed("Unable to start HEVC writer") }
        writer.startSession(atSourceTime: .zero)

        let minPTS = frames.map(\.ptsNanoseconds).min() ?? 0
        let defaultStep = CMTime(value: Int64(track.defaultDuration ?? 33_333_333), timescale: 1_000_000_000)
        var lastAppendedPTS: CMTime?
        var appendedCount = 0
        let total = max(1, frames.count)
        let reportStride = max(1, total / 50)

        for (index, frame) in frames.enumerated() {
            try Task.checkCancellation()
            let samplePTS = CMTime(value: max(0, frame.ptsNanoseconds - minPTS), timescale: 1_000_000_000)
            let sampleBuffer = try makeSampleBuffer(
                frame: frame,
                pts: samplePTS,
                duration: defaultStep,
                formatDescription: formatDescription,
            )

            let decoded = DecodedFrameState()
            var infoFlags = VTDecodeInfoFlags()
            let status = unsafe VTDecompressionSessionDecodeFrame(
                session,
                sampleBuffer: sampleBuffer,
                flags: [],
                infoFlagsOut: &infoFlags,
            ) { callbackStatus, _, imageBuffer, _, _ in
                decoded.status = callbackStatus
                decoded.pixelBuffer = imageBuffer
            }

            guard status == noErr else {
                throw WebMError.decodeFailed("VideoToolbox decode failed (\(status))")
            }
            guard decoded.status == noErr else {
                throw WebMError.decodeFailed("VideoToolbox frame decode failed (\(decoded.status))")
            }

            if let pixelBuffer = decoded.pixelBuffer, !frame.isInvisible {
                var appendPTS = samplePTS
                if let previous = lastAppendedPTS, appendPTS <= previous {
                    appendPTS = previous + CMTime(value: 1, timescale: 1_000)
                }
                while !input.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(2))
                }
                guard adaptor.append(pixelBuffer, withPresentationTime: appendPTS) else {
                    throw writer.error ?? WebMError.decodeFailed("Failed to append decoded WebM frame")
                }
                lastAppendedPTS = appendPTS
                appendedCount += 1
            }

            if let progress, index % reportStride == 0 {
                await progress(Double(index) / Double(total))
            }
        }

        guard appendedCount > 0, let lastPTS = lastAppendedPTS else {
            throw WebMError.noFrames
        }
        writer.endSession(atSourceTime: lastPTS + defaultStep)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? WebMError.decodeFailed("HEVC writer did not complete")
        }
        if let progress {
            await progress(1.0)
        }
    }

    private static func makeFormatDescription(
        track: WebMTrackInfo,
        firstKeyframe: Data,
    ) throws -> CMVideoFormatDescription {
        let codecType: CMVideoCodecType
        let atoms: [String: Data]
        switch track.codec {
        case .vp9:
            codecType = kCMVideoCodecType_VP9
            atoms = ["vpcC": WebMContainer.buildVP9CodecConfig(track: track, firstKeyframe: firstKeyframe)]
        case .av1:
            guard let codecPrivate = track.codecPrivate, !codecPrivate.isEmpty else {
                throw WebMError.unsupportedCodec("AV1")
            }
            codecType = kCMVideoCodecType_AV1
            atoms = ["av1C": codecPrivate]
        default:
            throw WebMError.unsupportedCodec(track.codec.displayName)
        }

        let extensions: [String: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String: atoms,
            kCMFormatDescriptionExtension_FullRangeVideo as String: track.color.range == 2,
        ]
        var formatDescription: CMVideoFormatDescription?
        let status = unsafe CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: codecType,
            width: Int32(track.width),
            height: Int32(track.height),
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &formatDescription,
        )
        guard status == noErr, let formatDescription else {
            throw WebMError.decodeFailed("Failed to create \(track.codec.displayName) format description (\(status))")
        }
        return formatDescription
    }

    private static func makeDecompressionSession(
        formatDescription: CMVideoFormatDescription,
        pixelFormat: OSType,
    ) throws -> VTDecompressionSession {
        let destinationAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let decoderSpec: [String: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: true,
        ]
        var session: VTDecompressionSession?
        let status = unsafe VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: destinationAttributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session,
        )
        guard status == noErr, let session else {
            throw WebMError.decodeFailed("Failed to create VideoToolbox decoder (\(status))")
        }
        return session
    }

    private static func makeSampleBuffer(
        frame: WebMFrame,
        pts: CMTime,
        duration: CMTime,
        formatDescription: CMVideoFormatDescription,
    ) throws -> CMSampleBuffer {
        let blockBuffer = try CMBlockBuffer(length: frame.data.count)
        try unsafe frame.data.withUnsafeBytes { rawBuffer in
            try unsafe blockBuffer.replaceDataBytes(with: rawBuffer)
        }
        let timing = CMSampleTimingInfo(
            duration: duration,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid,
        )
        return try CMSampleBuffer(
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            numSamples: 1,
            sampleTimings: [timing],
            sampleSizes: [frame.data.count],
        )
    }

    private static func makeColorProperties(track: WebMTrackInfo) -> [String: String] {
        if track.color.transferCharacteristics == 16 {
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
        if track.color.transferCharacteristics == 18 {
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
        return [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
    }

    // MARK: - Optional ffmpeg Fallback (VP8 / exotic profiles)

    private static func transcodeWithFFmpeg(
        ffmpeg: URL,
        source: URL,
        to output: URL,
        progress: (@MainActor @Sendable (Double) -> Void)?,
    ) async throws {
        try Task.checkCancellation()
        if let progress { await progress(0.1) }
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = [
            "-y",
            "-i", source.path,
            "-an",
            "-c:v", "hevc_videotoolbox",
            "-q:v", "65",
            "-tag:v", "hvc1",
            "-movflags", "+faststart",
            output.path,
        ]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                process.terminationHandler = { finished in
                    if finished.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        let message = String(bytes: data, encoding: .utf8)?
                            .split(whereSeparator: \.isNewline)
                            .last
                            .map(String.init) ?? "ffmpeg exited with status \(finished.terminationStatus)"
                        continuation.resume(throwing: WebMError.decodeFailed(message))
                    }
                }
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
        if let progress { await progress(1.0) }
    }

    private final class DecodedFrameState: @unchecked Sendable {
        var pixelBuffer: CVPixelBuffer?
        var status: OSStatus = noErr
    }
}
