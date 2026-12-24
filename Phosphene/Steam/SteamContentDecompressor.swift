import Foundation
import libzstd
import SWCompression
import zlib

nonisolated protocol SteamContentDecompressing: Sendable {
    func decompress(_ data: Data) throws -> Data
}

/// Unpacks Steam depot content (chunks and manifests) in pure Swift + libzstd/SWCompression,
/// supporting all three containers Steam's CDN serves:
/// - `VSZa` (zstd)
/// - `VZa` (raw LZMA, "VZip")
/// - `PK\x03\x04` (one-entry zip archive, stored or deflated)
nonisolated struct NativeSteamContentDecompressor: SteamContentDecompressing {
    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { "Steam content could not be decompressed (\(reason))" }
    }

    private static let zstdHeader = Data("VSZa".utf8)
    private static let zstdFooter = Data("zsv".utf8)
    private static let vzipHeader = Data("VZa".utf8)
    private static let vzipFooter = Data("zv".utf8)
    private static let zipHeader = Data([0x50, 0x4B, 0x03, 0x04])
    private static let zipEndOfDirectory = Data([0x50, 0x4B, 0x05, 0x06])
    private static let zipDirectoryEntry = Data([0x50, 0x4B, 0x01, 0x02])
    private static let maxUnpacked = 512 * 1_024 * 1_024

    func decompress(_ data: Data) throws -> Data {
        if data.starts(with: Self.zstdHeader) {
            return try unpackZstd(data)
        }
        if data.starts(with: Self.vzipHeader) {
            return try unpackVZip(data)
        }
        if data.starts(with: Self.zipHeader) {
            return try unpackZip(data)
        }
        let head = data.prefix(4).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined(separator: " ")
        throw Failure(reason: "unknown Steam content container (starts \(head))")
    }

    // MARK: - Containers

    /// `VSZa`, 4 bytes of CRC, the zstd frame, then CRC-32, size, 4 zero bytes and `zsv`.
    private func unpackZstd(_ data: Data) throws -> Data {
        let footerLen = 15
        let headerLen = Self.zstdHeader.count + 4
        guard data.count >= headerLen + footerLen, data.suffix(Self.zstdFooter.count) == Self.zstdFooter else {
            throw Failure(reason: "zstd: missing footer")
        }
        let footer = data.startIndex + data.count - footerLen
        let crc = try u32(in: data, at: footer)
        let size = try checkedSize(try u32(in: data, at: footer + 4))
        let frame = Data(data[(data.startIndex + headerLen) ..< footer])
        let output = try decompressZstdStream(frame, expectedSize: size)
        return try verify(output, expectedSize: size, expectedCRC: crc, format: "zstd")
    }

    /// `VZa`, 4 bytes of CRC or timestamp, 5 LZMA properties, the raw LZMA stream, then CRC-32, size and `zv`.
    private func unpackVZip(_ data: Data) throws -> Data {
        let propertiesAt = 7
        let footerLen = 10
        guard data.count >= propertiesAt + 5 + footerLen, data.suffix(Self.vzipFooter.count) == Self.vzipFooter else {
            throw Failure(reason: "VZip: missing footer")
        }
        let footer = data.startIndex + data.count - footerLen
        let crc = try u32(in: data, at: footer)
        let declared = try u32(in: data, at: footer + 4)
        let size = try checkedSize(declared)

        var stream = Data(capacity: (footer - (data.startIndex + propertiesAt)) + 8)
        stream.append(data[(data.startIndex + propertiesAt) ..< (data.startIndex + propertiesAt + 5)])
        var declared64 = UInt64(declared).littleEndian
        withUnsafeBytes(of: &declared64) { unsafe stream.append(contentsOf: $0) }
        stream.append(data[(data.startIndex + propertiesAt + 5) ..< footer])

        let output: Data
        do {
            output = try LZMA.decompress(data: stream)
        } catch {
            throw Failure(reason: "VZip: \(error)")
        }
        return try verify(output, expectedSize: size, expectedCRC: crc, format: "VZip")
    }

    /// One-entry zip archive, stored (0) or deflated (8).
    private func unpackZip(_ data: Data) throws -> Data {
        let endLen = 22
        guard data.count >= endLen else { throw Failure(reason: "zip: truncated") }
        var endOffset: Int?
        for offset in stride(from: data.count - endLen, through: 0, by: -1) {
            let idx = data.startIndex + offset
            if data[idx ..< idx + 4] == Self.zipEndOfDirectory {
                endOffset = idx
                break
            }
        }
        guard let end = endOffset else { throw Failure(reason: "zip: no end of central directory") }
        let directoryRel = Int(try u32(in: data, at: end + 16))
        let directory = data.startIndex + directoryRel
        guard directoryRel >= 0, directory + 46 <= data.endIndex,
              data[directory ..< directory + 4] == Self.zipDirectoryEntry
        else { throw Failure(reason: "zip: no central directory entry") }

        let method = try u16(in: data, at: directory + 10)
        let crc = try u32(in: data, at: directory + 16)
        let compressed = Int(try u32(in: data, at: directory + 20))
        let size = try checkedSize(try u32(in: data, at: directory + 24))
        let localRel = Int(try u32(in: data, at: directory + 42))
        let local = data.startIndex + localRel
        guard localRel >= 0, local + 30 <= data.endIndex,
              data[local ..< local + 4] == Self.zipHeader
        else { throw Failure(reason: "zip: no local header") }

        let nameLen = Int(try u16(in: data, at: local + 26))
        let extraLen = Int(try u16(in: data, at: local + 28))
        let start = local + 30 + nameLen + extraLen
        guard start >= local, start + compressed <= data.endIndex else {
            throw Failure(reason: "zip: entry is truncated")
        }
        let body = Data(data[start ..< start + compressed])

        let output: Data
        switch method {
        case 0:
            output = body
        case 8:
            do {
                output = try Deflate.decompress(data: body)
            } catch {
                throw Failure(reason: "zip: \(error)")
            }
        default:
            throw Failure(reason: "zip: unsupported method \(method)")
        }
        return try verify(output, expectedSize: size, expectedCRC: crc, format: "zip")
    }

    // MARK: - zstd streaming decode

    private func decompressZstdStream(_ frame: Data, expectedSize: Int) throws -> Data {
        guard let stream = unsafe ZSTD_createDStream() else {
            throw Failure(reason: "zstd: failed to create decoder")
        }
        defer { unsafe ZSTD_freeDStream(stream) }
        let initCode = unsafe ZSTD_initDStream(stream)
        guard ZSTD_isError(initCode) == 0 else {
            throw Failure(reason: "zstd: init error")
        }

        let chunkCapacity = max(Int(ZSTD_DStreamOutSize()), 65_536)
        var scratch = [UInt8](repeating: 0, count: chunkCapacity)
        var output = Data(capacity: min(expectedSize, 4 * 1_024 * 1_024))

        try unsafe frame.withUnsafeBytes { rawSrc in
            var input = unsafe ZSTD_inBuffer(src: rawSrc.baseAddress, size: rawSrc.count, pos: 0)
            while unsafe input.pos < input.size {
                let written: Int = try scratch.withUnsafeMutableBytes { rawDst in
                    var outBuf = unsafe ZSTD_outBuffer(dst: rawDst.baseAddress, size: rawDst.count, pos: 0)
                    let code = unsafe ZSTD_decompressStream(stream, &outBuf, &input)
                    guard ZSTD_isError(code) == 0 else {
                        let name = unsafe String(cString: ZSTD_getErrorName(code))
                        throw Failure(reason: "zstd: \(name)")
                    }
                    return unsafe outBuf.pos
                }
                if written > 0 {
                    guard output.count + written <= Self.maxUnpacked else {
                        throw Failure(reason: "zstd: exceeds maximum unpacked size")
                    }
                    output.append(contentsOf: scratch.prefix(written))
                }
            }
        }
        return output
    }

    // MARK: - Helpers

    private func u16(in data: Data, at index: Int) throws -> UInt16 {
        guard index >= data.startIndex, index + 2 <= data.endIndex else {
            throw Failure(reason: "Steam content is truncated")
        }
        return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private func u32(in data: Data, at index: Int) throws -> UInt32 {
        guard index >= data.startIndex, index + 4 <= data.endIndex else {
            throw Failure(reason: "Steam content is truncated")
        }
        return UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
    }

    private func checkedSize(_ declared: UInt32) throws -> Int {
        let size = Int(declared)
        guard size <= Self.maxUnpacked else {
            throw Failure(reason: "declared size \(size) is larger than any Steam chunk")
        }
        return size
    }

    private func verify(_ output: Data, expectedSize: Int, expectedCRC: UInt32, format: String) throws -> Data {
        guard output.count == expectedSize else {
            throw Failure(reason: "\(format): unpacked \(output.count) bytes, expected \(expectedSize)")
        }
        let actualCRC = Self.crc32(output)
        guard actualCRC == expectedCRC else {
            throw Failure(reason: "\(format): CRC mismatch")
        }
        return output
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc = zlib.crc32(0, nil, 0)
        unsafe data.withUnsafeBytes { raw in
            guard let base = unsafe raw.bindMemory(to: Bytef.self).baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let step = min(remaining, Int(UInt32.max))
                crc = unsafe zlib.crc32(crc, base.advanced(by: offset), uInt(step))
                offset += step
                remaining -= step
            }
        }
        return UInt32(truncatingIfNeeded: crc)
    }
}
