import AppKit
import Combine
import SwiftUI
import VeltoCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let monitor = Monitor()
    private let eventRouter = EventRouter()
    private let router = MenuRouter()
    private let notifier = Notifier()
    private var statusItem: NSStatusItem!
    private var menuWindow: MenuWindow!
    private var mainWindow: NSWindow?
    private var snoozeWindow: NSWindow?
    private let navigation = MainNavigation()
    private var subscriptions = Set<AnyCancellable>()
    private var clock: Timer?
    private let network = NetworkGate()
    private lazy var hotKey = HotKey { [weak self] in self?.toggleMenu() }
    private lazy var remote = RemoteControl(
        monitor: monitor,
        show: { [weak self] pane in self?.showWindow(pane, addSource: false) },
        setPreference: { preference, on in
            switch preference {
            case .notifications: UserDefaults.standard.set(on, forKey: Notifier.enabledKey)
            case .menuBarCount: UserDefaults.standard.set(on, forKey: AppDelegate.menuBarCountKey)
            case .globalShortcut: UserDefaults.standard.set(on, forKey: HotKey.enabledKey)
            case .launchAtLogin: try LoginItem.setEnabled(on)
            }
        },
        confirm: { title, detail, action in
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            alert.alertStyle = .warning
            alert.addButton(withTitle: action)
            alert.addButton(withTitle: "Cancel")
            return alert.runModal() == .alertFirstButtonReturn
        })
    static let menuBarCountKey = "menuBarCount"

    func applicationWillTerminate(_ notification: Notification) { remote.stop() }

    /// Links in the menu and the main window come from servers: only http(s) ones open.
    static func openWeb(_ url: URL) {
        guard Alert.web(url.absoluteString) != nil else { return }
        NSWorkspace.shared.open(url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        // Moving Velto.app breaks a Claude Code status line that runs its old CLI path: follow the move.
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/velto").path
        if FileManager.default.isExecutableFile(atPath: helper) { _ = try? ClaudeSettings.repairMoved(veltoPath: helper) }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = Theme.menuBarColorImage
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        // Right-click (or Control-click) opens a quick menu instead of the panel.
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let actions = MenuActions(
            refresh: { [weak self] in self?.monitor.refresh() },
            settings: { [weak self] add in self?.menuWindow.close(); self?.showWindow(.settings, addSource: add) },
            open: { [weak self] url in self?.menuWindow.close(); AppDelegate.openWeb(url) },
            quit: { NSApp.terminate(nil) },
            window: { [weak self] pane in self?.menuWindow.close(); self?.showWindow(pane, addSource: false) },
            edit: { [weak self] id in
                guard let self else { return }
                menuWindow.close()
                navigation.sourcePath = [id]
                showWindow(.sources, addSource: false)
            })
        menuWindow = MenuWindow { [monitor, router] in
            AnyView(MenuPanel { MenuView(monitor: monitor, router: router, actions: actions) })
        }
        menuWindow.onClose = { [weak self] in
            self?.statusItem.button?.highlight(false)
            self?.router.go(.root, animated: false)
        }

        SnoozeEditorWindow.present = { [weak self] alert, sourceID in self?.showSnoozeEditor(alert, in: sourceID) }

        monitor.$snapshot.sink { [weak self] snapshot in self?.updateStatusItem(snapshot) }.store(in: &subscriptions)
        monitor.onNewAlerts = { [weak self] alerts in self?.notifier.post(alerts) }
        monitor.onResolvedAlerts = { [weak self] alerts in self?.notifier.postResolved(alerts) }
        monitor.onEndedAlerts = { [weak self] alerts in self?.notifier.withdraw(alerts) }
        monitor.onReminders = { [weak self] alerts in self?.notifier.postReminders(alerts) }
        monitor.onRecoveredSources = { [weak self] sources in self?.notifier.withdrawOutages(sources) }
        monitor.onOutages = { [weak self] down, up in self?.notifier.postOutages(down: down, up: up) }
        monitor.onInfrastructureEvents = { [weak self] events in self?.eventRouter.receive(events) }
        eventRouter.isCurrent = { [weak self] event, now in self?.monitor.isCurrent(event, at: now) == true }
        notifier.config = { [weak self] in self?.monitor.config ?? Config() }
        notifier.onOpen = { [weak self] id in self?.showMenu(on: .source(id)) }
        notifier.onPause = { [weak self] until in self?.monitor.pauseNotifications(until: until) }
        notifier.onSnoozeAll = { [weak self] until in self?.monitor.snoozeAll(until: until) }
        notifier.onSnooze = { [weak self] sourceID, alertID, name, until in
            guard let self else { return }
            let alert = monitor.snapshot.sources.first { $0.id == sourceID }?.alerts.first { $0.id == alertID }
                ?? Alert(id: alertID, name: name, severity: .none)
            monitor.snooze(alert, in: sourceID, scope: .alert, until: until)
        }
        notifier.start()
        // Staleness depends on the clock, not only on new data, so the title is re-evaluated regularly.
        clock = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self.map { $0.updateStatusItem($0.monitor.snapshot) } }
        }
        remote.start()
        DistributedNotificationCenter.default().addObserver(forName: Store.refreshNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.monitor.refresh() }
        }
        // Waking from sleep: the cached state is old, check now instead of waiting for the timer.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.monitor.resetEventBaselines() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.monitor.resetEventBaselines()
                self?.monitor.refresh()
            }
        }

        // Settings toggles for the menu bar count and the global shortcut live in UserDefaults.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.hotKey.apply()
                self.map { $0.updateStatusItem($0.monitor.snapshot) }
            }
        }
        hotKey.apply()

        network.onChange = { [weak self] in self?.monitor.networkChanged() }
        network.start()
        monitor.start()
        // A first launch shows the Sources page and its suggestions; nothing is added until the user picks.
        switch LaunchWindow.decide(config: monitor.config, hasImportNotes: !monitor.importNotes.isEmpty,
                                   hasConfigError: monitor.configError != nil) {
        case .sources?: showWindow(.sources, addSource: false)
        case .settings?: showWindow(.settings, addSource: false)
        case nil: break
        }
    }

    /// Opening the app from Finder, Spotlight or the Dock shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(nil, addSource: false)
        return false
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true { showQuickMenu() } else { toggleMenu() }
    }

    private func toggleMenu() {
        guard let button = statusItem.button else { return }
        menuWindow.toggle(below: button)
        if menuWindow.isOpen { button.highlight(true) }
    }

    /// Opens the menu on `route`, or moves an open one there.
    private func showMenu(on route: MenuRoute) {
        guard let button = statusItem.button else { return }
        router.go(route, animated: menuWindow.isOpen)
        guard !menuWindow.isOpen else { return }
        menuWindow.open(below: button)
        button.highlight(true)
    }

    @objc private func openSettings() { showWindow(.settings, addSource: false) }
    @objc private func checkNow() { monitor.refresh() }
    @objc private func openWindow() { showWindow(nil, addSource: false) }
    @objc private func addSource() { showWindow(.sources, addSource: true) }
    @objc private func showRouting() { showWindow(.routing, addSource: false) }
    @objc private func toggleDeliveryPause() { eventRouter.setPaused(!eventRouter.settings.paused) }
    @objc private func showPane(_ sender: NSMenuItem) { showWindow(Pane.allCases[sender.tag], addSource: false) }
    @objc private func pauseNotifications(_ sender: NSMenuItem) {
        monitor.pauseNotifications(until: sender.tag < 0 ? nil : Snooze.presets()[sender.tag].until)
    }
    @objc private func snoozeAllFiring() { monitor.snoozeAll(until: Snooze.presets()[0].until) }

    /// The right-click menu: the everyday actions without opening anything.
    private func showQuickMenu() {
        let status = Status(snapshot: monitor.snapshot)
        let menu = NSMenu()
        let header = menu.addItem(withTitle: "Velto · \(status.headline)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "Check Now", action: #selector(checkNow), keyEquivalent: "r").target = self
        if status.firing > 0 {
            menu.addItem(withTitle: "Snooze All Firing for 1 Hour", action: #selector(snoozeAllFiring), keyEquivalent: "").target = self
        }
        menu.addItem(pauseMenuItem())
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Velto", action: #selector(openWindow), keyEquivalent: "o").target = self
        menu.addItem(withTitle: "Add Source…", action: #selector(addSource), keyEquivalent: "n").target = self
        menu.addItem(withTitle: "Routing…", action: #selector(showRouting), keyEquivalent: "").target = self
        if !eventRouter.settings.destinations.isEmpty {
            let pause = eventRouter.settings.paused ? "Resume Event Delivery" : "Pause Event Delivery"
            menu.addItem(withTitle: pause, action: #selector(toggleDeliveryPause), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Velto", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    /// "Pause Notifications" with the snooze presets, or "Resume Notifications" while paused.
    private func pauseMenuItem() -> NSMenuItem {
        if let until = monitor.config.notificationsPausedUntil, until > Date() {
            let item = NSMenuItem(title: "Resume Notifications (paused until \(Format.clock(until)))", action: #selector(pauseNotifications(_:)), keyEquivalent: "")
            item.tag = -1
            item.target = self
            return item
        }
        let item = NSMenuItem(title: "Pause Notifications", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for (index, preset) in Snooze.presets().enumerated() {
            let entry = submenu.addItem(withTitle: preset.label, action: #selector(pauseNotifications(_:)), keyEquivalent: "")
            entry.tag = index
            entry.target = self
        }
        item.submenu = submenu
        return item
    }

    private func updateStatusItem(_ snapshot: Snapshot) {
        let status = Status(snapshot: snapshot)
        guard let button = statusItem.button else { return }
        let showCount = UserDefaults.standard.object(forKey: Self.menuBarCountKey) as? Bool ?? true
        let text = showCount ? status.compact : ""
        // Digits stay monospaced so the item doesn't jitter as the count changes.
        button.attributedTitle = NSAttributedString(string: text.isEmpty ? "" : " " + text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
            .baselineOffset: 0.5,
        ])
        let paused = monitor.config.notificationsPausedUntil.flatMap { $0 > Date() ? "\nNotifications paused until \(Format.clock($0))" : nil } ?? ""
        button.toolTip = "Velto · \(status.headline)\n\(status.detail())" + paused
        button.setAccessibilityLabel("Velto, \(status.headline)")
        // Stale or unreachable dims the mark: the number shown is not current.
        button.appearsDisabled = status.health == .stale || status.health == .offline
    }

    /// Shows the main window, on `pane` if given. While it is open Velto is a regular app with a Dock
    /// icon and menu bar, like any windowed Mac app; closing it returns Velto to the menu bar only.
    func showWindow(_ pane: Pane?, addSource: Bool) {
        if mainWindow == nil {
            let actions = MainWindowActions(
                showMenu: { [weak self] in self?.showMenu(on: .root) },
                open: { AppDelegate.openWeb($0) })
            let hosting = NSHostingController(rootView: MainView(monitor: monitor, navigation: navigation, notifier: notifier,
                                                                actions: actions, eventRouter: eventRouter))
            let window = NSWindow(contentViewController: hosting)
            // Hidden in the glass title bar, but still what the Window menu and Mission Control show.
            navigation.$pane.sink { [weak window] pane in window?.title = (pane ?? .overview).title }.store(in: &subscriptions)
            Glass.configure(window)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 1080, height: 760))
            window.center()
            window.setFrameAutosaveName("VeltoMain")
            mainWindow = window
        }
        if let pane { navigation.pane = pane }
        if addSource { navigation.addSource(in: monitor) }
        NSApp.setActivationPolicy(.regular)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The custom snooze and silence editor, one at a time: opening it again replaces the alert it edits.
    private func showSnoozeEditor(_ alert: Alert, in sourceID: UUID) {
        menuWindow.close()
        let window = snoozeWindow ?? {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 720), styleMask: [], backing: .buffered, defer: false)
            Glass.configure(window)
            window.isReleasedWhenClosed = false
            window.title = "Snooze"
            window.center()
            snoozeWindow = window
            return window
        }()
        window.contentViewController = NSHostingController(rootView: SnoozeEditor(monitor: monitor, alert: alert, sourceID: sourceID) { [weak window] in
            window?.close()
        })
        window.setContentSize(NSSize(width: 640, height: 720))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    /// A menu-bar app shows no menu bar, but its windows still get ⌘Q, ⌘W and the edit shortcuts only
    /// through main-menu key equivalents. Without this, pasting a URL into Settings does nothing.
    private func installMainMenu() {
        let app = NSMenu(title: "Velto")
        app.addItem(withTitle: "About Velto", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "Check Now", action: #selector(checkNow), keyEquivalent: "r").target = self
        app.addItem(withTitle: "Add Source…", action: #selector(addSource), keyEquivalent: "n").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Velto", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Velto", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let view = NSMenu(title: "View")
        for (index, pane) in Pane.allCases.enumerated() {
            let key = pane == .routing ? "5" : pane == .settings ? "4" : "\(index + 1)"
            let item = view.addItem(withTitle: pane.title, action: #selector(showPane(_:)), keyEquivalent: key)
            item.tag = index
            item.target = self
        }
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = window
        let main = NSMenu()
        for submenu in [app, edit, view, window] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }
}
