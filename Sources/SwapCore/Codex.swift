import Foundation
import os

/// What one read of a Codex account says.
public struct CodexReading: Equatable, Sendable {
    public let email: String?
    /// "Plus", "Pro", …
    public let plan: String?
    /// nil when the plan reports no limits (usage-based workspaces).
    public let usage: Usage?
    /// The server says a limit is blocking use right now.
    public let limitReached: Bool
    public let fetchedAt: Date
}

public enum CodexReadResult: Equatable, Sendable {
    case reading(CodexReading)
    /// No ChatGPT login, or one that has expired or been revoked.
    case signedOut
}

/// Asks Codex itself, through `codex app-server` (JSON-RPC on stdio). Codex
/// reads and refreshes its own token, so the app never touches `auth.json`, and
/// reading limits calls no model.
struct CodexClient {
    let home: URL
    var environment = ProcessInfo.processInfo.environment

    /// Generous: a cold start with a slow network takes several seconds.
    static let timeout: TimeInterval = 20

    /// The account logged in at `codexHome`, or the one in a saved account's own home.
    func read(savedHome: URL? = nil) throws -> CodexReadResult {
        guard let codex = executable() else { throw SwapError("Codex isn't installed") }
        let server = try CodexServer(codex, environment: serverEnvironment(codex, savedHome: savedHome), directory: home)
        defer { server.close() }
        try server.initialize()
        let who = try server.send("account/read", ["refreshToken": false])
        let limits = try server.send("account/rateLimits/read")
        let deadline = Date().addingTimeInterval(Self.timeout)
        return try CodexParser.result(account: server.reply(to: who, by: deadline), limits: server.reply(to: limits, by: deadline), now: Date())
    }

    /// Keys in the environment outrank a home's own login, so a saved account's process gets none.
    func serverEnvironment(_ codex: String, savedHome: URL?) -> [String: String] {
        var env = environment
        // An npm install is a `#!/usr/bin/env node` script with node next to it.
        env["PATH"] = [URL(fileURLWithPath: codex).deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                       env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"].joined(separator: ":")
        if let savedHome {
            env["CODEX_HOME"] = savedHome.path
            for key in ["OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN"] { env[key] = nil }
        }
        return env
    }

    // MARK: Finding codex

    var codexHome: URL {
        if let dir = environment["CODEX_HOME"], !dir.isEmpty { return URL(fileURLWithPath: dir) }
        return home.appendingPathComponent(".codex")
    }

    private static let shellLookup = OSAllocatedUnfairLock<String??>(initialState: nil)

    /// launchd starts the app without Homebrew on its PATH, so the usual places
    /// are tried by name, then a login shell is asked (once per launch).
    func executable() -> String? {
        let fm = FileManager.default
        // Codex creates its home on first run; without one there is nothing to show.
        guard fm.fileExists(atPath: codexHome.path) else { return nil }
        let known = [home.appendingPathComponent(".local/bin/codex").path, "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                     "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"]
        if let path = known.first(where: fm.isExecutableFile) { return path }
        if let cached = Self.shellLookup.withLock({ $0 }) { return cached.flatMap { fm.isExecutableFile(atPath: $0) ? $0 : nil } }
        let out = try? execRun("/bin/zsh", ["-lc", "command -v codex"], timeout: 10).out
        // The profile may print too; the answer is the last line.
        let path = out?.split(whereSeparator: \.isNewline).last.map(String.init)
        let found = path.flatMap { $0.hasPrefix("/") && fm.isExecutableFile(atPath: $0) ? $0 : nil }
        Self.shellLookup.withLock { $0 = .some(found) }
        return found
    }
}

enum CodexParser {
    static func result(account: [String: Any], limits: [String: Any], now: Date) throws -> CodexReadResult {
        let info = (account["result"] as? [String: Any])?["account"] as? [String: Any]
        if account["result"] != nil, info?["type"] as? String != "chatgpt" { return .signedOut }
        // `account/read` also looks up workspaces and can fail alone; the limits are what matters.
        guard let result = limits["result"] as? [String: Any] else {
            let messages = [message(limits), message(account)]
            // "Your access token could not be refreshed… Please log out and sign in again."
            if messages.contains(where: { $0.contains("sign in again") }) { return .signedOut }
            throw SwapError("Codex: \(messages[0])")
        }
        let main = result["rateLimits"] as? [String: Any]
        let plan = planName(info?["planType"] as? String) ?? planName(main?["planType"] as? String)
        return .reading(CodexReading(email: info?["email"] as? String, plan: plan,
                                     usage: UsageParser.usage(stored(result), fetchedAt: now),
                                     limitReached: main?["rateLimitReachedType"] is String, fetchedAt: now))
    }

    private static func message(_ reply: [String: Any]) -> String {
        (reply["error"] as? [String: Any])?["message"] as? String ?? "unexpected answer"
    }

    /// The reply as `UsageParser` takes it. Windows are told apart by length:
    /// `primary` is the 5-hour one on some plans and the week on others.
    static func stored(_ result: [String: Any]) -> [String: Any]? {
        let main = result["rateLimits"] as? [String: Any] ?? [:]
        var out: [String: Any] = [:]
        var scoped: [[String: Any]] = []
        for w in windows(main) {
            switch w.minutes {
            case .some(1...1440) where out["five_hour"] == nil: out["five_hour"] = w.dict
            case .some(10080) where out["seven_day"] == nil: out["seven_day"] = w.dict
            default: scoped.append(named(w, label(w.minutes)))
            }
        }
        // Limits of their own for single models: the fuller window of each.
        let mainID = main["limitId"] as? String ?? "codex"
        let buckets = result["rateLimitsByLimitId"] as? [String: Any] ?? [:]
        for (id, value) in buckets.sorted(by: { $0.key < $1.key }) where id != mainID {
            guard let bucket = value as? [String: Any], let w = windows(bucket).max(by: { $0.pct < $1.pct }) else { continue }
            scoped.append(named(w, bucket["limitName"] as? String ?? id))
        }
        if !scoped.isEmpty { out["scoped"] = scoped }
        return out.isEmpty ? nil : out
    }

    private struct Window {
        let pct: Double
        let minutes: Int?
        let dict: [String: Any]
    }

    private static func windows(_ snapshot: [String: Any]) -> [Window] {
        ["primary", "secondary"].compactMap { key in
            guard let w = snapshot[key] as? [String: Any], let pct = UsageParser.number(w["usedPercent"]) else { return nil }
            var d: [String: Any] = ["pct": pct]
            if let reset = UsageParser.number(w["resetsAt"]) {
                d["resets_at"] = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: reset))
            }
            return Window(pct: pct, minutes: (w["windowDurationMins"] as? NSNumber)?.intValue, dict: d)
        }
    }

    private static func named(_ w: Window, _ name: String) -> [String: Any] {
        w.dict.merging(["name": name]) { $1 }
    }

    private static func label(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "Limit" }
        let days = Int((Double(minutes) / 1440).rounded())
        if (28...31).contains(days) { return "Month" }
        return days >= 1 ? "\(days) days" : "\(max(1, minutes / 60))h"
    }

    static func planName(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw != "unknown" else { return nil }
        switch raw {
        case "prolite": return "Pro Lite"
        case "promax": return "Pro Max"
        case "ent26", "hc_consumption": return "Enterprise"
        case _ where raw.hasPrefix("enterprise"): return "Enterprise"
        case _ where raw.hasPrefix("self_serve_business"): return "Business"
        default: return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
