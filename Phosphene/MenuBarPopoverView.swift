import AVKit
import Propofol
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var manager: PhospheneManager
    var openLibrary: () -> Void = {}
    var openSettings: () -> Void = {}
    @State private var selectedIndex = 0

    private enum Layout {
        static let footerSpacing: CGFloat = 6
    }

    private var prefsService: WallpaperPrefsService {
        manager.prefsService
    }

    var body: some View {
        // Zero blend distance: the footer's controls sit closer together than any nonzero
        // spacing would allow before their glass starts pooling into one shape.
        GlassEffectContainer(spacing: 0) {
            VStack(spacing: Theme.Space.md) {
                HStack {
                    Text("DriftWall").font(.heroTitle)
                    Spacer()
                }

                if prefsService.selections.isEmpty {
                    emptyStateSection
                } else {
                    heroSection
                    playbackScopePicker
                }

                footerSection
            }
            .popoverContainer()
        }
        .frame(width: Theme.popoverWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: prefsService.selections.count) {
            selectedIndex = min(selectedIndex, max(0, prefsService.selections.count - 1))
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
        .clipShape(Theme.concentricCardShape)
    }

    @ViewBuilder
    private var heroScrim: some View {
        if let selection = currentSelection {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 1) {
                    if let name = selection.videoName {
                        Text(name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(scrimSubtitle(for: selection))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(white: 1, opacity: 0.72))
                        .lineLimit(1)
                }
                Spacer()
                if prefsService.selections.count > 1 {
                    pageDots
                }
            }
            .padding(10)
            .padding(.top, 26)
            .background {
                LinearGradient(
                    colors: [.clear, Color(white: 0, opacity: 0.72)],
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
        if prefsService.pausedDisplays.contains(selection.displayID) {
            return String(localized: "Paused")
        }
        if prefsService.userPaused {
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
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .glassEffect(.clear)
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
        return PillPicker(
            title: String(localized: "Playback"),
            options: PlaybackScope.allCases.map { ($0, $0.title) },
            selection: $prefsService.playbackScope,
            height: 32,
            onTint: Theme.onAccent,
        )
    }

    // MARK: - Empty State

    private var emptyStateSection: some View {
        VStack(spacing: Theme.Space.sm) {
            Image(systemName: "film.stack")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.quaternary)

            if hasLibraryEntries {
                Text("Select a wallpaper in\nWallpaper Settings")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("Add a video to your Library\nto get started")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                HStack(spacing: Theme.Space.xs) {
                    Button("Open Library") {
                        openLibrary()
                    }
                    Button("Steam Workshop…") {
                        manager.library.section = .catalog
                        openLibrary()
                    }
                    .help("Browse and download wallpapers from Steam Workshop")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .glassCard()
    }

    private var hasLibraryEntries: Bool {
        !VideoDeploymentService.listEntries().isEmpty
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: Layout.footerSpacing) {
            Text(versionString)
                .modifier(RestingChip())

            HoverLabelChip(text: String(localized: "Library"), systemImage: "film.stack") {
                openLibrary()
            }

            HoverLabelChip(text: String(localized: "Choose"), systemImage: "photo.on.rectangle") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!)
            }
            .help("Choose the wallpaper in macOS Wallpaper Settings")

            Spacer(minLength: 0)

            FooterIconButton(String(localized: "Settings"), systemImage: "gearshape") {
                openSettings()
            }
            .help("Settings")

            FooterIconButton(String(localized: "Restart Wallpaper Agent"), systemImage: "arrow.clockwise") {
                WallpaperPrefsService.shared.restartWallpaperAgent()
            }
            .help("Force-restart the system WallpaperAgent if the wallpaper is stuck or wrong.")

            FooterIconButton(String(localized: "Quit DriftWall"), systemImage: "xmark") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
            .help("Quit DriftWall")
        }
    }

    private var versionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return "v\(version)"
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
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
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

// MARK: - Styles

/// The version chip's quiet states — a check in progress, its "nothing newer" answer — in the
/// same capsule as the resting chip, so the footer does not shift while they show.
private struct RestingChip: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Theme.Space.sm)
            .frame(height: Theme.footerControlHeight)
            .glassEffect(.regular, in: Capsule())
    }
}

/// A footer chip that shows its icon at rest and its title while hovered, so the footer
/// fits the popover's margins. VoiceOver reads the title either way.
private struct HoverLabelChip: View {
    let text: String
    let systemImage: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: systemImage)
                if isHovered {
                    Text(text)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.footerChip)
        .accessibilityLabel(text)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85)) {
                isHovered = hovering
            }
        }
    }
}

#Preview {
    MenuBarPopoverView(manager: PhospheneManager())
}
