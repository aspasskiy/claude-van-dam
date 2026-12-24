import SwapCore
import SwiftUI

/// A saved account of either provider, ready to draw.
struct AccountItem: Identifiable {
    struct Note {
        let text: String
        let warn: Bool
        init(_ text: String, warn: Bool = false) { self.text = text; self.warn = warn }
    }

    let id: String
    let name: String
    /// Of its avatar.
    let hue: Double
    let plan: String?
    let usage: Usage?
    /// The plan has no session limit, as opposed to one that isn't known.
    var noSession = false
    var paused = false
    var old = false
    var signedOut = false
    /// Being switched to or logged in to.
    var busy = false
    /// The login has a line of its own, with the spinner.
    var loggingIn = false
    var disabled = false
    var help = ""
    var error: String?
    /// Takes the place of the week's reset.
    var note: Note?
    var switchTo: () -> Void = {}
    var logIn: () -> Void = {}
    var remove: () -> Void = {}
    /// nil where there's nothing to export, as for Codex.
    var export: (() -> Void)?

    var week: UsageWindow? { usage?.sevenDay ?? usage?.scoped.first }
}

/// The accounts to switch to.
struct AccountList: View {
    static let avatar: CGFloat = 28
    let rows: [AccountItem]
    @Environment(\.dense) private var dense

    var body: some View {
        let session = rows.contains { $0.usage?.fiveHour != nil }
        // Plans without a week have a limit of another length, such as a month.
        let other = rows.contains { $0.usage?.sevenDay != nil } ? nil : rows.compactMap { $0.week?.name }.first
        let names = Dictionary(grouping: rows, by: { Self.parts($0.name).first })
        VStack(spacing: dense ? 0 : 2) {
            HStack(spacing: StatColumn.gap) {
                Text("Switch to").frame(maxWidth: .infinity, alignment: .leading)
                if session { Text("Session").fixedSize().frame(width: StatColumn.width, alignment: .trailing) }
                Text(other ?? "Week").fixedSize().frame(width: StatColumn.width, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, dense ? 0 : 4)
            ForEach(rows) { item in
                // me@one.com and me@two.com differ in their domains.
                let parts = Self.parts(item.name)
                let part = (names[parts.first]?.count ?? 0) > 1 ? parts.last : parts.first
                AccountRow(item: item, initial: String(part?.first { $0.isLetter || $0.isNumber } ?? "?").uppercased(), showsSession: session)
            }
        }
    }

    private static func parts(_ name: String) -> [Substring] { name.split(separator: "@") }
}

private enum StatColumn {
    static let width: CGFloat = 42
    static let gap: CGFloat = 10
}

/// Click to switch.
private struct AccountRow: View {
    let item: AccountItem
    let initial: String
    let showsSession: Bool
    @EnvironmentObject var store: Store
    @Environment(\.dense) private var dense
    @State private var hover = false

    var body: some View {
        let now = store.now
        Button(action: item.signedOut ? item.logIn : item.switchTo) {
            HStack(spacing: 10) {
                avatar
                VStack(alignment: .leading, spacing: dense ? 0 : 3) {
                    Text(item.name).font(.system(size: 13)).truncationMode(.middle).minimumScaleFactor(0.85)
                    HStack(spacing: 5) {
                        if let plan = item.plan { PlanBadge(plan: plan) }
                        caption(now: now).font(.caption11.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: StatColumn.gap) {
                    if showsSession { stat("Session", item.usage?.fiveHour?.effectivePct(at: now), none: item.noSession) }
                    stat(item.week?.name ?? "Week", item.week?.effectivePct(at: now))
                }
                .opacity(item.old ? 0.5 : 1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, dense ? 2 : 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hover && !item.disabled ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.disabled && !item.busy) // the busy one keeps its full strength
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
        .help([item.help, item.noSession ? "No session limit" : nil, item.error].compactMap { $0 }.joined(separator: "\n"))
        .contextMenu {
            if item.signedOut {
                Button("Log In Again", action: item.logIn)
            } else {
                Button("Switch to This Account", action: item.switchTo)
            }
            if let export = item.export { Button("Export Login…", action: export) }
            Divider()
            Button("Remove…", role: .destructive, action: item.remove)
        }
    }

    /// The account's letter; an arrow under the pointer, a spinner while switching.
    private var avatar: some View {
        let tint = Color(hue: item.hue, saturation: 0.6, brightness: 0.75)
        let arrow = hover && !item.disabled
        return ZStack {
            Circle().fill(arrow ? Color.accentColor : Color(hue: item.hue, saturation: 0.5, brightness: 0.9).opacity(0.2))
            if item.busy, !item.loggingIn {
                ProgressView().controlSize(.mini)
            } else if arrow {
                Image(systemName: item.signedOut ? "person.badge.key" : "arrow.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            } else {
                Text(initial).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(tint)
            }
        }
        .frame(width: AccountList.avatar, height: AccountList.avatar)
        .opacity(item.paused ? 0.6 : 1)
        .accessibilityHidden(true)
    }

    private func caption(now: Date) -> Text {
        let reset = item.week.flatMap { $0.hasRolled(at: now) ? nil : $0.resetsAt }
        let text = Text(item.note?.text ?? (item.paused ? "Paused" : reset.map { "Resets in \(Fmt.countdown(to: $0, from: now))" } ?? ""))
        if item.note?.warn == true {
            return Text("\(Text(Image(systemName: "exclamationmark.triangle.fill")).font(.system(size: 9)).foregroundStyle(Level.warn.color)) \(text)")
        }
        return text
    }

    private func stat(_ name: String, _ pct: Double?, none: Bool = false) -> some View {
        let high = Level(pct ?? 0) == .high
        return VStack(alignment: .trailing, spacing: 5) {
            Text(none ? "∞" : pct.map(Fmt.pct) ?? "—")
                .font(.system(size: 13, weight: high ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(high ? AnyShapeStyle(Level.high.ink) : pct == nil || item.paused ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            // No limit, no bar.
            Bar(pct: pct ?? 0, height: 4).opacity(none ? 0 : item.paused ? 0.6 : 1)
        }
        .frame(width: StatColumn.width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(none ? "No \(name.lowercased()) limit" : "\(name) \(pct.map(Fmt.pct) ?? "unknown")")
    }
}

/// Claude Code is logged in as an account that isn't saved yet (a bare /login).
struct UnmanagedLoginRow: View {
    let email: String
    @EnvironmentObject var store: Store

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.system(size: 15))
                .foregroundStyle(Level.warn.color)
                .frame(width: AccountList.avatar, height: AccountList.avatar)
            VStack(alignment: .leading, spacing: 2) {
                Text(email).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Text("Logged in but not saved").font(.caption11).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            TextButton(title: store.adding ? "Saving…" : "Save") { store.addCurrentLogin() }
                .disabled(store.adding)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}
