import AppKit
import VeltoCore

let app = NSApplication.shared
#if DEBUG
// `VELTO_SNAPSHOTS=<dir> swift run VeltoApp` renders the menu states to PNG for layout review, then quits.
if let directory = ProcessInfo.processInfo.environment["VELTO_SNAPSHOTS"] {
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        Snapshots.render(to: URL(fileURLWithPath: directory))
        exit(0)
    }
    app.run()
}
#endif
// One running app per Velto folder: a second copy would write the same config and snapshot. Checked
// before the app delegate exists, since creating it loads and saves the config.
let instanceLock = InstanceLock.acquire()
let otherInstance = NSRunningApplication.runningApplications(withBundleIdentifier: Store.bundleID)
    .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
if instanceLock == nil || otherInstance != nil {
    otherInstance?.activate(options: [])
    exit(0)
}
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
