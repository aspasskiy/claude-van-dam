import Foundation

/// A login made only to be handed to another machine. The CLI runs with a throwaway CLAUDE_CONFIG_DIR,
/// so Claude Code's own login and the saved ones aren't touched, and the machine gets a token
/// of its own: a copy of ours would sign one of the two out at the next refresh.
public struct SeparateLogin: Sendable {
    public enum Format: Sendable {
        /// For Import in this app on another Mac.
        case app
        /// Claude Code's own `~/.claude/.credentials.json`, for a Linux server.
        case credentials
    }

    /// The CLAUDE_CONFIG_DIR to log in with. The Keychain name depends on this exact text.
    public let configDir: URL

    public init() throws {
        configDir = FileManager.default.temporaryDirectory.appendingPathComponent("claude-van-dam-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// With CLAUDE_CONFIG_DIR set, Claude Code adds a hash of it to the Keychain item's name.
    var service: String { Self.service(configDir: configDir.path) }
    static func service(configDir: String) -> String { "\(Paths.liveService)-\(JSONFiles.sha256Hex(configDir).prefix(8))" }

    /// Writes the finished login to `url`, readable only by the user. Throws if it's another account's.
    public func save(_ account: Account, as format: Format, to url: URL) throws {
        let credential: String
        switch Keychain.read(service: service, account: Keychain.accountName) {
        case .value(let v) where !v.isEmpty: credential = v
        case .unavailable: throw SwapError("Keychain is unavailable — unlock it and try again")
        default:
            guard let data = FileManager.default.contents(atPath: configDir.appendingPathComponent(".credentials.json").path) else {
                throw SwapError("The login finished, but Claude Code didn't save it where expected")
            }
            credential = String(decoding: data, as: UTF8.self)
        }
        let config = FileManager.default.contents(atPath: configDir.appendingPathComponent(".claude.json").path).flatMap(JSONFiles.object)
        let data = try Self.file(credential: credential, config: config ?? [:], email: account.email,
                                 organizationUuid: account.organizationUuid, alias: account.alias, format: format)
        try JSONFiles.atomicWrite(data, to: url)
        chmod(url.path, 0o600)
    }

    /// Deletes this Mac's copy without logging out, which would end the exported login too.
    public func discard() {
        try? Keychain.delete(service: service, account: Keychain.accountName)
        try? FileManager.default.removeItem(at: configDir)
    }

    static func file(credential: String, config: [String: Any], email: String, organizationUuid: String,
                     alias: String?, format: Format) throws -> Data {
        guard let oauth = Credentials.oauthObject(credential), !Credentials.isWiped(credential),
              let profile = config["oauthAccount"] as? [String: Any], let identity = Adder.identity(in: config) else {
            throw SwapError("The new login is incomplete — nothing was exported")
        }
        guard identity.email.caseInsensitiveCompare(email) == .orderedSame else {
            throw SwapError("You logged in as \(identity.email), not \(email) — nothing was exported")
        }
        guard identity.organizationUuid == organizationUuid else {
            throw SwapError("You logged in to another organization of \(email) — nothing was exported")
        }
        // Only the login: the item can also hold this Mac's MCP tokens.
        let login: [String: Any] = ["claudeAiOauth": oauth]
        guard format == .app else { return try JSONFiles.serialize(login) }
        var entry: [String: Any] = [
            "number": 1,
            "email": identity.email,
            "uuid": identity.accountUuid,
            "organizationUuid": identity.organizationUuid,
            "organizationName": identity.organizationName,
            "added": ISODate.nowUTC(),
            "config": ["oauthAccount": profile],
            "credentials": login,
        ]
        if let alias { entry["alias"] = alias }
        return try JSONFiles.serialize([
            "version": Transfer.formatVersion,
            "exportedAt": ISODate.nowUTC(),
            "exportedFrom": "macos",
            "swapVersion": "\(AppInfo.slug)-\(AppInfo.version)",
            "encrypted": false,
            "activeAccountNumber": NSNull(),
            "accounts": [entry],
        ] as [String: Any])
    }
}
