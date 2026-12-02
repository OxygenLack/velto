import Foundation

/// Runs a local command: `/bin/ps`, the Docker CLI, token commands. A menu bar app starts without the
/// user's shell environment, so tools like `docker`, `gh` or `az` need `loginShell: true` to be on PATH.
public enum Shell {
    public struct Output: Sendable {
        public var status: Int32
        public var stdout: String
        public var stderr: String
        public var timedOut: Bool

        /// The first stderr line, capped: it names the problem ("Please run 'az login'") without echoing output.
        public var firstErrorLine: String? {
            stderr.split(separator: "\n").first.map { String($0.prefix(120)) }
        }
    }

    /// Stdout, trimmed, of a successful run. Errors: `notInstalled("<name> not found")` when the command
    /// doesn't exist, `unavailable` on a timeout or a non-zero exit (with the first stderr line).
    public static func run(_ arguments: [String], loginShell: Bool, timeout: TimeInterval = 20) async throws -> String {
        let name = commandName(arguments)
        let output = try await execute(arguments, loginShell: loginShell, timeout: timeout)
        if output.timedOut { throw FetchError.unavailable("\(name) timed out after \(Int(timeout))s") }
        // Exit status first: a login shell's startup files can print "command not found" for other tools.
        if output.status == 0 { return output.stdout }
        if output.status == 127 || output.stderr.contains("command not found") { throw FetchError.notInstalled("\(name) not found") }
        throw FetchError.unavailable("\(name) failed (exit \(output.status))" + (output.firstErrorLine.map { ": " + $0 } ?? ""))
    }

    /// Runs and reports everything; throws only when the process can't start. Login shell: `zsh -lc` with
    /// the arguments joined by spaces, so callers quote what needs quoting. Otherwise `arguments[0]` is the
    /// executable's path. `input`, when given, is written to stdin.
    public static func execute(_ arguments: [String], loginShell: Bool, timeout: TimeInterval = 20, input: Data? = nil) async throws -> Output {
        guard let first = arguments.first, !first.isEmpty else { throw FetchError.notInstalled("No command given") }
        let name = commandName(arguments)
        let once = Once()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                if loginShell {
                    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    process.arguments = ["-lc", arguments.joined(separator: " ")]
                } else {
                    process.executableURL = URL(fileURLWithPath: first)
                    process.arguments = Array(arguments.dropFirst())
                }
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                let stdin = input.map { _ in Pipe() }
                process.standardInput = stdin ?? FileHandle.nullDevice
                do { try process.run() } catch {
                    if once.claim() { continuation.resume(throwing: FetchError.notInstalled("\(name) not found")) }
                    return
                }
                if let input, let stdin {
                    // A command that exits without reading stdin must not kill Velto with SIGPIPE.
                    signal(SIGPIPE, SIG_IGN)
                    DispatchQueue.global(qos: .utility).async {
                        try? stdin.fileHandleForWriting.write(contentsOf: input)
                        try? stdin.fileHandleForWriting.close()
                    }
                }
                let timer = DispatchWorkItem {
                    if process.isRunning { process.terminate() }
                    // A child the command started can hold the pipes open after the command exits or is killed:
                    // stop waiting for them.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                        if once.claim() { continuation.resume(returning: Output(status: -1, stdout: "", stderr: "", timedOut: true)) }
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                // Drain both pipes while the process runs: a full pipe buffer (64 KB) would block it forever.
                let errors = Box()
                let reading = DispatchGroup()
                reading.enter()
                DispatchQueue.global(qos: .utility).async {
                    errors.data = err.fileHandleForReading.readDataToEndOfFile()
                    reading.leave()
                }
                let stdout = out.fileHandleForReading.readDataToEndOfFile()
                reading.wait()
                process.waitUntilExit()
                timer.cancel()
                guard once.claim() else { return }
                continuation.resume(returning: Output(
                    status: process.terminationStatus,
                    stdout: String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                    stderr: String(decoding: errors.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                    timedOut: process.terminationReason == .uncaughtSignal))
            }
        }
    }

    /// The token in a token command's output: its last non-empty line, trimmed. A login shell can print
    /// its own lines first ("Agent pid 123"), and the whole output must never become a header value.
    public static func tokenLine(_ stdout: String) throws -> String {
        let line = stdout.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? ""
        guard !line.isEmpty else { throw FetchError.credentials("Token command printed nothing") }
        guard !line.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw FetchError.credentials("Token command printed more than one line")
        }
        return line
    }

    /// "docker" for `docker ps …` or `/usr/local/bin/docker`.
    static func commandName(_ arguments: [String]) -> String {
        let first = arguments.first?.split(separator: " ").first.map(String.init) ?? ""
        return (first as NSString).lastPathComponent
    }

    private final class Box: @unchecked Sendable { var data = Data() }
}
