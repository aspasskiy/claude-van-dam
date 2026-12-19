import Foundation

/// Codex's background server. Terminal sessions run inside it, and it keeps the
/// login it loaded first: after auth.json is replaced it goes on spending the old
/// account, and nothing in Codex tells it otherwise.
///
/// `app/list` with `forceRefetch` makes it re-read the stored login (the one
/// call that does, short of a restart, which would end running work). That
/// would also change the account under a running turn, so it's only sent while
/// every thread is idle, the state Codex's own account switch insists on.
struct CodexDaemon {
    let codexHome: URL

    enum Sync: Equatable { case notRunning, done, busy }

    var socketPath: String {
        let link = codexHome.appendingPathComponent("app-server-control/app-server-control.sock").path
        // The link is there to keep the real path under sockaddr_un's 104 bytes.
        guard let real = realpath(link, nil) else { return link }
        defer { free(real) }
        return String(cString: real)
    }

    /// Moves the server to `accountID`, which auth.json holds by now.
    func sync(to accountID: String) throws -> Sync {
        guard let socket = UnixWebSocket(path: socketPath) else { return .notRunning }
        defer { socket.close() }
        var id = 0
        func call(_ method: String, _ params: [String: Any]? = nil) throws -> [String: Any] {
            id += 1
            try socket.send(CodexRPC.request(id, method, params))
            while true {
                let m = try socket.receive()
                if m["method"] == nil, (m["id"] as? NSNumber)?.intValue == id { return m }
            }
        }
        func result(_ reply: [String: Any]) throws -> [String: Any] {
            guard let r = reply["result"] as? [String: Any] else {
                throw SwapError("Codex: \((reply["error"] as? [String: Any])?["message"] as? String ?? "unexpected answer")")
            }
            return r
        }
        _ = try result(call("initialize", CodexRPC.hello))
        try socket.send(["method": "initialized"])

        for thread in try result(call("thread/loaded/list", [:]))["data"] as? [String] ?? [] {
            let reply = try call("thread/read", ["threadId": thread, "includeTurns": false])
            // A thread that closed since it was listed answers with an error.
            guard let t = (reply["result"] as? [String: Any])?["thread"] as? [String: Any] else { continue }
            if (t["status"] as? [String: Any])?["type"] as? String == "active" { return .busy }
        }
        // The list itself may fail; the login is re-read before that.
        _ = try call("app/list", ["forceRefetch": true, "limit": 1])
        let now = try result(call("account/rateLimits/read"))["accountId"] as? String
        guard now == nil || now == accountID else { throw SwapError("Codex's background server kept the old account") }
        return .done
    }
}

/// Just enough WebSocket for JSON text messages over a Unix socket, which
/// neither URLSession nor a plain pipe can do. Blocking.
final class UnixWebSocket {
    private var fd: Int32
    private var buffer = Data()

    /// nil when nothing listens there.
    init?(path: String, timeout: Int = 20) {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1, wait = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let hello = "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: \(key)\r\n\r\n"
        guard connected == 0, (try? write(Data(hello.utf8))) != nil, let head = try? readHead(), head.hasPrefix("HTTP/1.1 101") else {
            close()
            return nil
        }
    }

    deinit { close() }

    func close() {
        guard fd >= 0 else { return }
        Darwin.close(fd)
        fd = -1
    }

    func send(_ message: [String: Any]) throws {
        try send(opcode: 1, try JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]))
    }

    /// Clients must mask what they send.
    private func send(opcode: UInt8, _ payload: Data) throws {
        var frame = Data([0x80 | opcode])
        switch payload.count {
        case ..<126: frame.append(0x80 | UInt8(payload.count))
        case ..<65536: frame.append(0xFE); frame.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 255)])
        default: frame.append(0xFF); frame.append(contentsOf: (0..<8).map { UInt8(truncatingIfNeeded: payload.count >> (56 - 8 * $0)) })
        }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        frame.append(contentsOf: mask)
        frame.append(contentsOf: payload.enumerated().map { $1 ^ mask[$0 % 4] })
        try write(frame)
    }

    /// The next JSON message.
    func receive() throws -> [String: Any] {
        var message = Data()
        while true {
            let head = try read(2)
            var length = Int(head[1] & 0x7F)
            if length >= 126 { length = try read(length == 126 ? 2 : 8).reduce(0) { $0 << 8 | Int($1) } }
            guard length >= 0, length < 64 << 20 else { throw SwapError("Codex's background server sent something unreadable") }
            let payload = try read(length)
            switch head[0] & 0x0F {
            case 0, 1, 2:
                message.append(contentsOf: payload)
                guard head[0] & 0x80 != 0 else { continue }
                if let m = JSONFiles.object(message) { return m }
                message = Data()
            case 8: throw SwapError("Codex's background server hung up")
            case 9: try send(opcode: 10, Data(payload))
            default: break
            }
        }
    }

    private func readHead() throws -> String {
        while true {
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[buffer.startIndex..<end.upperBound], as: UTF8.self)
                buffer = Data(buffer[end.upperBound...])
                return head
            }
            try fill()
        }
    }

    private func read(_ count: Int) throws -> [UInt8] {
        while buffer.count < count { try fill() }
        let out = [UInt8](buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return out
    }

    private func fill() throws {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = Darwin.read(fd, &chunk, chunk.count)
        guard n > 0 else { throw SwapError("Codex's background server didn't answer") }
        buffer.append(contentsOf: chunk[0..<n])
    }

    private func write(_ data: Data) throws {
        var sent = 0
        try data.withUnsafeBytes { raw in
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                guard n > 0 else { throw SwapError("Codex's background server didn't answer") }
                sent += n
            }
        }
    }
}
