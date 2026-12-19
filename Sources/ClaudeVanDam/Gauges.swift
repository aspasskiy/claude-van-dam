import SwapCore
import SwiftUI

extension UsageWindow {
    /// How much of the week has passed, 0...1: where an even pace would be now.
    func weekElapsed(at now: Date) -> Double? {
        guard let left = resetsAt?.timeIntervalSince(now), left > 0, left < 604_800 + 3600 else { return nil }
        return max(0, 1 - left / 604_800) // clocks differ, so a new week can have a bit more than a week left
    }
}

/// A limit as a ring with its name and reset below: one of a pair.
struct Gauge: View {
    let title: String
    let window: UsageWindow?
    let weekly: Bool
    @EnvironmentObject var store: Store
    @Environment(\.dense) private var dense

    var body: some View {
        let now = store.now
        VStack(spacing: dense ? 4 : 8) {
            Ring(window: window, weekly: weekly, size: dense ? 60 : 80)
            VStack(spacing: 2) {
                Text(title).font(.system(size: 12, weight: .medium))
                Group {
                    if let window, window.hasRolled(at: now) {
                        Text("Reset")
                    } else if let reset = window?.resetsAt {
                        // A session ends within hours, so its time needs no weekday.
                        Text("\(Fmt.countdown(to: reset, from: now)) · \(weekly ? Fmt.clock(reset, now: now) : Fmt.time(reset))")
                    } else {
                        Text("Not started")
                    }
                }
                .font(.caption11.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The only limit there is: the ring with its facts beside it.
struct WideGauge: View {
    let title: String
    let window: UsageWindow
    let weekly: Bool
    let remark: String?
    @EnvironmentObject var store: Store
    @Environment(\.dense) private var dense

    var body: some View {
        let now = store.now
        HStack(spacing: 18) {
            Ring(window: window, weekly: weekly, size: dense ? 60 : 80)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if window.hasRolled(at: now) {
                    Text("Reset")
                } else if let reset = window.resetsAt {
                    Text("Resets in \(Fmt.countdown(to: reset, from: now)) · \(Fmt.clock(reset, now: now))").font(.system(size: 12).monospacedDigit())
                } else {
                    Text("Not started")
                }
                if let remark { Text(remark).font(.caption11).foregroundStyle(.secondary) }
            }
            .font(.system(size: 12))
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Ring: View {
    let window: UsageWindow?
    let weekly: Bool
    let size: CGFloat
    @EnvironmentObject var store: Store

    var body: some View {
        let line = size * 0.075
        let pct = window?.effectivePct(at: store.now) ?? 0
        let elapsed = weekly ? window?.weekElapsed(at: store.now) : nil
        ZStack {
            Circle().stroke(Color.primary.opacity(0.09), lineWidth: line)
            Circle()
                .trim(from: 0, to: min(max(pct, 0), 100) / 100)
                .stroke(Level(pct).color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let elapsed, pct < 100 {
                Capsule()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: 2, height: line + 5)
                    .offset(y: line / 2 - size / 2)
                    .rotationEffect(.degrees(360 * elapsed))
            }
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(Int(pct.rounded()))")
                    .font(.system(size: size * 0.3, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                Text("%").font(.system(size: size * 0.15, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            }
        }
        .padding(line / 2)
        .frame(width: size, height: size)
        .contentShape(Circle())
        .help(elapsed.map { "The mark is an even pace: \(Fmt.pct($0 * 100)) of the week has passed" } ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Fmt.pct(pct))
        .animation(.spring(duration: 0.5), value: pct)
    }
}

/// A lighter limit on one line: a model's week, extra spend.
struct LineMeter: View {
    let label: String
    let pct: Double
    let trailing: String
    var labelWidth: CGFloat = 48

    var body: some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: labelWidth, alignment: .leading).help(label)
            Bar(pct: pct, height: 4)
            Text(Fmt.pct(pct)).fontWeight(.medium).frame(width: 34, alignment: .trailing)
            Text(trailing).foregroundStyle(.secondary).fixedSize().frame(minWidth: 46, alignment: .trailing)
        }
        .font(.caption11.monospacedDigit())
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

struct Bar: View {
    let pct: Double
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.09))
                if pct > 0 {
                    Capsule().fill(Level(pct).color).frame(width: max(height, geo.size.width * min(pct, 100) / 100))
                }
            }
        }
        .frame(height: height)
        .animation(.spring(duration: 0.5), value: pct)
    }
}
