import XCTest
@testable import SwapCore

final class CodexTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_890_000)

    private func json(_ s: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any]
    }

    private let pro = #"{"id":2,"result":{"account":{"type":"chatgpt","email":"a@example.com","planType":"pro"},"requiresOpenaiAuth":true}}"#

    private func account(_ limits: String, who: String? = nil) throws -> CodexReading? {
        guard case .reading(let a) = try CodexParser.result(account: json(who ?? pro), limits: json(limits), now: now) else { return nil }
        return a
    }

    /// As 0.179 answers for a Pro account: the week is `primary` and there is nothing else.
    func testWeekInThePrimarySlotIsTheWeek() throws {
        let main = #"{"limitId":"codex","limitName":null,"primary":{"usedPercent":41,"windowDurationMins":10080,"resetsAt":1798235046},"secondary":null,"planType":"pro","rateLimitReachedType":null}"#
        let a = try account(#"{"id":3,"result":{"rateLimits":\#(main),"rateLimitsByLimitId":{"codex":\#(main)}}}"#)
        XCTAssertEqual(a?.email, "a@example.com")
        XCTAssertEqual(a?.plan, "Pro")
        XCTAssertNil(a?.usage?.fiveHour)
        XCTAssertEqual(a?.usage?.sevenDay?.pct, 41)
        XCTAssertEqual(a?.usage?.sevenDay?.resetsAt, Date(timeIntervalSince1970: 1_798_235_046))
        XCTAssertNotNil(a?.usage?.sevenDay?.expectedPct)
        XCTAssertEqual(a?.usage?.scoped, [])
        XCTAssertEqual(a?.limitReached, false)
    }

    func testSessionAndWeek() throws {
        let a = try account(#"""
        {"id":3,"result":{"rateLimits":{"limitId":"codex","rateLimitReachedType":"rate_limit_reached",
          "primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1797900000},
          "secondary":{"usedPercent":20,"windowDurationMins":10080,"resetsAt":1798235046}}}}
        """#)
        XCTAssertEqual(a?.usage?.fiveHour?.pct, 100)
        XCTAssertEqual(a?.usage?.sevenDay?.pct, 20)
        XCTAssertEqual(a?.limitReached, true)
    }

    func testOtherLengthsAndModelLimitsKeepTheirNames() throws {
        let a = try account(#"""
        {"id":3,"result":{"rateLimits":{"limitId":"codex",
            "primary":{"usedPercent":7,"windowDurationMins":43200,"resetsAt":1798235046},
            "secondary":{"usedPercent":9,"windowDurationMins":null,"resetsAt":null}},
          "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":7}},
            "spark":{"limitId":"spark","limitName":"Spark","primary":{"usedPercent":3,"windowDurationMins":300},
                     "secondary":{"usedPercent":55,"windowDurationMins":10080}}}}}
        """#)
        XCTAssertNil(a?.usage?.fiveHour)
        XCTAssertNil(a?.usage?.sevenDay)
        XCTAssertEqual(a?.usage?.scoped.map(\.name), ["Month", "Limit", "Spark"])
        XCTAssertEqual(a?.usage?.scoped.map(\.pct), [7, 9, 55])
    }

    func testPlanWithoutLimits() throws {
        let a = try account(#"{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":null,"secondary":null}}}"#)
        XCTAssertNotNil(a)
        XCTAssertNil(a?.usage)
    }

    func testSignedOutAndAPIKeyHaveNoAccount() throws {
        let refused = #"{"id":3,"error":{"code":-32600,"message":"codex account authentication required to read rate limits"}}"#
        XCTAssertNil(try account(refused, who: #"{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}"#))
        XCTAssertNil(try account(refused, who: #"{"id":2,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}"#))
    }

    func testFailedLimitsReadIsAnErrorNotZeroUsage() {
        XCTAssertThrowsError(try account(#"{"id":3,"error":{"code":-32603,"message":"offline"}}"#)) {
            XCTAssertEqual($0.localizedDescription, "Codex: offline")
        }
    }

    func testRevokedLoginIsSignedOut() throws {
        let why = "Your access token could not be refreshed because your refresh token was revoked. Please log out and sign in again."
        XCTAssertNil(try account(#"{"id":3,"error":{"message":"\#(why)"}}"#, who: #"{"id":2,"error":{"message":"\#(why)"}}"#))
    }

    func testLimitsCountWhenOnlyTheAccountReadFails() throws {
        let a = try account(#"{"id":3,"result":{"rateLimits":{"planType":"plus","primary":{"usedPercent":5,"windowDurationMins":300}}}}"#,
                            who: #"{"id":2,"error":{"message":"workspace routing discovery failed"}}"#)
        XCTAssertEqual(a?.plan, "Plus")
        XCTAssertEqual(a?.usage?.fiveHour?.pct, 5)
    }

    func testPlanNames() {
        XCTAssertEqual(CodexParser.planName("plus"), "Plus")
        XCTAssertEqual(CodexParser.planName("promax"), "Pro Max")
        XCTAssertEqual(CodexParser.planName("self_serve_business_usage_based"), "Business")
        XCTAssertEqual(CodexParser.planName("edu_plus"), "Edu Plus")
        XCTAssertNil(CodexParser.planName("unknown"))
    }

    // MARK: Talking to the server

    /// Runs a shell script in codex's place and asks it two things.
    private func exchange(_ script: String, timeout: TimeInterval = 5) throws -> [[String: Any]] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("codex")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: fake)
        chmod(fake.path, 0o700)
        let server = try CodexServer(fake.path, environment: ["PATH": "/usr/bin:/bin"], directory: dir)
        defer { server.close() }
        try server.initialize()
        let a = try server.send("a"), b = try server.send("b")
        let deadline = Date().addingTimeInterval(timeout)
        return try [server.reply(to: a, by: deadline), server.reply(to: b, by: deadline), server.notification("account/updated", by: deadline)]
    }

    func testRepliesInAnyOrderAmongOtherMessages() throws {
        let r = try exchange(#"""
        [ "$*" = "app-server --stdio --disable plugins" ] || exit 1
        read a; read b; read c; read d
        echo '{"id":1,"result":{}}'; echo '{"method":"account/updated","params":{"n":1}}'; echo '{"id":2,"method":"server/request"}'
        printf '{"id":3,"result":'; sleep 0.1; echo '{"n":3}}'; echo '{"id":2,"result":{"n":2}}'; cat >/dev/null
        """#)
        XCTAssertEqual((r[0]["result"] as? [String: Int])?["n"], 2)
        XCTAssertEqual((r[1]["result"] as? [String: Int])?["n"], 3)
        XCTAssertEqual((r[2]["params"] as? [String: Int])?["n"], 1)
    }

    func testServerThatQuitsFailsAtOnce() {
        let start = Date()
        XCTAssertThrowsError(try exchange("exit 1"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testSilentServerTimesOutAndIsStopped() throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("codex-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        XCTAssertThrowsError(try exchange("echo $$ > '\(pidFile.path)'; exec sleep 60", timeout: 0.5))
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        usleep(200_000)
        XCTAssertNotEqual(kill(pid, 0), 0)
    }

    func testNoCodexHomeMeansNotInstalled() {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertNil(CodexClient(home: nowhere, environment: [:]).executable())
    }

    func testSavedAccountsProcessGetsItsHomeAndNoKeys() {
        let client = CodexClient(home: URL(fileURLWithPath: "/h"), environment: ["OPENAI_API_KEY": "k", "CODEX_ACCESS_TOKEN": "t", "CODEX_HOME": "/other"])
        let env = client.serverEnvironment("/x/codex", savedHome: URL(fileURLWithPath: "/saved"))
        XCTAssertEqual(env["CODEX_HOME"], "/saved")
        XCTAssertNil(env["OPENAI_API_KEY"])
        XCTAssertNil(env["CODEX_ACCESS_TOKEN"])
        XCTAssertEqual(client.serverEnvironment("/x/codex", savedHome: nil)["OPENAI_API_KEY"], "k")
    }
}
