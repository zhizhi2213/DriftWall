import Foundation
import Observation

/// Coordinates Steam QR sign-in and native Workshop downloads into DriftWall's built-in folder,
/// requiring neither Steam client, SteamCMD, nor Sevoflurane/Wine.
@MainActor
@Observable
final class WorkshopDownloadService {
    enum ItemState: Equatable {
        case downloading(progress: Double, done: UInt64, total: UInt64)
        case failed(String)
    }

    struct ItemMeta: Equatable {
        let title: String
        let previewURL: URL?
        let kind: WorkshopKind?
    }

    struct QueueEntry: Identifiable, Equatable {
        let id: String
        let state: ItemState
        let meta: ItemMeta?
    }

    static let wallpaperEngineAppID: UInt32 = 431_960
    static let sharedAssetsDepotID: UInt32 = 431_961

    let session = SteamNativeSession()

    private(set) var states: [String: ItemState] = [:]
    private(set) var metadata: [String: ItemMeta] = [:]
    private(set) var order: [String] = []
    private(set) var isDownloadingAssets = false
    private(set) var assetsProgress: Double = 0
    private(set) var assetsError: String?

    var isSignInSheetPresented = false

    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var assetsTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDownloadIDs: [String] = []
    @ObservationIgnored private var pendingAssetsDownload = false

    /// Called on the main actor after a Workshop item finishes downloading.
    @ObservationIgnored var onItemDownloaded: (@MainActor (String) -> Void)?
    /// Called on the main actor after shared Scene assets finish downloading.
    @ObservationIgnored var onAssetsDownloaded: (@MainActor () -> Void)?

    init() {
        session.onChange = { [weak self] in
            self?.handleSessionChange()
        }
        Task {
            await session.restore()
        }
    }

    var isSignedIn: Bool { session.isSignedIn }
    var accountName: String? { session.accountName }

    var hasSceneAssets: Bool {
        (try? WorkshopDiscovery.builtInAssetsFolderURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    func state(for id: String) -> ItemState? {
        states[id]
    }

    var orderedEntries: [QueueEntry] {
        order.compactMap { id in
            guard let state = states[id] else { return nil }
            return QueueEntry(id: id, state: state, meta: metadata[id])
        }
    }

    var activeDownloadCount: Int {
        let items = states.values.count {
            if case .downloading = $0 { return true }
            return false
        }
        return items + (isDownloadingAssets ? 1 : 0)
    }

    var badgeCount: Int {
        states.count + ((isDownloadingAssets || assetsError != nil) ? 1 : 0)
    }

    var hasFailures: Bool {
        assetsError != nil || states.values.contains {
            if case .failed = $0 { return true }
            return false
        }
    }

    var activeSummary: (title: String, progress: Double, count: Int)? {
        let activeItems = orderedEntries.compactMap { entry -> (title: String, progress: Double)? in
            guard case let .downloading(progress, _, _) = entry.state else { return nil }
            let title = entry.meta?.title ?? String(localized: "Workshop #\(entry.id)")
            return (title, progress)
        }
        if let first = activeItems.first {
            let totalCount = activeItems.count + (isDownloadingAssets ? 1 : 0)
            let avg = activeItems.map(\.progress).reduce(0, +) / Double(activeItems.count)
            return (first.title, avg, totalCount)
        }
        if isDownloadingAssets {
            return (String(localized: "Shared Scene Assets"), assetsProgress, 1)
        }
        return nil
    }

    func presentSignIn() {
        isSignInSheetPresented = true
        if session.qr == .idle {
            session.beginQRSignIn()
        }
    }

    func dismissSignIn() {
        isSignInSheetPresented = false
        if !session.isSignedIn {
            session.cancelQRSignIn()
            pendingDownloadIDs.removeAll()
            pendingAssetsDownload = false
        }
    }

    func signOut() {
        cancelAll()
        do {
            try session.signOut()
        } catch {
            SteamLog.warn("Failed to sign out of Steam: \(error.localizedDescription)")
        }
    }

    // MARK: - Subscribed Workshop items

    func fetchSubscribedPage(page: Int, perPage: Int = 50) async throws -> (items: [CatalogItem], total: Int) {
        let client = try await session.contentClient()
        defer { session.release() }
        let result = try await client.subscribedFiles(of: Self.wallpaperEngineAppID, page: page, perPage: perPage)
        let items = result.items.compactMap { file -> CatalogItem? in
            guard file.result == 1, file.id > 0 else { return nil }
            let title = file.title.isEmpty ? String(localized: "Workshop #\(file.id)") : file.title
            return CatalogItem(
                id: String(file.id),
                title: title,
                preview: file.previewURL,
                kind: WorkshopKind(catalogTags: file.tags),
                fileSize: Int64(clamping: file.size),
                subscriptions: file.subscriptions,
                updated: file.timeUpdated ?? file.timeSubscribed ?? .distantPast,
                tags: file.tags,
                creatorID: file.creatorID,
            )
        }
        return (items, result.total)
    }

    func setSubscription(itemID: String, subscribed: Bool) async throws {
        guard let numericID = UInt64(itemID), numericID > 0 else {
            throw SteamContentClient.Failure.itemUnavailable(0, eresult: 8)
        }
        let client = try await session.contentClient()
        defer { session.release() }
        try await client.setSubscription(numericID, of: Self.wallpaperEngineAppID, subscribed: subscribed)
    }

    func inspectWorkshopItem(itemID: String) async throws -> WorkshopVideoInfo? {
        guard session.isSignedIn, let numericID = UInt64(itemID), numericID > 0 else { return nil }
        let client = try await session.contentClient()
        defer { session.release() }
        return try await client.inspectWorkshopItem(numericID, of: Self.wallpaperEngineAppID)
    }

    // MARK: - Workshop item download

    func download(itemID: String, title: String? = nil, previewURL: URL? = nil, kind: WorkshopKind? = nil) {
        if let title, !title.isEmpty {
            metadata[itemID] = ItemMeta(title: title, previewURL: previewURL, kind: kind)
        }
        if !order.contains(itemID) {
            order.insert(itemID, at: 0)
        }
        guard let numericID = UInt64(itemID), numericID > 0 else {
            states[itemID] = .failed(String(localized: "Invalid Workshop item ID."))
            return
        }
        if case .downloading = states[itemID] { return }

        guard session.isSignedIn else {
            if !pendingDownloadIDs.contains(itemID) {
                pendingDownloadIDs.append(itemID)
            }
            presentSignIn()
            return
        }

        states[itemID] = .downloading(progress: 0, done: 0, total: 0)
        tasks[itemID]?.cancel()
        tasks[itemID] = Task { [weak self] in
            guard let self else { return }
            await self.performItemDownload(itemID: itemID, numericID: numericID)
        }
    }

    func retry(itemID: String) {
        let meta = metadata[itemID]
        download(itemID: itemID, title: meta?.title, previewURL: meta?.previewURL, kind: meta?.kind)
    }

    func cancelDownload(itemID: String) {
        tasks.removeValue(forKey: itemID)?.cancel()
        if case .downloading = states[itemID] {
            states.removeValue(forKey: itemID)
            order.removeAll { $0 == itemID }
        }
    }

    func clearFailure(itemID: String) {
        if case .failed = states[itemID] {
            states.removeValue(forKey: itemID)
            order.removeAll { $0 == itemID }
        }
    }

    func clearAllFailures() {
        assetsError = nil
        let failedIDs = states.compactMap { id, state -> String? in
            if case .failed = state { return id }
            return nil
        }
        for id in failedIDs {
            states.removeValue(forKey: id)
        }
        order.removeAll { states[$0] == nil }
    }

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        assetsTask?.cancel()
        assetsTask = nil
        isDownloadingAssets = false
        states = states.filter {
            if case .downloading = $0.value { return false }
            return true
        }
        order.removeAll { states[$0] == nil }
    }

    private func performItemDownload(itemID: String, numericID: UInt64) async {
        defer { tasks.removeValue(forKey: itemID) }
        let fileManager = FileManager.default
        let staging = WorkshopDiscovery.builtInRootURL
            .appendingPathComponent(".staging-\(itemID)-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }

        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            let client = try await session.contentClient()
            defer { session.release() }

            _ = try await client.downloadWorkshopItem(
                numericID,
                of: Self.wallpaperEngineAppID,
                into: staging,
            ) { [weak self] done, total in
                let fraction = total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.states[itemID] else { return }
                    self.states[itemID] = .downloading(progress: fraction, done: done, total: total)
                }
            }

            try Task.checkCancellation()
            let destinationRoot = WorkshopDiscovery.builtInContentFolderURL
            try fileManager.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
            let destination = destinationRoot.appendingPathComponent(itemID, isDirectory: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: staging, to: destination)

            states.removeValue(forKey: itemID)
            order.removeAll { $0 == itemID }
            onItemDownloaded?(itemID)
        } catch is CancellationError {
            states.removeValue(forKey: itemID)
            order.removeAll { $0 == itemID }
        } catch {
            states[itemID] = .failed(Self.friendlyMessage(for: error))
            SteamLog.error("Workshop download \(itemID) failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Shared Scene assets (depot 431961)

    func downloadSceneAssets() {
        guard !isDownloadingAssets else { return }
        guard session.isSignedIn else {
            pendingAssetsDownload = true
            presentSignIn()
            return
        }
        isDownloadingAssets = true
        assetsProgress = 0
        assetsError = nil
        assetsTask?.cancel()
        assetsTask = Task { [weak self] in
            guard let self else { return }
            await self.performAssetsDownload()
        }
    }

    func cancelAssetsDownload() {
        assetsTask?.cancel()
        assetsTask = nil
        isDownloadingAssets = false
    }

    private func performAssetsDownload() async {
        defer {
            assetsTask = nil
            isDownloadingAssets = false
        }
        let fileManager = FileManager.default
        let staging = WorkshopDiscovery.builtInRootURL
            .appendingPathComponent(".staging-assets-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }

        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            let client = try await session.contentClient()
            defer { session.release() }

            _ = try await client.downloadDepot(
                app: Self.wallpaperEngineAppID,
                depot: Self.sharedAssetsDepotID,
                onlyPrefix: "assets/",
                into: staging,
            ) { [weak self] done, total in
                let fraction = total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
                Task { @MainActor [weak self] in
                    self?.assetsProgress = fraction
                }
            }

            try Task.checkCancellation()
            let extractedAssets = staging.appendingPathComponent("assets", isDirectory: true)
            guard fileManager.fileExists(atPath: extractedAssets.path) else {
                throw SteamContentClient.Failure.notDepotContent(UInt64(Self.sharedAssetsDepotID))
            }
            let destination = WorkshopDiscovery.builtInAssetsFolderURL
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: extractedAssets, to: destination)
            assetsProgress = 1
            onAssetsDownloaded?()
        } catch is CancellationError {
            assetsProgress = 0
        } catch {
            assetsError = Self.friendlyMessage(for: error)
            SteamLog.error("Shared scene assets download failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Session callbacks & errors

    private func handleSessionChange() {
        guard session.isSignedIn else { return }
        if isSignInSheetPresented {
            isSignInSheetPresented = false
        }
        let queued = pendingDownloadIDs
        pendingDownloadIDs.removeAll()
        for id in queued {
            download(itemID: id)
        }
        if pendingAssetsDownload {
            pendingAssetsDownload = false
            downloadSceneAssets()
        }
    }

    private static func friendlyMessage(for error: any Error) -> String {
        if case let SteamCMConnection.Failure.requestFailed(what, eresult) = error,
           what == SteamContentClient.depotKeyRequest,
           [15, 24, 40].contains(eresult) {
            return String(localized: "This Steam account does not appear to own Wallpaper Engine.")
        }
        if case SteamCMConnection.Failure.logOnRefused(84) = error {
            return String(localized: "Steam rate-limited sign-ins. Wait a few minutes and try again.")
        }
        return error.localizedDescription
    }
}
