import AVFoundation
import CoreVideo
import VideoToolbox

nonisolated struct VideoProbe {
    var fps: Double?
    var resolution: CGSize?
    var duration: Double?
    var isHDR: Bool?

    private static let registerSupplementalDecodersOnce: Void = {
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
    }()

    /// Enables Apple's supplemental VP9 decoder for the current process so AVFoundation and
    /// VideoToolbox can probe, decode, and play VP9 streams in MP4/MOV/WebM containers.
    static func registerSupplementalDecoders() {
        _ = registerSupplementalDecodersOnce
    }

    struct CodecInfo: Equatable, Sendable {
        let label: String
        let isHardwareDecoded: Bool
    }

    @concurrent
    static func inspectCodec(_ url: URL) async -> CodecInfo? {
        registerSupplementalDecoders()
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let description = try? await track.load(.formatDescriptions).first
        else { return nil }
        let code = CMFormatDescriptionGetMediaSubType(description)
        let label = switch code {
        case kCMVideoCodecType_HEVC: "HEVC"
        case kCMVideoCodecType_H264: "H.264"
        case kCMVideoCodecType_VP9: "VP9"
        case kCMVideoCodecType_AV1: "AV1"
        default: fourCharacterCode(code)
        }
        let isHardwareDecoded = code == kCMVideoCodecType_VP9
            ? isSupportedVP9(description)
            : VTIsHardwareDecodeSupported(code)
        return CodecInfo(label: label, isHardwareDecoded: isHardwareDecoded)
    }

    private static func fourCharacterCode(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "—"
    }

    @concurrent
    static func inspect(_ url: URL) async -> Self {
        registerSupplementalDecoders()
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video),
              let track = tracks.first else { return Self() }
        return await Self(
            fps: (try? track.load(.nominalFrameRate)).map(Double.init),
            resolution: try? track.load(.naturalSize),
            duration: (try? asset.load(.duration))?.seconds,
            isHDR: tracks.count == 1 ? classify(track) : nil,
        )
    }

    static func classify(_ track: AVAssetTrack) async -> Bool? {
        guard let formats = try? await track.load(.formatDescriptions), !formats.isEmpty,
              let characteristics = try? await track.load(.mediaCharacteristics) else { return nil }
        let markedHDR = characteristics.contains(.containsHDRVideo)
        var classifications = Set<Bool>()
        for format in formats {
            let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            if [kCVImageBufferTransferFunction_ITU_R_2100_HLG as String, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String].contains(transfer) {
                classifications.insert(true)
            } else if [
                kCVImageBufferTransferFunction_ITU_R_709_2 as String,
                kCVImageBufferTransferFunction_sRGB as String,
                kCVImageBufferTransferFunction_SMPTE_240M_1995 as String,
                kCVImageBufferTransferFunction_ITU_R_2020 as String,
            ].contains(transfer) {
                guard !markedHDR else { return nil }
                classifications.insert(false)
            } else if transfer == nil, markedHDR {
                classifications.insert(true)
            } else {
                return nil
            }
        }
        return classifications.count == 1 ? classifications.first : nil
    }

    struct HDRFormat: Equatable, Sendable {
        let colors: [String: String]
        let fullRange: Bool
        let staticMetadata: [String: Data]
    }

    static func colorProperties(_ format: CMFormatDescription) -> [String: String] {
        [
            AVVideoColorPrimariesKey: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String,
            AVVideoTransferFunctionKey: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
            AVVideoYCbCrMatrixKey: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String,
        ].compactMapValues { $0 }
    }

    private static func sampleDescriptionAtoms(_ format: CMFormatDescription) -> [String: Any] {
        CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any] ?? [:]
    }

    static func isHEVCMain10(_ format: CMFormatDescription) -> Bool {
        guard format.mediaSubType.rawValue == kCMVideoCodecType_HEVC,
              let config = sampleDescriptionAtoms(format)["hvcC"] as? Data, config.count >= 23 else { return false }
        // HEVCDecoderConfigurationRecord: profile IDC and luma/chroma bit_depth_minus8.
        return config[1] & 0x1F == 2 && config[17] & 7 == 2 && config[18] & 7 == 2
    }

    static func isH264High8(_ format: CMFormatDescription) -> Bool {
        guard let config = sampleDescriptionAtoms(format)["avcC"] as? Data, config.count >= 4 else { return false }
        return config[1] == 100 // AVC High profile (8-bit)
    }

    /// True when the VP9 track uses a 4:2:0 profile (Profile 0 8-bit or Profile 2 10-bit)
    /// that Apple's VideoToolbox VP9 decoder supports in hardware.
    static func isSupportedVP9(_ format: CMFormatDescription) -> Bool {
        registerSupplementalDecoders()
        guard format.mediaSubType.rawValue == kCMVideoCodecType_VP9,
              VTIsHardwareDecodeSupported(kCMVideoCodecType_VP9),
              let record = sampleDescriptionAtoms(format)["vpcC"] as? Data,
              record.count >= 12,
              record[0] == 1 else { return false }
        let profile = record[4]
        let depth = record[6] >> 4
        let chroma = (record[6] >> 1) & 0x07
        return chroma <= 1 && ((profile == 0 && depth == 8) || (profile == 2 && depth == 10))
    }

    static func hdrFormat(_ format: CMFormatDescription) -> HDRFormat? {
        switch format.mediaSubType.rawValue {
        case kCMVideoCodecType_HEVC, 0x6865_7631, // hev1
             kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
             kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy,
             kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ:
            break
        default:
            return nil
        }

        let colors = colorProperties(format)
        let transfer = colors[AVVideoTransferFunctionKey]
        let atoms = sampleDescriptionAtoms(format)
        guard colors.count == 3,
              transfer == AVVideoTransferFunction_ITU_R_2100_HLG || transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ,
              ["dvcC", "dvvC", "dvwC"].allSatisfy({ atoms[$0] == nil }) else { return nil }

        var metadata: [String: Data] = [:]
        for (extensionKey, atom, property, length) in [
            (kCMFormatDescriptionExtension_MasteringDisplayColorVolume, "mdcv", kVTCompressionPropertyKey_MasteringDisplayColorVolume, 24),
            (kCMFormatDescriptionExtension_ContentLightLevelInfo, "clli", kVTCompressionPropertyKey_ContentLightLevelInfo, 4),
        ] {
            let native = CMFormatDescriptionGetExtension(format, extensionKey: extensionKey)
            if let value = native ?? atoms[atom] {
                guard let data = value as? Data, data.count == length else { return nil }
                metadata[property as String] = data
            }
        }

        return HDRFormat(
            colors: colors,
            fullRange: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool ?? false,
            staticMetadata: metadata,
        )
    }
}
