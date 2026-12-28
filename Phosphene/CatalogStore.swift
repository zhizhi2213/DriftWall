import SwiftUI

/// The Steam Workshop listing the library window browses: the wallpapers loaded so far,
/// the one selected, and the ones asked of Steam.
@Observable
final class CatalogStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        /// The last page asked for could not be read.
        case failed
    }

    enum RemoteProbeState: Equatable {
        case probing
        case probed(WorkshopVideoInfo)
        case unavailable
    }

    /// Where a listed wallpaper stands on this Mac.
    enum Status: Equatable {
        case available
        case downloading(progress: Double, done: UInt64, total: UInt64)
        case failed(String)
        case downloaded
    }

    enum KindFilter: String, CaseIterable {
        case all
        case video
        case scene

        var label: String {
            switch self {
            case .all: String(localized: "All")
            case .video: String(localized: "Video")
            case .scene: String(localized: "Scene")
            }
        }

        func matches(_ kind: WorkshopKind) -> Bool {
            switch self {
            case .all: true
            case .video: kind == .video
            case .scene: kind == .scene
            }
        }
    }

    @ObservationIgnored private unowned let downloader: WorkshopDownloadService

    private(set) var items: [CatalogItem] = []
    private(set) var phase = Phase.idle
    /// How many wallpapers the whole listing holds.
    private(set) var total = 0
    var selection: Set<String> = []
    var kindFilter = KindFilter.all

    private(set) var subscribedItems: [CatalogItem] = []
    private(set) var subscribedIDs: Set<String> = []
    private(set) var subscribedPhase = Phase.idle
    private(set) var subscribedTotal = 0
    private(set) var subscribedError: String?
    var subscribedSelection: Set<String> = []
    private(set) var subscriptionBusyIDs: Set<String> = []
    private(set) var subscriptionErrors: [String: String] = [:]
    private(set) var remoteProbes: [String: RemoteProbeState] = [:]
    @ObservationIgnored private var probeTasks: [String: Task<Void, Never>] = [:]

    /// Followed Steam Workshop creators persisted locally for quick access.
    private(set) var followedCreators: [FollowedCreator] = []
    /// Non-nil when the Workshop view is showing one creator's published wallpapers.
    private(set) var activeAuthor: FollowedCreator?
    private(set) var authorItems: [CatalogItem] = []
    private(set) var authorPhase = Phase.idle
    private(set) var authorTotal = 0
    var authorSelection: Set<String> = []

    @ObservationIgnored private var pendingSubscription: (item: CatalogItem, subscribe: Bool)?
    @ObservationIgnored private var authorPage = 0
    @ObservationIgnored private var authorPageCount = 1
    @ObservationIgnored private var authorGeneration = 0
    @ObservationIgnored private static let followedCreatorsKey = "followedWorkshopCreators"

    var sort = CatalogSort.trending {
        didSet {
            if sort != oldValue {
                reload()
            }
        }
    }

    @ObservationIgnored private var search = ""
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var pageCount = 1
    /// Counts reloads, so a page that arrives after one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var subscribedPage = 0
    @ObservationIgnored private var subscribedHasMore = true
    @ObservationIgnored private var subscribedGeneration = 0
    @ObservationIgnored private var needsSubscribedRefresh = true
    @ObservationIgnored private var isRefreshingSubscribed = false

    init(downloader: WorkshopDownloadService) {
        self.downloader = downloader
        followedCreators = Self.loadFollowedCreators()
        if downloader.isSignedIn {
            hydrateSubscribedCache()
        }
    }

    func probedInfo(for itemID: String) -> WorkshopVideoInfo? {
        if case let .probed(info) = remoteProbes[itemID] {
            return info
        }
        return nil
    }

    /// Lazily inspects a selected Steam Workshop item's depot manifest (and first chunk for
    /// `.webm`) when signed into Steam, caching the format and compatibility in memory.
    func probeIfNeeded(itemID: String) {
        guard downloader.isSignedIn else { return }
        switch remoteProbes[itemID] {
        case .probing, .probed, .unavailable:
            return
        case nil:
            break
        }
        remoteProbes[itemID] = .probing
        probeTasks[itemID]?.cancel()
        probeTasks[itemID] = Task { [weak self] in
            guard let self else { return }
            defer { self.probeTasks.removeValue(forKey: itemID) }
            do {
                if let info = try await self.downloader.inspectWorkshopItem(itemID: itemID) {
                    self.remoteProbes[itemID] = .probed(info)
                } else {
                    self.remoteProbes[itemID] = .unavailable
                }
            } catch is CancellationError {
                if self.remoteProbes[itemID] == .probing {
                    self.remoteProbes.removeValue(forKey: itemID)
                }
            } catch {
                self.remoteProbes[itemID] = .unavailable
            }
        }
    }

    var selectedItem: CatalogItem? {
        if activeAuthor != nil {
            return authorItems.first { authorSelection.contains($0.id) }
        }
        return items.first { selection.contains($0.id) }
    }

    func filteredAuthorItems(matching query: String) -> [CatalogItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return authorItems }
        return authorItems.filter { item in
            item.title.localizedStandardContains(trimmed) || item.id.localizedStandardContains(trimmed)
        }
    }

    var selectedSubscribedItem: CatalogItem? {
        subscribedItems.first { subscribedSelection.contains($0.id) }
    }

    var filteredItems: [CatalogItem] {
        guard kindFilter != .all else { return items }
        return items.filter { kindFilter.matches($0.kind) }
    }

    func filteredSubscribedItems(matching query: String) -> [CatalogItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return subscribedItems.filter { item in
            guard kindFilter.matches(item.kind) else { return false }
            guard !trimmed.isEmpty else { return true }
            return item.title.localizedStandardContains(trimmed) || item.id.localizedStandardContains(trimmed)
        }
    }

    /// Whether the listing is showing the result of a search.
    var isSearching: Bool {
        !search.isEmpty
    }

    // MARK: - Loading

    /// Load the first page, the first time the listing is shown.
    func loadIfNeeded() {
        if phase == .idle {
            loadInitialOrCached()
        }
    }

    /// Search the Workshop for `text`; empty text shows the sorted listing.
    func search(for text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != search else { return }
        search = text
        reload()
    }

    /// Load the next page, when there is one. The grid asks as its last tile appears.
    func loadMore() {
        guard phase != .loading, page < pageCount else { return }
        phase = .loading
        let generation = generation
        let query = CatalogQuery(search: search, sort: sort, page: page + 1)
        Task(name: "Load Workshop page \(query.page)") {
            let result = try? await WorkshopCatalog.page(for: query)
            guard generation == self.generation else { return }
            guard let result else {
                phase = .failed
                return
            }
            if query.search.isEmpty, result.page == 1 {
                CatalogDiskCache.saveWorkshop(result, sort: query.sort)
            }
            let known = Set(items.map(\.id))
            items += result.items.filter { !known.contains($0.id) }
            page = result.page
            pageCount = result.pageCount
            total = result.total
            phase = .loaded
        }
    }

    private func reload() {
        generation += 1
        items = []
        selection = []
        page = 0
        pageCount = 1
        total = 0
        phase = .idle
        loadInitialOrCached()
    }

    private func loadInitialOrCached() {
        if search.isEmpty, let cached = CatalogDiskCache.loadWorkshop(sort: sort), !cached.items.isEmpty {
            items = cached.items
            page = cached.page
            pageCount = cached.pageCount
            total = cached.total
            phase = .loaded
            refreshWorkshopFirstPage(sort: sort, generation: generation)
            return
        }
        loadMore()
    }

    private func refreshWorkshopFirstPage(sort: CatalogSort, generation: Int) {
        let query = CatalogQuery(search: "", sort: sort, page: 1)
        Task(name: "Refresh Workshop page 1") {
            guard let fresh = try? await WorkshopCatalog.page(for: query) else { return }
            CatalogDiskCache.saveWorkshop(fresh, sort: sort)
            guard generation == self.generation, search.isEmpty else { return }
            if page <= 1 {
                items = fresh.items
                page = fresh.page
            }
            pageCount = fresh.pageCount
            total = fresh.total
            phase = .loaded
        }
    }

    // MARK: - Subscribed

    func loadSubscribedIfNeeded() {
        guard downloader.isSignedIn else { return }
        if subscribedPhase == .idle {
            hydrateSubscribedCache()
        }
        if !subscribedItems.isEmpty {
            if needsSubscribedRefresh {
                refreshSubscribedFirstPage()
            }
            return
        }
        if subscribedPhase == .idle {
            loadMoreSubscribed()
        }
    }

    func loadMoreSubscribed() {
        guard downloader.isSignedIn, subscribedPhase != .loading, subscribedHasMore else { return }
        subscribedPhase = .loading
        subscribedError = nil
        let generation = subscribedGeneration
        let nextPage = subscribedPage + 1
        let perPage = 50
        Task(name: "Load subscribed Workshop page \(nextPage)") {
            do {
                let result = try await downloader.fetchSubscribedPage(page: nextPage, perPage: perPage)
                guard generation == self.subscribedGeneration else { return }
                let known = Set(subscribedItems.map(\.id))
                let fresh = result.items.filter { !known.contains($0.id) }
                subscribedItems += fresh
                subscribedIDs.formUnion(result.items.map(\.id))
                subscribedPage = nextPage
                subscribedTotal = result.total
                subscribedHasMore = !result.items.isEmpty && subscribedItems.count < result.total
                subscribedPhase = .loaded
                needsSubscribedRefresh = false
                if nextPage == 1 {
                    CatalogDiskCache.saveSubscribed(items: result.items, total: result.total)
                }
            } catch is CancellationError {
                guard generation == self.subscribedGeneration else { return }
                subscribedPhase = subscribedItems.isEmpty ? .idle : .loaded
            } catch {
                guard generation == self.subscribedGeneration else { return }
                subscribedError = error.localizedDescription
                subscribedPhase = .failed
            }
        }
    }

    private func hydrateSubscribedCache() {
        guard let cached = CatalogDiskCache.loadSubscribed(), !cached.items.isEmpty else { return }
        subscribedItems = cached.items
        subscribedIDs = Set(cached.items.map(\.id))
        subscribedPage = 1
        subscribedTotal = max(cached.total, cached.items.count)
        subscribedHasMore = cached.items.count < subscribedTotal
        subscribedPhase = .loaded
        needsSubscribedRefresh = true
    }

    private func refreshSubscribedFirstPage() {
        guard downloader.isSignedIn, !isRefreshingSubscribed else { return }
        isRefreshingSubscribed = true
        let generation = subscribedGeneration
        Task(name: "Refresh subscribed Workshop page 1") {
            defer { isRefreshingSubscribed = false }
            guard let result = try? await downloader.fetchSubscribedPage(page: 1, perPage: 50) else { return }
            CatalogDiskCache.saveSubscribed(items: result.items, total: result.total)
            guard generation == self.subscribedGeneration else { return }
            needsSubscribedRefresh = false
            if subscribedPage <= 1 {
                subscribedItems = result.items
                subscribedIDs = Set(result.items.map(\.id))
                subscribedPage = 1
            } else {
                subscribedIDs.formUnion(result.items.map(\.id))
            }
            subscribedTotal = result.total
            subscribedHasMore = !result.items.isEmpty && subscribedItems.count < result.total
            subscribedPhase = .loaded
        }
    }

    func reloadSubscribed() {
        subscribedGeneration += 1
        subscribedItems = []
        subscribedIDs = []
        subscribedSelection = []
        subscribedPage = 0
        subscribedHasMore = true
        subscribedTotal = 0
        subscribedError = nil
        subscribedPhase = .idle
        needsSubscribedRefresh = false
        isRefreshingSubscribed = false
        loadMoreSubscribed()
    }

    func clearSubscribed() {
        subscribedGeneration += 1
        subscribedItems = []
        subscribedIDs = []
        subscribedSelection = []
        subscribedPage = 0
        subscribedHasMore = true
        subscribedTotal = 0
        subscribedError = nil
        subscribedPhase = .idle
        needsSubscribedRefresh = true
        isRefreshingSubscribed = false
        subscriptionBusyIDs = []
        subscriptionErrors = [:]
        pendingSubscription = nil
        CatalogDiskCache.clearSubscribed()
    }

    func isSubscribed(_ id: String) -> Bool {
        subscribedIDs.contains(id)
    }

    func isUpdatingSubscription(_ id: String) -> Bool {
        subscriptionBusyIDs.contains(id)
    }

    func subscriptionError(for id: String) -> String? {
        subscriptionErrors[id]
    }

    func toggleSubscription(id: String) {
        guard let item = item(withID: id) else { return }
        toggleSubscription(for: item)
    }

    func item(withID id: String) -> CatalogItem? {
        items.first { $0.id == id }
            ?? authorItems.first { $0.id == id }
            ?? subscribedItems.first { $0.id == id }
    }

    // MARK: - Authors & Following

    func isFollowing(creatorID: String) -> Bool {
        followedCreators.contains { $0.id == creatorID }
    }

    func creatorDisplayName(for creatorID: String) -> String {
        if let active = activeAuthor, active.id == creatorID, !active.name.isEmpty {
            return active.name
        }
        if let saved = followedCreators.first(where: { $0.id == creatorID }), !saved.name.isEmpty {
            return saved.name
        }
        return "Steam #\(creatorID.suffix(6))"
    }

    func toggleFollow(creatorID: String, name: String? = nil) {
        if let index = followedCreators.firstIndex(where: { $0.id == creatorID }) {
            followedCreators.remove(at: index)
        } else {
            let display = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = (display?.isEmpty == false ? display! : creatorDisplayName(for: creatorID))
            followedCreators.insert(FollowedCreator(id: creatorID, name: resolved, addedAt: Date()), at: 0)
        }
        Self.saveFollowedCreators(followedCreators)
    }

    func unfollow(creatorID: String) {
        followedCreators.removeAll { $0.id == creatorID }
        Self.saveFollowedCreators(followedCreators)
    }

    func openAuthor(id: String, name: String? = nil) {
        let initialName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (initialName?.isEmpty == false ? initialName! : creatorDisplayName(for: id))
        authorGeneration += 1
        activeAuthor = FollowedCreator(id: id, name: resolvedName, addedAt: Date())
        authorItems = []
        authorSelection = []
        authorPage = 0
        authorPageCount = 1
        authorTotal = 0
        authorPhase = .idle
        loadMoreAuthor()
    }

    func closeAuthor() {
        authorGeneration += 1
        activeAuthor = nil
        authorItems = []
        authorSelection = []
        authorPage = 0
        authorPageCount = 1
        authorTotal = 0
        authorPhase = .idle
    }

    func loadMoreAuthor() {
        guard let author = activeAuthor, authorPhase != .loading, authorPage < authorPageCount else { return }
        authorPhase = .loading
        let generation = authorGeneration
        let nextPage = authorPage + 1
        let creatorID = author.id
        Task(name: "Load author \(creatorID) page \(nextPage)") {
            let result = try? await WorkshopCatalog.authorPage(creatorID: creatorID, page: nextPage)
            guard generation == self.authorGeneration else { return }
            guard let result else {
                authorPhase = .failed
                return
            }
            if let realName = result.authorName, !realName.isEmpty {
                if activeAuthor?.id == creatorID {
                    activeAuthor?.name = realName
                }
                if let idx = followedCreators.firstIndex(where: { $0.id == creatorID }),
                   followedCreators[idx].name != realName {
                    followedCreators[idx].name = realName
                    Self.saveFollowedCreators(followedCreators)
                }
            }
            let known = Set(authorItems.map(\.id))
            authorItems += result.items.filter { !known.contains($0.id) }
            authorPage = result.page
            authorPageCount = result.pageCount
            authorTotal = result.total
            authorPhase = .loaded
        }
    }

    private static func loadFollowedCreators() -> [FollowedCreator] {
        guard let data = UserDefaults.standard.data(forKey: followedCreatorsKey) else { return [] }
        return (try? JSONDecoder().decode([FollowedCreator].self, from: data)) ?? []
    }

    private static func saveFollowedCreators(_ creators: [FollowedCreator]) {
        guard let data = try? JSONEncoder().encode(creators) else { return }
        UserDefaults.standard.set(data, forKey: followedCreatorsKey)
    }

    func toggleSubscription(for item: CatalogItem) {
        let shouldSubscribe = !isSubscribed(item.id)
        guard !subscriptionBusyIDs.contains(item.id) else { return }
        subscriptionErrors.removeValue(forKey: item.id)

        guard downloader.isSignedIn else {
            pendingSubscription = (item, shouldSubscribe)
            downloader.presentSignIn()
            return
        }

        performSubscriptionChange(item: item, subscribe: shouldSubscribe)
    }

    func handleSignInChanged(isSignedIn: Bool) {
        if isSignedIn {
            if let pending = pendingSubscription {
                pendingSubscription = nil
                performSubscriptionChange(item: pending.item, subscribe: pending.subscribe)
            }
            loadSubscribedIfNeeded()
        } else {
            clearSubscribed()
        }
    }

    private func performSubscriptionChange(item: CatalogItem, subscribe: Bool) {
        subscriptionBusyIDs.insert(item.id)
        subscriptionErrors.removeValue(forKey: item.id)
        let generation = subscribedGeneration
        Task(name: "\(subscribe ? "Subscribe" : "Unsubscribe") \(item.id)") {
            defer { subscriptionBusyIDs.remove(item.id) }
            do {
                try await downloader.setSubscription(itemID: item.id, subscribed: subscribe)
                guard generation == self.subscribedGeneration else { return }
                if subscribe {
                    let inserted = subscribedIDs.insert(item.id).inserted
                    if !subscribedItems.contains(where: { $0.id == item.id }) {
                        subscribedItems.insert(item, at: 0)
                    }
                    if inserted {
                        subscribedTotal = max(subscribedTotal + 1, subscribedItems.count)
                    }
                } else {
                    let removed = subscribedIDs.remove(item.id) != nil
                    subscribedItems.removeAll { $0.id == item.id }
                    subscribedSelection.remove(item.id)
                    if removed {
                        subscribedTotal = max(0, subscribedTotal - 1)
                    }
                }
                CatalogDiskCache.saveSubscribed(items: Array(subscribedItems.prefix(50)), total: subscribedTotal)
            } catch is CancellationError {
            } catch {
                subscriptionErrors[item.id] = error.localizedDescription
            }
        }
    }

    // MARK: - Getting

    /// Where `id` stands, given the ids of the wallpapers on this Mac.
    func status(of id: String, downloaded: Set<String>) -> Status {
        if downloaded.contains(id) {
            return .downloaded
        }
        switch downloader.state(for: id) {
        case let .downloading(progress, done, total):
            return .downloading(progress: progress, done: done, total: total)
        case let .failed(reason):
            return .failed(reason)
        case nil:
            return .available
        }
    }

    /// Download a wallpaper directly via DriftWall's native Steam client.
    func get(_ id: String) {
        let item = item(withID: id)
        downloader.download(itemID: id, title: item?.title, previewURL: item?.preview, kind: item?.kind)
    }

    func cancel(_ id: String) {
        downloader.cancelDownload(itemID: id)
    }
}

private nonisolated enum CatalogDiskCache {
    struct SubscribedCache: Codable {
        let items: [CatalogItem]
        let total: Int
    }

    private static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("DriftWall/catalog", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func workshopURL(sort: CatalogSort) -> URL {
        directory.appendingPathComponent("workshop-\(sort.rawValue).json")
    }

    private static var subscribedURL: URL {
        directory.appendingPathComponent("subscribed.json")
    }

    static func loadWorkshop(sort: CatalogSort) -> CatalogPage? {
        guard let data = try? Data(contentsOf: workshopURL(sort: sort)) else { return nil }
        return try? JSONDecoder().decode(CatalogPage.self, from: data)
    }

    static func saveWorkshop(_ page: CatalogPage, sort: CatalogSort) {
        guard let data = try? JSONEncoder().encode(page) else { return }
        try? data.write(to: workshopURL(sort: sort), options: .atomic)
    }

    static func loadSubscribed() -> SubscribedCache? {
        guard let data = try? Data(contentsOf: subscribedURL) else { return nil }
        return try? JSONDecoder().decode(SubscribedCache.self, from: data)
    }

    static func saveSubscribed(items: [CatalogItem], total: Int) {
        guard let data = try? JSONEncoder().encode(SubscribedCache(items: items, total: total)) else { return }
        try? data.write(to: subscribedURL, options: .atomic)
    }

    static func clearSubscribed() {
        try? FileManager.default.removeItem(at: subscribedURL)
    }
}
