import SwapCore
import SwiftUI

/// Claude and Codex one above the other, made of the same parts. This file only says
/// what goes into them; how they look is in ProviderSection, Limits, Gauges and AccountRow.
struct PopoverView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        ScrollsWhenTall(room: room) {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    if let error = store.error {
                        Banner(text: error, systemImage: "exclamationmark.triangle.fill", tint: Level.high.ink) { store.dismissError() }
                    }
                    if let notice = store.notice {
                        Banner(text: notice, systemImage: "checkmark.circle.fill", tint: Level.low.ink, onClose: nil)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, store.error == nil && store.notice == nil ? 0 : 12)
                ClaudeSection()
                if let codex = store.codex {
                    Divider().padding(.horizontal, 16)
                    CodexSection(codex: codex)
                }
            }
        }
        .frame(width: 340)
        .animation(.easeInOut(duration: 0.2), value: store.notice)
        .animation(.easeInOut(duration: 0.2), value: store.error)
    }

    /// The height there is, read anew with every tick: the next click can be on another screen.
    /// An open popover is the key window; before that, its screen is the one that was clicked.
    private var room: CGFloat {
        let mouse = NSEvent.mouseLocation
        let screen = NSApplication.shared.keyWindow?.screen ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? .main
        // The rest is for the popover's arrow.
        return max(400, (screen?.visibleFrame.height ?? 900) - 30)
    }
}

// MARK: - Claude

private struct ClaudeSection: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let active = store.active
        ProviderSection(
            provider: .claude,
            account: active?.title,
            status: !store.accounts.isEmpty ? "No active account" : store.refreshing ? "Loading…" : "No accounts yet",
            detail: active?.subtitle,
            plan: active?.plan,
            add: AddAction(help: "Add account: log in with another Claude account in your browser",
                           blocked: store.loginPending != nil || store.exporting != nil, waiting: store.loginPending != nil,
                           start: { store.logIn(email: nil) }, cancel: store.cancelLogin),
            rows: store.accounts.filter { !$0.active }.map(row)
        ) {
            if store.autoSwitch {
                Tag(text: "Auto \(Int(store.autoThreshold))%")
                    .help("Switches to the account with the most room at \(Int(store.autoThreshold))%, or earlier if usage is climbing fast. Right-click the menu bar icon to change.")
            }
            if let last = store.lastRefresh {
                Text(Fmt.ago(last, now: store.now)).font(.caption11).foregroundStyle(.secondary).help("When Claude's limits were read")
            }
            IconButton(systemImage: "arrow.clockwise", help: "Refresh", busy: store.refreshing) { store.refreshNow() }
                // The glyph, not its hover circle, ends on the margin.
                .padding(.trailing, -6)
        } limits: {
            if let active { limits(active) }
        } extra: {
            if let email = store.unmanagedLogin, store.loginPending == nil { UnmanagedLoginRow(email: email) }
        }
    }

    @ViewBuilder private func limits(_ account: Account) -> some View {
        let usage = account.displayUsage
        if let usage {
            LimitsView(usage: usage, noSession: usage.sessionUnlimited, sessionHelp: sessionHelp(account, usage))
                .opacity(account.isStale ? 0.5 : 1)
            if !account.isStale {
                if let full = usage.general.fullNote(now: store.now, brief: false) {
                    NoteLine(full, .full)
                } else if let hint = usage.sevenDay?.paceHint(now: store.now) {
                    NoteLine(hint, .warning)
                }
            }
        }
        switch account.status {
        case .reloginRequired:
            NoteLine("Signed out", .warning, button: "Log In Again") { store.logIn(email: account.email) }
        case .wrongAccount:
            NoteLine(account.problem ?? "", .warning, button: "Add Account") { store.logIn(email: nil) }
        case .ok, .unavailable, .apiKey:
            if let note = account.note(now: store.now) {
                NoteLine(note, account.problem == nil ? .old : .warning)
            } else if usage == nil {
                NoteLine("No limits read yet", .old)
            }
        }
    }

    private func sessionHelp(_ account: Account, _ usage: Usage) -> String {
        if usage.sessionUnlimited { return "No 5-hour session limit on this account — only the weekly limit applies" }
        if account.plan == "Ultra" {
            return "5-hour session limit. Ultra drops it once Anthropic verifies the account; until then this limit is temporary"
        }
        return "5-hour session limit"
    }

    private func row(_ account: Account) -> AccountItem {
        let now = store.now
        let waiting = store.loginPending == account.email
        var item = AccountItem(id: "\(account.number)", name: account.title, hue: account.avatarHue, plan: account.plan, usage: account.displayUsage)
        item.noSession = account.displayUsage?.sessionUnlimited == true
        item.paused = account.disabled
        item.old = account.isStale
        item.signedOut = account.status == .reloginRequired
        item.busy = store.switching == account.number || waiting
        item.loggingIn = waiting
        item.disabled = store.switching != nil || store.loginPending != nil
        item.help = (item.signedOut ? "Log in to \(account.title) again" : "Switch to \(account.title)") + " (slot \(account.number))"
        item.note = waiting ? .init("Logging in…")
            : item.signedOut ? .init("Signed out, log in", warn: true)
            : account.note(now: now).map { .init($0, warn: account.problem != nil) }
            ?? account.displayUsage?.general.fullNote(now: now, brief: true).map { .init($0) }
        item.switchTo = { store.switchTo(account.number) }
        item.logIn = { store.logIn(email: account.email) }
        item.remove = { store.confirmRemove(account) }
        if account.status != .apiKey, store.exporting == nil, store.loginPending == nil {
            item.export = { ExportPanel.run(account, store) }
        }
        return item
    }
}

// MARK: - Codex

private struct CodexSection: View {
    let codex: CodexView
    @EnvironmentObject var store: Store

    var body: some View {
        let reading = codex.activeLimits?.reading
        let loggedOut = !codex.readOnly && codex.active == nil
        ProviderSection(
            provider: .codex,
            account: codex.active?.email ?? reading?.email,
            status: loggedOut ? "Not logged in" : "Codex account",
            detail: nil,
            plan: reading?.plan ?? codex.active?.plan,
            add: codex.readOnly ? nil
                : AddAction(help: "Add Codex account: log in with another ChatGPT account. Codex keeps its current one until you switch",
                            blocked: store.codexSwitching != nil || store.codexLoggingIn, waiting: store.codexLoggingIn,
                            start: store.logInToCodex, cancel: store.cancelCodexLogin),
            error: store.codexError,
            dismissError: { store.codexError = nil },
            rows: codex.others.map(row)
        ) {
        } limits: {
            if !loggedOut { limits }
        } extra: {
        }
    }

    @ViewBuilder private var limits: some View {
        let now = store.now
        let state = codex.activeLimits
        let reading = state?.reading
        let old = reading.map { now.timeIntervalSince($0.fetchedAt) > 15 * 60 } ?? false
        if let usage = reading?.usage {
            LimitsView(usage: usage, noSession: usage.fiveHour == nil, sessionHelp: "5-hour session limit")
                .opacity(old ? 0.5 : 1)
        }
        if let state {
            if state.signedOut {
                if codex.readOnly {
                    NoteLine("Signed out — run codex login in Terminal", .warning)
                } else {
                    NoteLine("Signed out", .warning, button: "Log In Again", action: store.logInToCodex)
                }
            } else if let reading {
                if old {
                    NoteLine("Updated \(Fmt.ago(reading.fetchedAt, now: now))", .old).help(state.error ?? "")
                } else if let full = reading.limitNote(now: now) {
                    NoteLine(full, .full)
                } else if reading.usage?.labelled.isEmpty != false {
                    NoteLine("This plan reports no limits", .info)
                } else if let hint = reading.usage?.sevenDay?.paceHint(now: now) {
                    NoteLine(hint, .warning)
                }
            } else {
                NoteLine("Couldn't read Codex's limits", .warning).help(state.error ?? "")
            }
        } else {
            NoteLine("Reading limits…", .old)
        }
        if store.codexSyncPending != nil, store.codexSwitching == nil {
            NoteLine("Codex is finishing work on the previous account", .old)
                .help("Codex's background server moves to this account as soon as none of its sessions is working")
        }
    }

    private func row(_ account: CodexAccount) -> AccountItem {
        let limits = codex.limits[account.id]
        let reading = limits?.reading
        let name = account.email ?? "Codex account"
        var item = AccountItem(id: account.id, name: name, hue: Self.hue(account.id), plan: reading?.plan ?? account.plan, usage: reading?.usage)
        // Plans without a session limit report only the week.
        item.noSession = reading?.usage != nil && reading?.usage?.fiveHour == nil
        item.old = limits?.error != nil
        item.signedOut = limits?.signedOut == true
        item.busy = store.codexSwitching != nil && store.codexSwitching == account.number
        item.disabled = store.codexSwitching != nil || store.codexLoggingIn
        item.help = item.signedOut ? "Log in to \(name) again" : "Switch Codex to \(name)"
        item.error = limits?.error
        item.note = limits == nil ? .init("Reading limits…")
            : item.signedOut ? .init("Signed out, log in", warn: true)
            : reading == nil ? .init("Couldn't read its limits", warn: true)
            : reading?.limitNote(now: store.now, brief: true).map { .init($0) }
        item.switchTo = { store.switchCodex(to: account) }
        item.logIn = { store.logInToCodex() }
        item.remove = { store.confirmRemoveCodex(account) }
        return item
    }

    /// Stable across launches, unlike hashValue.
    private static func hue(_ id: String) -> Double {
        Double(id.utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) } % 360) / 360
    }
}

private extension CodexReading {
    /// nil while there is room.
    func limitNote(now: Date, brief: Bool = false) -> String? {
        let windows = usage?.labelled.map(\.window) ?? []
        if let note = windows.fullNote(now: now, brief: brief) { return note }
        return limitReached && !windows.contains { $0.hasRolled(at: now) } ? "Limit reached" : nil
    }
}
