import Foundation
import SwapCore

// Terminal harness for SwapCore; run without arguments for the command list.
let service = SwapService()
let args = Array(CommandLine.arguments.dropFirst())
let usage = """
usage: claude-van-dam-cli <command>
  list                 accounts with cached usage (no network)
  refresh              fetch due usage, then list
  add                  save the login Claude Code has now
  switch <n>           make account n Claude Code's login
  rotate               switch to the next account
  best                 switch to the account with the most headroom
  auto [--threshold N] [--go]
                       what auto-switch would do now; --go actually switches
  remove <n>           delete account n's saved login
  export <file>        write every account (with its login) to a file
  import <file>        add accounts from an export
  codex                Codex's accounts and limits, asked of the codex CLI
  codex add            log in to another ChatGPT account: prints the page to open
  codex switch <n>     make saved Codex account n the one Codex uses
  codex remove <n>     delete saved Codex account n's login
"""

func codex(_ args: [String]) throws {
    func show(_ name: String, _ result: Result<CodexReadResult, Error>) {
        switch result {
        case .success(.reading(let r)):
            print("\(name)  \(r.email ?? "-")  plan=\(r.plan ?? "-")  5h \(pct(r.usage?.fiveHour))  7d \(pct(r.usage?.sevenDay))  limitReached=\(r.limitReached)")
            for w in r.usage?.scoped ?? [] { print("    \(w.name ?? "-") \(pct(w))") }
        case .success(.signedOut): print("\(name)  signed out")
        case .failure(let e): print("\(name)  \(e.localizedDescription)")
        }
    }
    func sync(_ account: String) throws {
        print(try service.syncCodexDaemon(to: account) ? "Codex's background server follows" : "Codex's background server is busy on the previous account")
    }
    switch args.first {
    case nil:
        switch try service.codex() {
        case .unavailable: print("no codex here, or it has no ChatGPT login")
        case .readOnly: show("*", Result { try service.readCodex() })
        case .accounts(let list):
            if list.isEmpty { print("codex isn't logged in") }
            for a in list { show((a.active ? "*" : " ") + (a.number.map(String.init) ?? "-"), Result { try service.readCodex(a.active ? nil : a.number) }) }
        }
    case "add":
        let login = try service.startCodexLogin()
        print("open \(login.url.absoluteString)")
        let r = try login.finish()
        print("\(r.created ? "added" : "logged in again:") \(r.number) \(r.email ?? "-")\(r.active ? " (active)" : "")")
        if r.active { try sync(r.accountID) }
    case "switch" where args.count == 2 && Int(args[1]) != nil:
        let account = try service.switchCodex(to: Int(args[1])!)
        print("switched")
        try sync(account)
    case "remove" where args.count == 2 && Int(args[1]) != nil:
        try service.removeCodex(Int(args[1])!)
        print("removed")
    default: print(usage)
    }
}

func pct(_ w: UsageWindow?) -> String { w.map { "\(Int($0.pct.rounded()))%" } ?? "—" }

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(2)
}

func slot(_ i: Int) -> Int {
    guard args.count > i, let n = Int(args[i]) else { fail(usage) }
    return n
}

func file(_ i: Int) -> URL {
    guard args.count > i else { fail(usage) }
    return URL(fileURLWithPath: args[i])
}

do {
    switch args.first ?? "list" {
    case "list", "refresh":
        let snap = args.first == "refresh" ? try service.refresh() : try service.snapshot()
        for a in snap.accounts {
            let u = a.displayUsage
            let age = a.fetchedAt.map { "\(Int(Date().timeIntervalSince($0)))s" } ?? "-"
            let five = u?.sessionUnlimited == true ? "none" : pct(u?.fiveHour)
            print("\(a.active ? "*" : " ") \(a.number) \(a.email)  plan=\(a.plan ?? "-")  5h \(five)  7d \(pct(u?.sevenDay))  status=\(a.status.rawValue) stale=\(a.isStale) age=\(age)")
            if let w = u?.sevenDay {
                print("    7d expected=\(w.expectedPct.map { "\($0)" } ?? "-") ahead=\(w.aheadOfPace.map { "\($0)" } ?? "-") willLast=\(w.willLastToReset.map { "\($0)" } ?? "-") exhaust=\(w.projectedExhaustionAt.map { ISO8601DateFormatter().string(from: $0) } ?? "-")")
            }
        }
    case "switch":
        let r = try service.switchTo(slot(1))
        print("switched=\(r.switched) from=\(r.from.map(String.init) ?? "-") to=\(r.to.map(String.init) ?? "-") reason=\(r.reason)")
    case "export":
        print("exported \(try service.exportAccounts(to: file(1)))")
    case "import":
        let r = try service.importAccounts(from: file(1))
        print("imported=\(r.imported) replaced=\(r.replaced) skipped=\(r.skipped) liveReplaced=\(r.liveReplaced)")
    case "remove":
        print("removed \(try service.removeAccount(slot(1)))")
    case "auto":
        var policy = AutoSwitch.Policy()
        if let i = args.firstIndex(of: "--threshold"), i + 1 < args.count, let v = Double(args[i + 1]) { policy.threshold = v }
        let r = try service.autoSwitch(AutoSwitchSession(), policy: policy, dryRun: !args.contains("--go"))
        print("decision=\(r.decision) burnRate=\(String(format: "%.4f", r.burnRate))%/s switched=\(r.switched) failure=\(r.failure ?? "-")")
    case "add":
        let r = try service.addCurrent()
        print("slot=\(r.number) email=\(r.email) created=\(r.created) credentialChanged=\(r.credentialChanged) fixedMismatch=\(r.fixedMismatch)")
    case "rotate":
        let r = try service.rotate()
        print("switched=\(r.switched) to=\(r.to.map(String.init) ?? "-") reason=\(r.reason)")
    case "best":
        let r = try service.best()
        print("switched=\(r.switched) to=\(r.to.map(String.init) ?? "-") reason=\(r.reason)")
    case "codex":
        try codex(Array(CommandLine.arguments.dropFirst(2)))
    case "help", "-h", "--help":
        print(usage)
    default:
        fail(usage)
    }
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
