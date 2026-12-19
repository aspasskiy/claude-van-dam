import Foundation

/// One `codex app-server` child, spoken to in JSON-RPC on stdio.
final class CodexServer: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let exited = DispatchSemaphore(value: 0)
    private let inbox = RPCInbox()
    private let lock = NSLock()
    private var nextID = 0
    private var closed = false

    init(_ path: String, environment: [String: String], directory: URL) throws {
        process.executableURL = URL(fileURLWithPath: path)
        // With plugins on, every start also syncs their marketplaces (git, over the
        // network) and logs it. The flag holds for this process only.
        process.arguments = ["app-server", "--stdio", "--disable", "plugins"]
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exited = exited, inbox = inbox
        process.terminationHandler = { _ in exited.signal() }
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            inbox.receive(chunk)
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw SwapError("Couldn't start Codex: \(error.localizedDescription)")
        }
        // A server that died at once must fail the write, not kill the app with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    deinit { close() }

    func initialize() throws {
        try send("initialize", CodexRPC.hello)
        try write(["method": "initialized"])
    }

    /// Doesn't wait; pass the id to `reply`. The server quits at EOF, answered or
    /// not, so stdin stays open until `close`.
    @discardableResult
    func send(_ method: String, _ params: [String: Any]? = nil) throws -> Int {
        let id = lock.withLock { nextID += 1; return nextID }
        try write(CodexRPC.request(id, method, params))
        return id
    }

    private func write(_ message: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
        line.append(0x0A)
        do { try input.fileHandleForWriting.write(contentsOf: line) } catch { throw SwapError("Codex quit before answering") }
    }

    func reply(to id: Int, by deadline: Date) throws -> [String: Any] { try wait(by: deadline) { $0.reply(id) } }
    func notification(_ method: String, by deadline: Date) throws -> [String: Any] { try wait(by: deadline) { $0.notification(method) } }

    private func wait(by deadline: Date, _ find: (RPCInbox) -> [String: Any]?) throws -> [String: Any] {
        switch inbox.wait(until: deadline, find) {
        case .found(let m): return m
        case .ended: throw SwapError("Codex quit before answering")
        case .timedOut: throw SwapError("Codex didn't answer in time")
        }
    }

    /// EOF is the clean way out; a stuck server is stopped, so none pile up. Any thread, any number of times.
    func close() {
        guard lock.withLock({ defer { closed = true }; return !closed }) else { return }
        try? input.fileHandleForWriting.close()
        if exited.wait(timeout: .now() + 3) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        }
        output.fileHandleForReading.readabilityHandler = nil
        inbox.receive(Data())
    }
}

enum CodexRPC {
    static var hello: [String: Any] {
        ["clientInfo": ["name": AppInfo.slug, "title": AppInfo.name, "version": AppInfo.version]]
    }

    static func request(_ id: Int, _ method: String, _ params: [String: Any]?) -> [String: Any] {
        var r: [String: Any] = ["id": id, "method": method]
        if let params { r["params"] = params }
        return r
    }
}

/// Newline-delimited JSON-RPC messages from the server, kept until asked for.
final class RPCInbox: @unchecked Sendable {
    enum Wait { case found([String: Any]), ended, timedOut }

    private let condition = NSCondition()
    private var buffer = Data()
    private var replies: [Int: [String: Any]] = [:]
    private var notifications: [String: [String: Any]] = [:]
    private var ended = false

    /// An empty chunk is the end of the stream.
    func receive(_ chunk: Data) {
        condition.lock()
        defer { condition.broadcast(); condition.unlock() }
        if chunk.isEmpty { ended = true }
        buffer.append(chunk)
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            guard let m = JSONFiles.object(line) else { continue }
            // A server request has an id too, and a "method" that tells it from a reply.
            if let method = m["method"] as? String { notifications[method] = m }
            else if let id = (m["id"] as? NSNumber)?.intValue { replies[id] = m }
        }
    }

    fileprivate func reply(_ id: Int) -> [String: Any]? { replies[id] }
    fileprivate func notification(_ method: String) -> [String: Any]? { notifications[method] }

    /// `find` runs under the lock.
    func wait(until deadline: Date, _ find: (RPCInbox) -> [String: Any]?) -> Wait {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let m = find(self) { return .found(m) }
            if ended { return .ended }
            if !condition.wait(until: deadline) { return find(self).map { .found($0) } ?? .timedOut }
        }
    }
}
