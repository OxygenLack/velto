import Foundation

/// The channel between `velto` and the app: a Unix domain socket, `control.sock`, in Velto's folder.
/// Only this user can open it (the folder is 0700, the socket 0600, and the app checks the peer's uid
/// with `getpeereid`), and every request carries the token from `control.token` (0600), which the app
/// writes anew each launch. A request and its reply travel on one connection, each as one JSON line, so
/// no other process sees either.
public enum ControlSocket {
    public static var socketURL: URL { Store.directory.appendingPathComponent("control.sock") }
    public static var tokenURL: URL { Store.directory.appendingPathComponent("control.token") }
    /// Big enough for `velto backup import` of a large config.
    static let requestLimit = 32 * 1024 * 1024

    struct Envelope: Codable {
        var token: String
        var request: Control.Request
    }

    /// Fills a `sockaddr_un` with `path`; nil when the path is longer than the 104 bytes it holds.
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    /// The peer's uid, or nil when it can't be read.
    static func peerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// Same length and same bytes, compared without an early exit.
    static func tokensMatch(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count, !x.isEmpty else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        arc4random_buf(&bytes, bytes.count)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func setTimeout(_ fd: Int32, _ seconds: TimeInterval) {
        var time = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Writes all of `data`; false on any error.
    static func send(_ data: Data, on fd: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }

    /// Bytes up to the first newline (not included). Nil on EOF before one, an error, a timeout, or more than `limit`.
    static func readLine(_ fd: Int32, limit: Int, deadline: Date) -> Data? {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while Date() < deadline {
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            if let newline = chunk[0..<n].firstIndex(of: 0x0A) {
                data.append(contentsOf: chunk[0..<newline])
                return data
            }
            data.append(contentsOf: chunk[0..<n])
            guard data.count <= limit else { return nil }
        }
        return nil
    }

    // MARK: Client

    /// Sends one request to the running app and waits for its reply. Nil when the app isn't listening,
    /// the token can't be read or no reply comes within `timeout`.
    public static func exchange(_ request: Control.Request, directory: URL = Store.directory, timeout: TimeInterval) -> Control.Reply? {
        guard let token = try? String(contentsOf: directory.appendingPathComponent("control.token"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return nil }
        return exchange(request, token: token, socket: directory.appendingPathComponent("control.sock"), timeout: timeout)
    }

    /// Sends `request` once the app answers a ping. A running app may not be listening yet (it opens the socket
    /// late in its launch, e.g. while a login item starts it), so pings are retried for up to `ready` seconds
    /// before the request goes out exactly once. Nil when no ping is answered or the request gets no reply.
    public static func send(_ request: Control.Request, timeout: TimeInterval, ready: TimeInterval = 15, interval: TimeInterval = 0.2,
                            exchange: (Control.Request, TimeInterval) -> Control.Reply? = { ControlSocket.exchange($0, timeout: $1) }) -> Control.Reply? {
        let deadline = Date().addingTimeInterval(ready)
        while exchange(Control.Request(command: .ping), 0.5) == nil {
            guard Date() < deadline else { return nil }
            Thread.sleep(forTimeInterval: interval)
        }
        return exchange(request, timeout)
    }

    static func exchange(_ request: Control.Request, token: String, socket path: URL, timeout: TimeInterval) -> Control.Reply? {
        guard var address = address(path.path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setTimeout(fd, max(0.1, timeout))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // A socket left by another user is not Velto's.
        guard connected == 0, peerUID(fd) == getuid(),
              var body = try? JSONEncoder.control.encode(Envelope(token: token, request: request)) else { return nil }
        body.append(0x0A)
        guard send(body, on: fd),
              let line = readLine(fd, limit: requestLimit, deadline: Date().addingTimeInterval(timeout)),
              let reply = try? Store.decoder.decode(Control.Reply.self, from: line), reply.id == request.id else { return nil }
        return reply
    }
}

extension JSONEncoder {
    /// Compact: one request or reply per line.
    static let control: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}

/// The app's side of `ControlSocket`. Each connection carries one request; the handler's reply goes
/// back on it. A peer with another uid is dropped unanswered; a wrong token gets an error reply.
public final class ControlServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Control.Request) async -> Control.Reply

    private let directory: URL
    private let expectedUID: uid_t
    private let handler: Handler
    private let lock = NSLock()
    private var listening: Int32 = -1
    private var token = ""

    /// `expectedUID` is this process's user; tests pass another to see a foreign peer turned away.
    public init(directory: URL = Store.directory, expectedUID: uid_t = getuid(), handler: @escaping Handler) {
        self.directory = directory
        self.expectedUID = expectedUID
        self.handler = handler
    }

    public var socketURL: URL { directory.appendingPathComponent("control.sock") }
    public var tokenURL: URL { directory.appendingPathComponent("control.token") }

    public struct StartError: LocalizedError {
        public let errorDescription: String?
    }

    /// Writes a fresh token, binds the socket and starts accepting on a background thread.
    public func start() throws {
        let path = socketURL.path
        guard var address = ControlSocket.address(path) else {
            throw StartError(errorDescription: "control socket path is too long: \(path)")
        }
        let token = ControlSocket.newToken()
        try Store.writeData(Data(token.utf8), to: tokenURL)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError(errorDescription: "control socket: \(String(cString: strerror(errno)))") }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw StartError(errorDescription: "control socket: \(message)")
        }
        lock.withLock { self.listening = fd; self.token = token }
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "Velto control"
        thread.start()
    }

    /// Stops accepting and removes the socket and token files.
    public func stop() {
        let fd = lock.withLock { () -> Int32 in let fd = listening; listening = -1; return fd }
        guard fd >= 0 else { return }
        shutdown(fd, SHUT_RDWR)
        close(fd)
        unlink(socketURL.path)
        try? FileManager.default.removeItem(at: tokenURL)
    }

    deinit { stop() }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            guard ControlSocket.peerUID(client) == expectedUID else { close(client); continue }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        ControlSocket.setTimeout(client, 10)
        guard let line = ControlSocket.readLine(client, limit: ControlSocket.requestLimit, deadline: Date().addingTimeInterval(10)),
              let envelope = try? Store.decoder.decode(ControlSocket.Envelope.self, from: line) else { close(client); return }
        let expected = lock.withLock { token }
        guard ControlSocket.tokensMatch(envelope.token, expected) else {
            respond(Control.Reply(id: envelope.request.id, error: "not authorized · the control token doesn't match; restart Velto"), on: client)
            return
        }
        let handler = handler
        Task {
            let reply = await handler(envelope.request)
            self.respond(reply, on: client)
        }
    }

    private func respond(_ reply: Control.Reply, on client: Int32) {
        // A reply may take a while (a confirmation in the app); the client waits with its own timeout.
        ControlSocket.setTimeout(client, 10)
        if var data = try? JSONEncoder.control.encode(reply) {
            data.append(0x0A)
            _ = ControlSocket.send(data, on: client)
        }
        close(client)
    }
}
