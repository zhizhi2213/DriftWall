import AVFoundation
import Propofol
import SwiftUI

/// The inspector column: what is selected in the current section.
struct LibraryInspector: View {
    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog

    var body: some View {
        Group {
            switch store.section.content {
            case .videos:
                let selected = store.selectedVideos
                if selected.count == 1, let entry = selected.first {
                    VideoInspector(entry: entry)
                        .id(entry.id)
                } else if selected.count == 2, let pair = store.pairAction(for: store.videoSelection) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: InspectorMetrics.sectionSpacing) {
                            PairComparisonView(selection: pair, swapped: false, contentMode: .fill)
                                .aspectRatio(16 / 9, contentMode: .fit)
                                .clipShape(.rect(cornerRadius: InspectorMetrics.previewRadius))
                            PairMemberNames(pair: pair, swapped: false)
                            InspectorSection(title: "Paired Wallpaper Actions") {
                                VideoPairActionButtons(pair: pair, store: store)
                            }
                        }
                        .inspectorPadding()
                    }
                } else if selected.count > 1 {
                    SelectionSummary(count: selected.count, detail: nil)
                } else {
                    emptySelection(Text("Select a video to view its details."))
                }
            case .downloads:
                let selected = store.selectedDownloads
                if selected.count == 1, let item = selected.first {
                    DownloadInspector(item: item)
                } else if selected.count > 1 {
                    let renderable = store.renderableSelection.count
                    SelectionSummary(
                        count: selected.count,
                        detail: String(localized: "\(renderable) can become videos"),
                    )
                } else {
                    emptySelection(Text("Select wallpapers to see what Phosphene can make of them."))
                }
            case .transfers:
                emptySelection(Text("Download progress and retry controls appear in the list."))
            case .catalog:
                if let item = catalog.selectedItem {
                    CatalogInspector(item: item)
                } else {
                    emptySelection(Text("Select a wallpaper to view its details."))
                }
            case .subscribed:
                if let item = catalog.selectedSubscribedItem {
                    CatalogInspector(item: item)
                } else {
                    emptySelection(Text("Select a wallpaper to view its details."))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvasBackground)
    }

    private func emptySelection(_ description: Text) -> some View {
        ContentUnavailableView {
            Label("No Selection", systemImage: "sidebar.right")
        } description: {
            description
        }
    }
}

/// The inspector when several things are selected.
private struct SelectionSummary: View {
    let count: Int
    let detail: String?

    var body: some View {
        ContentUnavailableView {
            Label("\(count) Selected", systemImage: "square.stack")
        } description: {
            if let detail {
                Text(detail)
            }
        }
    }
}

// MARK: - Shared pieces

private enum InspectorMetrics {
    static let padding: CGFloat = 14
    static let sectionSpacing: CGFloat = 12
    static let previewRadius: CGFloat = 12
}

private extension View {
    /// The inspector's content padding. Its top inset is the grid's, so the preview lines
    /// up with the first row of tiles.
    func inspectorPadding() -> some View {
        padding(.horizontal, InspectorMetrics.padding)
            .padding(.bottom, InspectorMetrics.padding)
            .padding(.top, InspectorMetrics.padding)
    }
}

/// A titled group of inspector content in a FlClash-style rounded surface card.
private struct InspectorSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
    }
}

/// One fact: its name and its value.
private struct InfoRow: Identifiable {
    let label: String
    let value: String

    var id: String {
        label
    }
}

/// Facts as label and value rows, divided like Finder's preview pane.
private struct InfoRows: View {
    let rows: [InfoRow]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: row.label)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Text(verbatim: row.value)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 5)
                .overlay(alignment: .top) {
                    if row.id != rows.first?.id {
                        Divider()
                    }
                }
            }
        }
        .font(.callout)
    }
}

// MARK: - Video

private struct PairMemberNames: View {
    let pair: VideoPairSelection
    let swapped: Bool

    var body: some View {
        let light = pair.entry(light: true, swapped: swapped)?.name ?? String(localized: "File unavailable")
        let dark = pair.entry(light: false, swapped: swapped)?.name ?? String(localized: "File unavailable")
        VStack(alignment: .leading, spacing: 3) {
            Label(light, systemImage: "sun.max")
                .accessibilityLabel(Text("Light — \(light)"))
            Label(dark, systemImage: "moon")
                .accessibilityLabel(Text("Dark — \(dark)"))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// The video track's codec, and whether this Mac decodes it in hardware.
nonisolated struct VideoCodec: Equatable {
    let label: String
    let isHardwareDecoded: Bool

    static func load(from url: URL) async -> VideoCodec? {
        guard let info = await VideoProbe.inspectCodec(url) else { return nil }
        return VideoCodec(label: info.label, isHardwareDecoded: info.isHardwareDecoded)
    }
}

/// One library video: it plays, then its name, where it is in use, and its facts.
struct VideoInspector: View {
    let entry: VideoDeploymentService.EntryInfo

    @Environment(PhospheneManager.self) private var manager
    @Environment(LibraryStore.self) private var store
    @State private var codec: VideoCodec?
    @State private var fileSize: Int64?
    @State private var confirmingRemoveVariants = false
    @State private var memberRequest: Task<Void, Never>?
    @State private var memberVariantRemoval: AppearancePair.MemberVariantRemoval?
    @State private var sdrTargetID: String?

    private var pair: VideoPairSelection? {
        store.pairs[entry.id]
    }

    private var target: VideoOptimizationTarget {
        VideoOptimizationTarget(entry: entry, pair: pair)
    }

    private var isWorkingOnThis: Bool {
        manager.isOptimizing && manager.optimizingEntryID == target.id
    }

    private var isConvertingThis: Bool {
        isWorkingOnThis && manager.isConverting
    }

    /// What the file facts depend on: the entry, its file, and whether a conversion of it
    /// is running, so they reload once a conversion swaps the file.
    private struct FileKey: Equatable {
        let entryID: String
        let filename: String
        let isConverting: Bool
        let revision: Int
    }

    private var usedOn: [String] {
        manager.prefsService.selections.filter {
            $0.videoID == entry.id || pair?.saved?.contains($0.videoID) == true
        }.map { selection in
            if let spaceName = selection.spaceName {
                "\(selection.displayName) · \(spaceName)"
            } else {
                selection.displayName
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: InspectorMetrics.sectionSpacing) {
                if let pair, let record = pair.saved {
                    PairComparisonView(selection: pair, swapped: record.swapped, contentMode: .fill)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: InspectorMetrics.previewRadius))
                        .id(store.revision)
                } else {
                    VideoPreview(
                        url: VideoDeploymentService.videoURL(for: entry),
                        poster: VideoDeploymentService.thumbnailURL(for: entry.id),
                        revision: store.revision,
                    )
                }
                header
                if let codec, !codec.isHardwareDecoded {
                    softwareDecodeNotice(codec.label)
                }
                InfoRows(rows: facts)
                if playbackFPSOptions.count > 1 {
                    InspectorSection(title: "Playback") {
                        playbackFrameRatePicker
                    }
                }
                if let editablePair = store.pairAction(for: [entry.id]) {
                    InspectorSection(title: "Paired Wallpaper Actions") {
                        VideoPairActionButtons(pair: editablePair, store: store)
                    }
                }
                InspectorSection(title: "Optimization") {
                    optimization
                    memberVariantMenu
                }
            }
            .inspectorPadding()
        }
        .alert("Remove Variants", isPresented: $confirmingRemoveVariants) {
            Button("Remove", role: .destructive) {
                if let removal = memberVariantRemoval {
                    store.removeMemberVariants(removal)
                    memberVariantRemoval = nil
                } else {
                    manager.removeVariants(for: target)
                }
            }
            Button("Cancel", role: .cancel) { memberVariantRemoval = nil }
        } message: {
            if let removal = memberVariantRemoval {
                Text("Removes \(removal.filenames.formatted(.list(type: .and))). The original videos and paired variants are kept.")
            } else if pair != nil {
                Text("This will remove the optimized versions of both videos and keep the original pair.")
            } else {
                let rates = target.storedTiers.map { String(localized: "\($0.fps) fps") }
                Text("Deletes the \(rates.formatted(.list(type: .and))) copies.")
            }
        }
        .task(id: FileKey(
            entryID: entry.id, filename: entry.filename, isConverting: isConvertingThis, revision: store.revision,
        )) {
            let url = VideoDeploymentService.videoURL(for: entry)
            fileSize = VideoDeploymentService.fileSize(for: entry)
            let loaded = await VideoCodec.load(from: url)
            guard !Task.isCancelled else { return }
            codec = loaded
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                InspectorNameField(entryID: entry.id, name: entry.name)
                    .id(entry.id)
                if let pair, let record = pair.saved {
                    PairMemberNames(pair: pair, swapped: record.swapped)
                }
                let usedOn = usedOn
                if !usedOn.isEmpty {
                    Label {
                        Text("In use on \(usedOn.joined(separator: ", "))")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                    }
                    .font(.callout)
                }
            }
            Button("Open Wallpaper Settings…") { store.openWallpaperSettings() }
                .help("Phosphene wallpapers are selected in System Settings → Wallpaper")
        }
    }

    // MARK: Facts

    private var facts: [InfoRow] {
        var rows: [InfoRow] = []
        if entry.resolution != .zero {
            let size = "\(Int(entry.resolution.width)) × \(Int(entry.resolution.height))"
            rows.append(InfoRow(label: String(localized: "Resolution"), value: size))
        }
        if entry.fps > 0 {
            rows.append(InfoRow(label: String(localized: "Frame Rate"), value: String(localized: "\(Int(entry.fps.rounded())) fps")))
        }
        if entry.duration > 0 {
            let duration = Duration.seconds(entry.duration).formatted(.time(pattern: .minuteSecond))
            rows.append(InfoRow(label: String(localized: "Duration"), value: duration))
        }
        let totalSize = pair?.members.reduce(0) { $0 + (store.fileSize(ofVideo: $1.id) ?? 0) } ?? fileSize
        if let totalSize {
            let size = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
            rows.append(InfoRow(label: String(localized: "Size"), value: size))
        }
        if let sourceIsHDR = entry.sourceIsHDR {
            let range = sourceIsHDR ? String(localized: "HDR") : String(localized: "SDR")
            rows.append(InfoRow(label: String(localized: "Dynamic Range"), value: range))
        }
        if let codec {
            let decodeLabel = codec.isHardwareDecoded
                ? String(localized: "Hardware Decode")
                : String(localized: "Software Decode")
            rows.append(InfoRow(label: String(localized: "Codec"), value: "\(codec.label) · \(decodeLabel)"))
        }
        let added = entry.dateAdded.formatted(date: .abbreviated, time: .omitted)
        rows.append(InfoRow(label: String(localized: "Added"), value: added))
        return rows
    }

    // MARK: Playback frame rate

    private var sourceFPS: Int {
        Int(entry.fps.rounded())
    }

    /// Available cap options (`0` represents uncapped original frame rate).
    private var playbackFPSOptions: [Int] {
        guard sourceFPS > 15 else { return [] }
        return [15, 30, 60].filter { $0 < sourceFPS } + [0]
    }

    private var selectedPlaybackFPS: Int {
        let raw = entry.playbackFPS ?? (sourceFPS > VideoDeploymentService.EntryInfo.defaultMaxPlaybackFPS
            ? VideoDeploymentService.EntryInfo.defaultMaxPlaybackFPS : 0)
        guard raw > 0, raw < sourceFPS, playbackFPSOptions.contains(raw) else { return 0 }
        return raw
    }

    private var playbackFrameRatePicker: some View {
        Picker("Playback Frame Rate", selection: Binding(
            get: { selectedPlaybackFPS },
            set: { store.setPlaybackFPS(entryID: entry.id, to: $0) },
        )) {
            ForEach(playbackFPSOptions, id: \.self) { option in
                Text(playbackFPSLabel(for: option)).tag(option)
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func playbackFPSLabel(for option: Int) -> String {
        if option == 0 {
            return String(localized: "\(sourceFPS) fps (Original)")
        }
        if option == VideoDeploymentService.EntryInfo.defaultMaxPlaybackFPS {
            return String(localized: "\(option) fps (Default)")
        }
        return String(localized: "\(option) fps")
    }

    // MARK: Software decoding

    private func softwareDecodeNotice(_ codecLabel: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("This Mac decodes \(codecLabel) in software, so playback can stutter.")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
            }
            .font(.callout)

            if isConvertingThis {
                ProgressView(value: manager.optimizationProgress) {
                    Text("Converting…")
                        .font(.callout)
                }
                Button("Cancel") { manager.cancelOptimization() }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else if pair == nil {
                Button {
                    manager.convertToHEVC(entryID: entry.id)
                } label: {
                    Text("Convert to HEVC")
                        .frame(maxWidth: .infinity)
                }
                .disabled(manager.isOptimizing)
            }
        }
    }

    // MARK: Optimization

    @ViewBuilder
    private var memberVariantMenu: some View {
        if let pair = store.pairAction(for: [entry.id]), let record = pair.saved,
           pair.members.contains(where: { $0.variants?.contains(where: \.hasGeneratedFilename) == true }) {
            Menu("Remove Single-Video Variants…") {
                ForEach([true, false], id: \.self) { light in
                    if let member = pair.entry(light: light, swapped: record.swapped),
                       member.variants?.contains(where: \.hasGeneratedFilename) == true {
                        Button {
                            memberRequest?.cancel()
                            memberRequest = Task {
                                var isCurrent: Bool {
                                    !Task.isCancelled && store.pairAction(for: store.videoSelection)?.saved == record
                                }
                                do {
                                    let removal = try await record.memberVariantRemoval(for: member.id, in: VideoDeploymentService.videosFolderURL)
                                    guard isCurrent else { return }
                                    memberVariantRemoval = removal
                                    confirmingRemoveVariants = true
                                } catch {
                                    if isCurrent {
                                        store.libraryError = error.localizedDescription
                                    }
                                }
                            }
                        } label: {
                            let title = member.name
                            Label {
                                light ? Text("Light — \(title)") : Text("Dark — \(title)")
                            } icon: {
                                Image(systemName: light ? "sun.max" : "moon")
                            }
                        }
                    }
                }
            }
            .fixedSize()
            .onDisappear { memberRequest?.cancel() }
        }
    }

    @ViewBuilder
    private var optimization: some View {
        if isWorkingOnThis, !manager.isConverting {
            ProgressView(value: manager.optimizationProgress) {
                Text("Optimizing…")
                    .font(.callout)
            }
            Button("Cancel") { manager.cancelOptimization() }
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            let target = target
            let variants = target.tiers
            let storedTiers = target.storedTiers
            if variants.isEmpty {
                optimizationMenu(for: target, regenerating: !storedTiers.isEmpty)
            } else {
                if entry.sourceIsHDR == true {
                    Text(target.convertedToSDR ? "Optimized · SDR" : "Optimized · HDR")
                        .font(.callout)
                }
                InfoRows(rows: variants.map { variant in
                    InfoRow(
                        label: String(localized: "\(variant.fps) fps"),
                        value: "\(Int(variant.resolution.width)) × \(Int(variant.resolution.height))",
                    )
                })
            }
            if !storedTiers.isEmpty {
                Button("Remove Variants") {
                    memberRequest?.cancel()
                    memberVariantRemoval = nil
                    confirmingRemoveVariants = true
                }
            }
        }
    }

    @ViewBuilder
    private func optimizationMenu(for target: VideoOptimizationTarget, regenerating: Bool) -> some View {
        let unavailable = target.eligibilityError
        Menu {
            if entry.sourceIsHDR == true {
                Toggle("Convert to SDR", isOn: Binding(
                    get: { sdrTargetID == target.id },
                    set: { sdrTargetID = $0 ? target.id : nil },
                ))
                Divider()
            }
            ForEach(OptimizationPreset.allCases) { preset in
                Button {
                    manager.optimize(target, preset: preset, convertToSDR: sdrTargetID == target.id)
                } label: {
                    Text(preset.title)
                    Text(preset.description)
                }
            }
        } label: {
            if regenerating {
                Text("Regenerate Variants")
            } else {
                Text("Create Variants")
            }
        }
        .fixedSize()
        .disabled(unavailable != nil || manager.isOptimizing)
        if let unavailable {
            Text(unavailable.localizedDescription)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// The selected video, playing muted on a loop over its poster frame. A click opens it
/// in Quick Look.
private struct VideoPreview: View {
    let url: URL
    let poster: URL?
    let revision: Int

    @Environment(LibraryStore.self) private var store
    @Environment(\.appearsActive) private var appearsActive
    @State private var image: NSImage?
    @State private var player: LoopingPlayer?

    private struct Key: Equatable {
        let url: URL
        let revision: Int
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            }
            if let player {
                PlayerLayerView(player: player.player)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: InspectorMetrics.previewRadius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { store.toggleQuickLook() }
        .help("Click to open in Quick Look")
        .accessibilityLabel("Preview")
        .accessibilityAddTraits(.isButton)
        .task(id: Key(url: url, revision: revision)) {
            player?.stop()
            player = nil
            image = ThumbnailCache.cached(poster)
            if image == nil {
                image = await ThumbnailCache.image(at: poster)
            }
            guard !Task.isCancelled else { return }
            let looping = LoopingPlayer(url: url)
            if !appearsActive {
                looping.player.pause()
            }
            player = looping
        }
        .onChange(of: appearsActive) {
            if appearsActive {
                player?.player.play()
            } else {
                player?.player.pause()
            }
        }
        .onDisappear {
            player?.stop()
            player = nil
        }
    }
}

/// The video's name: a label that becomes a text field when clicked. A resident text
/// field would take the window's first responder and sit in editing mode.
private struct InspectorNameField: View {
    let entryID: String
    let name: String

    @Environment(LibraryStore.self) private var store
    @State private var draft = ""
    @State private var isEditing = false
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if isEditing {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onSubmit { finish(commit: true) }
                    .onExitCommand { finish(commit: false) }
                    .onChange(of: isFocused) { _, focused in
                        if !focused {
                            finish(commit: true)
                        }
                    }
                    .task { isFocused = true }
            } else {
                Text(verbatim: name)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        draft = name
                        isEditing = true
                    }
                    .help("Click to rename — the name also shows in the System Settings wallpaper picker")
            }
        }
        .font(.headline)
        .padding(.vertical, 2)
        .padding(.horizontal, 5)
        .background(
            isEditing || isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous),
        )
        .padding(.horizontal, -5)
        .onHover { isHovered = $0 }
    }

    private func finish(commit: Bool) {
        guard isEditing else { return }
        isEditing = false
        guard commit, store.section.content == .videos, store.videoSelection == [entryID] else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != name else { return }
        store.renameVideo(entryID: entryID, to: trimmed)
    }
}

// MARK: - Wallpaper Engine download

/// One Wallpaper Engine download: its video once made, or its Workshop preview before;
/// where it stands, the one action that offers, what the video leaves out, and its facts.
struct DownloadInspector: View {
    let item: WorkshopItem

    @Environment(LibraryStore.self) private var store
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(WorkshopDownloadService.self) private var downloader

    var body: some View {
        let status = workshop.status(of: item)
        let video = store.video(for: item)
        ScrollView {
            VStack(alignment: .leading, spacing: InspectorMetrics.sectionSpacing) {
                if let video {
                    VideoPreview(
                        url: VideoDeploymentService.videoURL(for: video),
                        poster: VideoDeploymentService.thumbnailURL(for: video.id),
                        revision: store.revision,
                    )
                } else {
                    DownloadPreview(url: item.preview, placeholder: item.kind.symbol, isDimmed: status.isUnsupported)
                }
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.title)
                            .font(.headline)
                            .lineLimit(3)
                        statusLine(status)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    action(status)
                    Button("Delete Download…", role: .destructive) {
                        store.requestDelete([item.id])
                    }
                }
                if let note {
                    Text(verbatim: note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                InfoRows(rows: facts(video: video))
            }
            .inspectorPadding()
        }
    }

    @ViewBuilder
    private func statusLine(_ status: WorkshopLibrary.ItemStatus) -> some View {
        switch status {
        case let .rendering(progress, phase):
            ProgressView(value: progress) {
                Text(verbatim: phase.isEmpty ? String(localized: "Starting…") : phase)
            }
        case .queued:
            Text("Waiting for the videos ahead of it.")
                .foregroundStyle(.secondary)
        case .outdated:
            Text("The author has updated this wallpaper since. Make the video again to get the changes.")
                .foregroundStyle(.orange)
        case let .failed(reason):
            Text(verbatim: reason)
                .foregroundStyle(.red)
        case let .unsupported(reason):
            Label {
                Text(verbatim: reason)
            } icon: {
                Image(systemName: "nosign")
                    .foregroundStyle(.secondary)
            }
        case .available:
            Label {
                Text(verbatim: workshop.videoInfo[item.id]?.supportSummary ?? String(localized: "Supported"))
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .made:
            EmptyView()
        }
    }

    @ViewBuilder
    private func action(_ status: WorkshopLibrary.ItemStatus) -> some View {
        switch status {
        case .rendering, .queued:
            Button("Stop Making Videos") { workshop.cancelAll() }
        case let .made(entryID):
            Button("Show in Library") { store.reveal(videoID: entryID) }
        case .outdated:
            Button("Make Video Again…") { store.requestMakeVideos([item.id]) }
        case .available, .failed:
            Button("Make Video…") { store.requestMakeVideos([item.id]) }
        case .unsupported:
            if item.kind == .scene, item.assets == nil {
                if downloader.isDownloadingAssets {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: downloader.assetsProgress) {
                            Text("Downloading shared scene assets…")
                                .font(.callout)
                        }
                        Button("Cancel") { downloader.cancelAssetsDownload() }
                    }
                } else {
                    Button("Download Shared Scene Assets") {
                        downloader.downloadSceneAssets()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                EmptyView()
            }
        }
    }

    /// What the video leaves out, in one sentence: scene features Phosphene skips, effects
    /// whose shader did not translate, and an audio visualizer.
    private var note: String? {
        var parts: [String] = []
        if case let .partial(omissions) = workshop.assessments[item.id] {
            parts += omissions
        }
        if let record = workshop.records[item.id]?.record {
            parts += record.omissions.filter { $0.hasPrefix("the ") }
            if record.omissions.contains("audio visualizer") {
                parts.append(String(localized: "the audio visualizer"))
            }
        }
        guard !parts.isEmpty else { return nil }
        return String(localized: "The video leaves out \(parts.formatted(.list(type: .and))).")
    }

    /// The download's facts; once it has a video, the video's facts take the place of the
    /// download's size.
    private func facts(video: VideoDeploymentService.EntryInfo?) -> [InfoRow] {
        var rows = [InfoRow(label: String(localized: "Type"), value: item.kind.name)]
        if let info = workshop.videoInfo[item.id] {
            rows.append(InfoRow(label: String(localized: "Format"), value: info.formatLabel))
            rows.append(InfoRow(label: String(localized: "Compatibility"), value: info.supportSummary))
        }
        if let video {
            rows += videoFacts(video)
        } else {
            let size = ByteCountFormatter.string(fromByteCount: item.sizeOnDisk, countStyle: .file)
            rows.append(InfoRow(label: String(localized: "Size"), value: size))
        }
        if let rating = item.contentRating, !rating.isEmpty {
            rows.append(InfoRow(label: String(localized: "Rating"), value: rating))
        }
        let updated = item.modified.formatted(date: .abbreviated, time: .omitted)
        rows.append(InfoRow(label: String(localized: "Updated"), value: updated))
        return rows
    }

    private func videoFacts(_ video: VideoDeploymentService.EntryInfo) -> [InfoRow] {
        var rows: [InfoRow] = []
        if video.resolution != .zero {
            let size = "\(Int(video.resolution.width)) × \(Int(video.resolution.height))"
            rows.append(InfoRow(label: String(localized: "Resolution"), value: size))
        }
        if video.fps > 0 {
            rows.append(InfoRow(label: String(localized: "Frame Rate"), value: String(localized: "\(Int(video.fps.rounded())) fps")))
        }
        let record = workshop.records[item.id]?.record
        if let record, record.settings != nil, record.loopDuration > 0 {
            let loop = Duration.seconds(record.loopDuration).formatted(.units(allowed: [.seconds], width: .abbreviated))
            let value = record.seamless ? String(localized: "\(loop), seamless") : String(localized: "\(loop), crossfade")
            rows.append(InfoRow(label: String(localized: "Loop"), value: value))
        }
        if let fileSize = store.fileSize(ofVideo: video.id) {
            let size = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
            rows.append(InfoRow(label: String(localized: "Size"), value: size))
        }
        if let record {
            rows.append(InfoRow(label: String(localized: "Made"), value: record.renderedAt.formatted(date: .abbreviated, time: .omitted)))
        }
        return rows
    }
}

/// A download's Workshop preview, animated when it is a GIF, at no more than one image
/// pixel per screen pixel. A click opens it in Quick Look.
private struct DownloadPreview: View {
    let url: URL?
    let placeholder: String
    let isDimmed: Bool

    @Environment(LibraryStore.self) private var store
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                ActualSizeFrame(pixelSize: image.pixelSize) {
                    AnimatedImageView(image: image)
                }
            } else {
                Rectangle()
                    .fill(.quaternary)
                Image(systemName: placeholder)
                    .font(.title)
                    .foregroundStyle(.tertiary)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .unsupportedDimming(isDimmed)
        .clipShape(RoundedRectangle(cornerRadius: InspectorMetrics.previewRadius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { store.toggleQuickLook() }
        .help("Click to open in Quick Look")
        .accessibilityLabel("Preview")
        .accessibilityAddTraits(.isButton)
        .task(id: url) {
            image = nil
            guard let url else { return }
            let loaded = await PreviewImage.animatedImage(at: url)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

// MARK: - Workshop wallpaper

/// One wallpaper on the Steam Workshop: its preview, native QR download action, and facts.
private struct CatalogInspector: View {
    let item: CatalogItem

    @Environment(LibraryStore.self) private var store
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(WorkshopDownloadService.self) private var downloader

    private var mediaInfo: WorkshopVideoInfo? {
        workshop.videoInfo[item.id] ?? catalog.probedInfo(for: item.id)
    }

    var body: some View {
        let status = catalog.status(of: item.id, downloaded: workshop.item(item.id) == nil ? [] : [item.id])
        let subscribed = catalog.isSubscribed(item.id)
        let updatingSubscription = catalog.isUpdatingSubscription(item.id)
        ScrollView {
            VStack(alignment: .leading, spacing: InspectorMetrics.sectionSpacing) {
                CatalogPreview(url: item.preview, placeholder: item.kind.symbol) {
                    store.previewingCatalogItem = item
                }
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.title)
                            .font(.headline)
                            .lineLimit(3)
                        compatibilityLine
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        action(status)
                        subscriptionButton(subscribed: subscribed, busy: updatingSubscription)
                    }
                    secondaryAction(status)
                }
                if case let .failed(reason) = status {
                    Text(verbatim: reason)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let subError = catalog.subscriptionError(for: item.id) {
                    Text(verbatim: subError)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !downloader.isSignedIn, status == .available {
                    Text("Click Download or Subscribe to sign in with a Steam QR code.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                InfoRows(rows: facts)
                if let creatorID = item.creatorID {
                    InspectorSection(title: "Creator") {
                        let following = catalog.isFollowing(creatorID: creatorID)
                        HStack(spacing: 8) {
                            Button {
                                store.openAuthor(id: creatorID)
                            } label: {
                                Label("More by Creator", systemImage: "person.crop.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                catalog.toggleFollow(creatorID: creatorID)
                            } label: {
                                Image(systemName: following ? "person.fill.checkmark" : "person.badge.plus")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel(following ? "Unfollow Creator" : "Follow Creator")
                            .help(following ? "Unfollow Creator" : "Follow Creator")
                        }
                    }
                }
                Button("Open Workshop Page") { workshop.openWorkshopPage(ofID: item.id) }
                    .buttonStyle(.link)
            }
            .inspectorPadding()
        }
        .task(id: "\(item.id)-\(downloader.isSignedIn)") {
            if workshop.videoInfo[item.id] == nil, downloader.isSignedIn {
                catalog.probeIfNeeded(itemID: item.id)
            }
        }
    }

    @ViewBuilder
    private var compatibilityLine: some View {
        if let info = mediaInfo {
            if info.isSupported {
                Label {
                    Text(verbatim: info.supportSummary)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            } else {
                Label {
                    Text(verbatim: info.unsupportedReason ?? info.supportSummary)
                } icon: {
                    Image(systemName: "nosign")
                        .foregroundStyle(.secondary)
                }
            }
        } else if catalog.remoteProbes[item.id] == .probing {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("Checking format & compatibility…")
                    .foregroundStyle(.secondary)
            }
        } else if item.kind == .web {
            Label {
                Text("Web wallpapers aren’t supported yet.")
            } icon: {
                Image(systemName: "nosign")
                    .foregroundStyle(.secondary)
            }
        } else if item.kind == .application {
            Label {
                Text("Application wallpapers are Windows programs.")
            } icon: {
                Image(systemName: "nosign")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func subscriptionButton(subscribed: Bool, busy: Bool) -> some View {
        Button {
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
    private func action(_ status: CatalogStore.Status) -> some View {
        switch status {
        case .downloaded:
            if let made = workshop.records[item.id] {
                Button("Show in Library") { store.reveal(videoID: made.entryID) }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Show in All Wallpapers") { store.reveal(downloadID: item.id) }
                    .buttonStyle(.borderedProminent)
            }
        case .downloading:
            Button("Cancel") { catalog.cancel(item.id) }
                .buttonStyle(.bordered)
        case .failed:
            Button("Try Again") { catalog.get(item.id) }
                .buttonStyle(.borderedProminent)
        case .available:
            Button("Download") { catalog.get(item.id) }
                .buttonStyle(.borderedProminent)
                .help("Download directly from Steam Workshop via QR sign-in")
        }
    }

    @ViewBuilder
    private func secondaryAction(_ status: CatalogStore.Status) -> some View {
        switch status {
        case .downloaded:
            HStack(spacing: 8) {
                if workshop.records[item.id] != nil {
                    Button("Open Wallpaper Settings…") { store.openWallpaperSettings() }
                }
                Button("Delete Download…", role: .destructive) {
                    store.requestDelete([item.id])
                }
            }
        case let .downloading(progress, done, total):
            if total > 0 {
                ProgressView(value: progress) {
                    let doneText = ByteCountFormatter.string(fromByteCount: Int64(clamping: done), countStyle: .file)
                    let totalText = ByteCountFormatter.string(fromByteCount: Int64(clamping: total), countStyle: .file)
                    Text(verbatim: "\(doneText) / \(totalText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Connecting to Steam…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        case .failed, .available:
            EmptyView()
        }
    }

    private var facts: [InfoRow] {
        var rows = [InfoRow(label: String(localized: "Type"), value: item.kind.name)]
        if let info = mediaInfo {
            rows.append(InfoRow(label: String(localized: "Format"), value: info.formatLabel))
            rows.append(InfoRow(label: String(localized: "Compatibility"), value: info.supportSummary))
        } else if item.kind == .web || item.kind == .application {
            rows.append(InfoRow(label: String(localized: "Compatibility"), value: String(localized: "Unsupported")))
        }
        rows += [
            InfoRow(
                label: String(localized: "Size"),
                value: ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file),
            ),
            InfoRow(label: String(localized: "Subscribers"), value: item.subscriptions.formatted()),
            InfoRow(
                label: String(localized: "Updated"), value: item.updated.formatted(date: .abbreviated, time: .omitted),
            ),
        ]
        return rows
    }
}

/// A Workshop wallpaper's animated preview, square as authors upload them.
/// Clicking opens the large animated preview sheet.
private struct CatalogPreview: View {
    let url: URL?
    let placeholder: String
    var onEnlarge: () -> Void

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: NSImage?
    @State private var animated: NSImage?
    @State private var isPlayingAnimation = true
    @State private var isHovered = false

    private var shouldAnimate: Bool {
        appearsActive && isPlayingAnimation
    }

    var body: some View {
        ZStack {
            if let animated {
                Rectangle()
                    .fill(.black)
                AnimatedImageView(image: animated, isAnimating: shouldAnimate)
                    .aspectRatio(animated.pixelSize.width / max(animated.pixelSize.height, 1), contentMode: .fit)
            } else if let image {
                Rectangle()
                    .fill(.black)
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Rectangle()
                    .fill(.quaternary)
                Image(systemName: placeholder)
                    .font(.title)
                    .foregroundStyle(.tertiary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: InspectorMetrics.previewRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: InspectorMetrics.previewRadius, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        }
        .overlay(alignment: .bottomTrailing) {
            if isHovered, url != nil {
                HStack(spacing: 6) {
                    if animated != nil {
                        Button {
                            isPlayingAnimation.toggle()
                        } label: {
                            Image(systemName: isPlayingAnimation ? "pause.fill" : "play.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(.black.opacity(0.65), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isPlayingAnimation ? "Pause Preview Animation" : "Play Preview Animation")
                        .help(isPlayingAnimation ? "Pause preview animation" : "Play preview animation")
                    }
                    Button(action: onEnlarge) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(.black.opacity(0.65), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open Large Preview")
                    .help("Click to open large preview")
                }
                .padding(8)
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .onTapGesture(perform: onEnlarge)
        .help("Click to open large preview")
        .accessibilityLabel("Preview")
        .accessibilityAddTraits(.isButton)
        .task(id: url) {
            isPlayingAnimation = !reduceMotion
            image = ThumbnailCache.cached(url)
            animated = PreviewImage.cachedRemoteAnimated(at: url)
            guard let url else { return }
            if image == nil {
                image = await ThumbnailCache.image(at: url)
            }
            guard !Task.isCancelled else { return }
            if animated == nil {
                let loaded = await PreviewImage.remoteAnimated(at: url)
                guard !Task.isCancelled else { return }
                animated = loaded
            }
        }
    }
}
