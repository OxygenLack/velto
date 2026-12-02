import Foundation

/// Containers that need attention, from `docker ps` in the login shell: works with Docker Desktop,
/// OrbStack, Colima, Podman's shim and remote hosts through `docker context`.
public struct Docker: Integration {
    public init() {}
    public var kind: SourceKind { .docker }
    public var label: String { "Docker" }
    public var group: IntegrationGroup { .local }
    public var needsURL: Bool { false }
    public var incompleteHint: String { "Context may only contain letters, digits, dots, dashes and underscores" }
    public var authMethods: [AuthMethod] { [] }

    public func endpoint(for source: Source) -> URL? { nil }
    public func isComplete(_ source: Source) -> Bool { Self.validContext(source.dockerContext) }

    /// The context goes into a shell command, so only plain names are allowed.
    public static func validContext(_ context: String) -> Bool {
        let trimmed = context.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    /// Only the fields Velto reads: `{{json .}}` would carry each container's full command line.
    static let format = #"'{"ID":{{json .ID}},"Names":{{json .Names}},"Image":{{json .Image}},"State":{{json .State}},"Status":{{json .Status}},"Labels":{{json .Labels}}}'"#

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        guard let docker = await Self.locate() else { throw FetchError.notInstalled(Self.notFound) }
        let context = source.dockerContext.trimmingCharacters(in: .whitespaces)
        let prefix = [docker] + (context.isEmpty ? [] : ["--context", context])
        let containers = Self.parse(try await Self.run(prefix + ["ps", "-a", "--no-trunc", "--format", Self.format], timeout: 15))
        var inspected: [String: Inspection] = [:]
        let unclear = Self.needsInspect(containers)
        // An inspect failure leaves those containers quiet rather than failing the source.
        if !unclear.isEmpty, let text = try? await Self.run(prefix + ["inspect", "--format", Self.inspectFormat] + unclear, timeout: 15) {
            inspected = Self.parseInspect(text)
        }
        return SourceResult(alerts: Self.alerts(containers, inspected: inspected))
    }

    public func suggestion() async -> Suggestion? {
        guard let docker = await Self.locate() else { return nil }
        let platform = (try? await Shell.run([docker, "version", "--format", "'{{.Server.Platform.Name}}'"], loginShell: true, timeout: 3)) ?? ""
        let name = platform.contains("OrbStack") ? "Docker · OrbStack" : platform.contains("Docker Desktop") ? "Docker · Docker Desktop" : "Docker"
        return Suggestion(source: Source(name: name, kind: .docker))
    }

    static let notFound = "docker not found · install Docker or OrbStack"

    /// Runs docker in the login shell (for DOCKER_HOST and friends) and names the usual failures.
    /// All of stderr is searched: a login shell may print its own noise before docker's message. A zero
    /// exit is success whatever stderr says, since that noise can contain "command not found" for other tools.
    static func run(_ arguments: [String], timeout: TimeInterval) async throws -> String {
        let output = try await Shell.execute(arguments, loginShell: true, timeout: timeout)
        if output.timedOut { throw FetchError.unavailable("docker timed out after \(Int(timeout))s") }
        if output.status == 0 { return output.stdout }
        if output.status == 127 || output.stderr.contains("command not found") { throw FetchError.notInstalled(notFound) }
        if output.stderr.contains("Cannot connect to the Docker daemon") || output.stderr.contains("Is the docker daemon running")
            || output.stderr.contains("docker daemon is not running")
            // Newer CLIs, e.g. with OrbStack stopped: "failed to connect to the docker API at unix://…".
            || output.stderr.contains("failed to connect to the docker API") {
            throw FetchError.unavailable("Docker isn't running")
        }
        let detail = output.stderr.split(whereSeparator: \.isNewline).last.map { ": " + $0.prefix(120) } ?? ""
        throw FetchError.unavailable("docker failed (exit \(output.status))\(detail)")
    }

    // MARK: Finding the CLI

    /// A `docker` defined as a shell function in `.zshrc` is invisible to `zsh -lc`, which skips `.zshrc`,
    /// so the usual install paths are tried after the login shell's PATH.
    static func executable(loginShellPath: String?, fileExists: (String) -> Bool) -> String? {
        if let path = loginShellPath, path.hasPrefix("/"), fileExists(path) { return path }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/docker", "/usr/local/bin/docker", home + "/.orbstack/bin/docker",
                "/Applications/Docker.app/Contents/Resources/bin/docker"].first(where: fileExists)
    }

    public static func executable(fileExists: (String) -> Bool) -> String? { executable(loginShellPath: nil, fileExists: fileExists) }

    private static let cache = PathCache()

    /// Found once per app run; looked up again after a miss, so installing Docker later is noticed.
    static func locate() async -> String? {
        if let cached = await cache.path { return cached }
        let lookup = try? await Shell.run(["command -v docker"], loginShell: true, timeout: 3)
        let shellPath = lookup?.split(whereSeparator: \.isNewline).last.map(String.init)
        let found = executable(loginShellPath: shellPath) { FileManager.default.isExecutableFile(atPath: $0) }
        await cache.set(found)
        return found
    }

    private actor PathCache {
        var path: String?
        func set(_ value: String?) { path = value }
    }

    // MARK: Pure rules

    public struct Container: Sendable, Equatable {
        public var id: String
        public var name: String
        public var image: String
        public var state: String
        public var status: String
        public var labels: [String: String]
    }

    /// One JSON object per line. `Labels` is `k=v,k=v`; a piece without `=` belongs to the previous value.
    public static func parse(_ lines: String) -> [Container] {
        struct Line: Decodable {
            let ID: String
            let Names: String?
            let Image: String?
            let State: String?
            let Status: String?
            let Labels: String?
        }
        return lines.split(whereSeparator: \.isNewline).compactMap { line in
            guard let row = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)) else { return nil }
            var labels: [String: String] = [:]
            var lastKey: String?
            for piece in (row.Labels ?? "").split(separator: ",", omittingEmptySubsequences: false) where !piece.isEmpty {
                if let equals = piece.firstIndex(of: "=") {
                    let key = String(piece[..<equals])
                    labels[key] = String(piece[piece.index(after: equals)...])
                    lastKey = key
                } else if let key = lastKey {
                    labels[key, default: ""] += "," + piece
                }
            }
            return Container(id: row.ID, name: row.Names ?? row.ID, image: row.Image ?? "", state: row.State ?? "", status: row.Status ?? "", labels: labels)
        }
    }

    /// 137 from `Exited (137) 4 minutes ago`.
    public static func exitCode(_ status: String) -> Int? {
        guard let open = status.range(of: "Exited ("), let close = status[open.upperBound...].firstIndex(of: ")") else { return nil }
        return Int(status[open.upperBound..<close])
    }

    static let composeProject = "com.docker.compose.project"
    static let inspectFormat = "'{{.Id}} {{.State.OOMKilled}} {{.HostConfig.RestartPolicy.Name}}'"

    public struct Inspection: Sendable, Equatable {
        public var oomKilled: Bool
        public var restartPolicy: String
        public init(oomKilled: Bool, restartPolicy: String) { self.oomKilled = oomKilled; self.restartPolicy = restartPolicy }
    }

    /// `<id> <oomKilled> <policy>` lines from `docker inspect`.
    public static func parseInspect(_ text: String) -> [String: Inspection] {
        var result: [String: Inspection] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            result[parts[0]] = Inspection(oomKilled: parts[1] == "true", restartPolicy: parts.count > 2 ? parts[2] : "")
        }
        return result
    }

    /// 143 (SIGTERM) and 130 (SIGINT) are what `docker stop` and Ctrl-C leave behind: someone stopped it.
    static func stoppedOnPurpose(_ code: Int) -> Bool { code == 143 || code == 130 }

    /// Exit codes that may mean a crash. 137 (SIGKILL) is also what `docker stop` leaves after its timeout,
    /// so it only counts when the kernel killed the container for memory.
    private static func failedExit(_ container: Container) -> Int? {
        guard container.state == "exited", let code = exitCode(container.status), code != 0, !stoppedOnPurpose(code) else { return nil }
        return code
    }

    /// A full or short container ID. Anything else is never passed on: the IDs go into a `zsh -lc` line.
    public static func isContainerID(_ id: String) -> Bool {
        id.range(of: "^[0-9a-f]{12,64}$", options: .regularExpression) != nil
    }

    /// Exits only `docker inspect` can judge: no Compose label (restart policy unknown) or 137 (OOM or a stop?).
    public static func needsInspect(_ containers: [Container]) -> [String] {
        containers.filter { container in
            guard isContainerID(container.id), let code = failedExit(container) else { return false }
            return container.labels[composeProject] == nil || code == 137
        }.map(\.id)
    }

    /// Unhealthy, restarting and dead containers are critical. A container that exited with an error is
    /// critical only when something meant it to run (a Compose project or a restart policy) and it wasn't
    /// stopped on purpose.
    public static func alerts(_ containers: [Container], inspected: [String: Inspection]) -> [Alert] {
        containers.compactMap { container -> Alert? in
            var broken = false
            var summary = container.status
            switch container.state {
            case "running": broken = container.status.contains("(unhealthy)")
            case "restarting", "dead": broken = true
            case "exited":
                guard let code = failedExit(container) else { break }
                let info = inspected[container.id]
                let policy = info?.restartPolicy ?? ""
                let meantToRun = container.labels[composeProject] != nil || !(policy.isEmpty || policy == "no")
                let crashed = code != 137 || info?.oomKilled == true
                broken = meantToRun && crashed
                if code == 137 { summary += " · out of memory" }
            default: break
            }
            guard broken else { return nil }
            var labels: [String: String] = [:]
            labels["compose_project"] = container.labels[composeProject]
            labels["compose_service"] = container.labels["com.docker.compose.service"]
            return Alert(id: "docker:\(container.id)", name: container.name, severity: .critical,
                         target: container.image.isEmpty ? nil : container.image, summary: summary, labels: labels)
        }.sorted(by: AlertParser.order)
    }
}
