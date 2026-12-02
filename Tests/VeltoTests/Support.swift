import Foundation
import Testing
@testable import VeltoCore

let now = Date(timeIntervalSince1970: 1_800_000_000)
let prod = Source(name: "production", kind: .prometheus, url: "https://prom.example.com/")
let lab = Source(name: "homelab", kind: .mimir, url: "https://mimir.example.com/prometheus", orgID: "lab")

func snapshot(_ sources: [SourceSnapshot], checked: TimeInterval = -10) -> Snapshot {
    Snapshot(checkedAt: now.addingTimeInterval(checked), refreshSeconds: 30, sources: sources)
}
func ok(_ source: Source, _ alerts: [Alert] = []) -> SourceSnapshot {
    SourceSnapshot(source: source, alerts: alerts, lastAttempt: now.addingTimeInterval(-10), lastSuccess: now.addingTimeInterval(-10))
}
func failed(_ source: Source, _ alerts: [Alert] = []) -> SourceSnapshot {
    SourceSnapshot(source: source, alerts: alerts, error: "Timed out after 10s", lastAttempt: now.addingTimeInterval(-10))
}
let critical = Alert(id: "1", name: "HighMemoryUsage", severity: .critical, target: "api-server-01", activeAt: now.addingTimeInterval(-23 * 60))
let warning = Alert(id: "2", name: "DiskSpaceLow", severity: .warning, target: "postgres-02", activeAt: now.addingTimeInterval(-8 * 60))

extension SourceSnapshot {
    func with(checks: [Check]) -> SourceSnapshot { var copy = self; copy.checks = checks; return copy }
}

/// Tests that read or write files under `VELTO_HOME`. The variable is process-wide and Swift Testing runs
/// tests in parallel, so every such suite nests in here and runs one test at a time.
@Suite(.serialized) enum VeltoHome {
    /// Points `VELTO_HOME` at a fresh temporary folder for the length of `body`.
    static func withTemporaryHome<T>(_ body: () throws -> T) rethrows -> T {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("velto-tests-\(UUID().uuidString)")
        setenv("VELTO_HOME", home.path, 1)
        defer { unsetenv("VELTO_HOME"); try? FileManager.default.removeItem(at: home) }
        return try body()
    }
}

/// A listening TCP socket on 127.0.0.1 with a free port, so the TCP probe has something real to reach.
func listener() -> (fd: Int32, port: UInt16) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
    listen(fd, 4)
    _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } }
    return (fd, UInt16(bigEndian: address.sin_port))
}

/// A listener that writes an SSH identification line (or any canned answer) to every connection, on a
/// background thread, and closes it after `hold` seconds.
func bannerListener(_ banner: String, hold: TimeInterval = 0.2) -> (fd: Int32, port: UInt16) {
    let server = listener()
    Thread.detachNewThread {
        while true {
            let client = accept(server.fd, nil, nil)
            guard client >= 0 else { return }
            _ = banner.withCString { write(client, $0, strlen($0)) }
            Thread.sleep(forTimeInterval: hold)
            close(client)
        }
    }
    return server
}
