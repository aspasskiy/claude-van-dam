import AppKit
import SwapCore
import UniformTypeIdentifiers

/// Where to save an account's new login and for which kind of machine; then the login starts.
@MainActor
enum ExportPanel {
    static func run(_ account: Account, _ store: Store) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(AppInfo.name) login \(account.email).json"
        panel.allowedContentTypes = [.json]
        panel.prompt = "Log In and Export"
        panel.message = "You'll log in to \(account.title) once more. The other machine gets that login; this Mac keeps its own."
        let format = NSPopUpButton()
        format.addItems(withTitles: ["\(AppInfo.name) on another Mac", "Claude Code on a Linux server"])
        let row = NSStackView(views: [NSTextField(labelWithString: "For:"), format])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        panel.accessoryView = row
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.exportLogin(account, as: format.indexOfSelectedItem == 1 ? .credentials : .app, to: url)
    }
}
