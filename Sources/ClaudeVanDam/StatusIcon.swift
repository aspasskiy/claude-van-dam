import AppKit

/// Two stacked bars for the active account: 5h on top, 7d below. An account
/// without a session limit (verified Ultra) gets one thicker bar for the week.
enum StatusIcon {
    /// Claude's bars and text, then Codex's after a small prompt sign. One image,
    /// since a status button takes only one, with the text drawn into it.
    static func pair(_ claude: NSImage, _ claudeText: String, _ codex: NSImage, _ codexText: String) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let sign = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
        func text(_ s: String, _ font: NSFont, _ alpha: CGFloat = 1) -> NSAttributedString {
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.labelColor.withAlphaComponent(alpha)])
        }
        // Made anew for each drawing: withAlphaComponent fixes labelColor to the appearance of that moment.
        func pieces() -> [(image: NSImage?, text: NSAttributedString?, gap: CGFloat)] {
            [
                (claude, nil, 0), (nil, claudeText.isEmpty ? nil : text(claudeText, font), 4),
                (nil, text(">", sign, 0.6), 8), (codex, nil, 3), (nil, codexText.isEmpty ? nil : text(codexText, font), 4),
            ].filter { $0.image != nil || $0.text != nil }
        }
        func width(_ p: (image: NSImage?, text: NSAttributedString?, gap: CGFloat)) -> CGFloat { ceil(p.image?.size.width ?? p.text!.size().width) }
        let size = NSSize(width: pieces().reduce(0) { $0 + $1.gap + width($1) }, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            var x: CGFloat = 0
            for p in pieces() {
                x += p.gap
                if let i = p.image { i.draw(in: NSRect(x: x, y: (rect.height - i.size.height) / 2, width: i.size.width, height: i.size.height)) }
                if let t = p.text { t.draw(at: NSPoint(x: x, y: (rect.height - t.size().height) / 2)) }
                x += width(p)
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    static func image(fiveHour: Double?, sevenDay: Double?, sessionUnlimited: Bool = false, dimmed: Bool) -> NSImage {
        let size = NSSize(width: 22, height: 16)
        let barHeight: CGFloat = 5
        let gap: CGFloat = 2.5
        let image = NSImage(size: size, flipped: false) { rect in
            // Drawn lazily inside the status button, so labelColor follows
            // the menu bar's light/dark appearance.
            let barWidth = rect.width - 1
            if sessionUnlimited {
                let h: CGFloat = 7
                drawBar(in: NSRect(x: 0.5, y: rect.midY - h / 2, width: barWidth, height: h), pct: sevenDay, dimmed: dimmed)
                return true
            }
            let top = NSRect(x: 0.5, y: rect.midY + gap / 2, width: barWidth, height: barHeight)
            let bottom = NSRect(x: 0.5, y: rect.midY - gap / 2 - barHeight, width: barWidth, height: barHeight)
            drawBar(in: top, pct: fiveHour, dimmed: dimmed)
            drawBar(in: bottom, pct: sevenDay, dimmed: dimmed)
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func drawBar(in rect: NSRect, pct: Double?, dimmed: Bool) {
        let radius = rect.height / 2
        NSColor.labelColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        guard let pct, pct > 0 else { return }
        let width = max(rect.height, rect.width * CGFloat(min(pct, 100)) / 100)
        let fill = NSRect(x: rect.minX, y: rect.minY, width: width, height: rect.height)
        let color = dimmed ? NSColor.labelColor.withAlphaComponent(0.5) : Level(pct).nsColor
        color.setFill()
        NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()
    }
}
