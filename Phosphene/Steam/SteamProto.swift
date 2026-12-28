import Foundation

/// The protobuf wire format as far as Steam's messages need it.
nonisolated enum SteamProto {
    struct Writer {
        private(set) var data = Data()

        init() {}

        mutating func varint(_ field: Int, _ value: UInt64) {
            key(field, wireType: 0)
            Self.append(varint: value, to: &data)
        }

        mutating func bool(_ field: Int, _ value: Bool) {
            varint(field, value ? 1 : 0)
        }

        mutating func fixed32(_ field: Int, _ value: UInt32) {
            key(field, wireType: 5)
            withUnsafeBytes(of: value.littleEndian) { unsafe data.append(contentsOf: $0) }
        }

        mutating func fixed64(_ field: Int, _ value: UInt64) {
            key(field, wireType: 1)
            withUnsafeBytes(of: value.littleEndian) { unsafe data.append(contentsOf: $0) }
        }

        mutating func bytes(_ field: Int, _ value: Data) {
            key(field, wireType: 2)
            Self.append(varint: UInt64(value.count), to: &data)
            data.append(value)
        }

        mutating func string(_ field: Int, _ value: String) {
            bytes(field, Data(value.utf8))
        }

        mutating func message(_ field: Int, _ value: Writer) {
            bytes(field, value.data)
        }

        private mutating func key(_ field: Int, wireType: UInt64) {
            Self.append(varint: UInt64(field) << 3 | wireType, to: &data)
        }

        static func append(varint value: UInt64, to data: inout Data) {
            var value = value
            while value >= 0x80 {
                data.append(UInt8(value & 0x7F) | 0x80)
                value >>= 7
            }
            data.append(UInt8(value))
        }
    }

    struct Message: Sendable {
        enum Value: Sendable {
            case varint(UInt64)
            case fixed32(UInt32)
            case fixed64(UInt64)
            case bytes(Data)
        }

        private let fields: [Int: [Value]]

        init(_ data: Data) throws {
            var fields: [Int: [Value]] = [:]
            var reader = Reader(data: data)
            while !reader.isAtEnd {
                let key = try reader.varint()
                let field = Int(key >> 3)
                guard field > 0 else { throw DecodingError(reason: "field number 0") }
                let value: Value
                switch key & 7 {
                case 0: value = .varint(try reader.varint())
                case 1: value = .fixed64(try reader.littleEndian(UInt64.self))
                case 2: value = .bytes(try reader.bytes(count: try reader.length()))
                case 5: value = .fixed32(try reader.littleEndian(UInt32.self))
                default: throw DecodingError(reason: "wire type \(key & 7)")
                }
                fields[field, default: []].append(value)
            }
            self.fields = fields
        }

        func varint(_ field: Int) -> UInt64? { varints(field).last }

        func varints(_ field: Int) -> [UInt64] {
            (fields[field] ?? []).compactMap { if case let .varint(value) = $0 { value } else { nil } }
        }

        func int32(_ field: Int) -> Int32? { varint(field).map { Int32(truncatingIfNeeded: $0) } }

        func bool(_ field: Int) -> Bool? { varint(field).map { $0 != 0 } }

        func fixed32(_ field: Int) -> UInt32? {
            (fields[field] ?? []).compactMap { if case let .fixed32(value) = $0 { value } else { nil } }.last
        }

        func float(_ field: Int) -> Float? { fixed32(field).map { Float(bitPattern: $0) } }

        func fixed64(_ field: Int) -> UInt64? {
            (fields[field] ?? []).compactMap { if case let .fixed64(value) = $0 { value } else { nil } }.last
        }

        func bytes(_ field: Int) -> Data? { allBytes(field).last }

        func string(_ field: Int) -> String? { bytes(field).flatMap { String(data: $0, encoding: .utf8) } }

        func messages(_ field: Int) throws -> [Message] { try allBytes(field).map(Message.init) }

        func message(_ field: Int) throws -> Message? { try bytes(field).map(Message.init) }

        private func allBytes(_ field: Int) -> [Data] {
            (fields[field] ?? []).compactMap { if case let .bytes(value) = $0 { value } else { nil } }
        }
    }

    struct DecodingError: LocalizedError {
        let reason: String
        var errorDescription: String? { "Malformed Steam message (\(reason))" }
    }

    struct Reader {
        let data: Data
        private(set) var offset: Int

        init(data: Data) {
            self.data = data
            offset = data.startIndex
        }

        var isAtEnd: Bool { offset >= data.endIndex }

        mutating func varint() throws -> UInt64 {
            var result: UInt64 = 0
            for shift in stride(from: UInt64(0), to: 64, by: 7) {
                guard offset < data.endIndex else { throw DecodingError(reason: "truncated varint") }
                let byte = data[offset]
                offset += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
            }
            throw DecodingError(reason: "varint longer than 64 bits")
        }

        mutating func length() throws -> Int {
            let value = try varint()
            guard value <= UInt64(data.endIndex - offset) else { throw DecodingError(reason: "length past the end") }
            return Int(value)
        }

        mutating func bytes(count: Int) throws -> Data {
            guard count >= 0, count <= data.endIndex - offset else { throw DecodingError(reason: "truncated bytes") }
            defer { offset += count }
            return Data(data[offset ..< offset + count])
        }

        mutating func littleEndian<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            let raw = try bytes(count: MemoryLayout<T>.size)
            return unsafe raw.withUnsafeBytes { unsafe T(littleEndian: $0.loadUnaligned(as: T.self)) }
        }
    }
}

nonisolated struct SteamPublishedFile: Sendable, Equatable {
    let id: UInt64
    let result: Int32
    let creatorID: String?
    let title: String
    let appID: UInt32
    let manifestID: UInt64
    let fileURL: String?
    let previewURL: URL?
    let size: UInt64
    let subscriptions: Int
    let tags: [String]
    let timeUpdated: Date?
    let timeSubscribed: Date?

    init(
        id: UInt64,
        result: Int32,
        creatorID: String? = nil,
        title: String,
        appID: UInt32,
        manifestID: UInt64,
        fileURL: String?,
        previewURL: URL? = nil,
        size: UInt64,
        subscriptions: Int = 0,
        tags: [String] = [],
        timeUpdated: Date?,
        timeSubscribed: Date? = nil,
    ) {
        self.id = id
        self.result = result
        self.creatorID = creatorID
        self.title = title
        self.appID = appID
        self.manifestID = manifestID
        self.fileURL = fileURL
        self.previewURL = previewURL
        self.size = size
        self.subscriptions = subscriptions
        self.tags = tags
        self.timeUpdated = timeUpdated
        self.timeSubscribed = timeSubscribed
    }
}

nonisolated struct SteamSubscribedPage: Sendable, Equatable {
    let items: [SteamPublishedFile]
    let total: Int
}

nonisolated extension SteamProto {
    /// Encodes a `CPublishedFile_GetUserFiles_Request` for `PublishedFile.GetUserFiles#1`.
    static func encodeUserFilesRequest(
        steamID: UInt64,
        appID: UInt32,
        page: Int,
        perPage: Int,
        type: String = "mysubscriptions",
    ) -> Data {
        var request = Writer()
        request.fixed64(1, steamID)
        request.varint(2, UInt64(appID))
        request.varint(4, UInt64(max(page, 1)))
        request.varint(5, UInt64(max(perPage, 1)))
        request.string(6, type)
        request.string(7, "subscriptions")
        request.bool(19, false) // return_vote_data
        request.bool(20, true) // return_tags
        request.bool(21, false) // return_kv_tags
        request.bool(24, false) // return_short_description
        return request.data
    }

    /// Encodes a `CPublishedFile_Subscribe_Request` or `CPublishedFile_Unsubscribe_Request`.
    /// `listType = 1` targets the user's standard Workshop subscriptions list.
    static func encodeSubscriptionRequest(
        publishedFileID: UInt64,
        appID: UInt32,
        subscribe: Bool,
        listType: UInt32 = 1,
    ) -> Data {
        var request = Writer()
        request.varint(1, publishedFileID)
        request.varint(2, UInt64(listType))
        request.varint(3, UInt64(appID))
        request.bool(4, false) // notify_client
        if subscribe {
            request.bool(5, false) // include_dependencies
        }
        return request.data
    }

    /// Parses a `CPublishedFile_GetUserFiles_Response`.
    static func parseUserFilesResponse(_ response: Message) throws -> SteamSubscribedPage {
        let total = Int(clamping: response.varint(1) ?? 0)
        let items = try response.messages(3).compactMap { details -> SteamPublishedFile? in
            let parsed = try parsePublishedFileDetails(details)
            return parsed.id > 0 ? parsed : nil
        }
        return SteamSubscribedPage(items: items, total: max(total, items.count))
    }

    /// Parses a `PublishedFileDetails` message.
    static func parsePublishedFileDetails(_ details: Message) throws -> SteamPublishedFile {
        let id = details.varint(2) ?? 0
        let rawCreator = details.fixed64(3) ?? details.varint(3) ?? 0
        let creatorID = rawCreator > 0 ? String(rawCreator) : nil
        let updated = details.varint(20).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        let subscribed = details.varint(56).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        let previewURL = details.string(11).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let tags = try details.messages(52).compactMap { tag -> String? in
            guard let name = tag.string(1), !name.isEmpty else { return nil }
            return name
        }
        return SteamPublishedFile(
            id: id,
            result: details.int32(1) ?? 2,
            creatorID: creatorID,
            title: details.string(16) ?? "",
            appID: UInt32(truncatingIfNeeded: details.varint(5) ?? 0),
            manifestID: details.fixed64(14) ?? 0,
            fileURL: details.string(10).flatMap { $0.isEmpty ? nil : $0 },
            previewURL: previewURL,
            size: details.varint(8) ?? 0,
            subscriptions: Int(clamping: details.varint(36) ?? 0),
            tags: tags,
            timeUpdated: updated,
            timeSubscribed: subscribed,
        )
    }
}
