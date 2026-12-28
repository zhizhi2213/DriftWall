import Foundation

nonisolated protocol SteamContentFetching: Sendable {
    func fetch(_ url: URL) async throws -> Data
}

nonisolated struct URLSessionSteamContentFetcher: SteamContentFetching {
    static let redirectLimit = 5

    private let session: URLSession
    private let plain: SteamPlainHTTP

    init(session: URLSession = .shared, plain: SteamPlainHTTP = SteamPlainHTTP()) {
        self.session = session
        self.plain = plain
    }

    func fetch(_ url: URL) async throws -> Data {
        var url = url
        for _ in 0 ... Self.redirectLimit {
            guard url.scheme?.lowercased() == "http" else {
                let (data, response) = try await session.data(from: url)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw SteamContentClient.Failure.http(status: status, url: url) }
                return data
            }
            let response = try await plain.get(url)
            if response.status == 200 { return response.body }
            guard [301, 302, 303, 307, 308].contains(response.status), let location = response.headers["location"],
                  let next = URL(string: location, relativeTo: url)?.absoluteURL, next.scheme?.lowercased() == "http",
                  next.path(percentEncoded: true) == url.path(percentEncoded: true),
                  next.query(percentEncoded: true) == url.query(percentEncoded: true)
            else {
                throw SteamContentClient.Failure.http(status: response.status, url: url)
            }
            url = next
        }
        throw URLError(.httpTooManyRedirects)
    }
}

/// Downloads depot content (Workshop items or shared scene assets) over a logged-on Steam CM session.
actor SteamContentClient {
    nonisolated enum Failure: LocalizedError, Equatable {
        case itemUnavailable(UInt64, eresult: Int32)
        case notDepotContent(UInt64)
        case noContentServers
        case http(status: Int, url: URL)
        case unsafePath(String)
        case chunkMismatch(String)
        case wrongApp(UInt64, app: UInt32)
        case insufficientSpace(needed: Int64, available: Int64)

        var errorDescription: String? {
            switch self {
            case let .wrongApp(id, app): "Workshop item \(id) belongs to app \(app), not Wallpaper Engine."
            case let .insufficientSpace(needed, available): "Not enough free disk space (\(needed) bytes needed, \(available) available)."
            case let .itemUnavailable(id, eresult): "Workshop item \(id) is not available (EResult \(eresult))."
            case let .notDepotContent(id): "Workshop item \(id) has no Steam depot content."
            case .noContentServers: "Steam listed no content server."
            case let .http(_, url): SteamContentClient.requestFailure(at: url, error: self)
            case let .unsafePath(path): "Steam listed a file outside the download folder: \(path)"
            case let .chunkMismatch(id): "A downloaded piece did not match Steam's checksum (\(id))."
            }
        }
    }

    static let itemDetailsMethod = "PublishedFile.GetDetails#1"
    static let userFilesMethod = "PublishedFile.GetUserFiles#1"
    static let subscribeMethod = "PublishedFile.Subscribe#1"
    static let unsubscribeMethod = "PublishedFile.Unsubscribe#1"
    static let depotKeyRequest = "the depot key"

    nonisolated struct ContentServer: Sendable, Equatable {
        let base: URL
    }

    static let serversPerRound = 3
    static let rounds = 2
    static let roundPause: Duration = .seconds(2)
    static let manifestLimit = 8 << 20

    private struct CDNToken {
        let query: String?
        let expires: Date
    }

    private let connection: SteamCMConnection
    private let api: any SteamWebAPI
    private let fetcher: any SteamContentFetching
    private let decompressor: any SteamContentDecompressing
    private let parallelChunks: Int
    private let freeSpace: @Sendable (URL) -> Int64?
    private let sleep: @Sendable (Duration) async throws -> Void
    private var depotKeys: [UInt32: Data] = [:]
    private var servers: [ContentServer] = []
    private var cdnTokens: [String: CDNToken] = [:]

    init(
        connection: SteamCMConnection,
        api: any SteamWebAPI = URLSessionSteamWebAPI(),
        fetcher: any SteamContentFetching = URLSessionSteamContentFetcher(),
        decompressor: any SteamContentDecompressing = NativeSteamContentDecompressor(),
        parallelChunks: Int = 6,
        freeSpace: @escaping @Sendable (URL) -> Int64? = SteamContentClient.systemFreeSpace,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    ) {
        self.connection = connection
        self.api = api
        self.fetcher = fetcher
        self.decompressor = decompressor
        self.parallelChunks = max(parallelChunks, 1)
        self.freeSpace = freeSpace
        self.sleep = sleep
    }

    func publishedFile(_ id: UInt64) async throws -> SteamPublishedFile {
        var request = SteamProto.Writer()
        request.fixed64(1, id)
        let response = try await connection.serviceMethod(Self.itemDetailsMethod, request.data)
        guard let details = try response.messages(1).first(where: { $0.varint(2) == id }) else {
            throw Failure.itemUnavailable(id, eresult: 9)
        }
        return try SteamProto.parsePublishedFileDetails(details)
    }

    func subscribedFiles(of app: UInt32, page: Int, perPage: Int = 50) async throws -> SteamSubscribedPage {
        let steamID = await connection.steamID
        guard steamID != 0 else { throw SteamCMConnection.Failure.notLoggedOn }
        let body = SteamProto.encodeUserFilesRequest(
            steamID: steamID,
            appID: app,
            page: max(page, 1),
            perPage: max(perPage, 1),
        )
        let response = try await connection.serviceMethod(Self.userFilesMethod, body)
        return try SteamProto.parseUserFilesResponse(response)
    }

    func setSubscription(_ id: UInt64, of app: UInt32, subscribed: Bool) async throws {
        let body = SteamProto.encodeSubscriptionRequest(
            publishedFileID: id,
            appID: app,
            subscribe: subscribed,
        )
        _ = try await connection.serviceMethod(
            subscribed ? Self.subscribeMethod : Self.unsubscribeMethod,
            body,
        )
    }

    func downloadWorkshopItem(
        _ id: UInt64,
        of app: UInt32,
        into directory: URL,
        progress: @escaping @Sendable (_ done: UInt64, _ total: UInt64) -> Void,
    ) async throws -> SteamPublishedFile {
        let item = try await publishedFile(id)
        guard item.result == 1 else { throw Failure.itemUnavailable(id, eresult: item.result) }
        guard item.appID == app else { throw Failure.wrongApp(id, app: item.appID) }
        guard item.manifestID != 0 else { throw Failure.notDepotContent(id) }
        let manifest = try await manifest(app: item.appID, depot: item.appID, manifestID: item.manifestID)
        try await download(manifest, app: item.appID, depot: item.appID, into: directory, progress: progress)
        return item
    }

    /// Inspects a remote Workshop item's format and compatibility without downloading the full
    /// payload: fetches only the 1-3 KB depot manifest, plus the first chunk if the primary
    /// media file is a `.webm` container so VP9 / AV1 / VP8 can be distinguished before download.
    func inspectWorkshopItem(_ id: UInt64, of app: UInt32) async throws -> WorkshopVideoInfo? {
        let item = try await publishedFile(id)
        guard item.result == 1 else { throw Failure.itemUnavailable(id, eresult: item.result) }
        guard item.appID == app else { throw Failure.wrongApp(id, app: item.appID) }
        guard item.manifestID != 0 else { throw Failure.notDepotContent(id) }
        let manifest = try await manifest(app: item.appID, depot: item.appID, manifestID: item.manifestID)

        var firstWebMChunk: Data?
        if let primary = WorkshopDiscovery.primaryMediaFile(in: manifest),
           (primary.path as NSString).pathExtension.lowercased() == "webm",
           let firstChunk = primary.chunks.first {
            let key = try await depotKey(app: item.appID, depot: item.appID)
            firstWebMChunk = try? await chunk(firstChunk, app: item.appID, depot: item.appID, key: key)
        }
        return WorkshopDiscovery.inspectRemoteMedia(manifest: manifest, firstWebMChunk: firstWebMChunk)
    }

    func downloadDepot(
        app: UInt32,
        depot: UInt32,
        branch: String = "public",
        onlyPrefix: String? = nil,
        into directory: URL,
        progress: @escaping @Sendable (_ done: UInt64, _ total: UInt64) -> Void,
    ) async throws -> UInt64 {
        let manifestID = try await currentManifestID(app: app, depot: depot, branch: branch)
        let fullManifest = try await manifest(app: app, depot: depot, manifestID: manifestID, branch: branch)
        try await download(
            fullManifest,
            app: app,
            depot: depot,
            onlyPrefix: onlyPrefix,
            into: directory,
            progress: progress,
        )
        return manifestID
    }

    func currentManifestID(app: UInt32, depot: UInt32, branch: String = "public") async throws -> UInt64 {
        var appRequest = SteamProto.Writer()
        appRequest.varint(1, UInt64(app))
        var request = SteamProto.Writer()
        request.message(2, appRequest)
        request.bool(3, false)
        let response = try await connection.request(
            SteamCMConnection.EMsg.clientPICSProductInfoRequest, request.data, what: "the app's product info",
        )
        guard let info = try response.messages(1).first(where: { $0.varint(1) == UInt64(app) }),
              let buffer = info.bytes(5), let text = String(data: buffer, encoding: .utf8)
        else {
            throw SteamCMConnection.Failure.requestFailed("the app's product info", eresult: 9)
        }
        let gid = try SteamKeyValues.parse(text)["appinfo"]?["depots"]?[String(depot)]?["manifests"]?[branch]
        guard let id = (gid?["gid"]?.string ?? gid?.string).flatMap(UInt64.init) else {
            throw SteamCMConnection.Failure.requestFailed("depot \(depot)'s \(branch) manifest", eresult: 9)
        }
        return id
    }

    func depotKey(app: UInt32, depot: UInt32) async throws -> Data {
        if let key = depotKeys[depot] { return key }
        var request = SteamProto.Writer()
        request.varint(1, UInt64(depot))
        request.varint(2, UInt64(app))
        let response = try await connection.request(
            SteamCMConnection.EMsg.clientGetDepotDecryptionKey, request.data, what: Self.depotKeyRequest,
        )
        let eresult = response.int32(1) ?? 2
        guard eresult == 1, let key = response.bytes(3) else {
            throw SteamCMConnection.Failure.requestFailed(Self.depotKeyRequest, eresult: eresult)
        }
        depotKeys[depot] = key
        return key
    }

    func manifest(app: UInt32, depot: UInt32, manifestID: UInt64, branch: String = "public") async throws -> SteamDepotManifest {
        let key = try await depotKey(app: app, depot: depot)
        var request = SteamProto.Writer()
        request.varint(1, UInt64(app))
        request.varint(2, UInt64(depot))
        request.varint(3, manifestID)
        request.string(4, branch)
        let code = try await connection.serviceMethod("ContentServerDirectory.GetManifestRequestCode#1", request.data)
        guard let requestCode = code.varint(1), requestCode != 0 else {
            throw SteamCMConnection.Failure.requestFailed("the manifest request code", eresult: 2)
        }
        return try await fetchFromAnyServer(
            "depot/\(depot)/manifest/\(manifestID)/5/\(requestCode)", app: app, depot: depot,
        ) { [decompressor] packed in
            let unpacked = try decompressor.decompress(packed)
            guard unpacked.count <= Self.manifestLimit else {
                throw SteamProto.DecodingError(reason: "manifest of \(unpacked.count) bytes")
            }
            var manifest = try SteamDepotManifest(unpacked)
            if manifest.filenamesEncrypted {
                try manifest.decryptFilenames(key: key)
            }
            return manifest
        }
    }

    func download(
        _ manifest: SteamDepotManifest,
        app: UInt32,
        depot: UInt32,
        onlyPrefix: String? = nil,
        into directory: URL,
        progress: @escaping @Sendable (_ done: UInt64, _ total: UInt64) -> Void,
    ) async throws {
        let key = try await depotKey(app: app, depot: depot)
        let root = directory.standardizedFileURL
        let files: [SteamDepotManifest.File] = if let onlyPrefix {
            manifest.files.filter { $0.path.lowercased().hasPrefix(onlyPrefix.lowercased()) }
        } else {
            manifest.files
        }
        let totalSize = files.reduce(UInt64(0)) { $0 + $1.size }
        let needed = Int64(clamping: totalSize) + 128 * 1_024 * 1_024
        let measure = freeSpace
        if let available = await Task.detached(priority: .utility, operation: { measure(root) }).value,
           available < needed {
            throw Failure.insufficientSpace(needed: needed, available: available)
        }

        let fileManager = FileManager.default
        var pieces: [(file: URL, chunk: SteamDepotManifest.Chunk)] = []
        for file in files {
            let destination = try Self.destination(of: file.path, in: root)
            if file.isDirectory {
                try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
                continue
            }
            if file.linkTarget != nil {
                SteamLog.info("Steam depot \(depot): skipped link \(file.path)")
                continue
            }
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fileManager.createFile(atPath: destination.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
            }
            let handle = try FileHandle(forWritingTo: destination)
            try handle.truncate(atOffset: file.size)
            try handle.close()
            pieces += file.chunks.map { (destination, $0) }
        }

        var done: UInt64 = 0
        progress(0, totalSize)
        try await withThrowingTaskGroup(of: (URL, SteamDepotManifest.Chunk, Data).self) { group in
            var next = pieces.makeIterator()
            func addNext() {
                guard let piece = next.next() else { return }
                group.addTask { [self] in
                    (piece.file, piece.chunk, try await chunk(piece.chunk, app: app, depot: depot, key: key))
                }
            }
            for _ in 0 ..< parallelChunks { addNext() }
            while let (file, chunk, data) = try await group.next() {
                let handle = try FileHandle(forWritingTo: file)
                try handle.seek(toOffset: chunk.offset)
                try handle.write(contentsOf: data)
                try handle.close()
                done += UInt64(data.count)
                progress(done, totalSize)
                addNext()
            }
        }
    }

    nonisolated func chunk(_ chunk: SteamDepotManifest.Chunk, app: UInt32, depot: UInt32, key: Data) async throws -> Data {
        try await fetchFromAnyServer("depot/\(depot)/chunk/\(chunk.hexID)", app: app, depot: depot) { [decompressor] packed in
            try Self.unpack(packed, chunk: chunk, key: key, decompressor: decompressor)
        }
    }

    nonisolated static func unpack(
        _ packed: Data,
        chunk: SteamDepotManifest.Chunk,
        key: Data,
        decompressor: any SteamContentDecompressing,
    ) throws -> Data {
        let data = try decompressor.decompress(try SteamDepotCrypto.decrypt(packed, key: key))
        guard data.count == Int(chunk.originalSize), SteamDepotCrypto.sha1(data) == chunk.id else {
            throw Failure.chunkMismatch(chunk.hexID)
        }
        return data
    }

    nonisolated static func destination(of path: String, in root: URL) throws -> URL {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !path.hasPrefix("/"), !components.isEmpty,
              components.allSatisfy({ $0 != ".." && $0 != "." }) else { throw Failure.unsafePath(path) }
        let destination = components.reduce(root) { $0.appending(path: String($1)) }.standardizedFileURL
        guard destination.path.hasPrefix(root.path + "/") else { throw Failure.unsafePath(path) }
        return destination
    }

    nonisolated static func systemFreeSpace(at url: URL) -> Int64? {
        var current = url
        while !FileManager.default.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        let values = try? current.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    // MARK: - Content servers

    nonisolated static func requestFailure(at url: URL, error: any Error) -> String {
        let kind = url.pathComponents.contains("manifest") ? "manifest" : "chunk"
        let reason: String
        if case let Failure.http(status, _) = error {
            reason = "HTTP \(status)"
        } else {
            let failure = error as NSError
            reason = "\(failure.domain) \(failure.code)"
        }
        return "Steam content server \(url.host() ?? "?") failed to deliver the \(kind) (\(reason))"
    }

    private nonisolated func fetchFromAnyServer<Content: Sendable>(
        _ path: String,
        app: UInt32,
        depot: UInt32,
        accept: @Sendable (Data) throws -> Content,
    ) async throws -> Content {
        var lastError: any Error = Failure.noContentServers
        for round in 0 ..< Self.rounds {
            if round > 0 { try await sleep(Self.roundPause) }
            var asked: [ContentServer] = []
            while asked.count < Self.serversPerRound, let server = try await contentServer(notIn: asked) {
                asked.append(server)
                let url = server.base.appending(path: path)
                do {
                    return try accept(try await fetch(url, app: app, depot: depot))
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    lastError = error
                    await moveToBack(server)
                    SteamLog.debug(Self.requestFailure(at: url, error: error))
                }
            }
        }
        throw lastError
    }

    private func contentServer(notIn asked: [ContentServer]) async throws -> ContentServer? {
        try await contentServers().first { !asked.contains($0) }
    }

    private func moveToBack(_ server: ContentServer) {
        guard let index = servers.firstIndex(of: server) else { return }
        servers.append(servers.remove(at: index))
    }

    private func fetch(_ url: URL, app: UInt32, depot: UInt32) async throws -> Data {
        func get(_ token: String?) async throws -> Data {
            do {
                return try await fetcher.fetch(Self.address(url, token: token))
            } catch let Failure.http(status, _) {
                throw Failure.http(status: status, url: url)
            }
        }
        let host = url.host() ?? ""
        let held = cdnTokens["\(depot) \(host)"].flatMap { $0.expires > Date() ? $0 : nil }
        do {
            return try await get(held?.query)
        } catch Failure.http(status: 403, url: _) where held == nil {
            guard let token = try await cdnToken(app: app, depot: depot, host: host) else {
                throw Failure.http(status: 403, url: url)
            }
            return try await get(token)
        }
    }

    private func cdnToken(app: UInt32, depot: UInt32, host: String) async throws -> String? {
        var request = SteamProto.Writer()
        request.varint(1, UInt64(depot))
        request.string(2, host)
        request.varint(3, UInt64(app))
        let response = try await connection.serviceMethod("ContentServerDirectory.GetCDNAuthToken#1", request.data)
        let text = response.string(1) ?? ""
        let query = text.hasPrefix("?") ? String(text.dropFirst()) : text
        let expires = response.varint(2).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        cdnTokens["\(depot) \(host)"] = CDNToken(query: query.isEmpty ? nil : query, expires: expires ?? .distantFuture)
        return query.isEmpty ? nil : query
    }

    nonisolated static func address(_ url: URL, token: String?) -> URL {
        guard let token, let tokened = URL(string: url.absoluteString + "?" + token) else { return url }
        return tokened
    }

    private func contentServers() async throws -> [ContentServer] {
        if !servers.isEmpty { return servers }
        let cell = await connection.cellID
        let data = try await api.json(
            "IContentServerDirectoryService/GetServersForSteamPipe/v1/",
            query: [URLQueryItem(name: "cell_id", value: String(cell))],
        )
        servers = try Self.contentServers(fromJSON: data)
        guard !servers.isEmpty else { throw Failure.noContentServers }
        return servers
    }

    nonisolated static func contentServers(fromJSON data: Data) throws -> [ContentServer] {
        struct Directory: Decodable {
            struct Response: Decodable { let servers: [Server] }
            struct Server: Decodable {
                let type: String
                let host: String
                let https_support: String?
            }
            let response: Response
        }
        return try JSONDecoder().decode(Directory.self, from: data).response.servers.compactMap { server in
            guard server.type == "CDN" || server.type == "SteamCache" else { return nil }
            let scheme = server.https_support == "unavailable" ? "http" : "https"
            return URL(string: "\(scheme)://\(server.host)/").map(ContentServer.init)
        }
    }
}
