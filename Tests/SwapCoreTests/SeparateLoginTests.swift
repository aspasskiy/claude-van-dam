import XCTest
@testable import SwapCore

final class SeparateLoginTests: XCTestCase {
    let credential = #"{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":4102444800000},"mcpOAuth":{"x":"secret"}}"#
    let config: [String: Any] = ["oauthAccount": ["emailAddress": "me@example.com", "organizationUuid": "O", "accountUuid": "U",
                                                  "organizationName": "Org"], "projects": ["/private": [:]]]

    func file(_ format: SeparateLogin.Format, email: String = "me@example.com", org: String = "O", credential: String? = nil) throws -> [String: Any] {
        let data = try SeparateLogin.file(credential: credential ?? self.credential, config: config, email: email,
                                          organizationUuid: org, alias: "work", format: format)
        return try XCTUnwrap(JSONFiles.object(data))
    }

    /// Checked against Claude Code 2.1.357, which finds an item under this name.
    func testKeychainNameOfAConfigDir() {
        XCTAssertEqual(SeparateLogin.service(configDir: "/tmp/x"), "Claude Code-credentials-" + JSONFiles.sha256Hex("/tmp/x").prefix(8))
    }

    func testAppFileHoldsOneAccountAndNoMCPTokens() throws {
        let root = try file(.app)
        XCTAssertEqual((root["version"] as? NSNumber)?.intValue, Transfer.formatVersion)
        let accounts = try XCTUnwrap(root["accounts"] as? [[String: Any]])
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts[0]["email"] as? String, "me@example.com")
        XCTAssertEqual(accounts[0]["alias"] as? String, "work")
        XCTAssertEqual((accounts[0]["credentials"] as? [String: Any])?.keys.sorted(), ["claudeAiOauth"])
        XCTAssertEqual((accounts[0]["config"] as? [String: Any])?.keys.sorted(), ["oauthAccount"])
    }

    func testCredentialsFileIsOnlyTheLogin() throws {
        XCTAssertEqual(try file(.credentials).keys.sorted(), ["claudeAiOauth"])
    }

    func testAnotherAccountOrOrganizationIsRefused() {
        XCTAssertThrowsError(try file(.app, email: "you@example.com"))
        XCTAssertThrowsError(try file(.app, org: "O2"))
    }

    func testAnUnfinishedLoginIsRefused() {
        XCTAssertThrowsError(try file(.app, credential: #"{"claudeAiOauth":{"accessToken":"","refreshToken":""}}"#))
        XCTAssertThrowsError(try file(.credentials, credential: "{}"))
    }
}
