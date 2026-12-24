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

    static let wallpaperEngineAppID: UInt32 = 431_960
    static let sharedAssetsDepotID: UInt32 = 431_961

    let session = SteamNativeSession()

    private(set) var states: [String: ItemState] = [:]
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

    // MARK: - Workshop item download

    func download(itemID: String) {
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

    func cancelDownload(itemID: String) {
        tasks.removeValue(forKey: itemID)?.cancel()
        if case .downloading = states[itemID] {
            states.removeValue(forKey: itemID)
        }
    }

    func clearFailure(itemID: String) {
        if case .failed = states[itemID] {
            states.removeValue(forKey: itemID)
        }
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
            onItemDownloaded?(itemID)
        } catch is CancellationError {
            states.removeValue(forKey: itemID)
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
