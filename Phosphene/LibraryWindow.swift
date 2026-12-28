import AppKit
import Propofol
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The library window: a sidebar of places, the selected place as a grid or a sortable
/// list, and an inspector for what is selected.
struct LibraryWindow: View {
    let manager: PhospheneManager
    var initialSelectionID: String?

    var body: some View {
        LibraryRoot(initialSelectionID: initialSelectionID)
            .environment(manager)
            .environment(manager.library)
            .environment(manager.library.catalog)
            .environment(manager.workshop)
            .environment(manager.downloader)
    }
}

/// Column widths, and the window minimum that holds the columns at their widest.
///
/// Never let the window be narrower than the columns can be: SwiftUI leaves the split
/// view's own minimum out of the window's `contentMinSize`, and a window below it sends
/// AppKit into an endless Update Constraints loop that ends in an exception (#35).
/// ``contentMin`` is what the browser is left with when the sidebar is at its widest; it
/// is never applied as a `.frame(minWidth:)` on the detail, which starts the same loop at
/// any window size.
///
/// The minimum counts the sidebar and the inspector only while each is shown. AppKit
/// takes the minimum for the width the browser must keep, so a column that opens in a
/// window narrower than the minimum plus the column pushes the whole split view aside
/// while it animates.
enum LibraryLayout {
    static let sidebarMin: CGFloat = 180
    static let sidebarIdeal: CGFloat = 210
    static let sidebarMax: CGFloat = 260
    /// The inspector keeps one width, so selecting a row never resizes the column.
    static let inspectorWidth: CGFloat = 280
    static let contentMin: CGFloat = 420
    static let dividers: CGFloat = 2
    static let windowMinHeight: CGFloat = 520
    /// Longer than a column takes to slide in.
    static let columnSettle: Duration = .milliseconds(500)
    /// The library window's scene and `NSWindow` identifier.
    static let windowID = "library"

    static func windowMinWidth(sidebar: Bool, inspector: Bool) -> CGFloat {
        contentMin + dividers + (sidebar ? sidebarMax : 0) + (inspector ? inspectorWidth : 0)
    }
}

// MARK: - Root

private struct LibraryRoot: View {
    let initialSelectionID: String?

    @Environment(PhospheneManager.self) private var manager
    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(WorkshopDownloadService.self) private var downloader

    /// Whether the window's minimum width counts each column. One turns true once its
    /// column has finished opening: a minimum raised as the column starts to open is the
    /// one AppKit holds the browser to.
    @State private var minimumHoldsSidebar = true
    @State private var minimumHoldsInspector = true

    var body: some View {
        @Bindable var store = store
        @Bindable var manager = manager
        @Bindable var downloader = downloader
        NavigationSplitView(columnVisibility: Binding {
            store.columnVisibility
        } set: { visibility in
            store.setColumnVisibility(visibility)
        }) {
            LibrarySidebar()
                .navigationSplitViewColumnWidth(
                    min: LibraryLayout.sidebarMin, ideal: LibraryLayout.sidebarIdeal, max: LibraryLayout.sidebarMax,
                )
        } detail: {
            LibraryDetail()
        }
        .frame(
            minWidth: LibraryLayout.windowMinWidth(sidebar: minimumHoldsSidebar, inspector: minimumHoldsInspector),
            minHeight: LibraryLayout.windowMinHeight,
        )
        .task(id: store.showsSidebar) {
            if store.showsSidebar {
                try? await Task.sleep(for: LibraryLayout.columnSettle)
                guard !Task.isCancelled else { return }
            }
            minimumHoldsSidebar = store.showsSidebar
        }
        .task(id: store.showInspector) {
            if store.showInspector {
                try? await Task.sleep(for: LibraryLayout.columnSettle)
                guard !Task.isCancelled else { return }
            }
            minimumHoldsInspector = store.showInspector
        }
        .sheet(isPresented: $store.isMakeVideosPresented) {
            MakeVideosSheet()
        }
        .sheet(item: $store.pairSheet) { selection in
            VideoPairSheet(selection: selection, completed: store.completePairEdit)
        }
        .sheet(isPresented: $downloader.isSignInSheetPresented) {
            SteamSignInSheet()
        }
        .sheet(item: $store.previewingCatalogItem) { item in
            CatalogPreviewSheet(item: item)
        }
        .quickLookPreview($store.quickLookURL, in: store.quickLookURLs)
        .modifier(CollectionDeletePrompt())
        .alert(store.pendingDelete?.title ?? "", isPresented: $store.isConfirmingDelete) {
            Button(store.pendingDelete?.isSinglePair == true ? "Delete Pair" : "Delete", role: .destructive) {
                store.confirmDelete()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: store.pendingDelete?.message ?? "")
        }
        .alert("Library Error", isPresented: Binding(
            get: { store.libraryError != nil },
            set: {
                if !$0 {
                    store.libraryError = nil
                }
            },
        ), presenting: store.libraryError) { _ in } message: { message in
            Text(verbatim: message)
        }
        .alert(manager.optimizationAlertTitle, isPresented: $manager.showOptimizationAlert) {} message: {
            Text(manager.optimizationAlertMessage)
        }
        .dropDestination(for: URL.self) { urls, _ in
            importDropped(urls)
        }
        .focusedSceneValue(store)
        // `phosphene://library/wallpaper-engine`: Sevoflurane opens the window at
        // the Wallpaper Engine section.
        .onOpenURL { url in
            if url.host == "library", url.path == "/wallpaper-engine" {
                store.section = .workshopAll
            }
        }
        .onAppear {
            store.reload()
            if let initialSelectionID, store.videoSelection.isEmpty {
                store.reveal(videoID: initialSelectionID)
            }
            if !workshop.hasScanned {
                workshop.refresh()
            }
            // Promote to a regular app for every open path (menu bar, URL scheme):
            // the window needs a Dock icon and menu bar while visible. The
            // AppDelegate's willClose observer demotes back to accessory.
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.activate()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: VideoDeploymentService.libraryChangedNotification),
        ) { _ in
            store.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workshop.refresh()
        }
        .onChange(of: downloader.isSignedIn) { _, isSignedIn in
            catalog.handleSignInChanged(isSignedIn: isSignedIn)
        }
    }

    private func importDropped(_ urls: [URL]) {
        let media = urls.filter { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return VideoDeploymentService.supportedMediaTypes.contains { type.conforms(to: $0) }
        }
        guard !media.isEmpty else { return }
        store.importVideos(media)
    }
}

// MARK: - Detail

/// The browser with its toolbar and status bar, and the inspector beside it. The
/// inspector belongs to the detail column, so showing it moves the browser alone.
private struct LibraryDetail: View {
    @Environment(LibraryStore.self) private var store
    @Environment(WorkshopLibrary.self) private var workshop

    var body: some View {
        @Bindable var store = store
        LibraryContent()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvasBackground)
            .navigationTitle(title)
            .safeAreaInset(edge: .top, spacing: 0) { DashboardHeaderStrip() }
            .safeAreaInset(edge: .bottom, spacing: 0) { LibraryStatusBar() }
            .inspector(isPresented: $store.showInspector) {
                LibraryInspector()
                    .inspectorColumnWidth(LibraryLayout.inspectorWidth)
            }
            .searchable(
                text: $store.search,
                placement: .toolbar,
                prompt: searchPrompt,
            )
            .toolbar { LibraryToolbar() }
    }

    private var searchPrompt: Text {
        switch store.section.content {
        case .videos: Text("Search Videos")
        case .downloads: Text("Search Wallpapers")
        case .transfers: Text("Search Downloads")
        case .catalog: Text("Search the Workshop")
        case .subscribed: Text("Search Subscribed")
        }
    }

    private var title: String {
        switch store.section {
        case .catalog:
            String(localized: "Workshop")
        case .subscribed:
            String(localized: "Subscribed")
        case .downloading:
            String(localized: "Downloading")
        case .allVideos:
            String(localized: "All Videos")
        case .lightDarkPairs:
            String(localized: "Light/Dark Pairs")
        case .inUse:
            String(localized: "In Use")
        case let .collection(id):
            store.collections.first { $0.id == id }?.name ?? String(localized: "Collection")
        case .workshopAll:
            String(localized: "Wallpaper Engine")
        case .workshopReady:
            String(localized: "Ready to Make")
        case let .workshopSource(id):
            workshop.sources.first { $0.id == id }?.label ?? String(localized: "Wallpaper Engine")
        }
    }
}

/// The current section's rows, or what to do when it has none.
private struct LibraryContent: View {
    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopDownloadService.self) private var downloader

    var body: some View {
        switch store.section.content {
        case .videos:
            let rows = store.videoRows
            Group {
                if !rows.isEmpty {
                    VideoBrowser(rows: rows)
                } else if !store.search.isEmpty {
                    ContentUnavailableView.search(text: store.search)
                } else {
                    VideoEmptyState()
                }
            }
            .navigationSubtitle(videoSubtitle(rows))
        case .downloads:
            let rows = store.workshopRows
            Group {
                if !rows.isEmpty {
                    WorkshopBrowser(rows: rows)
                } else if !store.search.isEmpty {
                    ContentUnavailableView.search(text: store.search)
                } else {
                    WorkshopEmptyState()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if store.hasScenesNeedingAssets, !downloader.hasSceneAssets {
                    SceneAssetsBanner()
                }
            }
            .navigationSubtitle(Text("\(rows.count) wallpapers"))
        case .transfers:
            DownloadsQueueView()
                .navigationSubtitle(transfersSubtitle)
        case .catalog:
            CatalogBrowser()
                .navigationSubtitle(catalogSubtitle)
        case .subscribed:
            SubscribedBrowser()
                .navigationSubtitle(subscribedSubtitle)
        }
    }

    private var subscribedSubtitle: String {
        guard downloader.isSignedIn, catalog.subscribedTotal > 0 else { return "" }
        let shown = catalog.filteredSubscribedItems(matching: store.search).count
        if !store.search.isEmpty {
            return String(localized: "\(shown) matching")
        }
        return String(localized: "\(catalog.subscribedTotal) wallpapers")
    }

    private var transfersSubtitle: String {
        let active = downloader.activeDownloadCount
        if active > 0 {
            return String(localized: "\(active) active")
        }
        let total = downloader.badgeCount
        return total > 0 ? String(localized: "\(total) failed") : ""
    }

    /// How many wallpapers the listing holds, in short form: "2.6M wallpapers".
    private var catalogSubtitle: String {
        guard catalog.total > 0 else { return "" }
        let count = catalog.total.formatted(.number.notation(.compactName))
        return String(localized: "\(count) wallpapers")
    }

    private func videoSubtitle(_ rows: [VideoRow]) -> String {
        if store.section == .lightDarkPairs {
            let size = ByteCountFormatter.string(fromByteCount: rows.map(\.fileSize).reduce(0, +), countStyle: .file)
            return rows.count == 1 ? String(localized: "1 pair · \(size)") : String(localized: "\(rows.count) pairs · \(size)")
        }
        guard !rows.isEmpty else { return String(localized: "\(rows.count) videos") }
        let bytes = rows.map(\.fileSize).reduce(0, +)
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return String(localized: "\(rows.count) videos · \(size)")
    }
}

// MARK: - Toolbar

private struct LibraryToolbar: ToolbarContent {
    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopDownloadService.self) private var downloader

    var body: some ToolbarContent {
        @Bindable var store = store
        @Bindable var catalog = catalog
        let content = store.section.content
        if content == .catalog {
            ToolbarItem {
                Picker("Sort", selection: $catalog.sort) {
                    ForEach(CatalogSort.allCases, id: \.self) { sort in
                        Text(verbatim: sort.name).tag(sort)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(catalog.isSearching || catalog.activeAuthor != nil)
                .help("Sort the Workshop’s wallpapers")
            }
        } else if content == .subscribed {
            if downloader.isSignedIn {
                ToolbarItem {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        catalog.reloadSubscribed()
                    }
                    .disabled(catalog.subscribedPhase == .loading)
                    .help("Refresh subscribed wallpapers from Steam")
                }
            }
        } else if content == .transfers {
            if downloader.hasFailures {
                ToolbarItem {
                    Button("Clear Failed") { downloader.clearAllFailures() }
                }
            }
            if downloader.activeDownloadCount > 0 {
                ToolbarItem {
                    Button("Cancel All") { downloader.cancelAll() }
                }
            }
        } else {
            ToolbarItem {
                Picker("View", selection: $store.viewMode) {
                    Label("Icons", systemImage: "square.grid.2x2")
                        .accessibilityLabel("Icons")
                        .tag(LibraryViewMode.icons)
                    Label("List", systemImage: "list.bullet")
                        .accessibilityLabel("List")
                        .tag(LibraryViewMode.list)
                }
                .pickerStyle(.segmented)
                .help("Show as icons or as a list")
            }
        }
        ToolbarSpacer(.fixed)
        if content == .downloads {
            ToolbarItem {
                // Prominent only while it can act: a filled button reads as the action to take.
                if store.renderableSelection.isEmpty {
                    makeVideosButton
                        .buttonStyle(.glass)
                        .disabled(true)
                } else {
                    makeVideosButton
                        .buttonStyle(.glassProminent)
                }
            }
            ToolbarItem {
                Button("Delete Download", systemImage: "trash", role: .destructive) {
                    store.requestDelete()
                }
                .disabled(!store.canDeleteSelection)
                .help("Delete the selected downloaded wallpapers")
            }
        } else if content == .videos {
            ToolbarItem {
                Button("Add Video", systemImage: "plus") {
                    store.addVideo()
                }
                .help("Add a video to the library")
            }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            Button("Inspector", systemImage: "sidebar.trailing") {
                store.toggleInspector()
            }
            .help(store.showInspector ? "Hide Inspector" : "Show Inspector")
        }
    }

    private var makeVideosButton: some View {
        Button("Make Videos…") {
            store.requestMakeVideos()
        }
        .help("Turn the selected wallpapers into looping videos")
    }
}

// MARK: - Status bar

/// The strip under the browser: where wallpapers are chosen, or the video being made,
/// and the icon size.
private struct LibraryStatusBar: View {
    @Environment(LibraryStore.self) private var store
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(WorkshopDownloadService.self) private var downloader

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 10) {
            if let current = workshop.current.flatMap(workshop.item) {
                ProgressView(value: workshop.progress)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                Text(verbatim: makingSummary(current))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Stop") { workshop.cancelAll() }
                    .buttonStyle(.link)
            } else if let summary = downloader.activeSummary {
                if summary.progress > 0 {
                    ProgressView(value: summary.progress)
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }
                Button {
                    store.section = .downloading
                } label: {
                    Text(verbatim: downloadingSummary(summary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .help("View active downloads")
                Button("Stop") { downloader.cancelAll() }
                    .buttonStyle(.link)
            } else {
                Button {
                    store.openWallpaperSettings()
                } label: {
                    Text("Wallpapers apply in System Settings \(Image(systemName: "arrow.up.right"))")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .buttonStyle(.plain)
                .layoutPriority(-1)
                .help("Open macOS Wallpaper Settings")
                WallpaperPlacementHelpButton()
            }
            Spacer(minLength: 0)
            if store.showsIcons {
                // The slider goes when the column is too narrow for it, so the status bar
                // never sets the detail column's minimum width.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Image(systemName: "photo")
                            .imageScale(.small)
                        Slider(value: $store.iconSize, in: LibraryIconSize.range)
                            .controlSize(.mini)
                            .frame(width: 96)
                            .help("Icon size")
                            .accessibilityLabel("Icon size")
                        Image(systemName: "photo")
                    }
                    Color.clear
                        .frame(width: 0, height: 0)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func makingSummary(_ item: WorkshopItem) -> String {
        let percent = workshop.progress.formatted(.percent.precision(.fractionLength(0)))
        let waiting = workshop.queue.count
        let base = String(localized: "Making “\(item.title)” · \(percent)")
        return waiting > 0 ? String(localized: "\(base) · \(waiting) waiting") : base
    }

    private func downloadingSummary(_ summary: (title: String, progress: Double, count: Int)) -> String {
        let percent = summary.progress.formatted(.percent.precision(.fractionLength(0)))
        if summary.count > 1 {
            return String(localized: "Downloading \(summary.count) items · \(percent)")
        }
        return summary.progress > 0
            ? String(localized: "Downloading “\(summary.title)” · \(percent)")
            : String(localized: "Downloading “\(summary.title)”…")
    }
}

/// Prompts the user to download Wallpaper Engine's shared scene assets once so downloaded
/// Scene wallpapers can be baked into low-memory videos.
private struct SceneAssetsBanner: View {
    @Environment(WorkshopDownloadService.self) private var downloader

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Scene wallpapers need Wallpaper Engine’s shared assets (one-time download) to bake into looping videos.")
                    .font(.callout)
                if let error = downloader.assetsError {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Spacer(minLength: 12)
            if downloader.isDownloadingAssets {
                ProgressView(value: downloader.assetsProgress)
                    .frame(width: 96)
                Button("Cancel") { downloader.cancelAssetsDownload() }
            } else {
                Button("Download Shared Scene Assets") {
                    downloader.downloadSceneAssets()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }
}

/// FlClash-inspired top dashboard KPI strip + quick type filter pills for Workshop & Subscribed.
private struct DashboardHeaderStrip: View {
    @Environment(PhospheneManager.self) private var manager
    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopDownloadService.self) private var downloader

    private var showsKindFilter: Bool {
        (store.section.content == .catalog && catalog.activeAuthor == nil)
            || store.section.content == .subscribed
    }

    var body: some View {
        let prefs = manager.prefsService
        let active = prefs.selections.first
        let isPaused = prefs.userPaused || prefs.alwaysPauseDesktop
        HStack(spacing: 8) {
            // Active Desktop Wallpaper KPI pill
            Button {
                if active != nil {
                    store.section = .inUse
                } else {
                    store.openWallpaperSettings()
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(active == nil ? Color.secondary.opacity(0.45) : (isPaused ? Color.orange : Color.green))
                        .frame(width: 7, height: 7)
                    Text("Desktop")
                        .foregroundStyle(.secondary)
                    Text(verbatim: active?.videoName ?? String(localized: "Not Set"))
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
                }
            }
            .buttonStyle(.plain)
            .help("View currently active desktop wallpaper")

            // Power / GPU Optimization KPI pill
            HStack(spacing: 6) {
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(prefs.pauseWhenOccluded ? Color.accentColor : Color.secondary)
                Text("GPU Eco")
                    .foregroundStyle(.secondary)
                Text(prefs.pauseWhenOccluded ? "On" : "Off")
                    .fontWeight(.medium)
                    .foregroundStyle(prefs.pauseWhenOccluded ? Color.accentColor : Color.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
            }
            .help("Pause playback automatically when displays are covered")

            if downloader.activeDownloadCount > 0 {
                Button {
                    store.section = .downloading
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                        Text("\(downloader.activeDownloadCount) downloading")
                            .fontWeight(.medium)
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.8)
                    }
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            if showsKindFilter {
                HStack(spacing: 5) {
                    ForEach(CatalogStore.KindFilter.allCases, id: \.self) { filter in
                        let selected = catalog.kindFilter == filter
                        Button {
                            catalog.kindFilter = filter
                        } label: {
                            Text(verbatim: filter.label)
                                .font(.caption.weight(selected ? .semibold : .medium))
                                .foregroundStyle(selected ? Theme.onAccent : Color.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Theme.cardSurface),
                                    in: Capsule(),
                                )
                                .overlay {
                                    if !selected {
                                        Capsule()
                                            .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(Theme.canvasBackground)
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - Empty states

private struct VideoEmptyState: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch store.section {
            case .lightDarkPairs:
                ContentUnavailableView {
                    Label {
                        Text("No Light/Dark Pairs")
                    } icon: {
                        Image(.lightDarkPair)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 34, height: 34)
                            .foregroundStyle(Color.accentColor)
                    }
                } description: {
                    Text("Select two videos in All Videos to create a light/dark pair.")
                } actions: {
                    Button("All Videos") { store.section = .allVideos }
                        .buttonStyle(.borderedProminent)
                    Button("Light/Dark Pair Converter…") { openWindow(value: PairConverterRequest.blank) }
                        .buttonStyle(.bordered)
                }
            case .collection:
                ContentUnavailableView {
                    Label("No Videos in This Collection", systemImage: "rectangle.stack")
                } description: {
                    Text("In All Videos, Control-click videos and choose Add to Collection.")
                } actions: {
                    Button("All Videos") { store.section = .allVideos }
                        .buttonStyle(.borderedProminent)
                }
            case .inUse:
                ContentUnavailableView {
                    Label("No Wallpaper in Use", systemImage: "play.rectangle")
                } description: {
                    Text("Choose a Phosphene video in System Settings › Wallpaper.")
                } actions: {
                    Button("Open Wallpaper Settings") { store.openWallpaperSettings() }
                        .buttonStyle(.borderedProminent)
                }
            default:
                ContentUnavailableView {
                    Label("No Videos", systemImage: "film.stack")
                } description: {
                    Text("Add a video to use as your wallpaper, or drop one here.")
                } actions: {
                    Button("Add Video…") { store.addVideo() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 440)
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
        .padding(24)
    }
}

private struct WorkshopEmptyState: View {
    @Environment(LibraryStore.self) private var store
    @Environment(WorkshopLibrary.self) private var workshop

    var body: some View {
        if store.section == .workshopReady, !workshop.items.isEmpty {
            ContentUnavailableView {
                Label("Nothing to Make", systemImage: "checkmark.circle")
            } description: {
                Text("Video wallpapers are added to All Videos automatically. Downloaded Scene wallpapers appear here to bake into low-memory videos.")
            } actions: {
                Button("Browse Steam Workshop") { store.section = .catalog }
                    .buttonStyle(.borderedProminent)
            }
        } else if !workshop.sources.isEmpty {
            ContentUnavailableView {
                Label("No Wallpapers Yet", systemImage: "square.and.arrow.down")
            } description: {
                Text("Browse the Steam Workshop inside DriftWall to download video or scene wallpapers.")
            } actions: {
                Button("Browse Steam Workshop") { store.section = .catalog }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            getStarted
        }
    }

    private var getStarted: some View {
        VStack(spacing: 0) {
            ContentUnavailableView {
                Label("Steam Workshop Wallpapers on Your Mac", systemImage: "wand.and.sparkles")
            } description: {
                Text("""
                Browse the Steam Workshop inside DriftWall, scan a Steam QR code to download directly, \
                and run wallpapers through macOS’s native wallpaper pipeline with minimal memory usage.
                """)
            } actions: {
                Button("Browse Steam Workshop") { store.section = .catalog }
                    .buttonStyle(.borderedProminent)
                Button("Add Folder…") { workshop.chooseFolder() }
                    .help("A Steam folder or any local folder of Wallpaper Engine wallpapers")
            }
            Text("Wallpaper Engine is a trademark of Wallpaper Engine Team; Steam is a trademark of Valve Corporation. DriftWall is an independent app.")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 48)
                .padding(.bottom, 20)
        }
    }
}

// MARK: - Menu commands

/// Every library action in the menu bar, with keyboard shortcuts.
struct LibraryCommands: Commands {
    @FocusedValue(LibraryStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Add Video…") { store?.addVideo() }
                .keyboardShortcut("o")
                .disabled(store == nil)
            Button("Add Wallpaper Engine Folder…") { store?.addFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("New Collection") { store?.newCollection() }
                .keyboardShortcut("n")
                .disabled(store == nil)
            Button("Custom Conversion…") { openWindow(id: "custom-conversion") }
            Button("Light/Dark Pair Converter…") { openWindow(value: PairConverterRequest.blank) }
            Divider()
            let pair = store.flatMap { $0.pairAction(for: $0.videoSelection) }
            Button(pair?.actionTitle ?? "Create Pair…") {
                store?.pairSheet = pair
            }
            .disabled(pair == nil)
            Button("Make Videos…") { store?.requestMakeVideos() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(store?.renderableSelection.isEmpty ?? true)
            Divider()
            Button("Quick Look") { store?.toggleQuickLook() }
                .keyboardShortcut("y")
                .disabled(!(store?.canPreviewSelection ?? false))
            Button("Show in Finder") { store?.showSelectionInFinder() }
                .keyboardShortcut("r")
                .disabled(!(store?.hasLocalSelection ?? false))
            Button("Delete…") { store?.requestDelete() }
                .keyboardShortcut(.delete)
                .disabled(!(store?.canDeleteSelection ?? false))
        }
        CommandGroup(before: .sidebar) {
            if let store {
                Picker("View", selection: Bindable(store).viewMode) {
                    Text("as Icons").tag(LibraryViewMode.icons)
                        .keyboardShortcut("1")
                    Text("as List").tag(LibraryViewMode.list)
                        .keyboardShortcut("2")
                }
                .pickerStyle(.inline)
            }
            Button("Make Icons Larger") { store?.stepIconSize(by: 1) }
                .keyboardShortcut("+")
                .disabled(store?.showsIcons != true)
            Button("Make Icons Smaller") { store?.stepIconSize(by: -1) }
                .keyboardShortcut("-")
                .disabled(store?.showsIcons != true)
            Divider()
        }
        SidebarCommands()
        CommandGroup(after: .sidebar) {
            Button(store?.showInspector == true ? "Hide Inspector" : "Show Inspector") {
                store?.toggleInspector()
            }
            .keyboardShortcut("i", modifiers: [.command, .control])
            .disabled(store == nil)
        }
    }
}
