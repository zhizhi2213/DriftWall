import Propofol
import SwiftUI

extension CatalogSort {
    var name: String {
        switch self {
        case .trending: String(localized: "Trending")
        case .mostSubscribed: String(localized: "Most Subscribed")
        case .newest: String(localized: "Newest")
        }
    }
}

/// The Steam Workshop's wallpapers as a grid that loads a page at a time.
struct CatalogBrowser: View {
    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopLibrary.self) private var workshop

    private enum Timing {
        /// How long typing rests before the search runs.
        static let searchPause: Duration = .milliseconds(400)
    }

    var body: some View {
        Group {
            if let author = catalog.activeAuthor {
                authorContent(author)
            } else {
                browseContent
            }
        }
        .task {
            catalog.loadIfNeeded()
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            catalog.loadSubscribedIfNeeded()
        }
        .task(id: store.search) {
            guard catalog.activeAuthor == nil else { return }
            try? await Task.sleep(for: Timing.searchPause)
            guard !Task.isCancelled else { return }
            catalog.search(for: store.search)
        }
    }

    private var browseContent: some View {
        let visibleItems = catalog.filteredItems
        return Group {
            if !visibleItems.isEmpty {
                LibraryGrid(tiles: tiles(for: visibleItems), selection: catalog.selection, tileAspect: 16 / 10) {
                    catalog.loadMore()
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { footer(phase: catalog.phase, retry: catalog.loadMore) }
            } else if !catalog.items.isEmpty, catalog.kindFilter != .all {
                ContentUnavailableView {
                    Label("No \(catalog.kindFilter.label) Wallpapers Loaded", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Switch back to All or load more wallpapers from the Workshop.")
                } actions: {
                    Button("Show All") { catalog.kindFilter = .all }
                        .buttonStyle(.borderedProminent)
                    Button("Load More") { catalog.loadMore() }
                }
            } else {
                switch catalog.phase {
                case .failed:
                    unreachable
                case .loaded:
                    ContentUnavailableView.search(text: store.search)
                case .idle, .loading:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !catalog.followedCreators.isEmpty {
                followedCreatorsBar
            }
        }
    }

    private func authorContent(_ author: FollowedCreator) -> some View {
        let visibleItems = catalog.filteredAuthorItems(matching: store.search)
        return Group {
            if !visibleItems.isEmpty {
                LibraryGrid(tiles: tiles(for: visibleItems), selection: catalog.authorSelection, tileAspect: 16 / 10) {
                    if store.search.isEmpty {
                        catalog.loadMoreAuthor()
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { footer(phase: catalog.authorPhase, retry: catalog.loadMoreAuthor) }
            } else {
                switch catalog.authorPhase {
                case .failed:
                    ContentUnavailableView {
                        Label("Couldn’t Load Creator’s Wallpapers", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("Check your internet connection and try again.")
                    } actions: {
                        Button("Try Again") { catalog.loadMoreAuthor() }
                            .buttonStyle(.borderedProminent)
                        Button("Back to Workshop") { catalog.closeAuthor() }
                    }
                case .loaded:
                    if !store.search.isEmpty {
                        ContentUnavailableView.search(text: store.search)
                    } else {
                        ContentUnavailableView {
                            Label("No Public Wallpapers", systemImage: "person.crop.square")
                        } description: {
                            Text("This creator has no public Wallpaper Engine items.")
                        } actions: {
                            Button("Back to Workshop") { catalog.closeAuthor() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                case .idle, .loading:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            authorHeaderBar(author)
        }
    }

    private var followedCreatorsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Label("Following", systemImage: "person.2.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 2)

                ForEach(catalog.followedCreators) { creator in
                    Button {
                        store.openAuthor(id: creator.id, name: creator.name)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.accentColor)
                            Text(verbatim: creator.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.cardSurface, in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("View Creator’s Wallpapers") {
                            store.openAuthor(id: creator.id, name: creator.name)
                        }
                        Button("Open in Steam") {
                            NSWorkspace.shared.open(creator.profileWorkshopURL)
                        }
                        Divider()
                        Button("Unfollow Creator", role: .destructive) {
                            catalog.unfollow(creatorID: creator.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .background(Theme.canvasBackground)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func authorHeaderBar(_ author: FollowedCreator) -> some View {
        let following = catalog.isFollowing(creatorID: author.id)
        return HStack(spacing: 10) {
            Button {
                catalog.closeAuthor()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Back to Workshop")
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.pillFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text(verbatim: author.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                if catalog.authorTotal > 0 {
                    Text("\(catalog.authorTotal) wallpapers")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Spacer(minLength: 8)

            Button {
                catalog.toggleFollow(creatorID: author.id, name: author.name)
            } label: {
                Label(
                    following ? "Following" : "Follow Creator",
                    systemImage: following ? "checkmark" : "plus",
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(following ? Color.primary : Theme.onAccent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    following ? AnyShapeStyle(Theme.pillFill) : AnyShapeStyle(Color.accentColor),
                    in: Capsule(),
                )
            }
            .buttonStyle(.plain)

            Button {
                NSWorkspace.shared.open(author.profileWorkshopURL)
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Theme.pillFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Creator in Steam")
            .help("Open creator’s Steam Workshop page")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Theme.cardSurface)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func tiles(for items: [CatalogItem]) -> [LibraryTileModel] {
        catalogTiles(for: items, catalog: catalog, workshop: workshop, showSubscribedBadge: true)
    }

    /// Under the grid while a further page loads, or when it could not.
    @ViewBuilder
    private func footer(phase: CatalogStore.Phase, retry: @escaping () -> Void) -> some View {
        switch phase {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        case .failed:
            HStack(spacing: 8) {
                Text("Couldn’t load more wallpapers.")
                    .foregroundStyle(.secondary)
                Button("Try Again") { retry() }
                    .buttonStyle(.link)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        case .idle, .loaded:
            EmptyView()
        }
    }

    private var unreachable: some View {
        ContentUnavailableView {
            Label("Can’t Reach the Workshop", systemImage: "wifi.exclamationmark")
        } description: {
            Text("Check your internet connection, or open the Workshop in Steam.")
        } actions: {
            Button("Try Again") { catalog.loadMore() }
            Button("Open Steam Workshop") { workshop.openWorkshop() }
        }
    }
}

/// Shared tile builder for Workshop and Subscribed remote grids.
@MainActor
private func catalogTiles(
    for items: [CatalogItem],
    catalog: CatalogStore,
    workshop: WorkshopLibrary,
    showSubscribedBadge: Bool,
) -> [LibraryTileModel] {
    let downloaded = Set(workshop.items.map(\.id))
    return items.map { item in
        let status = catalog.status(of: item.id, downloaded: downloaded)
        let mediaInfo = workshop.videoInfo[item.id] ?? catalog.probedInfo(for: item.id)
        let isUnsupported = mediaInfo?.isSupported == false || item.kind == .web || item.kind == .application
        let badge: LibraryTileModel.Badge? = switch status {
        case .available: isUnsupported ? .unsupported : nil
        case let .downloading(progress, _, _):
            progress > 0
                ? .working(label: progress.formatted(.percent.precision(.fractionLength(0))), progress: progress)
                : .getting
        case .failed: .failed
        case .downloaded: .downloaded
        }
        let help = switch status {
        case .available: mediaInfo?.unsupportedReason ?? mediaInfo?.supportSummary ?? ""
        case .downloading: String(localized: "Downloading from Steam")
        case let .failed(reason): reason
        case .downloaded: mediaInfo?.supportSummary ?? String(localized: "Downloaded")
        }
        let actionState: LibraryTileModel.ActionState = switch status {
        case .available: .available
        case let .downloading(progress, _, _): .downloading(progress)
        case .failed: .failed
        case .downloaded: .downloaded
        }
        let sizeText = item.fileSize > 0
            ? ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file)
            : nil
        let subsText: String = if let mediaInfo, !mediaInfo.isSupported {
            mediaInfo.supportSummary
        } else if item.subscriptions > 0 {
            String(localized: "\(item.subscriptions.formatted(.number.notation(.compactName))) subscribers")
        } else {
            item.kind.name
        }
        let dateText = item.updated > Date(timeIntervalSince1970: 0)
            ? item.updated.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
            : nil
        return LibraryTileModel(
            id: item.id, title: item.title, image: item.preview, imageFit: .fill, video: nil,
            placeholderSymbol: item.kind.symbol, isDimmed: isUnsupported, badge: badge, help: help,
            animatesRemotePreview: true,
            isSubscribed: showSubscribedBadge && catalog.isSubscribed(item.id),
            kindLabel: mediaInfo?.formatLabel ?? item.kind.name,
            sizeLabel: sizeText,
            subtitle: subsText,
            trailingMeta: dateText,
            actionState: actionState,
        )
    }
}

/// Wallpaper Engine items subscribed by the signed-in Steam account.
struct SubscribedBrowser: View {
    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(WorkshopDownloadService.self) private var downloader

    var body: some View {
        Group {
            if !downloader.isSignedIn {
                signInPrompt
            } else {
                let items = catalog.filteredSubscribedItems(matching: store.search)
                if !items.isEmpty {
                    LibraryGrid(
                        tiles: catalogTiles(for: items, catalog: catalog, workshop: workshop, showSubscribedBadge: false),
                        selection: catalog.subscribedSelection,
                        tileAspect: 16 / 10,
                    ) {
                        if store.search.isEmpty {
                            catalog.loadMoreSubscribed()
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { footer }
                } else if !catalog.subscribedItems.isEmpty, catalog.kindFilter != .all, store.search.isEmpty {
                    ContentUnavailableView {
                        Label("No \(catalog.kindFilter.label) Wallpapers in Subscribed", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("Switch the filter back to All to view your other subscribed wallpapers.")
                    } actions: {
                        Button("Show All") { catalog.kindFilter = .all }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    switch catalog.subscribedPhase {
                    case .failed:
                        failedState
                    case .loaded:
                        if !store.search.isEmpty {
                            ContentUnavailableView.search(text: store.search)
                        } else {
                            emptySubscribed
                        }
                    case .idle, .loading:
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .task(id: downloader.isSignedIn) {
            if downloader.isSignedIn {
                catalog.loadSubscribedIfNeeded()
            } else {
                catalog.clearSubscribed()
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch catalog.subscribedPhase {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        case .failed:
            HStack(spacing: 8) {
                Text("Couldn’t load more subscribed wallpapers.")
                    .foregroundStyle(.secondary)
                Button("Try Again") { catalog.loadMoreSubscribed() }
                    .buttonStyle(.link)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        case .idle, .loaded:
            EmptyView()
        }
    }

    private var signInPrompt: some View {
        ContentUnavailableView {
            Label("Sign In to Steam", systemImage: "qrcode")
        } description: {
            Text("Scan a Steam QR code to view and download wallpapers you’ve subscribed to on the Steam Workshop.")
        } actions: {
            Button("Sign In with Steam QR…") { downloader.presentSignIn() }
                .buttonStyle(.borderedProminent)
        }
    }

    private var emptySubscribed: some View {
        ContentUnavailableView {
            Label("No Subscribed Wallpapers", systemImage: "star.square.on.square")
        } description: {
            Text("Wallpapers you subscribe to in Wallpaper Engine’s Steam Workshop appear here.")
        } actions: {
            Button("Browse Steam Workshop") { store.section = .catalog }
                .buttonStyle(.borderedProminent)
            Button("Refresh") { catalog.reloadSubscribed() }
        }
    }

    private var failedState: some View {
        ContentUnavailableView {
            Label("Couldn’t Load Subscribed Wallpapers", systemImage: "wifi.exclamationmark")
        } description: {
            Text(verbatim: catalog.subscribedError ?? String(localized: "Check your internet connection and try again."))
        } actions: {
            Button("Try Again") { catalog.reloadSubscribed() }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// Large animated preview modal for Workshop and Subscribed items (double-click, Space, or inspector click).
struct CatalogPreviewSheet: View {
    let item: CatalogItem

    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var staticImage: NSImage?
    @State private var animatedImage: NSImage?
    @State private var isLoadingAnimated = false
    @State private var isPlayingAnimation = true

    private var status: CatalogStore.Status {
        catalog.status(of: item.id, downloaded: workshop.item(item.id) == nil ? [] : [item.id])
    }

    private var position: (index: Int, total: Int)? {
        store.catalogPreviewPosition(of: item)
    }

    private var canStepBackward: Bool {
        (position?.index ?? 0) > 0
    }

    private var canStepForward: Bool {
        guard let position else { return false }
        return position.index + 1 < position.total
    }

    var body: some View {
        VStack(spacing: 0) {
            previewCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)

            if let subError = catalog.subscriptionError(for: item.id) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                    Text(verbatim: subError)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(.red.opacity(0.08))
            }

            Divider()

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    let mediaInfo = workshop.videoInfo[item.id] ?? catalog.probedInfo(for: item.id)
                    HStack(spacing: 8) {
                        Text(verbatim: mediaInfo?.formatLabel ?? item.kind.name)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                        if let mediaInfo {
                            Label(
                                mediaInfo.supportSummary,
                                systemImage: mediaInfo.isSupported ? "checkmark.circle.fill" : "nosign",
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(mediaInfo.isSupported ? Color.green : Color.secondary)
                        } else if catalog.remoteProbes[item.id] == .probing {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        if item.fileSize > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                                .monospacedDigit()
                        }
                        if item.subscriptions > 0 {
                            Text("\(item.subscriptions.formatted()) subscribers")
                                .monospacedDigit()
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .frame(minWidth: 0, alignment: .leading)

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    if let creatorID = item.creatorID {
                        Button {
                            dismiss()
                            store.openAuthor(id: creatorID)
                        } label: {
                            Label("More by Creator", systemImage: "person.crop.circle")
                        }
                        .buttonStyle(.bordered)
                        .help("View all wallpapers by this creator")
                    }
                    subscriptionButton
                    actionControls
                    Button {
                        workshop.openWorkshopPage(ofID: item.id)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Open Workshop Page")
                    .help("Open Workshop Page")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 660, idealWidth: 760, minHeight: 560, idealHeight: 640)
        .onKeyPress(.space) {
            dismiss()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            store.stepCatalogPreview(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            store.stepCatalogPreview(by: 1)
            return .handled
        }
        .task(id: item.id) {
            if workshop.videoInfo[item.id] == nil {
                catalog.probeIfNeeded(itemID: item.id)
            }
        }
        .task(id: item.preview) {
            isPlayingAnimation = !reduceMotion
            staticImage = ThumbnailCache.cached(item.preview)
            animatedImage = PreviewImage.cachedRemoteAnimated(at: item.preview)
            guard let url = item.preview else {
                isLoadingAnimated = false
                return
            }
            if staticImage == nil {
                staticImage = await ThumbnailCache.image(at: url)
            }
            guard !Task.isCancelled else { return }
            if animatedImage == nil {
                isLoadingAnimated = true
                let loaded = await PreviewImage.remoteAnimated(at: url)
                guard !Task.isCancelled else { return }
                animatedImage = loaded
                isLoadingAnimated = false
            }
        }
    }

    private var previewCanvas: some View {
        ZStack {
            if let animatedImage {
                AnimatedImageView(image: animatedImage, isAnimating: appearsActive && isPlayingAnimation)
                    .aspectRatio(animatedImage.pixelSize.width / max(animatedImage.pixelSize.height, 1), contentMode: .fit)
                    .padding(24)
            } else if let staticImage {
                Image(nsImage: staticImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(24)
            } else {
                Image(systemName: item.kind.symbol)
                    .font(.system(size: 42))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .top) {
            HStack(spacing: 8) {
                if let position, position.total > 1 {
                    Text("\(position.index + 1) / \(position.total)")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.55), in: Capsule())
                }
                Spacer()
                if isLoadingAnimated {
                    ProgressView()
                        .controlSize(.small)
                        .padding(6)
                        .background(.black.opacity(0.55), in: Circle())
                }
                if animatedImage != nil {
                    canvasIconButton(
                        systemName: isPlayingAnimation ? "pause.fill" : "play.fill",
                        label: isPlayingAnimation ? String(localized: "Pause Preview Animation") : String(localized: "Play Preview Animation"),
                    ) {
                        isPlayingAnimation.toggle()
                    }
                }
                canvasIconButton(systemName: "xmark", label: String(localized: "Close")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(14)
        }
        .overlay(alignment: .leading) {
            if canStepBackward {
                canvasIconButton(systemName: "chevron.left", label: String(localized: "Previous Wallpaper")) {
                    store.stepCatalogPreview(by: -1)
                }
                .padding(.leading, 14)
            }
        }
        .overlay(alignment: .trailing) {
            if canStepForward {
                canvasIconButton(systemName: "chevron.right", label: String(localized: "Next Wallpaper")) {
                    store.stepCatalogPreview(by: 1)
                }
                .padding(.trailing, 14)
            }
        }
    }

    private func canvasIconButton(systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.55), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private var subscriptionButton: some View {
        let subscribed = catalog.isSubscribed(item.id)
        let busy = catalog.isUpdatingSubscription(item.id)
        return Button {
            catalog.toggleSubscription(for: item)
        } label: {
            if busy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Label(
                    subscribed ? "Subscribed" : "Subscribe",
                    systemImage: subscribed ? "star.fill" : "star",
                )
            }
        }
        .buttonStyle(.bordered)
        .disabled(busy)
        .help(subscribed ? "Unsubscribe from this Steam Workshop wallpaper" : "Subscribe to this wallpaper on Steam Workshop")
    }

    @ViewBuilder
    private var actionControls: some View {
        switch status {
        case .downloaded:
            if let made = workshop.records[item.id] {
                Button("Show in Library") {
                    dismiss()
                    store.reveal(videoID: made.entryID)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Show in All Wallpapers") {
                    dismiss()
                    store.reveal(downloadID: item.id)
                }
                .buttonStyle(.borderedProminent)
            }
        case let .downloading(progress, _, _):
            HStack(spacing: 8) {
                ProgressView(value: progress > 0 ? progress : nil)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Button("Cancel") { catalog.cancel(item.id) }
            }
        case .failed:
            Button("Try Again") { catalog.get(item.id) }
                .buttonStyle(.borderedProminent)
        case .available:
            Button("Download") { catalog.get(item.id) }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// Active and failed native Steam downloads (wallpapers and shared scene assets).
struct DownloadsQueueView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(WorkshopDownloadService.self) private var downloader

    private var filteredEntries: [WorkshopDownloadService.QueueEntry] {
        let query = store.search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return downloader.orderedEntries }
        return downloader.orderedEntries.filter { entry in
            entry.id.localizedStandardContains(query)
                || (entry.meta?.title.localizedStandardContains(query) ?? false)
        }
    }

    private var showsAssetsRow: Bool {
        downloader.isDownloadingAssets || downloader.assetsError != nil
    }

    var body: some View {
        let entries = filteredEntries
        if entries.isEmpty, !showsAssetsRow {
            if !store.search.isEmpty {
                ContentUnavailableView.search(text: store.search)
            } else {
                ContentUnavailableView {
                    Label("No Active Downloads", systemImage: "arrow.down.circle")
                } description: {
                    Text("Wallpapers you download from the Steam Workshop appear here with live progress.")
                } actions: {
                    Button("Browse Steam Workshop") { store.section = .catalog }
                        .buttonStyle(.borderedProminent)
                }
            }
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    summaryCard(entries: entries)
                    if showsAssetsRow {
                        assetsCard
                    }
                    ForEach(entries) { entry in
                        downloadCard(entry)
                    }
                }
                .padding(20)
            }
        }
    }

    private func summaryCard(entries: [WorkshopDownloadService.QueueEntry]) -> some View {
        let activeCount = downloader.activeDownloadCount
        let failedCount = entries.count {
            if case .failed = $0.state { return true }
            return false
        } + (downloader.assetsError != nil ? 1 : 0)
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.15))
                Image(systemName: activeCount > 0 ? "arrow.down.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(activeCount > 0 ? Color.accentColor : Color.red)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(activeCount > 0
                    ? String(localized: "Downloading \(activeCount) items")
                    : String(localized: "\(failedCount) failed transfers"))
                    .font(.headline)
                    .monospacedDigit()
                if let summary = downloader.activeSummary {
                    let pct = summary.progress.formatted(.percent.precision(.fractionLength(0)))
                    Text(verbatim: "\(summary.title) · \(pct)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .monospacedDigit()
                } else {
                    Text("Retry failed downloads or clear them from the queue.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 12)

            if downloader.hasFailures {
                Button("Clear Failed") { downloader.clearAllFailures() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if activeCount > 0 {
                Button("Cancel All") { downloader.cancelAll() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
    }

    private var assetsCard: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.pillFill)
                .frame(width: 76, height: 46)
                .overlay {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Shared Scene Assets")
                        .font(.callout.weight(.semibold))
                    Text("Required for Scenes")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.pillFill, in: Capsule())
                }
                if downloader.isDownloadingAssets {
                    ProgressView(value: downloader.assetsProgress)
                        .tint(Color.accentColor)
                    HStack {
                        Text("Downloading shared textures and shaders…")
                        Spacer()
                        Text(downloader.assetsProgress.formatted(.percent.precision(.fractionLength(0))))
                            .foregroundStyle(Color.accentColor)
                            .fontWeight(.medium)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                } else if let error = downloader.assetsError {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            if downloader.isDownloadingAssets {
                Button("Cancel") { downloader.cancelAssetsDownload() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                HStack(spacing: 6) {
                    Button("Try Again") { downloader.downloadSceneAssets() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("Dismiss") { downloader.clearAllFailures() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .padding(14)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
    }

    private func downloadCard(_ entry: WorkshopDownloadService.QueueEntry) -> some View {
        HStack(spacing: 14) {
            RowThumbnail(
                url: entry.meta?.previewURL,
                placeholder: entry.meta?.kind?.symbol ?? "arrow.down.circle",
            )
            .frame(width: 76, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Theme.cardBorder, lineWidth: 0.5)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.meta?.title ?? String(localized: "Workshop #\(entry.id)"))
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if let kind = entry.meta?.kind {
                        Text(verbatim: kind.name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Theme.pillFill, in: Capsule())
                    }
                }
                switch entry.state {
                case let .downloading(progress, done, total):
                    if total > 0 {
                        ProgressView(value: progress)
                            .tint(Color.accentColor)
                        let doneText = ByteCountFormatter.string(fromByteCount: Int64(clamping: done), countStyle: .file)
                        let totalText = ByteCountFormatter.string(fromByteCount: Int64(clamping: total), countStyle: .file)
                        let pct = progress.formatted(.percent.precision(.fractionLength(0)))
                        HStack {
                            Text(verbatim: "\(doneText) / \(totalText)")
                            Spacer()
                            Text(verbatim: pct)
                                .foregroundStyle(Color.accentColor)
                                .fontWeight(.medium)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .tint(Color.accentColor)
                        Text("Connecting to Steam…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case let .failed(reason):
                    Text(verbatim: reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            switch entry.state {
            case .downloading:
                Button {
                    downloader.cancelDownload(itemID: entry.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(Theme.pillFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
                .help("Cancel download")
            case .failed:
                HStack(spacing: 6) {
                    Button("Try Again") { downloader.retry(itemID: entry.id) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("Dismiss") { downloader.clearFailure(itemID: entry.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .padding(14)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
    }
}
