import Propofol
import SwiftUI

/// The library window's sidebar: FlClash-style tonal pill navigation with calm neutral icons,
/// tabular count badges, and a compact running-status card anchored at the bottom.
struct LibrarySidebar: View {
    @Environment(PhospheneManager.self) private var manager
    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(WorkshopDownloadService.self) private var downloader
    @AppStorage("librarySidebarShowsCollections") private var showsCollections = true

    var body: some View {
        let counts = store.counts
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sidebarGroup(title: "Library") {
                    navRow(
                        title: Text("All Videos"),
                        count: counts.all,
                        tag: .allVideos,
                    ) { isSelected in
                        symbolIcon("film.stack", isSelected: isSelected)
                    }

                    navRow(
                        title: Text("Light/Dark Pairs"),
                        count: counts.pairs,
                        tag: .lightDarkPairs,
                    ) { isSelected in
                        Image(.lightDarkPair)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 14, height: 14)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    }

                    navRow(
                        title: Text("In Use"),
                        count: counts.inUse,
                        tag: .inUse,
                    ) { isSelected in
                        symbolIcon("play.rectangle", isSelected: isSelected)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showsCollections.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: showsCollections ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .frame(width: 10)
                                Text("Collections")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            showsCollections = true
                            store.newCollection()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .background(Theme.pillFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("New Collection")
                        .help("New Collection")
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)
                    .contextMenu {
                        Button("New Collection") { store.newCollection() }
                    }

                    if showsCollections {
                        VStack(spacing: 2) {
                            ForEach(store.collections) { collection in
                                let tag = LibrarySection.collection(collection.id)
                                CollectionRow(
                                    collection: collection,
                                    count: counts.collections[collection.id] ?? 0,
                                    isSelected: store.section == tag,
                                    onSelect: { store.section = tag },
                                )
                                .collectionDropTarget(collection.id, store: store)
                                .contextMenu {
                                    Button("Rename") { store.editingCollection = collection.id }
                                    Divider()
                                    Button("Delete Collection…", role: .destructive) {
                                        store.deletingCollection = collection
                                    }
                                }
                            }
                        }
                    }
                }

                sidebarGroup(title: "Wallpaper Engine") {
                    navRow(
                        title: Text("All Wallpapers"),
                        count: counts.wallpapers,
                        tag: .workshopAll,
                    ) { isSelected in
                        symbolIcon("rectangle.stack", isSelected: isSelected)
                    }

                    navRow(
                        title: Text("Ready to Make"),
                        count: counts.readyToMake,
                        tag: .workshopReady,
                    ) { isSelected in
                        symbolIcon("wand.and.sparkles", isSelected: isSelected)
                    }

                    navRow(
                        title: Text("Downloading"),
                        count: downloader.badgeCount,
                        tag: .downloading,
                        accentBadge: downloader.activeDownloadCount > 0,
                    ) { isSelected in
                        symbolIcon("arrow.down.circle", isSelected: isSelected)
                    }

                    navRow(
                        title: Text("Workshop"),
                        count: 0,
                        tag: .catalog,
                    ) { isSelected in
                        symbolIcon("globe", isSelected: isSelected)
                    }

                    navRow(
                        title: Text("Subscribed"),
                        count: catalog.subscribedTotal,
                        tag: .subscribed,
                    ) { isSelected in
                        symbolIcon("star.square.on.square", isSelected: isSelected)
                    }

                    if store.showsSources {
                        ForEach(workshop.sources) { source in
                            let tag = LibrarySection.workshopSource(source.id)
                            navRow(
                                title: Text(verbatim: source.label),
                                count: workshop.items.count { $0.sourceID == source.id },
                                tag: tag,
                            ) { isSelected in
                                symbolIcon(symbol(for: source), isSelected: isSelected)
                            }
                            .help(source.contentFolder.path)
                            .contextMenu {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([source.contentFolder])
                                }
                                if source.kind == .folder {
                                    Divider()
                                    Button("Remove Folder") { workshop.removeFolder(source) }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .onChange(of: store.editingCollection) { _, editing in
            if editing != nil {
                showsCollections = true
            }
        }
        .task(id: store.showsSources) {
            // A place's row can be the stored selection after its row has gone.
            if !store.showsSources, case .workshopSource = store.section {
                store.section = .workshopAll
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomStatusCard }
    }

    private func sidebarGroup<Content: View>(
        title: LocalizedStringKey,
        @ViewBuilder content: () -> Content,
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
            VStack(spacing: 2) {
                content()
            }
        }
    }

    private func navRow<Icon: View>(
        title: Text,
        count: Int,
        tag: LibrarySection,
        accentBadge: Bool = false,
        @ViewBuilder icon: @escaping (Bool) -> Icon,
    ) -> some View {
        SidebarNavRow(
            isSelected: store.section == tag,
            count: count,
            accentBadge: accentBadge,
            action: { store.section = tag },
            title: { title },
            icon: { icon(store.section == tag) },
        )
    }

    private func symbolIcon(_ name: String, isSelected: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
    }

    private func symbol(for source: WorkshopSource) -> String {
        switch source.kind {
        case .driftwall: "arrow.down.circle"
        case .crossover, .whisky: "shippingbox"
        case .steam: "gamecontroller"
        case .folder: "folder"
        }
    }

    private var bottomStatusCard: some View {
        let prefs = manager.prefsService
        let active = prefs.selections.first
        let isPaused = prefs.userPaused || prefs.alwaysPauseDesktop
        return VStack(spacing: 8) {
            HStack(spacing: 9) {
                SidebarActiveThumb(
                    videoID: active?.videoID,
                    revision: store.revision,
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: active?.videoName ?? String(localized: "No Wallpaper in Use"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(active == nil ? Color.secondary.opacity(0.45) : (isPaused ? Color.orange : Color.green))
                            .frame(width: 6, height: 6)
                        Text(active == nil
                            ? String(localized: "System Settings")
                            : (prefs.userPaused
                                ? String(localized: "Paused")
                                : (prefs.alwaysPauseDesktop ? String(localized: "Lock Screen") : String(localized: "Playing"))))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if active != nil {
                        store.section = .inUse
                    } else {
                        store.openWallpaperSettings()
                    }
                }

                if active != nil {
                    Button {
                        prefs.userPaused.toggle()
                    } label: {
                        Image(systemName: prefs.userPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 26, height: 26)
                            .background(Theme.pillFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(prefs.userPaused ? "Resume Wallpaper" : "Pause Wallpaper")
                    .help(prefs.userPaused ? "Resume desktop wallpaper playback" : "Pause desktop wallpaper playback")
                }
            }

            Divider()
                .overlay(Theme.cardBorder)

            HStack(spacing: 6) {
                Button {
                    if !downloader.isSignedIn {
                        downloader.presentSignIn()
                    } else {
                        store.section = .subscribed
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(downloader.isSignedIn ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        if downloader.isSignedIn {
                            Text(verbatim: "Steam · \(downloader.accountName ?? String(localized: "Connected"))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else {
                            Text("Sign In to Steam")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Theme.pillFill.opacity(0.75), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(downloader.isSignedIn ? "View Steam subscribed wallpapers" : "Sign in with Steam QR code")

                Spacer(minLength: 4)

                if workshop.isScanning {
                    ProgressView()
                        .controlSize(.mini)
                        .help("Looking for Wallpaper Engine downloads")
                }

                Menu {
                    Button("Add Video…") { store.addVideo() }
                    Button("New Collection") { store.newCollection() }
                    Button("Add Wallpaper Engine Folder…") { store.addFolder() }
                    Divider()
                    Button("Open Steam Workshop") { workshop.openWorkshop() }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 24)
                .background(Theme.pillFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityLabel("Add")
                .help("Add a video, a collection, or a folder of Wallpaper Engine wallpapers")
            }
        }
        .padding(10)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .padding(.top, 6)
    }
}

/// FlClash-inspired navigation pill: calm neutral icon at rest, soft coral tint + leading
/// accent indicator bar when selected, and rounded tabular count badge.
private struct SidebarNavRow<Title: View, Icon: View>: View {
    let isSelected: Bool
    let count: Int
    var accentBadge = false
    let action: () -> Void
    @ViewBuilder var title: () -> Title
    @ViewBuilder var icon: () -> Icon

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon()
                    .frame(width: 20, height: 20)

                title()
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if count > 0 {
                    Text(count.formatted())
                        .font(.caption2.weight(isSelected || accentBadge ? .semibold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(badgeForeground)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeBackground, in: Capsule())
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.8)
                }
            }
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 3, height: 16)
                        .padding(.leading, 3)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    private var rowBackground: AnyShapeStyle {
        if isSelected {
            return AnyShapeStyle(Color.accentColor.opacity(0.13))
        }
        if isHovered {
            return AnyShapeStyle(Theme.pillFill)
        }
        return AnyShapeStyle(.clear)
    }

    private var badgeBackground: AnyShapeStyle {
        if accentBadge {
            return AnyShapeStyle(Color.accentColor)
        }
        if isSelected {
            return AnyShapeStyle(Color.accentColor.opacity(0.18))
        }
        return AnyShapeStyle(Theme.pillFill)
    }

    private var badgeForeground: AnyShapeStyle {
        if accentBadge {
            return AnyShapeStyle(Theme.onAccent)
        }
        if isSelected {
            return AnyShapeStyle(Color.accentColor)
        }
        return AnyShapeStyle(.secondary)
    }
}

private struct SidebarActiveThumb: View {
    let videoID: String?
    let revision: Int

    @State private var image: NSImage?

    private var url: URL? {
        videoID.flatMap { VideoDeploymentService.thumbnailURL(for: $0) }
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Theme.pillFill
                Image(systemName: "play.rectangle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 40, height: 24)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.5)
        }
        .task(id: ThumbnailKey(url: url, revision: revision)) {
            image = ThumbnailCache.cached(url)
            if image == nil {
                image = await ThumbnailCache.image(at: url)
            }
        }
    }
}

/// A collection in the sidebar, whose name is edited in place on double-click or menu action.
private struct CollectionRow: View {
    let collection: VideoCollection
    let count: Int
    let isSelected: Bool
    let onSelect: () -> Void

    @Environment(LibraryStore.self) private var store
    @FocusState private var isFocused: Bool
    @State private var draft = ""
    @State private var isHovered = false

    private var isEditing: Bool {
        store.editingCollection == collection.id
    }

    var body: some View {
        HStack(spacing: 8) {
            CollectionCover(url: store.coverURL(of: collection), revision: store.revision)
                .frame(width: 20, height: 20)

            if isEditing {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onExitCommand { store.editingCollection = nil }
                    .onChange(of: isFocused) { _, focused in
                        if !focused {
                            commit()
                        }
                    }
                    .task {
                        draft = collection.name
                        isFocused = true
                    }
            } else {
                Text(verbatim: collection.name)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 6)

            if !isEditing, count > 0 {
                Text(count.formatted())
                    .font(.caption2.weight(isSelected ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(Theme.pillFill),
                        in: Capsule(),
                    )
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected
                ? AnyShapeStyle(Color.accentColor.opacity(0.13))
                : AnyShapeStyle(isHovered ? Theme.pillFill : .clear),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous),
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.8)
            }
        }
        .overlay(alignment: .leading) {
            if isSelected {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: 16)
                    .padding(.leading, 3)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isHovered = $0 }
        .gesture(TapGesture(count: 2).onEnded { store.editingCollection = collection.id })
        .simultaneousGesture(TapGesture().onEnded { onSelect() })
    }

    private func commit() {
        guard isEditing else { return }
        store.renameCollection(collection.id, to: draft)
    }
}

/// A collection's icon: its first video's thumbnail, square, like an album in Photos.
private struct CollectionCover: View {
    let url: URL?
    let revision: Int

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Theme.cardBorder, lineWidth: 0.5)
                    }
            } else {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: ThumbnailKey(url: url, revision: revision)) {
            image = ThumbnailCache.cached(url)
            if image == nil {
                image = await ThumbnailCache.image(at: url)
            }
        }
    }
}
