import Foundation

/// HTTP, TCP, TLS and DNS checks with their own targets.
struct Probes: Integration {
    var kind: SourceKind { .probes }
    var label: String { "Probes" }
    var group: IntegrationGroup { .uptime }
    var needsURL: Bool { false }
    var checksOnly: Bool { true }
    var incompleteHint: String { "Needs a probe" }
    var authMethods: [AuthMethod] { [] }

    func endpoint(for source: Source) -> URL? { nil }

    func isComplete(_ source: Source) -> Bool {
        source.probes.contains { !$0.target.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Each probe carries its own state, so a probes source is never "offline" as a whole.
    func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        SourceResult(checks: await ProbeRunner.run(source.probes, skipTLSVerify: source.skipTLSVerify))
    }
}
