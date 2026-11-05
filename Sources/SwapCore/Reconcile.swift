import Foundation

/// Claude Code keeps a login in two places that are written separately: the
/// token in the Keychain and `oauthAccount` in ~/.claude.json. A login outside
/// the app, or a running session that keeps rotating the previous account's
/// token, can leave them naming different accounts. The token is what Claude
/// Code actually sends, so when it is a saved account's, ~/.claude.json is
/// brought in line with it.
struct Reconciler {
    let paths: Paths
    var creds: Credentials { Credentials(paths: paths) }

    enum Plan: Equatable {
        case consistent
        /// Can't tell whose token it is.
        case unknown
        /// The token is this saved slot's.
        case adopt(Int)
        /// The token is an account that isn't saved here.
        case foreign(email: String?)
    }

    enum Result: Equatable {
        case consistent, unknown
        case adopted(Int, email: String)
        case foreign(email: String?)
    }

    static func plan(identity: Adder.Identity, owner: TokenOwner, roster: Roster?) -> Plan {
        switch Adder.matches(owner, email: identity.email, organizationUuid: identity.organizationUuid,
                             accountUuid: identity.accountUuid) {
        case true?: return .consistent
        case nil: return .unknown
        case false?: break
        }
        let slot = roster?.sequence.first { n in
            guard let e = roster?.entries[n], e.kind == "oauth" else { return false }
            return Adder.matches(owner, email: e.email, organizationUuid: e.organizationUuid, accountUuid: e.uuid) == true
        }
        return slot.map(Plan.adopt) ?? .foreign(email: owner.email)
    }

    /// Network first, no lock held; the writes happen only if nothing moved meanwhile.
    func reconcile() throws -> Result {
        if let why = paths.unsupportedEnvironment { throw SwapError("Can't fix the login here (\(why)) — unset it and try again") }
        guard let configData = FileManager.default.contents(atPath: paths.globalConfig.path),
              let config = JSONFiles.object(configData), let identity = Adder.identity(in: config),
              case .value(let live) = creds.readLive(), !live.isEmpty,
              !Credentials.isAPIKey(live), !Credentials.isWiped(live), !Credentials.isExpired(live),
              let token = Credentials.accessToken(live), !token.isEmpty,
              let owner = Adder.fetchProfile(token) else { return .unknown }
        let roster = try Roster.load(paths)
        let n: Int
        switch Self.plan(identity: identity, owner: owner, roster: roster) {
        case .consistent: return .consistent
        case .unknown: return .unknown
        case .foreign(let email): return .foreign(email: email)
        case .adopt(let slot): n = slot
        }
        guard let e = roster?.entries[n],
              let slotData = FileManager.default.contents(atPath: paths.slotConfig(n, e.email).path),
              let oauth = JSONFiles.object(slotData)?["oauthAccount"] as? [String: Any] else {
            return .foreign(email: owner.email) // saved, but without a profile to put back
        }

        // Same order as a switch: consume → .lock → Claude Code's config lock.
        let consume = try FileLock(TokenRefresher.consumeLockURL(paths, n), timeout: 15)
        defer { consume.release() }
        let lock = try FileLock(paths.globalLock)
        defer { lock.release() }
        let configLock = try DirLock(paths.configLock, staleness: 10)
        defer { configLock.release() }

        guard case .value(let liveNow) = creds.readLive(), Credentials.fingerprint(liveNow) == Credentials.fingerprint(live),
              let configNowData = FileManager.default.contents(atPath: paths.globalConfig.path),
              var configNow = JSONFiles.object(configNowData), Adder.identity(in: configNow) == identity,
              let rosterNow = try Roster.load(paths), rosterNow.entries[n]?.email == e.email else { return .unknown }

        // Only ever forward: the plaintext-file fallback may hold a consumed predecessor.
        switch creds.readSlot(n, e.email) {
        case .unavailable(let why): throw SwapError("Can't read the backup of account \(n): \(why)")
        case .value(let stored) where stored == liveNow: break
        case .value(let stored) where UsageFetcher.expiresAt(stored) >= UsageFetcher.expiresAt(liveNow): break
        default: try creds.writeSlot(n, e.email, liveNow)
        }
        configNow["oauthAccount"] = oauth
        try JSONFiles.atomicWrite(try JSONFiles.serialize(configNow), to: paths.globalConfig)
        try rosterNow.writeActive(n, paths: paths)
        configLock.release()
        lock.release()
        consume.release()

        // Its row may carry a dead mark or a backoff from the old token: poll it afresh.
        Adder(paths: paths).clearDeadToken(n, email: e.email, organizationUuid: e.organizationUuid)
        return .adopted(n, email: e.email)
    }
}
