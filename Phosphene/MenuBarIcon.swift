import AppKit

/// Draws the menu bar status icon ("Drift Prism" — Scheme E): a rounded geometric prism
/// sliced by a transparent flowing wave cutout, rendered as a template image so macOS
/// adapts it cleanly to light, dark, and translucent menu bars.
@MainActor
enum MenuBarIcon {
    static func image(updateBadge: Bool) -> NSImage {
        updateBadge ? badged : plain
    }

    private static let plain = draw(badge: false)
    private static let badged = draw(badge: true)

    private enum Metrics {
        static let canvas: CGFloat = 18
        static let waveStrokeWidth: CGFloat = 1.85
        static let badgeRadius: CGFloat = 2.0
    }

    private static func draw(badge: Bool) -> NSImage {
        let size = NSSize(width: Metrics.canvas, height: Metrics.canvas)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()

            // Solid rounded diamond prism.
            let prism = NSBezierPath()
            prism.move(to: NSPoint(x: 9.0, y: 1.8))
            prism.curve(
                to: NSPoint(x: 10.4, y: 2.4),
                controlPoint1: NSPoint(x: 9.5, y: 1.8),
                controlPoint2: NSPoint(x: 10.0, y: 2.0),
            )
            prism.line(to: NSPoint(x: 15.6, y: 7.6))
            prism.curve(
                to: NSPoint(x: 15.6, y: 10.4),
                controlPoint1: NSPoint(x: 16.3, y: 8.3),
                controlPoint2: NSPoint(x: 16.3, y: 9.7),
            )
            prism.line(to: NSPoint(x: 10.4, y: 15.6))
            prism.curve(
                to: NSPoint(x: 7.6, y: 15.6),
                controlPoint1: NSPoint(x: 9.7, y: 16.3),
                controlPoint2: NSPoint(x: 8.3, y: 16.3),
            )
            prism.line(to: NSPoint(x: 2.4, y: 10.4))
            prism.curve(
                to: NSPoint(x: 2.4, y: 7.6),
                controlPoint1: NSPoint(x: 1.7, y: 9.7),
                controlPoint2: NSPoint(x: 1.7, y: 8.3),
            )
            prism.line(to: NSPoint(x: 7.6, y: 2.4))
            prism.curve(
                to: NSPoint(x: 9.0, y: 1.8),
                controlPoint1: NSPoint(x: 8.0, y: 2.0),
                controlPoint2: NSPoint(x: 8.5, y: 1.8),
            )
            prism.close()
            prism.fill()

            // True negative-space flowing drift wave cutout.
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            let wave = NSBezierPath()
            wave.lineWidth = Metrics.waveStrokeWidth
            wave.lineCapStyle = .round
            wave.lineJoinStyle = .round
            wave.move(to: NSPoint(x: 4.2, y: 10.2))
            wave.curve(
                to: NSPoint(x: 13.8, y: 7.8),
                controlPoint1: NSPoint(x: 6.8, y: 6.8),
                controlPoint2: NSPoint(x: 10.8, y: 11.4),
            )
            wave.stroke()

            if badge {
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let badgePath = NSBezierPath(ovalIn: NSRect(
                    x: 15.3 - Metrics.badgeRadius,
                    y: 2.9 - Metrics.badgeRadius,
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
}
