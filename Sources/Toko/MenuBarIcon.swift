import AppKit

/// The Toko robot and its coin, which fills up as the limit is used. As a
/// template image it follows the menu bar's own color, except when it is red.
enum MenuBarIcon {
    static func image(fraction: Double, isCritical: Bool) -> NSImage {
        // Flipped, so that y grows downwards as in Resources/AppIcon.svg.
        let image = NSImage(size: NSSize(width: 24, height: 18), flipped: true) { bounds in
            draw(fraction: fraction, color: isCritical ? .systemRed : .black, in: bounds)
            return true
        }
        image.isTemplate = !isCritical
        return image
    }

    private static func draw(fraction: Double, color: NSColor, in bounds: NSRect) {
        let coin = NSPoint(x: 17.5, y: 11.5)
        let radius = 4.9
        color.set()

        // Head, with the face and eyes cut out and a gap left around the coin.
        // Edges lie on whole points, so the eyes stay apart on 1x displays.
        NSGraphicsContext.saveGraphicsState()
        let gap = NSBezierPath(rect: bounds)
        gap.append(circle(coin, 6.7))
        gap.windingRule = .evenOdd
        gap.addClip()
        let head = NSBezierPath(roundedRect: NSRect(x: 1, y: 4, width: 14, height: 13), xRadius: 5.4, yRadius: 5.4)
        head.append(NSBezierPath(roundedRect: NSRect(x: 3, y: 7, width: 10, height: 5), xRadius: 2.5, yRadius: 2.5))
        for x in [4.0, 8.0] {
            head.append(NSBezierPath(roundedRect: NSRect(x: x, y: 8, width: 2, height: 3), xRadius: 1, yRadius: 1))
        }
        head.windingRule = .evenOdd
        head.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Antenna.
        NSBezierPath(rect: NSRect(x: 7, y: 2, width: 2, height: 2.4)).fill()
        circle(NSPoint(x: 8, y: 1.5), 1.5).fill()

        // Coin: an outline, and a slice that grows clockwise from the top.
        let outline = circle(coin, radius)
        outline.lineWidth = 1.2
        outline.stroke()
        guard fraction > 0 else { return }
        let slice = NSBezierPath()
        slice.move(to: coin)
        let steps = max(2, Int(64 * fraction))
        for step in 0...steps {
            let angle = 2 * Double.pi * fraction * Double(step) / Double(steps)
            slice.line(to: NSPoint(x: coin.x + radius * sin(angle), y: coin.y - radius * cos(angle)))
        }
        slice.close()
        slice.fill()
    }

    private static func circle(_ center: NSPoint, _ radius: Double) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}
