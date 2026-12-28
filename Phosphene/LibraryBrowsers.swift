import AVFoundation
import CryptoKit
import ImageIO
import Propofol
import SwiftUI

// MARK: - Thumbnails

/// Thumbnails shared by every row and tile, so scrolling never decodes the same file
/// twice. Remote Workshop thumbnails are persisted as small JPEGs in Caches and
/// deduplicated across concurrent callers so reopening or switching tabs is instant.
nonisolated enum ThumbnailCache {
    static let maxPixels = 720
    /// Separate memory caches so local library reloads never wipe remote Workshop thumbnails.
    private nonisolated(unsafe) static let localCache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    private nonisolated(unsafe) static let remoteCache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 400
        return cache
    }()

    private actor InFlight {
        private var tasks: [URL: Task<NSImage?, Never>] = [:]

        func run(for url: URL, work: @escaping @Sendable () async -> NSImage?) async -> NSImage? {
            if let existing = tasks[url] {
                return await existing.value
            }
            let task = Task<NSImage?, Never> { await work() }
            tasks[url] = task
            let result = await task.value
            tasks[url] = nil
            return result
        }
    }

    private static let inFlight = InFlight()

    private static let diskDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DriftWall/remote-thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private static func diskURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        return diskDirectory.appendingPathComponent(hex + ".jpg")
    }

    /// The thumbnail if it was decoded before, for a first draw without a wait.
    static func cached(_ url: URL?) -> NSImage? {
        guard let url else { return nil }
        return url.isFileURL
            ? unsafe localCache.object(forKey: url as NSURL)
            : unsafe remoteCache.object(forKey: url as NSURL)
    }

    @concurrent
    static func image(at url: URL?) async -> NSImage? {
        guard let url else { return nil }
        if let hit = cached(url) {
            return hit
        }
        if url.isFileURL {
            guard let decoded = PreviewImage.thumbnail(at: url, maxPixels: maxPixels) else { return nil }
            unsafe localCache.setObject(decoded, forKey: url as NSURL)
            return decoded
        }
        return await inFlight.run(for: url) {
            if let hit = cached(url) { return hit }
            let file = diskURL(for: url)
            if FileManager.default.fileExists(atPath: file.path),
               let fromDisk = PreviewImage.thumbnail(at: file, maxPixels: maxPixels) {
                DiskCacheMaintenance.touch(file)
                unsafe remoteCache.setObject(fromDisk, forKey: url as NSURL)
                return fromDisk
            }
            if let animatedDisk = PreviewImage.cachedRemoteAnimatedDiskURL(for: url),
               let fromAnimated = PreviewImage.thumbnail(at: animatedDisk, maxPixels: maxPixels) {
                saveDiskThumbnail(fromAnimated, to: file)
                unsafe remoteCache.setObject(fromAnimated, forKey: url as NSURL)
                return fromAnimated
            }
            guard let decoded = await remoteThumbnail(at: url) else { return nil }
            saveDiskThumbnail(decoded, to: file)
            unsafe remoteCache.setObject(decoded, forKey: url as NSURL)
            return decoded
        }
    }

    /// Shared HTTP/2 session with persistent connection pooling and no cookies.
    private static let remote: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 15
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }()

    private enum Remote {
        /// First range probe: 64 KB holds the first frame of most Steam Workshop GIFs
        /// at 1/3 the latency of a 192 KB pull.
        static let fastHead = 64 * 1_024
        static let fallbackHead = 192 * 1_024
    }

    /// A still of a web image: tries a compact 64 KB range first, widens to 192 KB if needed,
    /// and only fetches the full file when a frame spans beyond 192 KB.
    private static func remoteThumbnail(at url: URL) async -> NSImage? {
        for bytes in [Remote.fastHead, Remote.fallbackHead] {
            var request = URLRequest(url: url)
            request.setValue("bytes=0-\(bytes - 1)", forHTTPHeaderField: "Range")
            if let (data, response) = try? await remote.data(for: request),
               let status = (response as? HTTPURLResponse)?.statusCode {
                if status == 200 {
                    return PreviewImage.thumbnail(of: data, maxPixels: maxPixels)
                }
                if status == 206, let image = PreviewImage.firstFrame(ofPartial: data, maxPixels: maxPixels) {
                    return image
                }
            }
        }
        guard let (data, response) = try? await remote.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return PreviewImage.thumbnail(of: data, maxPixels: maxPixels)
    }

    private static func saveDiskThumbnail(_ image: NSImage, to file: URL) {
        guard let cg = unsafe image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let dest = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    static func removeLocal() {
        unsafe localCache.removeAllObjects()
    }

    static func removeAll() {
        unsafe localCache.removeAllObjects()
        unsafe remoteCache.removeAllObjects()
    }
}

/// What a thumbnail load depends on: the file, and the library revision it was read at.
struct ThumbnailKey: Equatable {
    let url: URL?
    let revision: Int
}

/// A small 16:9 thumbnail for a table row.
struct RowThumbnail: View {
    let url: URL?
    let placeholder: String
    var revision = 0

    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: placeholder)
                                .imageScale(.small)
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .frame(width: 48, height: 27)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .task(id: ThumbnailKey(url: url, revision: revision)) {
                image = ThumbnailCache.cached(url)
                if image == nil {
                    image = await ThumbnailCache.image(at: url)
                }
            }
    }
}

/// The same split poster and delayed, synchronized preview for grid tiles and table rows.
private struct LibraryPairThumbnail: View {
    let pair: VideoPairSelection
    let revision: Int

    @Environment(\.appearsActive) private var appearsActive
    @State private var isHovered = false
    @State private var isPlaying = false

    var body: some View {
        VideoPairPreview(selection: pair, swapped: pair.saved?.swapped == true, contentMode: .fill, isPlaying: isPlaying)
            .id(revision)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 && appearsActive }
            .onScrollVisibilityChange(threshold: 0.01) { visible in
                if !visible {
                    isHovered = false
                }
            }
            .onChange(of: appearsActive) {
                if !appearsActive {
                    isHovered = false
                }
            }
            .task(id: isHovered) {
                isPlaying = false
                guard isHovered else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                isPlaying = true
            }
            .onDisappear {
                isHovered = false
                isPlaying = false
            }
    }
}

// MARK: - Videos

/// The library's videos as a sortable table or a grid of thumbnails.
struct VideoBrowser: View {
    let rows: [VideoRow]

    @Environment(LibraryStore.self) private var store
    @Environment(PhospheneManager.self) private var manager

    var body: some View {
        switch store.viewMode {
        case .list: table
        case .icons: LibraryGrid(tiles: tiles, selection: store.videoSelection)
        }
    }

    private var tiles: [LibraryTileModel] {
        let working = manager.isOptimizing ? manager.optimizingEntryID : nil
        return rows.map { row in
            let pair = store.pairs[row.id]
            let badge: LibraryTileModel.Badge? = if (pair?.id ?? row.id) == working {
                .working(
                    label: manager.isConverting ? String(localized: "Converting") : String(localized: "Optimizing"),
                    progress: manager.optimizationProgress,
                )
            } else if row.isInUse {
                .inUse
            } else {
                nil
            }
            let effectiveFPS = row.entry.effectivePlaybackFPS
            let fpsText = effectiveFPS > 0 ? "\(effectiveFPS) fps" : ""
            let sizeText = ByteCountFormatter.string(fromByteCount: row.fileSize, countStyle: .file)
            let subtitle = [row.resolutionLabel == "—" ? "" : row.resolutionLabel, fpsText]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            return LibraryTileModel(
                id: row.id, title: row.name,
                image: row.isPair ? nil : VideoDeploymentService.thumbnailURL(for: row.id), imageFit: .fill,
                video: row.isPair ? nil : VideoDeploymentService.videoURL(for: row.entry),
                placeholderSymbol: "film", isDimmed: false, badge: badge,
                help: row.isInUse ? String(localized: "In use as wallpaper") : "", isPair: row.isPair,
                kindLabel: row.isPair ? String(localized: "Pair") : (row.resolutionLabel == "—" ? String(localized: "Video") : row.resolutionLabel),
                sizeLabel: sizeText,
                subtitle: subtitle.isEmpty ? String(localized: "Video") : subtitle,
                trailingMeta: row.dateAdded.formatted(.dateTime.month(.twoDigits).day(.twoDigits)),
            )
        }
    }

    private var table: some View {
        @Bindable var store = store
        return Table(of: VideoRow.self, selection: $store.videoSelection, sortOrder: $store.videoSort) {
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: 8) {
                    if let pair = store.pairs[row.id] {
                        LibraryPairThumbnail(pair: pair, revision: store.revision)
                            .frame(width: 48, height: 27)
                            .clipShape(.rect(cornerRadius: 4))
                            .accessibilityHidden(true)
                    } else {
                        RowThumbnail(
                            url: VideoDeploymentService.thumbnailURL(for: row.id), placeholder: "film",
                            revision: store.revision,
                        )
                    }
                    Text(row.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if row.isPair {
                        Image(.lightDarkPair)
                            .help("Light/Dark Pair")
                            .accessibilityLabel("Light/Dark Pair")
                    }
                    if row.isInUse {
                        Spacer(minLength: 4)
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .help("In use as wallpaper")
                            .accessibilityLabel("In use")
                    }
                }
            }
            .width(min: ColumnWidth.nameMin)
            TableColumn("Resolution", value: \.pixelCount) { row in
                Text(row.resolutionLabel)
            }
            .width(min: ColumnWidth.resolution, ideal: ColumnWidth.resolution, max: ColumnWidth.resolution * 2)
            TableColumn("Frame Rate", value: \.fps) { row in
                Text(row.fps > 0 ? "\(Int(row.fps.rounded())) fps" : "—")
            }
            .width(min: ColumnWidth.frameRate, ideal: ColumnWidth.frameRate, max: ColumnWidth.frameRate * 2)
            TableColumn("Duration", value: \.duration) { row in
                Text(Duration.seconds(row.duration).formatted(.time(pattern: .minuteSecond)))
                    .monospacedDigit()
            }
            .width(min: ColumnWidth.duration, ideal: ColumnWidth.duration, max: ColumnWidth.duration * 2)
            TableColumn("Size", value: \.fileSize) { row in
                Text(ByteCountFormatter.string(fromByteCount: row.fileSize, countStyle: .file))
                    .monospacedDigit()
            }
            .width(min: ColumnWidth.size, ideal: ColumnWidth.size, max: ColumnWidth.size * 2)
            TableColumn("Added", value: \.dateAdded) { row in
                Text(row.dateAdded, format: Date.FormatStyle(date: .numeric, time: .omitted))
                    .monospacedDigit()
            }
            .width(min: ColumnWidth.date, ideal: ColumnWidth.date, max: ColumnWidth.date * 2)
        } rows: {
            ForEach(rows) { row in
                TableRow(row)
                    .draggable(LibraryVideoItem(id: row.id))
            }
        }
        .clearsCollectionDropTarget(store)
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { ids in
            LibraryItemMenu(ids: ids)
        } primaryAction: { ids in
            store.toggleQuickLook(ids.first)
        }
        .onKeyPress(.space) {
            store.toggleQuickLook()
            return .handled
        }
        .onDeleteCommand { store.requestDelete() }
        .revealsSelection(rows.first { store.videoSelection.contains($0.id) }?.id, in: store.section)
    }
}

/// Widths of the table columns beside Name, each wide enough for its header with the
/// sort indicator and for its longest value; Name takes the rest.
private enum ColumnWidth {
    static let nameMin: CGFloat = 160
    static let resolution: CGFloat = 96
    static let frameRate: CGFloat = 90
    static let duration: CGFloat = 76
    static let size: CGFloat = 80
    static let date: CGFloat = 92
    static let status: CGFloat = 116
    static let type: CGFloat = 108
    static let source: CGFloat = 120
}

extension View {
    /// Scroll the row or tile `id` into view when this appears and when the section
    /// changes, so switching views or places keeps the selection in sight.
    func revealsSelection(_ id: String?, in section: LibrarySection) -> some View {
        modifier(RevealSelection(id: id, section: section))
    }
}

private struct RevealSelection: ViewModifier {
    let id: String?
    let section: LibrarySection

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onAppear { reveal(proxy) }
                .onChange(of: section) { reveal(proxy) }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        if let id {
            proxy.scrollTo(id)
        }
    }
}

// MARK: - Wallpaper Engine

/// The Wallpaper Engine downloads as a sortable table or a grid of previews.
struct WorkshopBrowser: View {
    let rows: [WorkshopRow]

    @Environment(LibraryStore.self) private var store
    @Environment(WorkshopLibrary.self) private var workshop

    var body: some View {
        switch store.viewMode {
        case .list: table
        case .icons: LibraryGrid(tiles: rows.map(Self.tile), selection: workshop.staged)
        }
    }

    /// A download draws as its library video once it has one: the video's thumbnail,
    /// playing on hover. Before that it draws its Workshop preview.
    private static func tile(for row: WorkshopRow) -> LibraryTileModel {
        let badge: LibraryTileModel.Badge? = switch row.status {
        case .available: nil
        case .made: .made
        case .outdated: .outdated
        case .failed: .failed
        case .unsupported: .unsupported
        case .queued: .waiting
        case let .rendering(progress, _):
            .working(label: progress.formatted(.percent.precision(.fractionLength(0))), progress: progress)
        }
        let help = switch row.status {
        case .available: row.videoInfo?.supportSummary ?? String(localized: "Supported")
        case .made: String(localized: "In your library")
        case .queued: String(localized: "Waiting to be made")
        case .rendering: String(localized: "Making its video")
        default: row.status.explanation ?? ""
        }
        return LibraryTileModel(
            id: row.id, title: row.title,
            image: thumbnail(of: row), imageFit: .fill,
            video: row.video.map(VideoDeploymentService.videoURL(for:)),
            placeholderSymbol: row.item.kind.symbol, isDimmed: row.status.isUnsupported, badge: badge, help: help,
            kindLabel: row.kindName,
            sizeLabel: row.size > 0 ? ByteCountFormatter.string(fromByteCount: row.size, countStyle: .file) : nil,
            subtitle: row.statusName,
            trailingMeta: row.modified > .distantPast ? row.modified.formatted(.dateTime.month(.twoDigits).day(.twoDigits)) : nil,
        )
    }

    private static func thumbnail(of row: WorkshopRow) -> URL? {
        guard let video = row.video else { return row.item.preview }
        return VideoDeploymentService.thumbnailURL(for: video.id)
    }

    private var table: some View {
        @Bindable var workshop = workshop
        @Bindable var store = store
        return Table(rows, selection: $workshop.staged, sortOrder: $store.workshopSort) {
            TableColumn("Name", value: \.title) { row in
                HStack(spacing: 8) {
                    RowThumbnail(
                        url: Self.thumbnail(of: row), placeholder: row.item.kind.symbol, revision: store.revision,
                    )
                    Text(row.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(row.status.isUnsupported ? .secondary : .primary)
                }
            }
            .width(min: ColumnWidth.nameMin)
            TableColumn("Status", value: \.statusRank) { row in
                Text(row.statusName)
                    .foregroundStyle(row.status.isUnsupported ? .secondary : .primary)
                    .help(row.status.explanation ?? "")
            }
            .width(min: ColumnWidth.status, ideal: ColumnWidth.status, max: ColumnWidth.status * 2)
            TableColumn("Type", value: \.kindName) { row in
                Text(row.kindName)
            }
            .width(min: ColumnWidth.type, ideal: ColumnWidth.type, max: ColumnWidth.type * 2)
            TableColumn("Size", value: \.size) { row in
                Text(ByteCountFormatter.string(fromByteCount: row.size, countStyle: .file))
                    .monospacedDigit()
            }
            .width(min: ColumnWidth.size, ideal: ColumnWidth.size, max: ColumnWidth.size * 2)
            TableColumn("Updated", value: \.modified) { row in
                Text(row.modified, format: Date.FormatStyle(date: .numeric, time: .omitted))
                    .monospacedDigit()
            }
            .width(min: ColumnWidth.date, ideal: ColumnWidth.date, max: ColumnWidth.date * 2)
            if workshop.sources.count > 1 {
                TableColumn("Source", value: \.sourceLabel) { row in
                    Text(row.sourceLabel)
                        .foregroundStyle(.secondary)
                }
                .width(min: ColumnWidth.source, ideal: ColumnWidth.source, max: ColumnWidth.source * 2)
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { ids in
            LibraryItemMenu(ids: ids)
        } primaryAction: { ids in
            store.toggleQuickLook(ids.first)
        }
        .onKeyPress(.space) {
            store.toggleQuickLook()
            return .handled
        }
        .onDeleteCommand { store.requestDelete() }
        .revealsSelection(rows.first { workshop.staged.contains($0.id) }?.id, in: store.section)
    }
}

// MARK: - Grid

/// Thumbnails at exactly the icon size, as many to a row as fit, with the leftover width
/// spread evenly between the columns like Finder's icon view. Arrow keys move the
/// selection and Space previews it.
struct LibraryGrid: View {
    let tiles: [LibraryTileModel]
    let selection: Set<String>
    /// A thumbnail's width over its height.
    var tileAspect: CGFloat = 16 / 9
    /// Called as the last tile comes into view, for a list that loads in pages.
    var onReachEnd: (() -> Void)?

    @Environment(LibraryStore.self) private var store

    var body: some View {
        let size = CGFloat(store.iconSize)
        // The reader takes whatever width the split view leaves and has no minimum of its
        // own, so the grid never holds the column wider than the window can give it: a
        // browser that needs room for its columns makes the split view hide the sidebar
        // while the inspector opens. The column count follows the width in the same
        // layout pass.
        GeometryReader { proxy in
            LibraryGridColumns(
                tiles: tiles, selection: selection, tileWidth: size,
                columns: LibraryGridMetrics.columns(in: proxy.size.width, tileWidth: size),
                tileAspect: tileAspect, onReachEnd: onReachEnd,
            )
        }
    }
}

/// The grid at a column count. Its inputs change only when a column is gained or lost,
/// so resizing the window re-renders it only then.
private struct LibraryGridColumns: View {
    let tiles: [LibraryTileModel]
    let selection: Set<String>
    let tileWidth: CGFloat
    let columns: Int
    let tileAspect: CGFloat
    let onReachEnd: (() -> Void)?

    @Environment(LibraryStore.self) private var store
    @Environment(\.controlActiveState) private var controlActiveState
    @FocusState private var isFocused: Bool

    var body: some View {
        let isEmphasized = controlActiveState == .key
        let dragsVideos = store.section.content == .videos
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: columns),
                    alignment: .leading,
                    spacing: LibraryGridMetrics.rowSpacing,
                ) {
                    ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                        CellPlacement(placement: LibraryGridMetrics.placement(ofColumn: index % columns, columns: columns)) {
                            LibraryTile(
                                model: tile, width: tileWidth, aspect: tileAspect,
                                isSelected: selection.contains(tile.id),
                                isEmphasized: isEmphasized, revision: store.revision,
                            )
                            .libraryVideoDragItem(tile.id, enabled: dragsVideos)
                        }
                        .onAppear {
                            if index == tiles.count - 1 {
                                onReachEnd?()
                            }
                        }
                    }
                }
                .padding(LibraryGridMetrics.padding)
                .libraryVideoDragContainer(selection: selection, order: tiles.map(\.id), enabled: dragsVideos)
                .clearsCollectionDropTarget(store)
            }
            .background {
                // A click on empty space clears the selection, as in Finder.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { store.clearSelection() }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            .onKeyPress(.space) {
                store.toggleQuickLook()
                return .handled
            }
            .onMoveCommand { direction in
                if let id = store.moveSelection(direction, columns: columns) {
                    proxy.scrollTo(id)
                }
            }
            .onDeleteCommand { store.requestDelete() }
            .revealsSelection(tiles.first { selection.contains($0.id) }?.id, in: store.section)
        }
    }
}

/// Places its one subview across the width it is offered: at `placement` 0 against the
/// leading edge, at 1 against the trailing edge.
private struct CellPlacement: Layout {
    let placement: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let size = subview.sizeThatFits(.unspecified)
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(.unspecified)
        subview.place(
            at: CGPoint(x: bounds.minX + (bounds.width - size.width) * placement, y: bounds.minY),
            proposal: ProposedViewSize(size),
        )
    }
}

// MARK: - Tile

/// A muted player that loops one file.
final class LoopingPlayer {
    let player: AVQueuePlayer
    private let looper: AVPlayerLooper

    init(url: URL) {
        let item = AVPlayerItem(url: url)
        player = AVQueuePlayer(playerItem: item)
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: item)
        player.play()
    }

    func stop() {
        looper.disableLooping()
        player.pause()
    }
}

/// One thumbnail and its name. A click selects it with Finder's modifier rules, a double
/// click opens Quick Look, and a video plays while the pointer rests on it.
struct LibraryTile: View {
    let model: LibraryTileModel
    let width: CGFloat
    /// The thumbnail's width over its height.
    let aspect: CGFloat
    let isSelected: Bool
    /// Whether the selection draws in the accent color: in the key window.
    let isEmphasized: Bool
    let revision: Int

    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("workshopHoverAnimatedPreviews") private var hoverAnimatedPreviews = true
    @State private var image: NSImage?
    @State private var animatedPreview: NSImage?
    @State private var isHovered = false
    @State private var preview: LoopingPlayer?

    private enum Metrics {
        static let badgeSize: CGFloat = 20
        static let badgeInset: CGFloat = 8
        static let hoverDelay: Duration = .milliseconds(350)
    }

    var body: some View {
        VStack(spacing: 0) {
            thumbnail
            cardFooter
        }
        .frame(width: width, alignment: .top)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? selectionStyle
                        : AnyShapeStyle(isHovered ? Theme.cardBorderStrong : Theme.cardBorder),
                    lineWidth: isSelected ? 2 : 0.8,
                )
        }
        .shadow(
            color: isSelected
                ? Color.accentColor.opacity(isEmphasized ? 0.22 : 0.08)
                : Color.black.opacity(isHovered ? 0.14 : 0.05),
            radius: isSelected ? 8 : (isHovered ? 10 : 4),
            y: isHovered ? 4 : 2,
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .onHover { isHovered = $0 }
        .gesture(TapGesture(count: 2).onEnded { store.toggleQuickLook(model.id) })
        .simultaneousGesture(TapGesture().onEnded { store.click(model.id) })
        .contextMenu { LibraryItemMenu(clicked: model.id) }
        .help(model.help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.title)
        .accessibilityValue(model.isPair ? Text("Light/Dark Pair") : Text(""))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.click(model.id) }
        .task(id: ThumbnailKey(url: model.image, revision: revision)) {
            image = ThumbnailCache.cached(model.image)
            if image == nil {
                image = await ThumbnailCache.image(at: model.image)
            }
        }
        .task(id: isHovered ? model.video : nil) {
            preview?.stop()
            preview = nil
            guard isHovered, let video = model.video else { return }
            try? await Task.sleep(for: Metrics.hoverDelay)
            guard !Task.isCancelled else { return }
            preview = LoopingPlayer(url: video)
        }
        .task(id: isHovered && appearsActive && !reduceMotion && hoverAnimatedPreviews && model.animatesRemotePreview ? model.image : nil) {
            animatedPreview = nil
            guard isHovered, appearsActive, !reduceMotion, hoverAnimatedPreviews, model.animatesRemotePreview, let url = model.image else { return }
            if let cached = PreviewImage.cachedRemoteAnimated(at: url) {
                animatedPreview = cached
                return
            }
            try? await Task.sleep(for: Metrics.hoverDelay)
            guard !Task.isCancelled else { return }
            let loaded = await PreviewImage.remoteAnimated(at: url)
            guard !Task.isCancelled else { return }
            animatedPreview = loaded
        }
        .onDisappear {
            preview?.stop()
            preview = nil
            animatedPreview = nil
        }
    }

    private var cardFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(model.isDimmed ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if model.subtitle != nil || model.trailingMeta != nil {
                    HStack(spacing: 6) {
                        if let subtitle = model.subtitle {
                            Text(verbatim: subtitle)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        if let trailing = model.trailingMeta {
                            Text(verbatim: trailing)
                                .lineLimit(1)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }

            if model.actionState != .none {
                Divider()
                catalogActionRow
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    private var catalogActionRow: some View {
        let isSub = catalog.isSubscribed(model.id)
        let isSubBusy = catalog.isUpdatingSubscription(model.id)
        let showTextLabels = width >= 185
        return HStack(spacing: 6) {
            Button {
                store.toggleQuickLook(model.id)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "eye")
                        .font(.system(size: 11, weight: .medium))
                    if showTextLabels {
                        Text("Preview")
                            .font(.caption.weight(.medium))
                    }
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(Theme.pillFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Preview")
            .help("Preview wallpaper")

            Button {
                catalog.toggleSubscription(id: model.id)
            } label: {
                Group {
                    if isSubBusy {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: isSub ? "star.fill" : "star")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isSub ? Color.yellow : Color.secondary)
                    }
                }
                .frame(width: 28, height: 26)
                .background(
                    isSub ? Color.yellow.opacity(0.15) : Theme.pillFill,
                    in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous),
                )
            }
            .buttonStyle(.plain)
            .disabled(isSubBusy)
            .accessibilityLabel(isSub ? "Unsubscribe" : "Subscribe")
            .help(isSub ? "Unsubscribe from this wallpaper" : "Subscribe on Steam Workshop")

            catalogDownloadButton(showTextLabels: showTextLabels)
        }
    }

    @ViewBuilder
    private func catalogDownloadButton(showTextLabels: Bool) -> some View {
        switch model.actionState {
        case .downloaded:
            Button {
                store.reveal(downloadID: model.id)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                    if showTextLabels {
                        Text("Saved")
                            .font(.caption.weight(.medium))
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, showTextLabels ? 8 : 7)
                .frame(height: 26)
                .background(Theme.pillFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show Downloaded Wallpaper")
            .help("Show in All Wallpapers")
        case let .downloading(progress):
            Button {
                catalog.cancel(model.id)
            } label: {
                HStack(spacing: 4) {
                    if progress > 0 {
                        Text(progress.formatted(.percent.precision(.fractionLength(0))))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel Download")
            .help("Downloading — click to cancel")
        case .failed:
            Button {
                catalog.get(model.id)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 26)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Retry Download")
            .help("Download failed — click to retry")
        case .available:
            Button {
                catalog.get(model.id)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(Theme.onAccent)
                .frame(width: 30, height: 26)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Download")
            .help("Download wallpaper from Steam")
        case .none:
            EmptyView()
        }
    }

    /// The selection border: the accent in the key window, gray elsewhere, like a
    /// table's selection.
    private var selectionStyle: AnyShapeStyle {
        isEmphasized
            ? AnyShapeStyle(Color.accentColor)
            : AnyShapeStyle(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
    }

    private var thumbnail: some View {
        ZStack {
            if model.isPair, let pair = store.pairs[model.id] {
                LibraryPairThumbnail(pair: pair, revision: revision)
            } else if let image {
                switch model.imageFit {
                case .fill:
                    if let animatedPreview {
                        AnimatedImageView(image: animatedPreview, isAnimating: appearsActive)
                            .scaledToFill()
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    }
                case .actualSize:
                    ActualSizeFrame(pixelSize: image.pixelSize) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                    }
                case .fit:
                    Rectangle()
                        .fill(.black)
                    if let animatedPreview {
                        AnimatedImageView(image: animatedPreview, isAnimating: appearsActive)
                            .aspectRatio(animatedPreview.pixelSize.width / max(animatedPreview.pixelSize.height, 1), contentMode: .fit)
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                    }
                }
            } else {
                Rectangle()
                    .fill(.quaternary)
                Image(systemName: model.placeholderSymbol)
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
            if !model.isPair, let preview {
                PlayerLayerView(player: preview.player)
            }
        }
        .frame(width: width, height: (width / aspect).rounded())
        .clipped()
        .unsupportedDimming(model.isDimmed)
        .overlay(alignment: .bottomTrailing) {
            if model.actionState == .none {
                badge
            }
        }
        .overlay(alignment: .topLeading) {
            if let kindLabel = model.kindLabel {
                Text(verbatim: kindLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(Metrics.badgeInset)
                    .accessibilityHidden(true)
            } else if model.isSubscribed {
                Image(systemName: "star.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.yellow)
                    .frame(width: Metrics.badgeSize, height: Metrics.badgeSize)
                    .background(.black.opacity(0.6), in: Circle())
                    .padding(Metrics.badgeInset)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.isPair {
                pill { Image(.lightDarkPair) }
            } else if let sizeLabel = model.sizeLabel {
                Text(verbatim: sizeLabel)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(Metrics.badgeInset)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch model.badge {
        case .inUse:
            symbolBadge("checkmark", fill: AnyShapeStyle(Color.accentColor))
        case .made:
            symbolBadge("film", fill: AnyShapeStyle(.black.opacity(0.55)))
        case .outdated:
            symbolBadge("arrow.triangle.2.circlepath", fill: AnyShapeStyle(.orange))
        case .failed:
            symbolBadge("exclamationmark", fill: AnyShapeStyle(.red))
        case .unsupported:
            symbolBadge("nosign", fill: AnyShapeStyle(.gray))
        case .waiting:
            pill { Text("Waiting") }
        case .getting:
            pill {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
                Text("Getting")
            }
        case .downloaded:
            symbolBadge("arrow.down", fill: AnyShapeStyle(.black.opacity(0.55)))
        case let .working(label, progress):
            pill {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .tint(.white)
                Text(verbatim: label)
            }
        case nil:
            EmptyView()
        }
    }

    private func symbolBadge(_ symbol: String, fill: AnyShapeStyle) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: Metrics.badgeSize, height: Metrics.badgeSize)
            .background(fill, in: Circle())
            .padding(Metrics.badgeInset)
    }

    private func pill(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 5, content: content)
            .font(.caption2)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(Metrics.badgeInset)
    }
}

// MARK: - Context menu

/// What a click with the secondary button offers for videos or downloads. A click on an
/// unselected item acts on that item; a click inside the selection acts on all of it.
struct LibraryItemMenu: View {
    private let explicit: Set<String>?
    private let clicked: String?

    @Environment(LibraryStore.self) private var store
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(CatalogStore.self) private var catalog

    init(ids: Set<String>) {
        explicit = ids
        clicked = nil
    }

    init(clicked: String) {
        explicit = nil
        self.clicked = clicked
    }

    private var ids: Set<String> {
        if let explicit {
            return explicit
        }
        guard let clicked else { return [] }
        let selection = store.selection
        return selection.contains(clicked) ? selection : [clicked]
    }

    var body: some View {
        let ids = ids
        if !ids.isEmpty {
            switch store.section.content {
            case .videos: videoItems(ids)
            case .downloads: downloadItems(ids)
            case .transfers: EmptyView()
            case .catalog, .subscribed: catalogItems(ids)
            }
        }
    }

    @ViewBuilder
    private func catalogItems(_ ids: Set<String>) -> some View {
        if let id = ids.first {
            let downloaded = workshop.item(id) != nil
            let subscribed = catalog.isSubscribed(id)
            Button("Preview") { store.toggleQuickLook(id) }
            Button(subscribed ? "Unsubscribe" : "Subscribe") { catalog.toggleSubscription(id: id) }
                .disabled(catalog.isUpdatingSubscription(id))
            if let creatorID = catalog.item(withID: id)?.creatorID {
                let following = catalog.isFollowing(creatorID: creatorID)
                Button("View Creator’s Wallpapers") { store.openAuthor(id: creatorID) }
                Button(following ? "Unfollow Creator" : "Follow Creator") {
                    catalog.toggleFollow(creatorID: creatorID)
                }
            }
            Divider()
            if downloaded {
                Button("Show in All Wallpapers") { store.reveal(downloadID: id) }
                Button("Delete Download…", role: .destructive) { store.requestDelete([id]) }
            } else {
                Button("Download") { catalog.get(id) }
            }
            Button("Open Workshop Page") { workshop.openWorkshopPage(ofID: id) }
        }
    }

    @ViewBuilder
    private func videoItems(_ ids: Set<String>) -> some View {
        Button("Quick Look") { store.toggleQuickLook(ids.first) }
        Button("Open Wallpaper Settings…") { store.openWallpaperSettings() }
        if let pair = store.pairAction(for: ids) {
            VideoPairActionButtons(pair: pair, store: store)
        }
        Divider()
        Menu("Add to Collection") {
            ForEach(store.collections) { collection in
                Button(collection.name) { store.addVideos(ids, toCollection: collection.id) }
            }
            if !store.collections.isEmpty {
                Divider()
            }
            Button("New Collection") { store.newCollection(with: ids) }
        }
        if case .collection = store.section {
            Button("Remove from Collection") { store.removeFromCollection(ids) }
        }
        Divider()
        Button("Show in Finder") { store.showInFinder(ids) }
        Divider()
        let title: LocalizedStringKey = if ids.count == 1, let id = ids.first, store.pairs[id] != nil {
            "Delete Pair…"
        } else {
            ids.count == 1 ? "Delete…" : "Delete \(ids.count) Videos…"
        }
        Button(title, role: .destructive) {
            store.requestDelete(ids)
        }
    }

    @ViewBuilder
    private func downloadItems(_ ids: Set<String>) -> some View {
        let renderable = ids.filter { workshop.assessments[$0]?.isRenderable ?? false }
        if !renderable.isEmpty {
            Button(renderable.count == 1 ? "Make Video…" : "Make \(renderable.count) Videos…") {
                store.requestMakeVideos(ids)
            }
            Divider()
        }
        Button("Quick Look") { store.toggleQuickLook(ids.first) }
        if ids.count == 1, let item = ids.first.flatMap(workshop.item), item.workshopPageURL != nil {
            Button("Open Workshop Page") { workshop.openWorkshopPage(of: item) }
        }
        Button("Show in Finder") { store.showInFinder(ids) }
        Divider()
        Button(ids.count == 1 ? "Delete…" : "Delete \(ids.count) Wallpapers…", role: .destructive) {
            store.requestDelete(ids)
        }
    }
}
