import Foundation
import Testing
@testable import VeltoCore

@Suite struct ProbeTests {
    @Test("Probes and target health") func probes() async throws {
        var probes = Source(name: "lab", kind: .probes)
        #expect(!probes.isComplete && probes.alertsURL() == nil, "probes without targets are incomplete")
        probes.probes = [Probe(type: .tcp, target: "  ")]
        #expect(!probes.isComplete, "blank target is incomplete")
        probes.probes.append(Probe(name: "Site", type: .tls, target: "example.com", expectStatus: 200...204, warnDays: 30, critDays: 10))
        #expect(probes.isComplete && probes.displayName == "lab", "one target is enough")
        let decoded = try Store.decoder.decode(Source.self, from: Store.encoder.encode(probes))
        #expect(decoded.probes == probes.probes, "probe config round-trips")
        #expect(try Store.decoder.decode(Probe.self, from: Data(#"{"target":"x"}"#.utf8)).warnDays == 14, "sparse probe loads")

        let site = probes.probes[1]
        #expect(site.tlsState(daysLeft: 30) == .ok && site.tlsState(daysLeft: 29) == .warn && site.tlsState(daysLeft: 10) == .warn && site.tlsState(daysLeft: 9) == .crit, "TLS day thresholds")
        #expect(Probe().tlsState(daysLeft: 14) == .ok && Probe().tlsState(daysLeft: 6) == .crit, "default TLS thresholds")
        #expect(site.statusIsUp(204) && !site.statusIsUp(301), "expected status range")
        #expect(Probe().statusIsUp(302) && !Probe().statusIsUp(404) && !Probe().statusIsUp(500), "default status range")
        #expect(Probe.hostAndPort("db.example.com:5432", defaultPort: nil)! == ("db.example.com", 5432), "host:port")
        #expect(Probe.hostAndPort("example.com", defaultPort: 443)! == ("example.com", 443) && Probe.hostAndPort("example.com", defaultPort: nil) == nil, "default port")
        #expect(Probe.hostAndPort("https://example.com/x", defaultPort: nil)! == ("example.com", 443) && Probe.hostAndPort("[::1]:22", defaultPort: nil)! == ("::1", 22), "url and IPv6")

        func targets(_ health: [String]) -> Data {
            Data(("{\"status\":\"success\",\"data\":{\"activeTargets\":[" + health.map { "{\"health\":\"\($0)\",\"labels\":{}}" }.joined(separator: ",") + "],\"droppedTargets\":[]}}").utf8)
        }
        let allUp = try TargetHealth.check(from: targets(Array(repeating: "up", count: 5) + ["unknown"]))
        #expect(allUp.state == .ok && allUp.display == "6/6", "all targets up")
        let someDown = try TargetHealth.check(from: targets(Array(repeating: "up", count: 214) + ["down", "down"]))
        #expect(someDown.state == .warn && someDown.display == "214/216" && someDown.message == "2 down", "some targets down")
        #expect(try TargetHealth.check(from: targets(Array(repeating: "up", count: 8) + ["down", "down"])).state == .crit, "more than 10% down")
        #expect(try TargetHealth.check(from: targets(Array(repeating: "up", count: 9) + ["down"])).state == .warn, "exactly 10% is warn")
        #expect(TargetHealth.check(error: "x").state == .unknown, "targets failure is unknown")
        var mimirTargets = lab; mimirTargets.watchTargets = true
        #expect(await Fetcher.targetCheck(for: mimirTargets, credentials: Credentials()) == nil, "target toggle ignored for Mimir")
        #expect(await Fetcher.targetCheck(for: prod, credentials: Credentials()) == nil, "no target check unless watched")

        let open = listener()
        defer { close(open.fd) }
        let openCheck = await ProbeRunner.run(Probe(type: .tcp, target: "127.0.0.1:\(open.port)"), skipTLSVerify: false)
        #expect(openCheck.state == .ok && openCheck.display.hasPrefix("open · "), "TCP open")
        let closed = listener()
        close(closed.fd)
        let closedCheck = await ProbeRunner.run(Probe(type: .tcp, target: "127.0.0.1:\(closed.port)"), skipTLSVerify: false)
        #expect(closedCheck.state == .crit && closedCheck.display == "closed", "TCP closed")
        #expect(await ProbeRunner.run(Probe(type: .tcp, target: "nope"), skipTLSVerify: false).state == .unknown, "TCP target without port")
        #expect(await ProbeRunner.run(Probe(type: .http, target: "example.com"), skipTLSVerify: false).state == .unknown, "HTTP needs a full URL")
        #expect(await ProbeRunner.run(Probe(type: .dns, target: "localhost"), skipTLSVerify: false).state == .ok, "DNS resolves localhost")
        let result = try await Fetcher.fetch(for: Source(kind: .probes, probes: [Probe(type: .tcp, target: "127.0.0.1:\(closed.port)")]), credentials: Credentials())
        #expect(result.alerts.isEmpty && result.checks.count == 1 && result.checks[0].state == .crit, "probes source fetch never throws")
    }

    @Test("Ping and SSH probes") func pingAndSSH() async {
        #expect(Probe.pingState(sent: 3, received: 3) == .ok && Probe.pingState(sent: 3, received: 2) == .warn
              && Probe.pingState(sent: 3, received: 1) == .warn && Probe.pingState(sent: 3, received: 0) == .crit, "ping states")
        #expect(Probe.sshVersion(banner: "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3\r\n") == "OpenSSH_9.6p1", "OpenSSH banner")
        #expect(Probe.sshVersion(banner: "SSH-2.0-dropbear_2022.83\r\n") == "dropbear_2022.83", "Dropbear banner")
        #expect(Probe.sshVersion(banner: "HTTP/1.1 400 Bad Request\r\n") == nil && Probe.sshVersion(banner: "") == nil, "not SSH")

        let pinged = await ProbeRunner.run(Probe(type: .ping, target: "127.0.0.1"), skipTLSVerify: false)
        #expect(pinged.state == .ok && pinged.display.hasSuffix(" ms · 0% loss"), "ping localhost: \(pinged.display) \(pinged.message ?? "")")
        #expect(await ProbeRunner.run(Probe(type: .ping, target: " "), skipTLSVerify: false).state == .unknown, "ping without a target")

        let ssh = bannerListener("SSH-2.0-VeltoTest\r\n")
        defer { close(ssh.fd) }
        let good = await ProbeRunner.run(Probe(type: .ssh, target: "127.0.0.1:\(ssh.port)"), skipTLSVerify: false)
        #expect(good.state == .ok && good.display.hasPrefix("VeltoTest · "), "SSH banner: \(good.display)")
        let silent = listener()
        defer { close(silent.fd) }
        let quiet = await ProbeRunner.run(Probe(type: .ssh, target: "127.0.0.1:\(silent.port)"), skipTLSVerify: false)
        #expect(quiet.state == .crit && quiet.display == "no banner", "SSH without a banner: \(quiet.display)")
        let gone = listener()
        close(gone.fd)
        #expect(await ProbeRunner.run(Probe(type: .ssh, target: "127.0.0.1:\(gone.port)"), skipTLSVerify: false).display == "closed", "SSH port closed")
    }
}

extension ProbeTests {
    @Test("hostAndPort rejects ports above 65535 (#46)") func invalidPorts() {
        #expect(Probe.hostAndPort("https://h:70000", defaultPort: nil) == nil)
        #expect(Probe.hostAndPort("tcp://db:99999", defaultPort: nil) == nil)
        #expect(Probe.hostAndPort("https://h:70000", defaultPort: 443) == nil, "an invalid port is not replaced by the default")
        #expect(Probe.hostAndPort("https://h:8443", defaultPort: nil)?.port == 8443)
        #expect(Probe.hostAndPort("https://h", defaultPort: nil)?.port == 443)
    }

    @Test("TLS probe says expired before untrusted (#37)") func tlsExpiredFirst() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let probe = Probe(type: .tls, target: "example.com")
        let expired = probe.tlsCheck(expiry: now.addingTimeInterval(-3 * 86400), trustError: "“example.com” certificate is expired", now: now)
        #expect(expired.state == .crit && expired.display == "expired" && expired.value == -3, "expired leaf plus failed trust: \(expired.display)")
        let untrusted = probe.tlsCheck(expiry: now.addingTimeInterval(40 * 86400), trustError: "“example.com” certificate name does not match input", now: now)
        #expect(untrusted.state == .crit && untrusted.display == "untrusted" && untrusted.message == "“example.com” certificate name does not match input", "trust error shown")
        #expect(probe.tlsCheck(expiry: now.addingTimeInterval(40 * 86400), trustError: nil, now: now).display == "40 days")
        #expect(probe.tlsCheck(expiry: now.addingTimeInterval(1.5 * 86400), trustError: nil, now: now).display == "1 day")
        #expect(probe.tlsCheck(expiry: nil, trustError: nil, now: now).state == .unknown)
        #expect(probe.tlsCheck(expiry: nil, trustError: "x", now: now).display == "untrusted")
    }
}
