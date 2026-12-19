import Foundation

/// A ChatGPT login in Codex, named without a network call from auth.json.
public struct CodexAccount: Identifiable, Equatable, Sendable {
    /// User and workspace: one person can hold a login in each of several workspaces.
    public let id: String
    /// nil for a login that isn't saved here yet.
    public let number: Int?
    public let email: String?
    public let plan: String?
    /// The one Codex uses.
    public let active: Bool
}

public enum CodexState: Equatable, Sendable {
    /// No Codex on this Mac, or one that runs on an API key, which has no plan limits.
    case unavailable
    /// Codex keeps its login in the Keychain: its limits can be read, but not switched.
    case readOnly
    /// The active one first. Empty when signed out with nothing saved.
    case accounts([CodexAccount])
}

/// Who an auth.json belongs to. The file itself is only ever copied whole:
/// Codex keeps fields of its own in it.
struct CodexIdentity: Equatable {
    let userID: String
    let accountID: String
    let email: String?
    let plan: String?
    var id: String { "\(userID)|\(accountID)" }

    /// nil unless it holds a complete ChatGPT login.
    init?(_ auth: Data?) {
        guard let root = auth.flatMap(JSONFiles.object), (root["auth_mode"] as? String ?? "chatgpt") == "chatgpt",
              let tokens = root["tokens"] as? [String: Any],
              let refresh = tokens["refresh_token"] as? String, !refresh.isEmpty,
              let account = tokens["account_id"] as? String, !account.isEmpty,
              let claims = (tokens["id_token"] as? String).flatMap(Self.claims) else { return nil }
        let openAI = claims["https://api.openai.com/auth"] as? [String: Any] ?? [:]
        guard let user = (openAI["chatgpt_user_id"] ?? openAI["user_id"]) as? String, !user.isEmpty else { return nil }
        userID = user
        accountID = account
        email = claims["email"] as? String
        plan = CodexParser.planName(openAI["chatgpt_plan_type"] as? String)
    }

    /// Only to label the login, so the signature isn't checked.
    private static func claims(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        return Data(base64Encoded: b64).flatMap(JSONFiles.object)
    }
}

/// Saved Codex logins. Each has a Codex home of its own, so Codex itself reads
/// its limits and renews its token there.
///
/// Refresh tokens work once, so a login must be in use in one place only: the
/// active account's is `~/.codex/auth.json`, and the copy in its saved home is
/// a backup that no Codex process is ever started on.
struct CodexAccounts {
    /// The home Codex itself uses.
    let codexHome: URL
    let root: URL

    struct Entry: Codable, Equatable {
        let number: Int
        let userID: String
        let accountID: String
        var email: String?
        var plan: String?
        var id: String { "\(userID)|\(accountID)" }
    }
    private struct Roster: Codable {
        var schemaVersion = 1
        var accounts: [Entry] = []
    }

    private var rosterFile: URL { root.appendingPathComponent("accounts.json") }
    private var rosterLock: URL { root.appendingPathComponent(".lock") }
    func savedHome(_ n: Int) -> URL { root.appendingPathComponent("account-\(n)") }
    private func savedAuth(_ n: Int) -> URL { savedHome(n).appendingPathComponent("auth.json") }
    /// Held while a Codex process runs on that saved home.
    private func savedLock(_ n: Int) -> URL { root.appendingPathComponent(".account-\(n).lock") }

    /// Codex follows a symlinked auth.json, and locks next to the file it leads to.
    private var liveAuth: URL { codexHome.appendingPathComponent("auth.json").resolvingSymlinksInPath() }

    // MARK: Reading

    private func roster() throws -> Roster {
        guard let data = FileManager.default.contents(atPath: rosterFile.path) else { return Roster() }
        // Never "empty": rewriting it from scratch would lose every account.
        guard let r = try? JSONDecoder().decode(Roster.self, from: data) else { throw SwapError("\(rosterFile.path) is unreadable") }
        return r
    }

    private func write(_ roster: Roster) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try JSONFiles.atomicWrite(try encoder.encode(roster), to: rosterFile)
    }

    func liveIdentity() -> CodexIdentity? { CodexIdentity(FileManager.default.contents(atPath: liveAuth.path)) }

    /// The line of Codex's config.toml that sets `key`.
    private func configLine(_ key: String) -> String? {
        let data = FileManager.default.contents(atPath: codexHome.appendingPathComponent("config.toml").path) ?? Data()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(key) && $0.dropFirst(key.count).drop(while: \.isWhitespace).hasPrefix("=") }
    }

    /// Any other `cli_auth_credentials_store` than the default keeps logins out of auth.json.
    var keepsLoginInFile: Bool {
        guard let line = configLine("cli_auth_credentials_store") else { return true }
        return line.contains("\"file\"") || line.contains("'file'")
    }

    func state() throws -> CodexState {
        guard keepsLoginInFile else { return .readOnly }
        let live = liveIdentity()
        if live == nil, hasOtherLogin { return .unavailable }
        let saved = try roster().accounts
        var out = saved.filter { $0.id != live?.id }.map { e in
            let now = CodexIdentity(FileManager.default.contents(atPath: savedAuth(e.number).path))
            return CodexAccount(id: e.id, number: e.number, email: now?.email ?? e.email, plan: now?.plan ?? e.plan, active: false)
        }
        if let live {
            out.insert(CodexAccount(id: live.id, number: saved.first { $0.id == live.id }?.number,
                                    email: live.email, plan: live.plan, active: true), at: 0)
        }
        return .accounts(out)
    }

    /// auth.json holds a login that can't be saved here, such as an API key: overwriting it would lose it.
    private var hasOtherLogin: Bool {
        guard let data = FileManager.default.contents(atPath: liveAuth.path), CodexIdentity(data) == nil else { return false }
        guard let root = JSONFiles.object(data) else { return true }
        let key = root["OPENAI_API_KEY"] as? String ?? ""
        let refresh = (root["tokens"] as? [String: Any])?["refresh_token"] as? String ?? ""
        return !key.isEmpty || !refresh.isEmpty || (root["auth_mode"] as? String ?? "chatgpt") != "chatgpt"
    }

    /// Runs `body` on an inactive account's home, which can't become active meanwhile.
    func withSavedHome<T>(_ n: Int, _ body: (URL) throws -> T) throws -> T {
        let lock = try lockSaved(n)
        defer { lock.release() }
        guard let e = try roster().accounts.first(where: { $0.number == n }) else { throw SwapError("That Codex account is gone") }
        guard e.id != liveIdentity()?.id else { throw SwapError("That Codex account is active now") }
        guard FileManager.default.fileExists(atPath: savedAuth(n).path) else { throw SwapError("That Codex account has no saved login") }
        return try body(savedHome(n))
    }

    // MARK: Changing

    private func lockSaved(_ n: Int) throws -> FileLock {
        // Longer than a read of its limits can take.
        do { return try FileLock(savedLock(n), timeout: CodexClient.timeout + 8) } catch {
            throw SwapError("That Codex account is being refreshed — try again in a moment")
        }
    }

    /// Codex's own two locks around auth.json, in its order. It never holds them over the network.
    private func withCodexLocks<T>(_ body: () throws -> T) throws -> T {
        let locks: [FileLock]
        do {
            let first = try FileLock(codexHome.appendingPathComponent("auth.lock"))
            locks = [first, try FileLock(liveAuth.deletingLastPathComponent().appendingPathComponent("auth.json.lock"))]
        } catch { throw SwapError("Codex is updating its login — try again in a few seconds") }
        defer { locks.reversed().forEach { $0.release() } }
        return try body()
    }

    private func withRoster<T>(_ body: (inout Roster) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        chmod(root.path, 0o700)
        let lock = try FileLock(rosterLock, timeout: 30)
        defer { lock.release() }
        var r = try roster()
        let before = r.accounts
        let out = try body(&r)
        if r.accounts != before { try write(r) }
        return out
    }

    /// The account's entry, new if need be, with `auth` as its saved login.
    private func save(_ auth: Data, as who: CodexIdentity, in r: inout Roster) throws -> (number: Int, created: Bool) {
        let index = r.accounts.firstIndex { $0.id == who.id }
        let n = index.map { r.accounts[$0].number } ?? (r.accounts.map(\.number).max() ?? 0) + 1
        let home = savedHome(n)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        chmod(home.path, 0o700)
        try writeConfig(home)
        if FileManager.default.contents(atPath: savedAuth(n).path) != auth { try JSONFiles.atomicWrite(auth, to: savedAuth(n)) }
        let entry = Entry(number: n, userID: who.userID, accountID: who.accountID, email: who.email, plan: who.plan)
        if let index { r.accounts[index] = entry } else { r.accounts.append(entry) }
        return (n, index == nil)
    }

    /// None of Codex's settings (MCP servers, hooks) but the address it reaches ChatGPT at.
    private func writeConfig(_ home: URL) throws {
        let lines = ["cli_auth_credentials_store = \"file\"", configLine("chatgpt_base_url")].compactMap { $0 }
        let config = Data((lines.joined(separator: "\n") + "\n").utf8), url = home.appendingPathComponent("config.toml")
        if FileManager.default.contents(atPath: url.path) != config { try JSONFiles.atomicWrite(config, to: url) }
    }

    /// Codex renews the active login in place; keep its backup current, so a
    /// `codex login` as someone else doesn't leave a spent one behind.
    func backUpLive() throws {
        guard keepsLoginInFile, let who = liveIdentity(), try roster().accounts.contains(where: { $0.id == who.id }) else { return }
        try saveLive(onlyIfKnown: true)
    }

    private func saveLive(onlyIfKnown: Bool) throws {
        try withRoster { r in
            try withCodexLocks {
                guard let auth = FileManager.default.contents(atPath: liveAuth.path), let who = CodexIdentity(auth),
                      !onlyIfKnown || r.accounts.contains(where: { $0.id == who.id }) else { return }
                _ = try save(auth, as: who, in: &r)
            }
        }
    }

    /// Makes a saved account Codex's login; returns its ChatGPT workspace id.
    ///
    /// A refresh that Codex has on the wire at this very moment can't be seen
    /// and would leave the departing backup spent. It happens about once in
    /// ten days, and costs a new login to that account.
    func activate(_ n: Int) throws -> CodexIdentity {
        try requireSwitchable()
        let inUse = try lockSaved(n)
        defer { inUse.release() }
        return try withRoster { r in
            guard let entry = r.accounts.first(where: { $0.number == n }) else { throw SwapError("That Codex account is gone") }
            guard let target = FileManager.default.contents(atPath: savedAuth(n).path), let who = CodexIdentity(target), who.id == entry.id else {
                throw SwapError("\(entry.email ?? "That account") has no saved login — log in to it again")
            }
            return try withCodexLocks {
                let live = FileManager.default.contents(atPath: liveAuth.path)
                if let live {
                    if hasOtherLogin { throw SwapError("Codex holds a login that can't be saved here and would be lost — run codex logout first") }
                    if let current = CodexIdentity(live) {
                        if current.id == who.id { return current }
                        _ = try save(live, as: current, in: &r)
                        // Must be on disk before its login leaves ~/.codex.
                        try write(r)
                    }
                }
                try JSONFiles.atomicWrite(target, to: liveAuth)
                return who
            }
        }
    }

    private func requireSwitchable() throws {
        guard keepsLoginInFile else { throw SwapError("Codex keeps its login in the Keychain (cli_auth_credentials_store), so accounts can't be switched here") }
        let root = FileManager.default.contents(atPath: liveAuth.path).flatMap(JSONFiles.object)
        guard (root?["other_sessions"] as? [Any] ?? []).isEmpty else {
            throw SwapError("Codex already holds two accounts of its own — log out of one of them in Codex first")
        }
    }

    /// A home for a login in progress, away from every saved one.
    func createLoginHome() throws -> URL {
        try requireSwitchable()
        // The account Codex has now must be saved before it can be switched away from.
        try saveLive(onlyIfKnown: false)
        let fm = FileManager.default
        // Leftovers of a login the app didn't live to finish.
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix("login-") {
            let old = root.appendingPathComponent(name)
            let made = (try? fm.attributesOfItem(atPath: old.path))?[.creationDate] as? Date ?? Date()
            if Date().timeIntervalSince(made) > 3600 { try? fm.removeItem(at: old) }
        }
        let home = root.appendingPathComponent("login-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        chmod(home.path, 0o700)
        try writeConfig(home)
        return home
    }

    /// Stores the login a finished sign-in left in `home`.
    func adopt(loginHome home: URL) throws -> CodexLoginResult {
        guard let auth = FileManager.default.contents(atPath: home.appendingPathComponent("auth.json").path), let who = CodexIdentity(auth) else {
            throw SwapError("The login finished, but Codex saved no ChatGPT account")
        }
        let known = try roster().accounts.first { $0.id == who.id }?.number
        let inUse = try known.map(lockSaved)
        defer { inUse?.release() }
        return try withRoster { r in
            let saved = try save(auth, as: who, in: &r)
            // Logging in again to the active account, or with Codex signed out: Codex gets it too.
            let active = try withCodexLocks { () -> Bool in
                let live = liveIdentity()
                guard live?.id == who.id || (live == nil && !hasOtherLogin) else { return false }
                try JSONFiles.atomicWrite(auth, to: liveAuth)
                return true
            }
            return CodexLoginResult(id: who.id, number: saved.number, email: who.email, created: saved.created, active: active, accountID: who.accountID)
        }
    }

    func remove(_ n: Int) throws {
        let inUse = try lockSaved(n)
        defer { inUse.release() }
        try withRoster { r in
            guard let e = r.accounts.first(where: { $0.number == n }) else { return }
            guard e.id != liveIdentity()?.id else { throw SwapError("Codex is using this account — switch to another one first") }
            r.accounts.removeAll { $0.number == n }
            try? FileManager.default.removeItem(at: savedHome(n))
        }
    }
}

public struct CodexLoginResult: Equatable, Sendable {
    public let id: String
    public let number: Int
    public let email: String?
    public let created: Bool
    /// It's also Codex's login now.
    public let active: Bool
    public let accountID: String
}

/// One sign-in, run by a Codex server in a home of its own: whatever happens
/// to it, the login Codex is using stays as it is.
public final class CodexLogin: @unchecked Sendable {
    private let accounts: CodexAccounts
    private let home: URL
    private let server: CodexServer
    /// The page to sign in on. It ends at a localhost address that the server listens on.
    public let url: URL

    init(client: CodexClient, accounts: CodexAccounts) throws {
        guard let codex = client.executable() else { throw SwapError("Codex isn't installed") }
        let home = try accounts.createLoginHome()
        do {
            let server = try CodexServer(codex, environment: client.serverEnvironment(codex, savedHome: home), directory: client.home)
            try server.initialize()
            let reply = try server.reply(to: server.send("account/login/start", ["type": "chatgpt"]), by: Date().addingTimeInterval(CodexClient.timeout))
            guard let s = (reply["result"] as? [String: Any])?["authUrl"] as? String, let url = URL(string: s), url.scheme?.hasPrefix("http") == true else {
                server.close()
                throw SwapError("Codex: \((reply["error"] as? [String: Any])?["message"] as? String ?? "no sign-in page")")
            }
            (self.accounts, self.home, self.server, self.url) = (accounts, home, server, url)
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
    }

    /// Blocks until the sign-in is done and stored, fails, or is cancelled.
    public func finish(within timeout: TimeInterval = 15 * 60) throws -> CodexLoginResult {
        defer { cancel() }
        let done = try server.notification("account/login/completed", by: Date().addingTimeInterval(timeout))
        let params = done["params"] as? [String: Any]
        guard params?["success"] as? Bool == true else { throw SwapError("Codex login: \(params?["error"] as? String ?? "didn't finish")") }
        // Closed first: from here on only the saved home may use this login.
        server.close()
        return try accounts.adopt(loginHome: home)
    }

    public func cancel() {
        server.close()
        try? FileManager.default.removeItem(at: home)
    }
}
