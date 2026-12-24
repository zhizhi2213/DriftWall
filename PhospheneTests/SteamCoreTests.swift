import Foundation
import libzstd
import SWCompression
import Testing

@Suite("Steam Content & Crypto")
struct SteamCoreTests {
    private func sampleData() -> Data {
        var data = Data()
        for i: UInt32 in 0 ..< 10_000 {
            var v = (i % 251).littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        return data
    }

    private func packZstd(_ plain: Data) -> Data {
        let bound = ZSTD_compressBound(plain.count)
        var compressed = Data(count: bound)
        let written: Int = compressed.withUnsafeMutableBytes { dst in
            plain.withUnsafeBytes { src in
                ZSTD_compress(dst.baseAddress, bound, src.baseAddress, plain.count, 1)
            }
        }
        #expect(ZSTD_isError(written) == 0)
        compressed.count = written

        var packed = Data("VSZa".utf8)
        packed.append(contentsOf: [0, 0, 0, 0])
        packed.append(compressed)
        var crc = NativeSteamContentDecompressor.crc32(plain).littleEndian
        var size = UInt32(plain.count).littleEndian
        withUnsafeBytes(of: &crc) { packed.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { packed.append(contentsOf: $0) }
        packed.append(contentsOf: [0, 0, 0, 0])
        packed.append(Data("zsv".utf8))
        return packed
    }

    private func packZip(_ plain: Data, deflate: Bool) -> Data {
        let body = deflate ? Deflate.compress(data: plain) : plain
        var method = UInt16(deflate ? 8 : 0).littleEndian
        var compressed = UInt32(body.count).littleEndian
        var size = UInt32(plain.count).littleEndian
        var crc = NativeSteamContentDecompressor.crc32(plain).littleEndian
        let name = Data("z".utf8)
        var nameLen = UInt16(name.count).littleEndian

        var archive = Data([0x50, 0x4B, 0x03, 0x04, 20, 0, 8, 0])
        withUnsafeBytes(of: &method) { archive.append(contentsOf: $0) }
        archive.append(Data(repeating: 0, count: 16))
        withUnsafeBytes(of: &nameLen) { archive.append(contentsOf: $0) }
        archive.append(contentsOf: [0, 0])
        archive.append(name)
        archive.append(body)

        var dirOffset = UInt32(archive.count).littleEndian
        archive.append(Data([0x50, 0x4B, 0x01, 0x02, 20, 0, 20, 0, 8, 0]))
        withUnsafeBytes(of: &method) { archive.append(contentsOf: $0) }
        archive.append(Data(repeating: 0, count: 4))
        withUnsafeBytes(of: &crc) { archive.append(contentsOf: $0) }
        withUnsafeBytes(of: &compressed) { archive.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { archive.append(contentsOf: $0) }
        withUnsafeBytes(of: &nameLen) { archive.append(contentsOf: $0) }
        archive.append(Data(repeating: 0, count: 12))
        archive.append(Data(repeating: 0, count: 4))
        archive.append(name)

        var dirLen = UInt32(archive.count - Int(UInt32(littleEndian: dirOffset))).littleEndian
        archive.append(Data([0x50, 0x4B, 0x05, 0x06, 0, 0, 0, 0, 1, 0, 1, 0]))
        withUnsafeBytes(of: &dirLen) { archive.append(contentsOf: $0) }
        withUnsafeBytes(of: &dirOffset) { archive.append(contentsOf: $0) }
        archive.append(contentsOf: [0, 0])
        return archive
    }

    @Test func decompressesZstdAndZipContainers() throws {
        let plain = sampleData()
        let decompressor = NativeSteamContentDecompressor()

        let zstdPacked = packZstd(plain)
        #expect(try decompressor.decompress(zstdPacked) == plain)

        var corrupted = zstdPacked
        corrupted[corrupted.count - 15] ^= 0xFF
        #expect(throws: (any Error).self) {
            _ = try decompressor.decompress(corrupted)
        }

        #expect(try decompressor.decompress(packZip(plain, deflate: false)) == plain)
        #expect(try decompressor.decompress(packZip(plain, deflate: true)) == plain)

        #expect(throws: (any Error).self) {
            _ = try decompressor.decompress(Data("nope".utf8))
        }
    }

    @Test func encryptsAndDecryptsDepotChunks() throws {
        let key = Data((0 ..< 32).map(UInt8.init))
        let iv = Data((100 ..< 116).map(UInt8.init))
        let plain = Data("hello driftwall steam depot chunk".utf8)
        let encrypted = try SteamDepotCrypto.encrypt(plain, key: key, iv: iv)
        let decrypted = try SteamDepotCrypto.decrypt(encrypted, key: key)
        #expect(decrypted == plain)
    }

    @Test func parsesKeyValuesAndProtobuf() throws {
        var writer = SteamProto.Writer()
        writer.varint(1, 431_960)
        writer.string(2, "DriftWall")
        let msg = try SteamProto.Message(writer.data)
        #expect(msg.varint(1) == 431_960)
        #expect(msg.string(2) == "DriftWall")

        let kv = try SteamKeyValues.parse(#""appinfo" { "depots" { "431961" { "manifests" { "public" { "gid" "12345" } } } } }"#)
        #expect(kv["appinfo"]?["depots"]?["431961"]?["manifests"]?["public"]?["gid"]?.string == "12345")
    }
}
