import AppKit
import SwiftUI

enum Level {
    case low, mid, warn, high

    init(_ pct: Double) {
        switch pct.rounded() { // as it is printed
        case ..<50: self = .low
        case ..<75: self = .mid
        case ..<90: self = .warn
        default: self = .high
        }
    }

    /// Fills of rings and bars.
    var nsColor: NSColor {
        switch self {
        case .low: return NSColor(srgbRed: 0.20, green: 0.78, blue: 0.47, alpha: 1)
        case .mid: return NSColor(srgbRed: 0.93, green: 0.74, blue: 0.16, alpha: 1)
        case .warn: return NSColor(srgbRed: 0.98, green: 0.55, blue: 0.18, alpha: 1)
        case .high: return NSColor(srgbRed: 0.96, green: 0.30, blue: 0.30, alpha: 1)
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// The same for text and symbols, dark enough to read on light.
    var ink: Color {
        switch self {
        case .low: return Color(nsColor: .adaptive(light: 0x12804C, dark: 0x45D18D))
        case .mid, .warn: return Color(nsColor: .adaptive(light: 0xAD5200, dark: 0xFFAB4A))
        case .high: return Color(nsColor: .adaptive(light: 0xC9252A, dark: 0xFF6B63))
        }
    }
}

extension NSColor {
    static func adaptive(light: Int, dark: Int) -> NSColor {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return NSColor(name: nil) { color($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) }
    }
}

enum Fmt {
    private static let en = Locale(identifier: "en_US_POSIX")

    private static let hourMinute: DateFormatter = {
        let f = DateFormatter()
        f.locale = en
        f.dateFormat = "HH:mm"
        return f
    }()

    static func time(_ date: Date) -> String { hourMinute.string(from: date) }

    private static let weekdayTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = en
        f.dateFormat = "EEE HH:mm"
        return f
    }()

    /// "$12", "€12".
    static func money(_ value: Double, _ currency: String) -> String {
        value.formatted(.currency(code: currency).precision(.fractionLength(0)).locale(Locale(identifier: "en_US")))
    }

    static func pct(_ value: Double) -> String { "\(Int(value.rounded()))%" }

    /// "2d 9h", "3h 18m", "48m", "<1m".
    static func countdown(to date: Date, from now: Date) -> String {
        let s = Int(date.timeIntervalSince(now))
        if s < 60 { return "<1m" }
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        return "\(m)m"
    }

    private static let monthDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = en
        f.dateFormat = "MMM d"
        return f
    }()

    /// "14:00" today, "Sat 22:59" within a week, "Jan 4" after it.
    static func clock(_ date: Date, now: Date) -> String {
        if date.timeIntervalSince(now) > 8 * 86400 { return monthDay.string(from: date) }
        return Calendar.current.isDate(date, inSameDayAs: now) ? time(date) : weekdayTime.string(from: date)
    }

    static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }
}
