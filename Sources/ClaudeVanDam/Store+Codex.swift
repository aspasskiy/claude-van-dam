import AppKit
import SwapCore

/// What the popover and the menu bar show of Codex.
struct CodexView: Equatable {
    /// The active one first.
    var accounts: [CodexAccount] = []
    /// Codex keeps its login in the Keychain: limits of the one account only, no switching.
    var readOnly = false
    /// By account id; `liveKey` while `readOnly`.
    var limits: [String: Limits] = [:]

    struct Limits: Equatable {
        var reading: CodexReading?
        /// Why the last read failed; the last numbers stay, and age.
        var error: String?
        var signedOut = false
        var triedAt = Date()
    }

    static let liveKey = "live"
    var active: CodexAccount? { accounts.first { $0.active } }
    var others: [CodexAccount] { accounts.filter { !$0.active } }
    var activeLimits: Limits? { limits[readOnly ? Self.liveKey : active?.id ?? ""] }

    static var demo: CodexView {
        let d = Demo.codex()
        return CodexView(accounts: d.accounts, limits: d.readings.mapValues { Limits(reading: $0) })
    }
}

/// A sign-in under way: its window, and the Codex server that waits for it.
@MainActor
final class CodexLoginSession {
    var window: LoginWindow?
    var login: CodexLogin?
}

extension Store {
    /// Runs beside `refresh()`, never in it: each read starts a `codex` process
    /// and takes seconds, and Claude's numbers must not wait for it.
    func refreshCodex(olderThan age: TimeInterval = 0, others: TimeInterval? = nil) {
        guard showCodex, !Self.demo, codexRefresh == nil, codexSwitching == nil else { return }
        let service = service
        codexRefresh = Task {
            defer { codexRefresh = nil }
            let state = await Task.detached(priority: .utility) { Result { try service.codex() } }.value
            guard showCodex else { return } // hidden meanwhile
            apply(state)
            guard let view = codex else { return }
            var due: [(key: String, number: Int?)] = view.readOnly ? [(CodexView.liveKey, nil)] : []
            // A saved account's own home is only read while Codex isn't using that account.
            due += view.accounts.map { ($0.id, $0.active ? nil : $0.number) }
            for (key, number) in due {
                let limit = number == nil ? age : others ?? age
                if let last = codex?.limits[key]?.triedAt, Date().timeIntervalSince(last) < limit { continue }
                let result = await Task.detached(priority: .utility) { Result { try service.readCodex(number) } }.value
                // Switching waits for this read, and the rest can wait for the switch.
                guard showCodex, codex != nil else { return }
                store(result, for: key)
                if codexSwitching != nil { return }
            }
        }
    }

    private func apply(_ state: Result<CodexState, Error>) {
        guard showCodex else { return }
        switch state {
        case .success(.unavailable): codex = nil
        case .success(.readOnly): codex = CodexView(readOnly: true, limits: codex?.limits ?? [:])
        case .success(.accounts(let list)):
            let known = codex?.limits ?? [:]
            codex = CodexView(accounts: list, limits: known.filter { id, _ in list.contains { $0.id == id } })
        case .failure(let e):
            codexError = e.localizedDescription
            if codex == nil { codex = CodexView() } // somewhere to say so
        }
    }

    private func store(_ result: Result<CodexReadResult, Error>, for key: String) {
        var limits = codex?.limits[key] ?? .init()
        limits.triedAt = Date()
        limits.error = nil
        switch result {
        case .success(.reading(let r)): limits.reading = r; limits.signedOut = false
        case .success(.signedOut): limits.reading = nil; limits.signedOut = true
        case .failure(let e): limits.error = e.localizedDescription
        }
        codex?.limits[key] = limits
    }

    // MARK: Switching

    func switchCodex(to account: CodexAccount) {
        guard !Self.demo, let number = account.number, codexSwitching == nil, !codexLoggingIn else { return }
        codexSwitching = number
        let service = service
        Task {
            // A read of the departing account may be renewing its login right now.
            await codexRefresh?.value
            do {
                codexSyncPending = try await Task.detached(priority: .userInitiated) { try service.switchCodex(to: number) }.value
                apply(await Task.detached { Result { try service.codex() } }.value)
                codexError = nil
                showNotice("Codex switched to \(account.email ?? "the other account"). ChatGPT and open codex windows may need a restart.")
            } catch {
                codexError = error.localizedDescription
            }
            codexSwitching = nil
            syncCodexServer()
            refreshCodex(olderThan: 60)
        }
    }

    /// Every few seconds while a switch hasn't reached Codex's background server.
    func syncCodexServer() {
        guard let target = codexSyncPending, !codexSyncing, codexSwitching == nil else { return }
        codexSyncing = true
        let service = service
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try service.syncCodexDaemon(to: target) } }.value
            codexSyncing = false
            guard codexSyncPending == target else { return }
            switch result {
            case .success(true): codexSyncPending = nil
            case .success(false): break // at work; asked again
            case .failure(let e):
                codexSyncPending = nil
                codexError = "\(e.localizedDescription). Restart Codex to finish switching."
            }
        }
    }

    /// Asks first; the login Codex is using can't be removed.
    func confirmRemoveCodex(_ account: CodexAccount) {
        guard !Self.demo, let number = account.number else { return }
        let alert = NSAlert()
        alert.messageText = "Remove \(account.email ?? "this Codex account")?"
        alert.informativeText = "Its saved login is deleted from this Mac. To bring it back, use Add Codex account and log in again."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let service = service
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try service.removeCodex(number) } }.value
            if case .failure(let e) = result { codexError = e.localizedDescription } else { codexError = nil }
            apply(await Task.detached { Result { try service.codex() } }.value)
        }
    }

    // MARK: Logging in

    /// Adds an account, or logs in to a saved one again. Codex keeps the login
    /// it has until the new one is switched to.
    func logInToCodex() {
        guard !Self.demo, !codexLoggingIn, codexSwitching == nil else { return }
        codexLoggingIn = true
        codexError = nil
        let session = CodexLoginSession()
        codexLogin = session
        let service = service
        Task {
            do {
                let login = try await Task.detached(priority: .userInitiated) { try service.startCodexLogin() }.value
                guard codexLogin === session else { return Self.cancel(login) }
                session.login = login
                let window = LoginWindow(codexPage: login.url)
                window.onCancel = { self.cancelCodexLogin() }
                session.window = window
                window.showPage()
                let r = try await Task.detached(priority: .userInitiated) { try login.finish() }.value
                let wanted = codexLogin === session
                if wanted { endCodexLogin() }
                // Without Codex's own login changed there is nothing for its server to pick up.
                if r.active { codexSyncPending = r.accountID }
                if wanted { showNotice("\(r.created ? "Added" : "Logged in again as") \(r.email ?? "a Codex account")") }
                apply(await Task.detached { Result { try service.codex() } }.value)
                codex?.limits[r.id] = nil
                refreshCodex(olderThan: 60)
            } catch {
                guard codexLogin === session else { return } // cancelled
                endCodexLogin()
                codexError = error.localizedDescription
            }
        }
    }

    private func endCodexLogin() {
        codexLogin?.window?.close()
        codexLogin = nil
        codexLoggingIn = false
    }

    func cancelCodexLogin() {
        let login = codexLogin?.login
        endCodexLogin()
        if let login { Self.cancel(login) }
    }

    /// Stopping the server can take seconds.
    private static func cancel(_ login: CodexLogin) { Task.detached { login.cancel() } }
}
