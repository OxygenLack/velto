import Foundation
import Network
import Security

/// A built-in check that needs no Prometheus: is this URL answering, this port open, this certificate
/// far from expiry, this name resolving.
public struct Probe: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case http, tcp, tls, dns, ping, ssh

        public var label: String {
            switch self {
            case .http: "HTTP"
            case .tcp: "TCP port"
            case .tls: "TLS certificate"
            case .dns: "DNS"
            case .ping: "Ping"
            case .ssh: "SSH"
            }
        }

        public var placeholder: String {
            switch self {
            case .http: "https://status.example.com/health"
            case .tcp: "db.example.com:5432"
            case .tls: "example.com:443"
            case .dns: "example.com"
            case .ping: "192.168.1.1"
            case .ssh: "host.example.com:22"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var type: Kind
    public var target: String
    /// HTTP only: the statuses that count as up. Default 200...399.
    public var expectStatus: ClosedRange<Int>?
    /// TLS only: days left that turn the check warn and crit.
    public var warnDays: Int
    public var critDays: Int

    public init(id: UUID = UUID(), name: String = "", type: Kind = .http, target: String = "", expectStatus: ClosedRange<Int>? = nil,
                warnDays: Int = 14, critDays: Int = 7) {
        self.id = id; self.name = name; self.type = type; self.target = target; self.expectStatus = expectStatus
        self.warnDays = warnDays; self.critDays = critDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Probe()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        type = try c.decodeIfPresent(Kind.self, forKey: .type) ?? d.type
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? d.target
        expectStatus = try c.decodeIfPresent(ClosedRange<Int>.self, forKey: .expectStatus)
        warnDays = try c.decodeIfPresent(Int.self, forKey: .warnDays) ?? d.warnDays
        critDays = try c.decodeIfPresent(Int.self, forKey: .critDays) ?? d.critDays
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? target.trimmingCharacters(in: .whitespaces) : trimmed
    }

    // MARK: Pure rules

    public func statusIsUp(_ status: Int) -> Bool { (expectStatus ?? 200...399).contains(status) }

    public func tlsState(daysLeft: Int) -> CheckState {
        daysLeft < critDays ? .crit : daysLeft < warnDays ? .warn : .ok
    }

    /// "host:port" with an optional scheme or IPv6 brackets. `defaultPort` fills in a bare host.
    public static func hostAndPort(_ value: String, defaultPort: UInt16?) -> (host: String, port: UInt16)? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("://"), let url = URL(string: text), let host = url.host {
            if let given = url.port {
                guard let port = UInt16(exactly: given) else { return nil }
                return (host, port)
            }
            guard let port = (url.scheme == "https" ? 443 : url.scheme == "http" ? 80 : defaultPort) else { return nil }
            return (host, port)
        }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            let host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            if rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()) { return (host, port) }
            return defaultPort.map { (host, $0) }
        }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, !parts[0].isEmpty, let port = UInt16(parts[1]) { return (String(parts[0]), port) }
        guard !text.isEmpty, parts.count == 1, let port = defaultPort else { return nil }
        return (text, port)
    }

    /// Every reply is fine, some lost warns, none back is down.
    public static func pingState(sent: Int, received: Int) -> CheckState {
        received >= sent ? .ok : received > 0 ? .warn : .crit
    }

    /// "OpenSSH_9.6p1" from `SSH-2.0-OpenSSH_9.6p1 Ubuntu-3`; nil when it isn't an SSH banner.
    public static func sshVersion(banner: String) -> String? {
        let line = banner.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard line.hasPrefix("SSH-") else { return nil }
        let parts = line.split(separator: "-", maxSplits: 2)
        guard parts.count == 3, let software = parts[2].split(separator: " ").first else { return nil }
        return String(software)
    }

    func check(_ state: CheckState, _ display: String, value: Double? = nil, message: String? = nil) -> Check {
        Check(id: id.uuidString, name: displayName, value: value, display: display, state: state, message: message)
    }
}

/// `/api/v1/targets`: how many scrape targets answer.
public enum TargetHealth {
    public static let checkID = "targets"

    /// Warn when any target is down, crit when more than 10% are. Targets not scraped yet count as up.
    public static func check(from data: Data) throws -> Check {
        struct Response: Decodable {
            struct DataBlock: Decodable { let activeTargets: [Target] }
            struct Target: Decodable { let health: String }
            let data: DataBlock
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw FetchError.unexpectedResponse }
        let total = response.data.activeTargets.count
        let down = response.data.activeTargets.filter { $0.health == "down" }.count
        let state: CheckState = down == 0 ? .ok : Double(down) > Double(total) * 0.1 ? .crit : .warn
        return Check(id: checkID, name: "Targets up", value: Double(total - down), display: "\(total - down)/\(total)", state: state,
                     message: down == 0 ? nil : "\(down) down")
    }

    public static func check(error: String) -> Check {
        Check(id: checkID, name: "Targets up", display: "error", state: .unknown, message: error)
    }
}

/// Runs probes. Network failures become crit checks with a short reason; nothing throws.
public enum ProbeRunner {
    public static func run(_ probes: [Probe], skipTLSVerify: Bool) async -> [Check] {
        let usable = probes.filter { !$0.target.trimmingCharacters(in: .whitespaces).isEmpty }
        return await withTaskGroup(of: (Int, Check).self) { group in
            for (index, probe) in usable.enumerated() {
                group.addTask { (index, await run(probe, skipTLSVerify: skipTLSVerify)) }
            }
            var results: [(Int, Check)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    public static func run(_ probe: Probe, skipTLSVerify: Bool) async -> Check {
        switch probe.type {
        case .http: await http(probe, skipTLSVerify: skipTLSVerify)
        case .tcp: await tcp(probe)
        case .tls: await tls(probe, skipTLSVerify: skipTLSVerify)
        case .dns: await dns(probe)
        case .ping: await ping(probe)
        case .ssh: await ssh(probe)
        }
    }

    static func http(_ probe: Probe, skipTLSVerify: Bool) async -> Check {
        let target = probe.target.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: target), url.scheme == "http" || url.scheme == "https", url.host != nil else {
            return probe.check(.unknown, "invalid URL", message: "Use a full URL, e.g. https://example.com/health")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Velto", forHTTPHeaderField: "User-Agent")
        let source = Source(kind: .probes, skipTLSVerify: skipTLSVerify)
        let start = Date()
        do {
            let (_, status) = try await Fetcher.exchange(request, for: source)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            return probe.check(probe.statusIsUp(status) ? .ok : .crit, "\(status) · \(ms) ms", value: Double(status))
        } catch {
            return probe.check(.crit, "down", message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    static func tcp(_ probe: Probe, timeout: TimeInterval = 5) async -> Check {
        guard let (host, port) = Probe.hostAndPort(probe.target, defaultPort: nil) else {
            return probe.check(.unknown, "invalid target", message: "Use host:port, e.g. db.example.com:5432")
        }
        let start = Date()
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let open: Bool = await withCheckedContinuation { continuation in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { continuation.resume(returning: true) }
                // NWConnection waits for a path instead of failing on a refused port: treat that as closed.
                case .failed, .waiting, .cancelled: if once.claim() { continuation.resume(returning: false) }
                default: break
                }
            }
            connection.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.claim() { continuation.resume(returning: false) }
            }
        }
        connection.cancel()
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        return open ? probe.check(.ok, "open · \(ms) ms", value: Double(ms)) : probe.check(.crit, "closed", message: "No connection to \(host):\(port)")
    }

    static func tls(_ probe: Probe, skipTLSVerify: Bool, now: Date = Date()) async -> Check {
        guard let (host, port) = Probe.hostAndPort(probe.target, defaultPort: 443),
              let url = URL(string: "https://\(host.contains(":") ? "[\(host)]" : host):\(port)/") else {
            return probe.check(.unknown, "invalid target", message: "Use host:port, e.g. example.com:443")
        }
        let capture = TrustCapture()
        let session = URLSession(configuration: .ephemeral, delegate: capture, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        _ = try? await session.data(for: request) // cancelled on purpose once the certificate is in hand
        guard let trust = capture.trust else { return probe.check(.crit, "no TLS", message: "No TLS handshake with \(host):\(port)") }
        if !skipTLSVerify, !SecTrustEvaluateWithError(trust, nil) {
            return probe.check(.crit, "untrusted", message: "The certificate chain is not trusted")
        }
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              let expiry = notAfter(leaf) else {
            return probe.check(.unknown, "unreadable", message: "Could not read the certificate's expiry date")
        }
        let days = Int((expiry.timeIntervalSince(now) / 86400).rounded(.down))
        return probe.check(probe.tlsState(daysLeft: days), days < 0 ? "expired" : days == 1 ? "1 day" : "\(days) days", value: Double(days))
    }

    static func notAfter(_ certificate: SecCertificate) -> Date? {
        let key = kSecOIDX509V1ValidityNotAfter
        guard let values = SecCertificateCopyValues(certificate, [key] as CFArray, nil) as? [CFString: Any],
              let entry = values[key] as? [CFString: Any], let number = entry[kSecPropertyKeyValue] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: number.doubleValue)
    }

    static func dns(_ probe: Probe, timeout: TimeInterval = 5) async -> Check {
        let host = NetworkCondition.hostName(probe.target)
        guard !host.isEmpty else { return probe.check(.unknown, "invalid target") }
        let address: String? = await race(timeout: timeout, fallback: nil) {
            var result: UnsafeMutablePointer<addrinfo>?
            var text: String?
            if getaddrinfo(host, nil, nil, &result) == 0, let first = result {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    text = String(cString: buffer)
                }
                freeaddrinfo(result)
            }
            return text
        }
        return address.map { probe.check(.ok, $0) } ?? probe.check(.crit, "no answer", message: "\(host) did not resolve")
    }

    /// Runs blocking work such as getaddrinfo on its own thread and returns `fallback` once `timeout`
    /// passes: getaddrinfo can block well past any sane wait when DNS is unreachable.
    static func race<T>(timeout: TimeInterval, fallback: T, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let once = Once()
            DispatchQueue.global(qos: .utility).async {
                let value = work()
                if once.claim() { continuation.resume(returning: value) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.claim() { continuation.resume(returning: fallback) }
            }
        }
    }
}

extension ProbeRunner {
    /// Three ICMP echo requests, 200 ms apart, each waiting up to 1 s. Uses an unprivileged ICMP datagram
    /// socket, so it needs no root. Resolving the name gives up after `resolveTimeout`. A name with
    /// IPv6 and IPv4 addresses that gets no reply on the first one is tried on the other family too.
    static func ping(_ probe: Probe, count: Int = 3, resolveTimeout: TimeInterval = 3,
                     resolve: @escaping @Sendable (String) -> [Pinger.Address] = Pinger.resolve) async -> Check {
        let host = NetworkCondition.hostName(probe.target)
        guard !host.isEmpty else { return probe.check(.unknown, "invalid target", message: "Use a host name or address, e.g. 192.168.1.1") }
        let addresses = await race(timeout: resolveTimeout, fallback: [], { resolve(host) })
        guard !addresses.isEmpty else { return probe.check(.crit, "no answer", message: "\(host) did not resolve") }
        func named(_ text: String) -> String { text == host ? host : "\(host) (\(text))" }
        var silent: [String] = []
        var failure: String?
        for address in Pinger.candidates(addresses) {
            let result: Result<[Double], PingError> = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { continuation.resume(returning: Pinger.run(address, count: count)) }
            }
            switch result {
            case .failure(.socket(let reason)): failure = failure ?? reason
            case .success(let times) where times.isEmpty: silent.append(address.text)
            case .success(let times):
                let loss = Int((Double(count - times.count) / Double(count) * 100).rounded())
                let average = times.reduce(0, +) / Double(times.count)
                return probe.check(Probe.pingState(sent: count, received: times.count), "\(Int(average.rounded())) ms · \(loss)% loss", value: average,
                                   message: loss > 0 ? "\(count - times.count) of \(count) lost from \(named(address.text))" : nil)
            }
        }
        if silent.isEmpty, let failure { return probe.check(.unknown, "error", message: failure) }
        return probe.check(Probe.pingState(sent: count, received: 0), "100% loss", message: "No reply from \(named(silent.joined(separator: ", ")))")
    }

    /// Connects and reads the server's identification line, which every SSH server sends first.
    static func ssh(_ probe: Probe, timeout: TimeInterval = 5) async -> Check {
        guard let (host, port) = Probe.hostAndPort(probe.target, defaultPort: 22) else {
            return probe.check(.unknown, "invalid target", message: "Use host or host:port, e.g. host.example.com:22")
        }
        enum Outcome { case closed, silent(Int), banner(String, Int) }
        let start = Date()
        let connected = Flag()
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let outcome: Outcome = await withCheckedContinuation { continuation in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let ms = Int(Date().timeIntervalSince(start) * 1000)
                    connected.set(ms)
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 256) { data, _, _, _ in
                        let text = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                        if once.claim() { continuation.resume(returning: text.isEmpty ? .silent(ms) : .banner(text, ms)) }
                    }
                case .failed, .waiting, .cancelled: if once.claim() { continuation.resume(returning: .closed) }
                default: break
                }
            }
            connection.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.claim() { continuation.resume(returning: connected.value.map { .silent($0) } ?? .closed) }
            }
        }
        connection.cancel()
        switch outcome {
        case .closed: return probe.check(.crit, "closed", message: "No connection to \(host):\(port)")
        case .silent: return probe.check(.crit, "no banner", message: "\(host):\(port) sent no SSH banner within \(Int(timeout))s")
        case .banner(let text, let ms):
            guard let version = Probe.sshVersion(banner: text) else {
                return probe.check(.crit, "no banner", message: "\(host):\(port) is not an SSH server")
            }
            return probe.check(.ok, "\(version) · \(ms) ms", value: Double(ms))
        }
    }
}

enum PingError: Error { case socket(String) }

/// Blocking ICMP echo over a `SOCK_DGRAM` socket. Run off the main thread.
enum Pinger {
    /// One entry of the getaddrinfo list, copied out so it outlives `freeaddrinfo`.
    struct Address: @unchecked Sendable {
        var family: Int32
        var storage = sockaddr_storage()
        var length: socklen_t

        /// The numeric form, e.g. "2001:db8::1", for messages.
        var text: String {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = withUnsafePointer(to: storage) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getnameinfo($0, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST)
                }
            }
            return status == 0 ? String(cString: buffer) : "?"
        }
    }

    /// The addresses to ping, in order: getaddrinfo's first, then the first of the other family, so a
    /// dual-stack host that drops ICMP on one family is still reached on the other.
    static func candidates(_ addresses: [Address]) -> [Address] {
        guard let first = addresses.first else { return [] }
        return [first] + (addresses.first { $0.family != first.family }.map { [$0] } ?? [])
    }

    /// Every address of `host` in getaddrinfo's order; empty when it does not resolve. Blocks.
    static func resolve(_ host: String) -> [Address] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_DGRAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(list) }
        return sequence(first: first, next: { $0.pointee.ai_next }).compactMap { entry in
            guard let source = entry.pointee.ai_addr else { return nil }
            var address = Address(family: entry.pointee.ai_family, length: entry.pointee.ai_addrlen)
            memcpy(&address.storage, source, Int(entry.pointee.ai_addrlen))
            return address
        }
    }

    static func run(_ target: Address, count: Int) -> Result<[Double], PingError> {
        let family = target.family
        let v6 = family == AF_INET6
        var address = target.storage
        let length = target.length

        let fd = socket(family, SOCK_DGRAM, v6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP)
        guard fd >= 0 else { return .failure(.socket(String(cString: strerror(errno)))) }
        defer { close(fd) }
        var wait = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))

        let identifier = UInt16.random(in: 1...UInt16.max)
        let token = UInt64.random(in: 1...UInt64.max)
        var times: [Double] = []
        for sequence in 0..<UInt16(count) {
            if sequence > 0 { usleep(200_000) }
            let packet = echoRequest(v6: v6, identifier: identifier, sequence: sequence, token: token)
            let start = Date()
            let sent = packet.withUnsafeBytes { bytes in
                withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, length)
                } }
            }
            guard sent == packet.count else { continue }
            while Date().timeIntervalSince(start) < 1 {
                var buffer = [UInt8](repeating: 0, count: 1024)
                let read = recv(fd, &buffer, buffer.count, 0)
                guard read > 0 else { continue }
                if isReply(Array(buffer[0..<read]), v6: v6, sequence: sequence, token: token) {
                    times.append(Date().timeIntervalSince(start) * 1000)
                    break
                }
            }
        }
        return .success(times)
    }

    /// Type, code, checksum, identifier, sequence, then an 8-byte token that marks our own replies.
    static func echoRequest(v6: Bool, identifier: UInt16, sequence: UInt16, token: UInt64) -> [UInt8] {
        var packet: [UInt8] = [v6 ? 128 : 8, 0, 0, 0, UInt8(identifier >> 8), UInt8(identifier & 0xff), UInt8(sequence >> 8), UInt8(sequence & 0xff)]
        packet += withUnsafeBytes(of: token.bigEndian, Array.init)
        if !v6 { // the kernel fills in the ICMPv6 checksum, which covers a pseudo-header
            let sum = checksum(packet)
            packet[2] = UInt8(sum >> 8); packet[3] = UInt8(sum & 0xff)
        }
        return packet
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count { sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1]); index += 2 }
        if index < bytes.count { sum += UInt32(bytes[index]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
        return ~UInt16(sum)
    }

    /// Matches by sequence and token, not identifier: the kernel may rewrite the identifier of datagram
    /// ICMP sockets. On macOS a received IPv4 datagram still starts with the IP header, so skip it first.
    static func isReply(_ data: [UInt8], v6: Bool, sequence: UInt16, token: UInt64) -> Bool {
        var bytes = data[...]
        if !v6, let first = bytes.first, first >> 4 == 4 { bytes = bytes.dropFirst(Int(first & 0x0f) * 4) }
        let icmp = Array(bytes)
        guard icmp.count >= 16, icmp[0] == (v6 ? 129 : 0) else { return false }
        let replySequence = UInt16(icmp[6]) << 8 | UInt16(icmp[7])
        return replySequence == sequence && Array(icmp[8..<16]) == withUnsafeBytes(of: token.bigEndian, Array.init)
    }
}

/// A value set once from a callback and read from another.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int?
    var value: Int? { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ value: Int) { lock.lock(); stored = value; lock.unlock() }
}

/// Keeps the server's trust from the TLS handshake, then cancels: only the certificate is needed.
private final class TrustCapture: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var captured: SecTrust?
    var trust: SecTrust? { lock.lock(); defer { lock.unlock() }; return captured }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        keep(trust)
        return (.cancelAuthenticationChallenge, nil)
    }

    private func keep(_ trust: SecTrust) { lock.lock(); captured = trust; lock.unlock() }
}

/// Lets exactly one of two racing callbacks resume a continuation.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
