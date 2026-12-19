import SwapCore
import SwiftUI

extension Usage {
    /// Every window with its name, shortest first.
    var labelled: [(label: String, window: UsageWindow)] {
        [fiveHour.map { ("Session", $0) }, sevenDay.map { ("Week", $0) }].compactMap { $0 } + scoped.map { ($0.name ?? "Limit", $0) }
    }

    /// The limits that stop all work; a model's own limit leaves the other models.
    var general: [UsageWindow] { [fiveHour, sevenDay].compactMap { $0 } }
}

extension [UsageWindow] {
    /// Set while a limit is used up: when the last of them resets.
    func fullNote(now: Date, brief: Bool) -> String? {
        let full = filter { $0.effectivePct(at: now) >= 100 }
        guard !full.isEmpty else { return nil }
        guard let back = full.compactMap(\.resetsAt).max() else { return "Limit reached" }
        return (brief ? "Back in " : "Limit reached, back in ") + Fmt.countdown(to: back, from: now)
    }
}

extension UsageWindow {
    func paceHint(now: Date) -> String? {
        guard !hasRolled(at: now), pct < 100 else { return nil }
        if willLastToReset == false, let end = projectedExhaustionAt, end > now {
            return "At this pace the week runs out \(Fmt.clock(end, now: now))"
        }
        return aheadOfPace == true ? "Ahead of an even weekly pace" : nil
    }
}

/// The active account's limits: a ring for each general one, a line for the rest.
struct LimitsView: View {
    let usage: Usage
    /// The plan has no session limit, as opposed to one that isn't known.
    let noSession: Bool
    let sessionHelp: String
    @EnvironmentObject var store: Store
    @Environment(\.dense) private var dense

    var body: some View {
        // Some plans have only a limit of another length, and it deserves the ring.
        let main = usage.sevenDay ?? usage.scoped.first
        let name = usage.sevenDay != nil ? "Week" : main?.name ?? "Limit"
        VStack(alignment: .leading, spacing: dense ? 8 : 14) {
            if noSession || main == nil {
                if let only = main ?? usage.fiveHour {
                    WideGauge(title: main == nil ? "Session" : name, window: only, weekly: usage.sevenDay != nil, remark: noSession ? "No session limit" : nil)
                        .help(noSession ? sessionHelp : "")
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    Gauge(title: "Session", window: usage.fiveHour, weekly: false).frame(maxWidth: .infinity).help(sessionHelp)
                    Gauge(title: name, window: main, weekly: usage.sevenDay != nil).frame(maxWidth: .infinity)
                }
            }
            let models = usage.scoped.dropFirst(usage.sevenDay == nil ? 1 : 0)
            if !models.isEmpty || usage.spend != nil {
                // Codex names its models in full, such as GPT-5.3-Codex-Spark.
                let width: CGFloat = models.contains { ($0.name ?? "").count > 8 } ? 120 : 48
                VStack(spacing: 7) {
                    // By place: two limits can have one name.
                    ForEach(Array(models.enumerated()), id: \.offset) { _, w in
                        LineMeter(label: w.name ?? "Limit", pct: w.effectivePct(at: store.now), trailing: left(w), labelWidth: width)
                    }
                    if let spend = usage.spend {
                        LineMeter(label: "Extra", pct: spend.pct, trailing: "\(Fmt.money(spend.used, spend.currency))/\(Fmt.money(spend.limit, spend.currency))", labelWidth: width)
                            .help("Extra usage paid for")
                    }
                }
            }
        }
    }

    private func left(_ w: UsageWindow) -> String {
        w.hasRolled(at: store.now) ? "Reset" : w.resetsAt.map { Fmt.countdown(to: $0, from: store.now) } ?? ""
    }
}

/// One line about the active account. The symbol carries the colour, so the text stays readable.
struct NoteLine: View {
    enum Kind { case full, warning, old, info }
    let text: String
    let kind: Kind
    let button: String?
    let action: () -> Void

    init(_ text: String, _ kind: Kind, button: String? = nil, action: @escaping () -> Void = {}) {
        self.text = text
        self.kind = kind
        self.button = button
        self.action = action
    }

    private var warns: Bool { kind == .full || kind == .warning }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: warns ? "exclamationmark.triangle.fill" : kind == .old ? "clock" : "info.circle")
                .font(.system(size: 10))
                .foregroundStyle(kind == .full ? Level.high.color : kind == .warning ? Level.warn.color : .secondary)
            Text(text)
                .font(.caption11)
                .foregroundStyle(warns ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let button { TextButton(title: button, action: action) }
        }
    }
}
