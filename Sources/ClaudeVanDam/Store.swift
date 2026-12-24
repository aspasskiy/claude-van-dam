import Foundation
import SwapCore
import SwiftUI
import UserNotifications

@MainActor
final class Store: ObservableObject {
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var refreshing = false
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    /// Slot being switched to; -1 for best/next switches.
    @Published private(set) var switching: Int?
    @Published private(set) var now = Date()
    /// A Claude Code login that isn't saved yet.
    @Published private(set) var unmanagedLogin: String?
    /// Login in progress: "" for a new account, else the email being re-logged.
    @Published private(set) var loginPending: String?
    @Published private(set) var adding = false
    /// The account a separate login is being made for, to export.
    @Published private(set) var exporting: String?
    private var exportWindow: LoginWindow?
    private var exportLogin: SeparateLogin?
    private var loginWindow: LoginWindow?
    /// The CLI finished, so the login it left is the result.
    private var loginExited = false
    private var loginBaseline: LoginState?
    private var loginDeadline = Date.distantPast
    private var loginChecking = false
    /// A changed login must read the same twice (2 s apart) before it's stored:
    /// the token and ~/.claude.json are written separately.
    private var loginCandidate: LoginState?
    private var loginFailures = 0

    /// Survives relaunches: the assertion is re-taken at startup.
    @Published var keepAwake: Bool = UserDefaults.standard.bool(forKey: "keepAwake") {
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: "keepAwake")
            applyKeepAwake()
        }
    }
    /// Remembered while Keep Awake is off; defaults to letting the display sleep.
    @Published var keepAwakeMode: KeepAwakeMode = KeepAwakeMode(rawValue: UserDefaults.standard.string(forKey: "keepAwakeMode") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(keepAwakeMode.rawValue, forKey: "keepAwakeMode")
            applyKeepAwake()
        }
    }
    private let awake = KeepAwake()
    private func applyKeepAwake() { awake.set(keepAwake ? keepAwakeMode : nil) }

    @Published var autoSwitch: Bool = UserDefaults.standard.bool(forKey: "autoSwitch") {
        didSet {
            UserDefaults.standard.set(autoSwitch, forKey: "autoSwitch")
            if autoSwitch { Notifier.requestPermission(); refresh() }
        }
    }
    @Published var autoThreshold: Double = UserDefaults.standard.object(forKey: "autoThreshold") as? Double ?? 95 {
        didSet {
            UserDefaults.standard.set(autoThreshold, forKey: "autoThreshold")
            let service = service, value = autoThreshold
            Task.detached { service.setAutoSwitchThreshold(value) }
            refresh()
        }
    }
    private let autoSession = AutoSwitchSession(lastSwitch: UserDefaults.standard.object(forKey: "autoLastSwitch") as? Date)
    /// One "all accounts are at the limit" alert per episode.
    private var exhaustedNotified = false

    /// Codex's accounts and limits (Store+Codex.swift); nil when there is no Codex to show.
    @Published var codex: CodexView?
    /// A failed switch or login. Kept out of `error`, which every Claude refresh clears.
    @Published var codexError: String?
    /// The saved account being switched to.
    @Published var codexSwitching: Int?
    @Published var codexLoggingIn = false
    /// The workspace Codex's background server has yet to move to: it's busy on the previous account.
    @Published var codexSyncPending: String?
    @Published var showCodex: Bool = UserDefaults.standard.object(forKey: "showCodex") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showCodex, forKey: "showCodex")
            if showCodex { refreshCodex() } else { codex = nil; codexError = nil }
        }
    }
    @Published var trayCodex: Bool = UserDefaults.standard.object(forKey: "trayCodex") as? Bool ?? true {
        didSet { UserDefaults.standard.set(trayCodex, forKey: "trayCodex") }
    }
    var codexRefresh: Task<Void, Never>?
    var codexSyncing = false
    var codexLogin: CodexLoginSession?

    @Published var trayText: TrayText = TrayText(rawValue: UserDefaults.standard.string(forKey: "trayText") ?? "") ?? .percent {
        didSet { UserDefaults.standard.set(trayText.rawValue, forKey: "trayText") }
    }

    var popoverVisible = false {
        didSet {
            guard popoverVisible, !oldValue else { return }
            now = Date()
            refresh()
            refreshCodex(olderThan: 60)
        }
    }

    var active: Account? { accounts.first { $0.active } }

    let service = SwapService()
    /// The usage store decides which accounts are due, so polling every 60 s
    /// doesn't mean an API call per account every 60 s.
    private let refreshInterval = 60
    private var ticks = 0
    private var timer: Timer?
    private var noticeTask: Task<Void, Never>?
    private var refreshQueued = false

    private var claudeJSONModified: Date?

    /// `--demo`: made-up accounts for screenshots; never touches real state.
    static let demo = CommandLine.arguments.contains("--demo")

    func start() {
        if Self.demo {
            accounts = Demo.snapshot().accounts
            codex = .demo
            lastRefresh = Date()
            return
        }
        applyKeepAwake()
        if autoSwitch {
            Notifier.requestPermission()
            let service = service, value = autoThreshold
            Task.detached { service.setAutoSwitchThreshold(value) }
        }
        refresh()
        refreshCodex()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        ticks += 1
        // Countdowns only need per-second precision while someone is looking.
        if popoverVisible || ticks % 30 == 0 { now = Date() }
        if ticks % 2 == 0 { checkActiveAccountChange(); checkLogin() }
        if ticks % 5 == 0 { syncCodexServer() }
        if ticks % refreshInterval == 0 { refresh(); refreshCodex(olderThan: 300, others: 900) }
    }

    /// The Refresh button and menu item.
    func refreshNow() {
        refresh()
        refreshCodex()
    }

    func refresh() {
        guard !Self.demo else { return }
        // A pass already in flight may predate a switch; run one more after it.
        guard !refreshing else { refreshQueued = true; return }
        refreshing = true
        let service = service
        Task {
            defer {
                refreshing = false
                if refreshQueued { refreshQueued = false; refresh() }
            }
            do {
                let snap = try await Task.detached(priority: .utility) { try service.refresh() }.value
                accounts = snap.accounts
                unmanagedLogin = snap.unmanagedLogin
                lastRefresh = Date()
                now = Date()
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            await runAutoSwitch()
        }
    }

    // MARK: Auto-switch

    /// Debug renders run a second copy of the app; it must never switch accounts.
    var autoSwitchSuspended = CommandLine.arguments.contains("--render") || demo

    private func runAutoSwitch() async {
        guard autoSwitch, !autoSwitchSuspended, switching == nil, loginPending == nil, !adding else { return }
        let service = service, session = autoSession
        let policy = AutoSwitch.Policy(threshold: autoThreshold)
        switching = -1
        let result = await Task.detached(priority: .userInitiated) { Result { try service.autoSwitch(session, policy: policy) } }.value
        switching = nil
        switch result {
        case .failure(let e):
            self.error = "Auto-switch: \(e.localizedDescription)"
        case .success(let r):
            if let failure = r.failure { self.error = "Auto-switch: \(failure)" }
            switch r.decision {
            case .switchTo(_, let email, let from, let projected) where r.switched:
                UserDefaults.standard.set(session.lastSwitch, forKey: "autoLastSwitch")
                exhaustedNotified = false
                let name = accounts.first { $0.email == email }?.title ?? email
                let why = projected ? "was about to hit the limit (\(Int(from))%)" : "reached \(Int(from))%"
                showNotice("Auto-switched to \(name)")
                var body = "The previous account \(why). Running sessions move over within ~30 s."
                if from >= 100 { body += " A session that already stopped needs “continue”." }
                Notifier.post(title: "Switched to \(name)", body: body)
                refresh()
            case .exhausted(let recovery):
                guard !exhaustedNotified else { break }
                exhaustedNotified = true
                let when = recovery.map { " First one frees up at \(Fmt.clock($0, now: Date()))." } ?? ""
                Notifier.post(title: "Every account is near its limit", body: "Nothing to switch to.\(when)")
            case .stay:
                exhaustedNotified = false
            default:
                break
            }
        }
    }

    func switchTo(_ number: Int) {
        guard !Self.demo else { return }
        let service = service
        performSwitch(marker: number) { try service.switchTo(number) }
    }

    private func performSwitch(marker: Int, _ op: @escaping @Sendable () throws -> SwitchResult) {
        guard switching == nil else { return }
        switching = marker
        autoSession.noteSwitch()
        UserDefaults.standard.set(autoSession.lastSwitch, forKey: "autoLastSwitch")
        Task {
            defer { switching = nil }
            do {
                let result = try await Task.detached(priority: .userInitiated) { try op() }.value
                if result.switched {
                    let name = accounts.first { $0.number == result.to }?.title ?? result.toEmail ?? "account"
                    showNotice("Switched to \(name). Running sessions pick it up within ~30 s.")
                } else {
                    showNotice(Self.describe(result.reason))
                }
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            refresh()
        }
    }

    private static func describe(_ reason: String) -> String {
        switch reason {
        case "already-active": return "Already on this account"
        case "already-best": return "Already on the account with the most headroom"
        case "candidates-exhausted": return "Every account is at its limit"
        case "usage-unavailable": return "Usage unknown for some accounts — not switching"
        case "only-one-account": return "Only one account"
        case "no-valid-target": return "No account to switch to"
        default: return reason
        }
    }

    func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { notice = nil }
        }
    }

    func dismissError() { error = nil }

    /// Asks first; the live Claude Code login is never touched.
    func confirmRemove(_ account: Account) {
        guard !Self.demo else { return }
        let alert = NSAlert()
        alert.messageText = "Remove \(account.title)?"
        alert.informativeText = "Its saved login is deleted from this Mac. To bring it back, use Add account and log in again."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let service = service
        let number = account.number
        Task {
            do {
                let email = try await Task.detached(priority: .userInitiated) { try service.removeAccount(number) }.value
                showNotice("Removed \(email)")
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            refresh()
        }
    }

    // MARK: Login and add

    /// Store the login Claude Code has now.
    func addCurrentLogin() {
        guard !Self.demo else { return }
        guard !adding else { return }
        adding = true
        let service = service
        Task {
            defer { adding = false }
            do {
                let r = try await Task.detached(priority: .userInitiated) { try service.addCurrent() }.value
                showNotice(r.fixedMismatch ? "Claude Code was logged in as \(r.email) — fixed"
                           : r.created ? "Added \(r.email) as account \(r.number)" : "Saved the login for \(r.email)")
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            refresh()
        }
    }

    /// Saves the current login, then runs `claude auth login` in a private
    /// window and stores whatever account it ends up logged in as.
    func logIn(email: String?) {
        guard !Self.demo else { return }
        guard loginPending == nil, !adding, exporting == nil else { return }
        loginPending = email ?? ""
        let window = LoginWindow(email: email)
        loginWindow = window
        let service = service
        Task {
            do {
                let (baseline, fixed) = try await Task.detached(priority: .userInitiated) { try service.prepareLogin() }.value
                guard loginWindow === window else { return }
                // Claude Code already held this account's token; only ~/.claude.json named another.
                if let fixed, let email, fixed.caseInsensitiveCompare(email) == .orderedSame {
                    cancelLogin()
                    showNotice("Claude Code was already logged in as \(fixed) — fixed")
                    error = nil
                    refresh()
                    return
                }
                loginBaseline = baseline
                loginDeadline = Date().addingTimeInterval(15 * 60)
                window.onCancel = { self.cancelLogin() }
                window.onExit = { status, output in self.loginCLIExited(status, output) }
                try await window.start()
                error = nil
            } catch {
                guard loginWindow === window else { return }
                cancelLogin()
                self.error = error.localizedDescription
            }
        }
    }

    private func loginCLIExited(_ status: Int32, _ output: String) {
        loginWindow = nil
        guard status == 0 else {
            cancelLogin()
            error = output.isEmpty ? "The login didn't finish" : output
            return
        }
        loginExited = true
        loginDeadline = min(loginDeadline, Date().addingTimeInterval(20))
    }

    func cancelLogin() {
        loginWindow?.close()
        loginWindow = nil
        loginExited = false
        loginPending = nil
        loginBaseline = nil
        loginCandidate = nil
        loginFailures = 0
    }

    private func checkLogin() {
        guard let expected = loginPending, let baseline = loginBaseline, !loginChecking else { return }
        // Read before the login state, so a token refresh seen just before the CLI exits isn't taken for its result.
        let exited = loginExited
        if Date() > loginDeadline {
            cancelLogin()
            if exited { error = "The login finished, but Claude Code's login didn't change" }
            return
        }
        loginChecking = true
        let service = service
        Task {
            defer { loginChecking = false }
            let state = await Task.detached(priority: .utility) { service.loginState() }.value
            guard loginPending != nil, state.fingerprint != nil, state.email != nil, state != baseline else {
                loginCandidate = nil
                return
            }
            guard state == loginCandidate else {
                loginCandidate = state
                return
            }
            loginCandidate = nil
            do {
                // While the CLI runs, a token that isn't the account in ~/.claude.json is
                // its login half-written: leave ~/.claude.json to the CLI.
                let r = try await Task.detached(priority: .userInitiated) { try service.addCurrent(adoptForeign: exited) }.value
                // A token refresh of the account we started on also changes the
                // fingerprint: it got saved, but keep waiting for the real login.
                let done = expected.isEmpty ? state.email != baseline.email || r.created : r.email == expected
                if done || exited {
                    cancelLogin()
                    showNotice(r.created ? "Added \(r.email) as account \(r.number)" : "Logged in again as \(r.email)")
                } else {
                    loginBaseline = state
                }
                error = nil
            } catch {
                // The CLI writes the token and ~/.claude.json separately: wait for it
                // to finish rather than give up on it (and stop it) mid-login.
                if error is ForeignLoginError, !exited { refresh(); return }
                // Usually a half-written login; give it a few more reads.
                loginFailures += 1
                if loginFailures >= 3 {
                    cancelLogin()
                    self.error = error.localizedDescription
                }
            }
            refresh()
        }
    }

    // MARK: Export

    /// Logs in to the account once more, apart from the login used here, and writes that one to `url`.
    func exportLogin(_ account: Account, as format: SeparateLogin.Format, to url: URL) {
        guard !Self.demo, exporting == nil, loginPending == nil else { return }
        exporting = account.email
        Task {
            do {
                let login = try SeparateLogin()
                exportLogin = login
                let window = LoginWindow(email: account.email, configDir: login.configDir)
                exportWindow = window
                window.onCancel = { self.cancelExport() }
                window.onExit = { status, output in
                    guard status == 0 else {
                        self.cancelExport()
                        self.error = output.isEmpty ? "The login didn't finish" : output
                        return
                    }
                    Task {
                        let result = await Task.detached { Result { try login.save(account, as: format, to: url) } }.value
                        self.cancelExport()
                        switch result {
                        case .success:
                            self.error = nil
                            Self.showExported(account, format, url)
                        case .failure(let e): self.error = e.localizedDescription
                        }
                    }
                }
                do { try await window.start() } catch {
                    guard exportWindow === window else { return }
                    throw error
                }
            } catch {
                cancelExport()
                self.error = error.localizedDescription
            }
        }
    }

    /// Also the end of a finished export: this Mac keeps no copy of that login.
    func cancelExport() {
        exportWindow?.close()
        exportWindow = nil
        exportLogin?.discard()
        exportLogin = nil
        exporting = nil
    }

    private static func showExported(_ account: Account, _ format: SeparateLogin.Format, _ url: URL) {
        let alert = NSAlert()
        alert.messageText = "Exported a login for \(account.title)"
        alert.informativeText = (format == .app
            ? "On the other Mac, right-click \(AppInfo.name) and choose Import Accounts…"
            : "On the server, save the file as ~/.claude/.credentials.json and run chmod 600 on it. It replaces the login there.")
            + "\n\nUse it on one machine only, and delete the file afterwards: whoever has it can use this account."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Show in Finder")
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// A /login in Claude Code (or another switcher) rewrites
    /// ~/.claude.json; re-read when the logged-in identity there changes.
    private func checkActiveAccountChange() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: service.globalConfigPath),
              let modified = attrs[.modificationDate] as? Date,
              modified != claudeJSONModified else { return }
        let first = claudeJSONModified == nil
        claudeJSONModified = modified
        guard !first, !refreshing, switching == nil else { return }
        let service = service
        Task {
            guard let snap = try? await Task.detached(priority: .utility, operation: { try service.snapshot() }).value else { return }
            unmanagedLogin = snap.unmanagedLogin
            guard snap.active?.number != active?.number else { return }
            accounts = snap.accounts
        }
    }
}

enum TrayText: String, CaseIterable, Identifiable {
    case percent, account, both, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .percent: return "Percentage"
        case .account: return "Account"
        case .both: return "Account and percentage"
        case .none: return "Bars only"
        }
    }
}

// MARK: - Display helpers

extension Account {
    var title: String { alias ?? email }

    /// Distinct hue per slot, so same-initial accounts still look different.
    var avatarHue: Double {
        let palette: [Double] = [0.62, 0.40, 0.08, 0.88, 0.53, 0.75, 0.15, 0.97]
        return palette[(number - 1 + palette.count) % palette.count]
    }

    var subtitle: String? {
        var parts: [String] = []
        if alias != nil { parts.append(email) }
        if !organizationName.isEmpty, organizationName != "\(email)'s Organization" { parts.append(organizationName) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var problem: String? {
        switch status {
        case .ok, .unavailable: return nil
        case .reloginRequired: return "Signed out — click to log in"
        case .wrongAccount: return "Claude Code holds another account's login — log in again with Add account"
        case .apiKey: return "API key — no subscription limits"
        }
    }

    func note(now: Date) -> String? {
        if let problem { return problem }
        if let fetchedAt, now.timeIntervalSince(fetchedAt) > 15 * 60 { return "Updated \(Fmt.ago(fetchedAt, now: now))" }
        return nil
    }
}

/// macOS notifications (asks once). A bare executable (`swift run`) has no
/// bundle, and UNUserNotificationCenter raises there, so it stays silent.
enum Notifier {
    private static var available: Bool { Bundle.main.bundleIdentifier != nil }

    static func requestPermission() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
