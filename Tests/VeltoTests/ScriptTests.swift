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

    @Test("#40: a failed release build leaves the working tree clean") func failedBuildRestores() throws {
        let publish = try Self.text("publish-release.sh")
        #expect(publish.contains("trap restore EXIT"))
        #expect(publish.contains("git checkout -- VERSION RELEASE_NOTES.md \"$CASK\""))

        // A throwaway checkout of publish-release.sh with a build that fails, and stubs for gh and swift.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("velto-release-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = dir.appendingPathComponent("repo"), bin = dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("Casks"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let files = [
            "VERSION": "1.0.0\n",
            "RELEASE_NOTES.md": "# Velto v1.0.0\n\n---\n",
            "Casks/velto.rb": "cask \"velto\" do\n  version \"1.0.0\"\n  sha256 \"0\"\nend\n",
            "publish-release.sh": publish,
            "build-release.sh": "exit 1\n",
        ]
        for (name, content) in files { try content.write(to: repo.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        for tool in ["gh": "exit 1", "swift": "exit 0"] {
            let url = bin.appendingPathComponent(tool.key)
            try "#!/bin/sh\n\(tool.value)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let git = "git -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false"
        let setup = "git init -q -b main && git add -A && \(git) commit -q -m 'fix: something' && git clone -q --bare . ../origin.git && git remote add origin ../origin.git && git fetch -q origin"
        #expect(try Self.run(setup, in: repo, path: bin) == 0)

        #expect(try Self.run("bash publish-release.sh patch -y", in: repo, path: bin) != 0, "the stub build fails")
        let status = Pipe()
        #expect(try Self.run("git status --porcelain", in: repo, path: bin, output: status) == 0)
        let dirty = String(decoding: status.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(dirty.isEmpty, "left behind: \(dirty)")
    }

    @Test("#38: the release asset exists before the cask goes live on main") func releaseBeforeCask() throws {
        let publish = try Self.commands("publish-release.sh")
        let release = try #require(publish.firstIndex { $0.hasPrefix("gh release create") })
        let tag = try #require(publish.firstIndex { $0.hasPrefix("git push -q origin \"$TAG\"") })
        let main = try #require(publish.firstIndex { $0.hasPrefix("git push -q origin main") })
        #expect(tag < release && release < main)
        #expect(publish.filter { $0.hasPrefix("git push -q origin main") }.count == 1)
        #expect(!publish.contains { $0.contains("<notes>") }, "the retry hint names the kept notes file")
    }

    @Test("#13: only zap disconnects Claude Code's status line and deletes Keychain items") func caskZap() throws {
        let cask = try Self.text("Casks/velto.rb")
        let zap = try #require(cask.range(of: "zap script:"))
        let caveats = try #require(cask.range(of: "caveats"))
        let zapStanza = cask[zap.lowerBound..<caveats.lowerBound]
        #expect(zapStanza.contains("claude disconnect"))
        #expect(zapStanza.contains("co.varell.velto.webhook") && zapStanza.contains("delete-generic-password"))
        #expect(zapStanza.contains("Contents/Helpers/velto"), "the bundled CLI, which still exists when zap's script runs")
        // `uninstall` also runs on `brew upgrade`, which must not disconnect or delete anything.
        let uninstall = cask.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("uninstall") }
        #expect(uninstall == ["  uninstall quit: \"co.varell.velto\""])
        #expect(cask[caveats.lowerBound...].contains("velto claude disconnect"))
        let usage = try Self.text("docs/USAGE.md")
        #expect(usage.contains("Run `velto claude disconnect` before `brew uninstall`"))
    }

    static func run(_ command: String, in directory: URL, path: URL, output: Pipe? = nil) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        process.standardOutput = output ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
