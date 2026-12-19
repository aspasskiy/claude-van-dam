import Foundation

/// Made-up accounts for screenshots (`--demo`): no Keychain, files or network.
public enum Demo {
    public static func snapshot(now: Date = Date()) -> Snapshot {
        func window(_ pct: Double, resetsIn hours: Double, name: String? = nil) -> UsageWindow {
            UsageWindow(name: name, pct: pct, resetsAt: now.addingTimeInterval(hours * 3600),
                        expectedPct: nil, aheadOfPace: nil, projectedExhaustionAt: nil, willLastToReset: nil)
        }
        func usage(_ five: Double?, _ fiveIn: Double, _ week: Double, _ weekIn: Double) -> Usage {
            Usage(fiveHour: five.map { window($0, resetsIn: fiveIn) }, sevenDay: window(week, resetsIn: weekIn),
                  scoped: [], spend: nil, sessionUnlimited: five == nil)
        }
        func account(_ n: Int, _ email: String, active: Bool = false, _ u: Usage?, plan: String,
                     status: UsageStatus = .ok, disabled: Bool = false) -> Account {
            Account(number: n, email: email, organizationName: "", organizationUuid: "demo-\(n)", alias: nil,
                    disabled: disabled, active: active, status: status, usage: u, lastGoodUsage: u,
                    fetchedAt: now.addingTimeInterval(-90), plan: plan)
        }
        return Snapshot(accounts: [
            account(1, "work@example.com", active: true, usage(62, 2.3, 71, 52), plan: "Max"),
            account(2, "personal@example.com", usage(nil, 0, 34, 101), plan: "Ultra"),
            account(3, "side@example.com", usage(100, 1.2, 88, 19), plan: "Pro"),
        ])
    }

    public static func codex(now: Date = Date()) -> (accounts: [CodexAccount], readings: [String: CodexReading]) {
        func window(_ pct: Double, resetsIn hours: Double) -> UsageWindow {
            UsageWindow(name: nil, pct: pct, resetsAt: now.addingTimeInterval(hours * 3600),
                        expectedPct: nil, aheadOfPace: nil, projectedExhaustionAt: nil, willLastToReset: nil)
        }
        func reading(_ email: String, _ plan: String, _ five: UsageWindow?, _ seven: UsageWindow) -> CodexReading {
            CodexReading(email: email, plan: plan, usage: Usage(fiveHour: five, sevenDay: seven, scoped: [], spend: nil),
                         limitReached: false, fetchedAt: now.addingTimeInterval(-90))
        }
        return ([CodexAccount(id: "1", number: 1, email: "work@example.com", plan: "Plus", active: true),
                 CodexAccount(id: "2", number: 2, email: "personal@example.com", plan: "Pro", active: false)],
                ["1": reading("work@example.com", "Plus", window(18, resetsIn: 3.4), window(46, resetsIn: 78)),
                 "2": reading("personal@example.com", "Pro", nil, window(7, resetsIn: 120))])
    }
}
