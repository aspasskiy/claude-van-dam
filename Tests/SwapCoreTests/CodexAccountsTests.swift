import XCTest
@testable import SwapCore

final class CodexAccountsTests: XCTestCase {
    private var dir: URL!
    private var accounts: CodexAccounts!
    private var live: URL { accounts.codexHome.appendingPathComponent("auth.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-accounts-\(UUID().uuidString)")
        accounts = CodexAccounts(codexHome: dir.appendingPathComponent("codex"), root: dir.appendingPathComponent("saved"))
        try FileManager.default.createDirectory(at: accounts.codexHome, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func auth(_ who: String, token: String = "1", workspace: String? = nil) -> Data {
        let claims = #"{"email":"\#(who)@example.com","https://api.openai.com/auth":{"chatgpt_user_id":"u-\#(who)","chatgpt_plan_type":"plus"}}"#
        let jwt = "h." + Data(claims.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") + ".s"
        return Data(#"{"auth_mode":"chatgpt","OPENAI_API_KEY":null,"future":{"x":1},"tokens":{"id_token":"\#(jwt)","access_token":"a","refresh_token":"\#(who)-\#(token)","account_id":"\#(workspace ?? "w-" + who)"}}"#.utf8)
    }

    private func read(_ url: URL) -> Data? { FileManager.default.contents(atPath: url.path) }
    private func saved(_ n: Int) -> Data? { read(accounts.savedHome(n).appendingPathComponent("auth.json")) }
    private func mode(_ url: URL) throws -> Int { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) }
    private func list() throws -> [CodexAccount] {
        guard case .accounts(let a) = try accounts.state() else { return [] }
        return a
    }

    @discardableResult
    private func logIn(_ data: Data) throws -> CodexLoginResult {
        let home = try accounts.createLoginHome()
        try data.write(to: home.appendingPathComponent("auth.json"))
        return try accounts.adopt(loginHome: home)
    }

    func testAddingASecondAccountLeavesTheLiveLoginAlone() throws {
        try auth("one").write(to: live)
        let r = try logIn(auth("two"))
        XCTAssertEqual(r.number, 2)
        XCTAssertTrue(r.created)
        XCTAssertFalse(r.active)
        XCTAssertEqual(read(live), auth("one"))
        XCTAssertEqual(saved(1), auth("one"))
        XCTAssertEqual(try list().map(\.email), ["one@example.com", "two@example.com"])
        XCTAssertEqual(try list().map(\.active), [true, false])
        XCTAssertEqual(try mode(accounts.savedHome(2).appendingPathComponent("auth.json")), 0o600)
        XCTAssertEqual(try mode(accounts.savedHome(2)), 0o700)
    }

    func testSwitchKeepsTheLatestTokenOfTheDepartingAccount() throws {
        try auth("one").write(to: live)
        try logIn(auth("two"))
        try auth("one", token: "2").write(to: live) // Codex renewed it
        XCTAssertEqual(try accounts.activate(2).accountID, "w-two")
        XCTAssertEqual(read(live), auth("two"))
        XCTAssertEqual(saved(1), auth("one", token: "2"))
        XCTAssertEqual(try mode(live), 0o600)
        _ = try accounts.activate(1)
        XCTAssertEqual(read(live), auth("one", token: "2"))
    }

    func testSwitchSavesALoginMadeOutsideTheApp() throws {
        try auth("one").write(to: live)
        try logIn(auth("two"))
        try auth("three").write(to: live)
        XCTAssertNil(try list().first?.number)
        _ = try accounts.activate(2)
        XCTAssertEqual(saved(3), auth("three"))
        XCTAssertEqual(try list().count, 3)
    }

    func testSwitchWorksWhenCodexIsSignedOut() throws {
        try auth("one").write(to: live)
        try logIn(auth("two"))
        try FileManager.default.removeItem(at: live)
        _ = try accounts.activate(1)
        XCTAssertEqual(read(live), auth("one"))
    }

    func testAPIKeyAndKeychainLoginsAreNeverReplaced() throws {
        try auth("one").write(to: live)
        try logIn(auth("two"))
        let key = Data(#"{"auth_mode":"apikey","OPENAI_API_KEY":"sk-x"}"#.utf8)
        try key.write(to: live)
        XCTAssertEqual(try accounts.state(), .unavailable)
        XCTAssertThrowsError(try accounts.activate(1))
        XCTAssertEqual(read(live), key)

        // A ChatGPT login whose owner can't be told.
        let unknown = Data(#"{"auth_mode":"chatgpt","tokens":{"id_token":"x","refresh_token":"r","account_id":"w"}}"#.utf8)
        try unknown.write(to: live)
        XCTAssertThrowsError(try accounts.activate(1))
        XCTAssertEqual(read(live), unknown)

        try auth("one").write(to: live)
        try Data("model = \"x\"\ncli_auth_credentials_store = \"keyring\"\n".utf8).write(to: accounts.codexHome.appendingPathComponent("config.toml"))
        XCTAssertEqual(try accounts.state(), .readOnly)
        XCTAssertThrowsError(try accounts.activate(2))
        XCTAssertEqual(read(live), auth("one"))
    }

    func testCodexsOwnSecondAccountIsNotDropped() throws {
        try auth("one").write(to: live)
        try logIn(auth("two"))
        var root = try XCTUnwrap(JSONFiles.object(auth("one")))
        root["other_sessions"] = [["x": 1]]
        let both = try JSONFiles.serialize(root)
        try both.write(to: live)
        XCTAssertThrowsError(try accounts.activate(2))
        XCTAssertEqual(read(live), both)
    }

    func testLoggingInAgainToTheActiveAccountReachesCodex() throws {
        try auth("one").write(to: live)
        try logIn(auth("two"))
        let r = try logIn(auth("one", token: "9"))
        XCTAssertFalse(r.created)
        XCTAssertTrue(r.active)
        XCTAssertEqual(read(live), auth("one", token: "9"))
        XCTAssertEqual(saved(1), auth("one", token: "9"))
    }

    func testSameWorkspaceOtherPersonIsAnotherAccount() throws {
        try auth("one", workspace: "team").write(to: live)
        try logIn(auth("two", workspace: "team"))
        XCTAssertEqual(try list().count, 2)
    }

    func testActiveAccountsSavedHomeIsOffLimits() throws {
        try auth("one").write(to: live)
        try logIn(auth("two"))
        XCTAssertThrowsError(try accounts.withSavedHome(1) { _ in })
        XCTAssertEqual(try accounts.withSavedHome(2) { $0 }, accounts.savedHome(2))
        XCTAssertThrowsError(try accounts.remove(1))
        try accounts.remove(2)
        XCTAssertEqual(try list().map(\.number), [1])
        XCTAssertNil(saved(2))
    }

    func testBackupFollowsRenewalsOfAKnownAccountOnly() throws {
        try auth("one").write(to: live)
        try accounts.backUpLive()
        XCTAssertFalse(FileManager.default.fileExists(atPath: accounts.root.path))
        try logIn(auth("two"))
        try auth("one", token: "2").write(to: live)
        try accounts.backUpLive()
        XCTAssertEqual(saved(1), auth("one", token: "2"))
    }

    func testUnreadableRosterIsAnErrorNotAnEmptyOne() throws {
        try auth("one").write(to: live)
        try logIn(auth("two"))
        let file = accounts.root.appendingPathComponent("accounts.json")
        try Data("{".utf8).write(to: file)
        XCTAssertThrowsError(try accounts.state())
        XCTAssertThrowsError(try accounts.activate(2))
        XCTAssertEqual(read(file), Data("{".utf8))
    }

    func testSymlinkedAuthFileStaysALink() throws {
        let real = dir.appendingPathComponent("elsewhere.json")
        try auth("one").write(to: real)
        try FileManager.default.createSymbolicLink(at: live, withDestinationURL: real)
        try logIn(auth("two"))
        _ = try accounts.activate(2)
        XCTAssertEqual(read(real), auth("two"))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: live.path))
    }
}
