import AppKit

/// Draws the menu bar status icon: flowing aurora waves with a subtle starlight accent,
/// rendered as a template image so macOS adapts it to light and dark menu bars.
@MainActor
enum MenuBarIcon {
    static func image(updateBadge: Bool) -> NSImage {
        updateBadge ? badged : plain
    }

    private static let plain = draw(badge: false)
    private static let badged = draw(badge: true)

    private enum Metrics {
        static let canvas: CGFloat = 18
        static let strokeWidth: CGFloat = 1.65
        static let sparkleRadius: CGFloat = 1.25
        static let badgeRadius: CGFloat = 2.2
    }

    private static func draw(badge: Bool) -> NSImage {
        let size = NSSize(width: Metrics.canvas, height: Metrics.canvas)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()

            drawWave(yOffset: 2.3)
            drawWave(yOffset: -2.3)

            // Starlight accent in upper-left negative space, keeping top-right open for badge.
            let sparkle = NSBezierPath(ovalIn: NSRect(
                x: 3.4 - Metrics.sparkleRadius,
                y: 14.5 - Metrics.sparkleRadius,
                width: Metrics.sparkleRadius * 2,
                height: Metrics.sparkleRadius * 2,
            ))
            sparkle.fill()

            if badge {
                let badgePath = NSBezierPath(ovalIn: NSRect(
                    x: 14.6 - Metrics.badgeRadius,
                    y: 14.6 - Metrics.badgeRadius,
                    width: Metrics.badgeRadius * 2,
                    height: Metrics.badgeRadius * 2,
                ))
                badgePath.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawWave(yOffset: CGFloat) {
        let path = NSBezierPath()
        path.lineWidth = Metrics.strokeWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: NSPoint(x: 2.2, y: 8.2 + yOffset))
        path.curve(
            to: NSPoint(x: 15.8, y: 9.8 + yOffset),
            controlPoint1: NSPoint(x: 6.4, y: 14.2 + yOffset),
            controlPoint2: NSPoint(x: 11.4, y: 4.0 + yOffset),
        )
        path.stroke()
    }
}
