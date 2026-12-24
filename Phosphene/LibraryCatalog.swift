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
            if !catalog.items.isEmpty {
                LibraryGrid(tiles: tiles, selection: catalog.selection, tileAspect: 1) {
                    catalog.loadMore()
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { footer }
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
        .task { catalog.loadIfNeeded() }
        .task(id: store.search) {
            try? await Task.sleep(for: Timing.searchPause)
            guard !Task.isCancelled else { return }
            catalog.search(for: store.search)
        }
    }

    private var tiles: [LibraryTileModel] {
        let downloaded = Set(workshop.items.map(\.id))
        return catalog.items.map { item in
            let status = catalog.status(of: item.id, downloaded: downloaded)
            let badge: LibraryTileModel.Badge? = switch status {
            case .available: nil
            case let .downloading(progress, _, _):
                progress > 0
                    ? .working(label: progress.formatted(.percent.precision(.fractionLength(0))), progress: progress)
                    : .getting
            case .failed: .failed
            case .downloaded: .downloaded
            }
            let help = switch status {
            case .available: ""
            case .downloading: String(localized: "Downloading from Steam")
            case let .failed(reason): reason
            case .downloaded: String(localized: "Downloaded")
            }
            return LibraryTileModel(
                id: item.id, title: item.title, image: item.preview, imageFit: .fit, video: nil,
                placeholderSymbol: item.kind.symbol, isDimmed: false, badge: badge, help: help,
            )
        }
    }

    /// Under the grid while a further page loads, or when it could not.
    @ViewBuilder
    private var footer: some View {
        switch catalog.phase {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        case .failed:
            HStack(spacing: 8) {
                Text("Couldn’t load more wallpapers.")
                    .foregroundStyle(.secondary)
                Button("Try Again") { catalog.loadMore() }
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
            List {
                if showsAssetsRow {
                    assetsRow
                }
                ForEach(entries) { entry in
                    downloadRow(entry)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private var assetsRow: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.quaternary)
                .frame(width: 48, height: 27)
                .overlay {
                    Image(systemName: "square.stack.3d.up")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text("Shared Scene Assets")
                    .font(.headline)
                if downloader.isDownloadingAssets {
                    ProgressView(value: downloader.assetsProgress)
                    Text(downloader.assetsProgress.formatted(.percent.precision(.fractionLength(0))))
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
            } else {
                Button("Try Again") { downloader.downloadSceneAssets() }
                Button("Dismiss") { downloader.clearAllFailures() }
            }
        }
        .padding(.vertical, 4)
    }

    private func downloadRow(_ entry: WorkshopDownloadService.QueueEntry) -> some View {
        HStack(spacing: 12) {
            RowThumbnail(
                url: entry.meta?.previewURL,
                placeholder: entry.meta?.kind?.symbol ?? "arrow.down.circle",
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.meta?.title ?? String(localized: "Workshop #\(entry.id)"))
                        .font(.headline)
                        .lineLimit(1)
                    if let kind = entry.meta?.kind {
                        Text(verbatim: kind.name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                switch entry.state {
                case let .downloading(progress, done, total):
                    if total > 0 {
                        ProgressView(value: progress)
                        let doneText = ByteCountFormatter.string(fromByteCount: Int64(clamping: done), countStyle: .file)
                        let totalText = ByteCountFormatter.string(fromByteCount: Int64(clamping: total), countStyle: .file)
                        let pct = progress.formatted(.percent.precision(.fractionLength(0)))
                        Text(verbatim: "\(doneText) / \(totalText) · \(pct)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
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
                Button("Cancel") { downloader.cancelDownload(itemID: entry.id) }
            case .failed:
                Button("Try Again") { downloader.retry(itemID: entry.id) }
                Button("Dismiss") { downloader.clearFailure(itemID: entry.id) }
            }
        }
        .padding(.vertical, 4)
    }
}
