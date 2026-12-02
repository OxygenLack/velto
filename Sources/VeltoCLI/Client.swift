import AppKit
import VeltoCore

/// Sends one command to the running app and returns its answer. Starts the app in the background when it
/// isn't running: it is the only process that writes the config, reads the Keychain or calls a source.
func send(_ command: Control.Command, timeout: TimeInterval = 20) -> String? {
    if !appIsRunning() { launchApp() }
    var timeout = timeout
    if mayAskFirst(command) {
        // The app asks before it runs a new command, stores a secret or imports: give the user time to answer.
        FileHandle.standardError.write(Data("Confirm in Velto if it asks…\n".utf8))
        timeout = max(timeout, 180)
    }
    let request = Control.Request(command: command)
    guard let reply = ControlSocket.exchange(request, timeout: timeout) else {
        fail("Velto didn't answer. Is it up to date? Check with: velto doctor")
    }
    if let error = reply.error { fail(error) }
    return reply.message
}

/// Whether the app may show a confirmation before carrying out `command` (see `Control.needsConfirmation`).
private func mayAskFirst(_ command: Control.Command) -> Bool {
    switch command {
    case .setSecret, .importSources: return true
    case .saveSource(let source):
        let old = (try? Store.loadConfig())??.sources.first { $0.id == source.id }
        return Control.needsConfirmation(source, old: old, hasSecret: true) != nil
    default: return false
    }
}

/// The Velto.app this CLI ships in (Contents/Helpers/velto), so the app it starts speaks the same version;
/// otherwise whichever copy Launch Services knows.
private func appURL() -> URL? {
    let own = URL(fileURLWithPath: executablePath()).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    if Bundle(url: own)?.bundleIdentifier == Store.bundleID { return own }
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: Store.bundleID)
}

/// Opens Velto without bringing it forward, then waits until it answers a ping.
private func launchApp() {
    guard let url = appURL() else { fail("the Velto app isn't running and Velto.app wasn't found") }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    // The app must read the same folder as this CLI.
    if let home = ProcessInfo.processInfo.environment["VELTO_HOME"] { configuration.environment = ["VELTO_HOME": home] }
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
        if ControlSocket.exchange(Control.Request(command: .ping), timeout: 0.5) != nil { return }
        Thread.sleep(forTimeInterval: 0.2)
    }
    fail("started \(url.path), but it didn't answer within 15 seconds · an older Velto can't take commands; update it")
}
