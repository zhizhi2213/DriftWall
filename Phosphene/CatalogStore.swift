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

    @ObservationIgnored private var pendingSubscription: (item: CatalogItem, subscribe: Bool)?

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
        if downloader.isSignedIn {
            hydrateSubscribedCache()
        }
    }

    var selectedItem: CatalogItem? {
        items.first { selection.contains($0.id) }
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
        guard let item = items.first(where: { $0.id == id }) ?? subscribedItems.first(where: { $0.id == id }) else { return }
        toggleSubscription(for: item)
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
        let item = items.first { $0.id == id } ?? subscribedItems.first { $0.id == id }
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
