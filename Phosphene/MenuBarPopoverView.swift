import AVKit
import Propofol
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var manager: PhospheneManager
    var openLibrary: () -> Void = {}
    var openSettings: () -> Void = {}
    @State private var selectedIndex = 0
    @State private var activeFPS: Int = 0
    @State private var libraryRevision = 0

    private var prefsService: WallpaperPrefsService {
        manager.prefsService
    }

    var body: some View {
        VStack(spacing: 12) {
            headerSection

            if prefsService.selections.isEmpty {
                emptyStateSection
            } else {
                heroSection
                playbackScopePicker
            }

            quickActionsSection
            footerSection
        }
        .padding(14)
        .background(Theme.canvasBackground)
        .frame(width: Theme.popoverWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: prefsService.selections.count) {
            selectedIndex = min(selectedIndex, max(0, prefsService.selections.count - 1))
        }
        .task(id: "\(currentSelection?.videoID ?? ""):\(libraryRevision)") {
            activeFPS = resolvedFPS(for: currentSelection?.videoID)
        }
        .onReceive(NotificationCenter.default.publisher(for: VideoDeploymentService.libraryChangedNotification)) { _ in
            libraryRevision += 1
        }
    }

    private func resolvedFPS(for videoID: String?) -> Int {
        guard let videoID else { return 0 }
        return VideoDeploymentService.listEntries().first { $0.id == videoID }?.effectivePlaybackFPS ?? 0
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("DriftWall")
                    .font(.system(size: 16, weight: .bold))
                Text(versionString)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.pillFill, in: Capsule())
            }

            Spacer(minLength: 4)

            if let selection = currentSelection {
                let status = statusBadge(for: selection)
                HStack(spacing: 5) {
                    Circle()
                        .fill(status.color)
                        .frame(width: 6, height: 6)
                    Text(verbatim: status.label)
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.cardSurface, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
                }
            }
        }
    }

    // MARK: - Hero

    private var currentSelection: WallpaperPrefsService.WallpaperSelection? {
        guard !prefsService.selections.isEmpty else { return nil }
        let index = min(selectedIndex, prefsService.selections.count - 1)
        return prefsService.selections[index]
    }

    private var heroSection: some View {
        ZStack {
            if let selection = currentSelection {
                VideoPreviewCard(
                    videoID: selection.videoID,
                    videoURL: selection.videoURL,
                    displayID: selection.displayID,
                )
                .id("\(selection.id):\(selection.videoID)")
            }

            if prefsService.selections.count > 1 {
                carouselArrows
            }
        }
        .overlay(alignment: .bottom) { heroScrim }
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
    }

    @ViewBuilder
    private var heroScrim: some View {
        if let selection = currentSelection {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    if let name = selection.videoName {
                        Text(name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text(scrimSubtitle(for: selection))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(white: 1, opacity: 0.78))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if prefsService.selections.count > 1 {
                    pageDots
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .padding(.top, 28)
            .background {
                LinearGradient(
                    colors: [.clear, Color(white: 0, opacity: 0.76)],
                    startPoint: .top,
                    endPoint: .bottom,
                )
            }
        }
    }

    private func scrimSubtitle(for selection: WallpaperPrefsService.WallpaperSelection) -> String {
        var parts: [String] = []
        if prefsService.selections.count > 1 {
            parts.append(selection.displayName)
            if let spaceName = selection.spaceName {
                parts.append(spaceName)
            }
        }
        parts.append(playbackStatusText(for: selection))
        return parts.joined(separator: " · ")
    }

    private func statusBadge(for selection: WallpaperPrefsService.WallpaperSelection) -> (label: String, color: Color) {
        if prefsService.alwaysPauseDesktop {
            return (String(localized: "Lock Screen"), .orange)
        }
        if prefsService.fullscreenDisplays.contains(selection.displayID)
            || (prefsService.pauseWhenOccluded && (prefsService.desktopOccluded || prefsService.occludedDisplays.contains(selection.displayID))) {
            return (String(localized: "Paused"), .orange)
        }
        if prefsService.pausedDisplays.contains(selection.displayID) || prefsService.userPaused {
            return (String(localized: "Paused"), .secondary)
        }
        if activeFPS > 0 {
            return ("\(String(localized: "Playing")) · \(activeFPS) fps", .green)
        }
        return (String(localized: "Playing"), .green)
    }

    private func playbackStatusText(for selection: WallpaperPrefsService.WallpaperSelection) -> String {
        if prefsService.alwaysPauseDesktop {
            return String(localized: "Playing on Lock Screen")
        }
        if prefsService.fullscreenDisplays.contains(selection.displayID) {
            return String(localized: "Paused — Fullscreen App")
        }
        if prefsService.pauseWhenOccluded,
           prefsService.desktopOccluded || prefsService.occludedDisplays.contains(selection.displayID) {
            return String(localized: "Paused — Display Covered")
        }
        if prefsService.pausedDisplays.contains(selection.displayID) || prefsService.userPaused {
            return String(localized: "Paused")
        }
        return String(localized: "Playing")
    }

    private var carouselArrows: some View {
        HStack {
            carouselArrow(systemName: "chevron.left", step: -1)
            Spacer()
            carouselArrow(systemName: "chevron.right", step: 1)
        }
        .padding(.horizontal, 8)
    }

    private func carouselArrow(systemName: String, step: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                let count = prefsService.selections.count
                selectedIndex = (selectedIndex + step + count) % count
            }
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private var pageDots: some View {
        HStack(spacing: 4) {
            ForEach(0 ..< prefsService.selections.count, id: \.self) { index in
                Circle()
                    .fill(Color(white: 1, opacity: index == selectedIndex ? 1 : 0.35))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: - Playback Scope

    private var playbackScopePicker: some View {
        @Bindable var prefsService = prefsService
        return HStack(spacing: 4) {
            ForEach(PlaybackScope.allCases, id: \.self) { scope in
                let selected = prefsService.playbackScope == scope
                Button {
                    prefsService.playbackScope = scope
                } label: {
                    Text(verbatim: scope.title)
                        .font(.caption.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.onAccent : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(
                            selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous),
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
    }

    // MARK: - Quick Actions

    private var quickActionsSection: some View {
        HStack(spacing: 8) {
            PopoverActionTile(
                title: String(localized: "Library"),
                systemImage: "film.stack",
                accentIcon: true,
            ) {
                openLibrary()
            }

            PopoverActionTile(
                title: String(localized: "Workshop"),
                systemImage: "globe",
                accentIcon: false,
            ) {
                manager.library.section = .catalog
                openLibrary()
            }

            PopoverActionTile(
                title: String(localized: "Choose"),
                systemImage: "photo.on.rectangle",
                accentIcon: false,
            ) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!)
            }
            .help("Choose the wallpaper in macOS Wallpaper Settings")
        }
    }

    // MARK: - Empty State

    private var emptyStateSection: some View {
        VStack(spacing: 8) {
            Image(systemName: "film.stack")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)

            if hasLibraryEntries {
                Text("Select a wallpaper in\nWallpaper Settings")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("Add a video to your Library\nto get started")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
        }
    }

    private var hasLibraryEntries: Bool {
        !VideoDeploymentService.listEntries().isEmpty
    }

    // MARK: - Footer

    private var footerSection: some View {
        @Bindable var prefs = prefsService
        return HStack(spacing: 6) {
            Button {
                prefs.pauseWhenOccluded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(prefs.pauseWhenOccluded ? Color.accentColor : Color.secondary)
                    Text("GPU Eco")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(prefs.pauseWhenOccluded ? "On" : "Off")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(prefs.pauseWhenOccluded ? Color.accentColor : Color.secondary)
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.cardBorder, lineWidth: 0.8)
                }
            }
            .buttonStyle(.plain)
            .help("Pause playback automatically when displays are covered")

            Spacer(minLength: 4)

            PopoverUtilityButton(systemName: "gearshape", label: String(localized: "Settings")) {
                openSettings()
            }

            PopoverUtilityButton(
                systemName: "arrow.clockwise",
                label: String(localized: "Restart Wallpaper Agent"),
                helpText: String(localized: "Force-restart the system WallpaperAgent if the wallpaper is stuck or wrong."),
            ) {
                WallpaperPrefsService.shared.restartWallpaperAgent()
            }

            PopoverUtilityButton(systemName: "power", label: String(localized: "Quit DriftWall")) {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    private var versionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return "v\(version)"
    }
}

// MARK: - Components

private struct PopoverActionTile: View {
    let title: String
    let systemImage: String
    let accentIcon: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(accentIcon ? Color.accentColor : Color.primary)
                Text(verbatim: title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                isHovered ? Theme.cardElevated : Theme.cardSurface,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous),
            )
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isHovered ? Theme.cardBorderStrong : Theme.cardBorder, lineWidth: 0.8)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct PopoverUtilityButton: View {
    let systemName: String
    let label: String
    var helpText: String?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background(
                    isHovered ? Theme.cardElevated : Theme.cardSurface,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous),
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isHovered ? Theme.cardBorderStrong : Theme.cardBorder, lineWidth: 0.8)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(helpText ?? label)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Playback scope

/// The tri-state the popover's scope picker edits, projected over the two underlying flags.
private enum PlaybackScope: CaseIterable {
    case everywhere
    case lockScreen
    case paused

    var title: String {
        switch self {
        case .everywhere: String(localized: "Everywhere")
        case .lockScreen: String(localized: "Lock Screen")
        case .paused: String(localized: "Paused")
        }
    }
}

private extension WallpaperPrefsService {
    var playbackScope: PlaybackScope {
        get {
            if userPaused {
                return .paused
            }
            if alwaysPauseDesktop {
                return .lockScreen
            }
            return .everywhere
        }
        set {
            withAnimation(.easeInOut(duration: 0.18)) {
                switch newValue {
                case .everywhere:
                    userPaused = false
                    alwaysPauseDesktop = false
                case .lockScreen:
                    alwaysPauseDesktop = true
                    userPaused = false
                case .paused:
                    userPaused = true
                    alwaysPauseDesktop = false
                }
            }
        }
    }
}

#Preview {
    MenuBarPopoverView(manager: PhospheneManager())
}
