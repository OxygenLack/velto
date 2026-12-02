import Foundation
import Testing

/// The packaging scripts can't run in a test, so these read them as text and check the properties that
/// broke releases before.
@Suite struct ScriptTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func text(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }

    /// Lines that run something, without comments.
    static func commands(_ name: String) throws -> [String] {
        try text(name).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("#") }
    }

    @Test("#41: the release build assembles its own bundle and leaves a running Velto alone") func releaseBundle() throws {
        let release = try Self.commands("build-release.sh")
        #expect(!release.contains { $0.contains("build-app.sh") }, "build-app.sh installs and relaunches")
        #expect(release.contains { $0.contains("make-bundle.sh") })
        let bundle = try Self.commands("make-bundle.sh")
        for script in [release, bundle] {
            #expect(!script.contains { $0.contains("pkill") || $0.contains("ditto \"$APP\"") || $0.hasPrefix("open ") })
        }
        for script in ["build-app.sh", "build-release.sh", "make-bundle.sh"] {
            let vtool = try Self.commands(script).filter { $0.contains("vtool ") }
            #expect(vtool.allSatisfy { !$0.contains("2>/dev/null") }, "\(script): a vtool failure must say so")
        }
    }
}
