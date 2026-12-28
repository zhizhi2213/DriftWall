import AppKit

/// Draws the menu bar status icon as a monochrome template adaptation of the Coral Drift
/// app icon: a macOS squircle silhouette with the app icon's three flowing ribbons and
/// starlight accents punched out as true negative space, adapting automatically to light,
/// dark, and translucent menu bars.
@MainActor
enum MenuBarIcon {
    static func image(updateBadge: Bool) -> NSImage {
        updateBadge ? badged : plain
    }

    private static let plain = draw(badge: false)
    private static let badged = draw(badge: true)

    private enum Metrics {
        static let canvas: CGFloat = 18
        static let inset: CGFloat = 1.5
        static let boxSize: CGFloat = 15.0
        static let cornerRadius: CGFloat = 3.6
        static let badgeRadius: CGFloat = 2.1
    }

    private static func draw(badge: Bool) -> NSImage {
        let size = NSSize(width: Metrics.canvas, height: Metrics.canvas)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()

            // App icon squircle container.
            let squircleRect = NSRect(
                x: Metrics.inset,
                y: Metrics.inset,
                width: Metrics.boxSize,
                height: Metrics.boxSize,
            )
            let squircle = NSBezierPath(
                roundedRect: squircleRect,
                xRadius: Metrics.cornerRadius,
                yRadius: Metrics.cornerRadius,
            )
            squircle.fill()

            // Punch out the exact three flowing ribbons and starlight from DriftWall.icon
            // (mapped from the 1024x1024 vector space into the 15x15pt squircle).
            NSGraphicsContext.current?.compositingOperation = .destinationOut

            let transform = AffineTransform(translationByX: Metrics.inset, byY: Metrics.inset)
            let scale = Metrics.boxSize / 1_024.0
            var scaled = transform
            scaled.scale(scale)

            let cutouts = [
                lowerWavePath(),
                middleRibbonPath(),
                upperCrestPath(),
                starlightPath(),
                orbPath(),
            ]
            for path in cutouts {
                path.transform(using: scaled)
                path.fill()
            }

            if badge {
                // Carve a thin halo then draw the update indicator dot at top-right.
                let halo = NSBezierPath(ovalIn: NSRect(
                    x: 15.4 - (Metrics.badgeRadius + 0.9),
                    y: 2.6 - (Metrics.badgeRadius + 0.9),
                    width: (Metrics.badgeRadius + 0.9) * 2,
                    height: (Metrics.badgeRadius + 0.9) * 2,
                ))
                halo.fill()

                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let dot = NSBezierPath(ovalIn: NSRect(
                    x: 15.4 - Metrics.badgeRadius,
                    y: 2.6 - Metrics.badgeRadius,
                    width: Metrics.badgeRadius * 2,
                    height: Metrics.badgeRadius * 2,
                ))
                dot.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Lower wave from `01_violet_wave.svg`.
    private static func lowerWavePath() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 148, y: 708))
        p.curve(to: NSPoint(x: 590, y: 606), controlPoint1: NSPoint(x: 275, y: 592), controlPoint2: NSPoint(x: 435, y: 568))
        p.curve(to: NSPoint(x: 872, y: 512), controlPoint1: NSPoint(x: 715, y: 636), controlPoint2: NSPoint(x: 806, y: 592))
        p.curve(to: NSPoint(x: 894, y: 584), controlPoint1: NSPoint(x: 904, y: 472), controlPoint2: NSPoint(x: 938, y: 522))
        p.curve(to: NSPoint(x: 520, y: 732), controlPoint1: NSPoint(x: 802, y: 710), controlPoint2: NSPoint(x: 676, y: 772))
        p.curve(to: NSPoint(x: 198, y: 788), controlPoint1: NSPoint(x: 384, y: 696), controlPoint2: NSPoint(x: 276, y: 720))
        p.curve(to: NSPoint(x: 148, y: 708), controlPoint1: NSPoint(x: 156, y: 824), controlPoint2: NSPoint(x: 108, y: 746))
        p.close()
        return p
    }

    /// Hero middle ribbon from `02_cyan_ribbon.svg`.
    private static func middleRibbonPath() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 134, y: 544))
        p.curve(to: NSPoint(x: 568, y: 402), controlPoint1: NSPoint(x: 242, y: 396), controlPoint2: NSPoint(x: 408, y: 344))
        p.curve(to: NSPoint(x: 874, y: 322), controlPoint1: NSPoint(x: 698, y: 448), controlPoint2: NSPoint(x: 796, y: 408))
        p.curve(to: NSPoint(x: 898, y: 386), controlPoint1: NSPoint(x: 906, y: 286), controlPoint2: NSPoint(x: 942, y: 332))
        p.curve(to: NSPoint(x: 522, y: 512), controlPoint1: NSPoint(x: 804, y: 504), controlPoint2: NSPoint(x: 676, y: 564))
        p.curve(to: NSPoint(x: 190, y: 608), controlPoint1: NSPoint(x: 390, y: 468), controlPoint2: NSPoint(x: 274, y: 508))
        p.curve(to: NSPoint(x: 134, y: 544), controlPoint1: NSPoint(x: 154, y: 652), controlPoint2: NSPoint(x: 98, y: 594))
        p.close()
        return p
    }

    /// Upper crest from `03_aurora_crest.svg`.
    private static func upperCrestPath() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 214, y: 352))
        p.curve(to: NSPoint(x: 692, y: 252), controlPoint1: NSPoint(x: 324, y: 218), controlPoint2: NSPoint(x: 518, y: 188))
        p.curve(to: NSPoint(x: 814, y: 244), controlPoint1: NSPoint(x: 740, y: 270), controlPoint2: NSPoint(x: 784, y: 266))
        p.curve(to: NSPoint(x: 826, y: 308), controlPoint1: NSPoint(x: 844, y: 222), controlPoint2: NSPoint(x: 868, y: 270))
        p.curve(to: NSPoint(x: 638, y: 334), controlPoint1: NSPoint(x: 772, y: 356), controlPoint2: NSPoint(x: 694, y: 358))
        p.curve(to: NSPoint(x: 270, y: 406), controlPoint1: NSPoint(x: 494, y: 274), controlPoint2: NSPoint(x: 356, y: 302))
        p.curve(to: NSPoint(x: 214, y: 352), controlPoint1: NSPoint(x: 238, y: 446), controlPoint2: NSPoint(x: 180, y: 394))
        p.close()
        return p
    }

    /// Upper-left 4-point starlight (optically boosted slightly for 18pt Retina crispness).
    private static func starlightPath() -> NSBezierPath {
        let cx: CGFloat = 228
        let cy: CGFloat = 216
        let r: CGFloat = 68
        let p = NSBezierPath()
        p.move(to: NSPoint(x: cx, y: cy - r))
        p.curve(to: NSPoint(x: cx + r, y: cy), controlPoint1: NSPoint(x: cx, y: cy), controlPoint2: NSPoint(x: cx, y: cy))
        p.curve(to: NSPoint(x: cx, y: cy + r), controlPoint1: NSPoint(x: cx, y: cy), controlPoint2: NSPoint(x: cx, y: cy))
        p.curve(to: NSPoint(x: cx - r, y: cy), controlPoint1: NSPoint(x: cx, y: cy), controlPoint2: NSPoint(x: cx, y: cy))
        p.curve(to: NSPoint(x: cx, y: cy - r), controlPoint1: NSPoint(x: cx, y: cy), controlPoint2: NSPoint(x: cx, y: cy))
        p.close()
        return p
    }

    /// Lower-right accent orb (optically boosted for 18pt Retina legibility).
    private static func orbPath() -> NSBezierPath {
        let r: CGFloat = 34
        return NSBezierPath(ovalIn: NSRect(x: 822 - r, y: 766 - r, width: r * 2, height: r * 2))
    }
}
