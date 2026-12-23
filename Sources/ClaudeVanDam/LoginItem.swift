import AppKit
import ServiceManagement

/// Launch at Login through the system's login items. They open the app the way Finder does,
/// so a copy Gatekeeper hasn't cleared yet asks once instead of being killed.
@MainActor
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
            // Switched off in System Settings before: only the user can allow it again.
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            if isEnabled { removeLegacyAgents() }
        } else {
            try SMAppService.mainApp.unregister()
            removeLegacyAgents()
        }
    }

    // MARK: Up to 1.2.0 it was a LaunchAgent

    /// Those agents ran the binary directly and restarted it whenever it was killed: after an update,
    /// Gatekeeper blocked it every 10 seconds. The first label is this app's, the rest its older names'.
    private static let legacyLabels = ["site.spasskiy.claude-van-dam", "site.spasskiy.claude-monet", "site.spasskiy.csbar"]

    private static var legacyAgents: [URL] {
        let agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        return legacyLabels.map { agents.appendingPathComponent("\($0).plist") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Turns an old agent into a login item. The agent stays until the login item is really on,
    /// so the setting can't get lost.
    static func migrate() {
        // Only the installed copy: a build elsewhere would register itself.
        guard !legacyAgents.isEmpty,
              Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == "Applications" else { return }
        if !isEnabled {
            do { try SMAppService.mainApp.register() } catch { NSLog("login item: %@", error.localizedDescription) }
        }
        if isEnabled { removeLegacyAgents() }
    }

    /// Files only: launchd may be running this very process as the agent, and unloading would kill it.
    private static func removeLegacyAgents() {
        for url in legacyAgents { try? FileManager.default.removeItem(at: url) }
    }
}
