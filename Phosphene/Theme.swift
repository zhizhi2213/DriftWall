import AppKit
import Propofol
import SwiftUI

/// Phosphene's palette on top of Propofol's shared tokens — the coral identity. The accent is
/// backed by the AccentColor asset (light + dark variants).
extension Theme {
    /// Foreground for content sitting *on* the saturated coral accent (the scope picker's selected
    /// segment, prominent footer chips). The accent fill stays light in both light and dark mode,
    /// so this is a fixed warm near-black rather than `.primary` (which would flip to white in
    /// dark mode and fail contrast on coral).
    static let onAccent = Color(.sRGB, red: 0.20, green: 0.06, blue: 0.03, opacity: 1)

    /// Adaptive console surfaces for the FlClash-inspired dashboard layout (Scheme B).
    static let canvasBackground = dynamicColor(
        light: NSColor(srgbRed: 0.933, green: 0.945, blue: 0.965, alpha: 1),
        dark: NSColor(srgbRed: 0.071, green: 0.075, blue: 0.090, alpha: 1),
    )
    static let cardSurface = dynamicColor(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        dark: NSColor(srgbRed: 0.129, green: 0.133, blue: 0.153, alpha: 1),
    )
    static let cardElevated = dynamicColor(
        light: NSColor(srgbRed: 0.968, green: 0.973, blue: 0.984, alpha: 1),
        dark: NSColor(srgbRed: 0.161, green: 0.165, blue: 0.192, alpha: 1),
    )
    static let cardBorder = dynamicColor(
        light: NSColor.black.withAlphaComponent(0.08),
        dark: NSColor.white.withAlphaComponent(0.09),
    )
    static let cardBorderStrong = dynamicColor(
        light: NSColor.black.withAlphaComponent(0.14),
        dark: NSColor.white.withAlphaComponent(0.16),
    )
    static let pillFill = dynamicColor(
        light: NSColor.black.withAlphaComponent(0.055),
        dark: NSColor.white.withAlphaComponent(0.08),
    )

    static let cardRadius: CGFloat = 14
    static let controlRadius: CGFloat = 8

    private static func dynamicColor(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}
