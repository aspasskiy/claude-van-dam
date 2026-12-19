import AppKit
import SwiftUI

@MainActor struct Provider {
    let name: String
    let addTitle: String
    /// The icon of the first of these apps that is installed; the symbol without one.
    let apps: [String]
    let symbol: String
    let tint: Color

    static let claude = Provider(name: "Claude", addTitle: "Add account", apps: ["com.anthropic.claudefordesktop"],
                                 symbol: "text.bubble.fill", tint: .clay)
    static let codex = Provider(name: "Codex", addTitle: "Add Codex account", apps: ["com.openai.codex", "com.openai.chat"],
                                symbol: "chevron.left.forwardslash.chevron.right", tint: Color(red: 0.33, green: 0.42, blue: 0.68))

    private static var icons: [String: (icon: NSImage?, at: Date)] = [:]

    /// A missing app is looked for again every minute: it can be installed later.
    var icon: NSImage? {
        if let known = Self.icons[name], known.icon != nil || known.at.timeIntervalSinceNow > -60 { return known.icon }
        let app = apps.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
        let icon = app.map { NSWorkspace.shared.icon(forFile: $0.path) }
        Self.icons[name] = (icon, Date())
        return icon
    }
}

/// "Add account", and the browser login it starts.
struct AddAction {
    let help: String
    let blocked: Bool
    let waiting: Bool
    let start: () -> Void
    let cancel: () -> Void
}

/// One provider: who is active, their limits, and the accounts to switch to.
struct ProviderSection<Trailing: View, Limits: View, Extra: View>: View {
    let provider: Provider
    /// Who is active, or what there is instead.
    let account: String?
    let status: String
    let detail: String?
    let plan: String?
    let add: AddAction?
    var error: String?
    var dismissError: () -> Void = {}
    let rows: [AccountItem]
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let limits: Limits
    @ViewBuilder let extra: Extra
    @Environment(\.dense) private var dense

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: dense ? 10 : 14) {
                header
                if let error {
                    Banner(text: error, systemImage: "exclamationmark.triangle.fill", tint: Level.high.ink, onClose: dismissError)
                }
                limits
            }
            .padding(.horizontal, 16)
            .padding(.bottom, dense ? 6 : 12)
            VStack(spacing: dense ? 0 : 2) {
                if !rows.isEmpty { AccountList(rows: rows) }
                extra
                if let add { AddRow(title: provider.addTitle, add: add) }
            }
            .padding(.horizontal, 8)
        }
        .padding(.top, dense ? 10 : 14)
        .padding(.bottom, dense ? 4 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ProviderIcon(provider: provider)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(provider.name).font(.system(size: 14, weight: .semibold))
                    if let plan { PlanBadge(plan: plan) }
                    Spacer(minLength: 0)
                    trailing
                }
                .frame(height: 18)
                HStack(spacing: 4) {
                    if let account { Text(account).layoutPriority(1) } else { Text(status).foregroundStyle(.secondary) }
                    if let detail { Text("· \(detail)").foregroundStyle(.secondary) }
                }
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
                .help([account, detail].compactMap { $0 }.joined(separator: "\n"))
            }
        }
    }
}

private struct ProviderIcon: View {
    let provider: Provider

    var body: some View {
        Group {
            if let icon = provider.icon {
                // App icons have a margin of their own.
                Image(nsImage: icon).resizable().interpolation(.high).padding(-3)
            } else {
                Image(systemName: provider.symbol)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(provider.tint))
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }
}

/// "+ Add account": opens a sign-in in a private login window.
private struct AddRow: View {
    let title: String
    let add: AddAction
    @Environment(\.dense) private var dense
    @State private var hover = false

    var body: some View {
        if add.waiting {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).frame(width: AccountList.avatar)
                Text("Waiting for the browser login…").font(.system(size: 12)).lineLimit(1).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                TextButton(title: "Cancel", action: add.cancel)
            }
            .padding(.horizontal, 8)
            .frame(height: dense ? 30 : 40)
        } else {
            Button(action: add.start) {
                HStack(spacing: 10) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: AccountList.avatar, height: dense ? 22 : AccountList.avatar)
                        .background(Circle().strokeBorder(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])))
                    Text(title).font(.system(size: 12))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(hover ? Color.primary : Color.secondary)
                .padding(.horizontal, 8)
                .frame(height: dense ? 30 : 40)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hover ? 0.06 : 0)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(add.blocked)
            .opacity(add.blocked ? 0.4 : 1)
            .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
            .help(add.help)
        }
    }
}
