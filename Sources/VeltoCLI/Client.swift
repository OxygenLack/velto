import AppKit
import VeltoCore

/// Sends one command to the running app and returns its answer. Starts the app in the background when it
/// isn't running: it is the only process that writes the config, reads the Keychain or calls a source.
func send(_ command: Control.Command, timeout: TimeInterval = 20) -> String? {
    if !appIsRunning() { launchApp() }
    let request = Control.Request(command: command)
    guard let reply = exchange(request, timeout: timeout) else {
        fail("Velto didn't answer. Is it up to date? Check with: velto doctor")
    }
    if let error = reply.error { fail(error) }
    return reply.message
}

/// Sends a request and waits for the reply with the same id.
private func exchange(_ request: Control.Request, timeout: TimeInterval) -> Control.Reply? {
    final class Box: @unchecked Sendable { var reply: Control.Reply? }
    let box = Box()
    let center = DistributedNotificationCenter.default()
    let observer = center.addObserver(forName: Control.replyNotification, object: nil, queue: nil) { note in
        guard let reply = Control.decode(Control.Reply.self, from: note.userInfo), reply.id == request.id else { return }
        box.reply = reply
    }
    defer { center.removeObserver(observer) }
    center.postNotificationName(Control.requestNotification, object: nil, userInfo: Control.encode(request), deliverImmediately: true)
    let deadline = Date().addingTimeInterval(timeout)
    while box.reply == nil, Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    return box.reply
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
        if exchange(Control.Request(command: .ping), timeout: 0.5) != nil { return }
    }
    fail("started \(url.path), but it didn't answer within 15 seconds · an older Velto can't take commands; update it")
}
