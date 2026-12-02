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

    @Test("HTTP probe decides on the headers (#107)") func httpProbeHeaders() async {
        // 200 and a body that never finishes, as from an event stream or a slow download.
        let stream = bannerListener("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: 1000000\r\n\r\npartial", hold: 15)
        defer { close(stream.fd) }
        let start = Date()
        let check = await ProbeRunner.run(Probe(type: .http, target: "http://127.0.0.1:\(stream.port)/events"), skipTLSVerify: false)
        #expect(check.state == .ok && check.value == 200 && check.display.hasPrefix("200 · "), "\(check.display) \(check.message ?? "")")
        #expect(Date().timeIntervalSince(start) < 5, "does not wait for the body")
    }

    @Test("HTTP probe can stop at a redirect (#34)") func httpProbeRedirects() async throws {
        let target = bannerListener("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        defer { close(target.fd) }
        let redirect = bannerListener("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(target.port)/\r\nContent-Length: 0\r\n\r\n")
        defer { close(redirect.fd) }
        let url = "http://127.0.0.1:\(redirect.port)/app"
        let followed = await ProbeRunner.run(Probe(type: .http, target: url), skipTLSVerify: false)
        #expect(followed.state == .ok && followed.value == 200, "follows by default: \(followed.display)")
        let first = await ProbeRunner.run(Probe(type: .http, target: url, expectStatus: 302...302, followRedirects: false), skipTLSVerify: false)
        #expect(first.state == .ok && first.value == 302, "first answer counts: \(first.display)")
        let login = await ProbeRunner.run(Probe(type: .http, target: url, expectStatus: 200...299, followRedirects: false), skipTLSVerify: false)
        #expect(login.state == .crit && login.value == 302, "a redirect is not up: \(login.display)")
        #expect(try Store.decoder.decode(Probe.self, from: Data(#"{"target":"x"}"#.utf8)).followRedirects, "older probes keep following")
        let off = Probe(type: .http, target: url, followRedirects: false)
        #expect(try Store.decoder.decode(Probe.self, from: Store.encoder.encode(off)).followRedirects == false, "round-trips")
    }
}
