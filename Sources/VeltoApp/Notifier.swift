import AppKit
import UserNotifications
import VeltoCore

/// Native notifications for alerts that start firing. "New" means absent from the same source's previous
/// successful check, so a source coming back online, or a first check, never floods the screen.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let enabledKey = "notifyNewAlerts"
    /// Clicking a notification opens the menu on that source.
    var onOpen: ((UUID) -> Void)?
    /// "Snooze" buttons on a notification: source id, alert id, alert name, until.
    var onSnooze: ((UUID, String, String, Date) -> Void)?
    /// "Snooze All 1 Hour" on a batch notification.
    var onSnoozeAll: ((Date) -> Void)?
    /// "Pause Notifications 1 Hour" on a batch notification.
    var onPause: ((Date) -> Void)?
    /// Read when posting, so sound follows Settings without being passed around.
    var config: () -> Config = { Config() }

    private nonisolated static let alertCategory = "alert"
    private nonisolated static let linkCategory = "alert-link"
    private nonisolated static let batchCategory = "batch"
    private nonisolated static let snoozeHour = "snooze-1h"
    private nonisolated static let snoozeFour = "snooze-4h"
    private nonisolated static let snoozeTomorrow = "snooze-tomorrow"
    private nonisolated static let openLink = "open-link"
    private nonisolated static let snoozeAllHour = "snooze-all-1h"
    private nonisolated static let pauseHour = "pause-1h"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// UNUserNotificationCenter needs a real app bundle; under `swift run` there is none.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    func start() {
        center?.delegate = self
        let snoozes = [
            UNNotificationAction(identifier: Self.snoozeHour, title: "Snooze 1 Hour"),
            UNNotificationAction(identifier: Self.snoozeFour, title: "Snooze 4 Hours"),
            UNNotificationAction(identifier: Self.snoozeTomorrow, title: "Snooze Until Tomorrow"),
        ]
        center?.setNotificationCategories([
            UNNotificationCategory(identifier: Self.alertCategory, actions: snoozes, intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.linkCategory,
                                   actions: [UNNotificationAction(identifier: Self.openLink, title: "Open in Browser", options: .foreground)] + snoozes,
                                   intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.batchCategory, actions: [
                UNNotificationAction(identifier: Self.snoozeAllHour, title: "Snooze All 1 Hour"),
                UNNotificationAction(identifier: Self.pauseHour, title: "Pause Notifications 1 Hour"),
            ], intentIdentifiers: []),
        ])
        if Self.isEnabled { requestAuthorization() }
    }

    func requestAuthorization() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Whether macOS lets Velto notify at all. Nil when running without an app bundle.
    func authorization() async -> UNAuthorizationStatus? {
        guard let center else { return nil }
        return await center.notificationSettings().authorizationStatus
    }

    static func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }

    func post(_ new: [(source: SourceSnapshot, alert: Alert)]) {
        guard Self.isEnabled, let center, !new.isEmpty else { return }
        // More than three at once is one event (a network blip, a deploy); one summary says that better.
        if new.count > 3 {
            let content = batch(title: "\(new.count) new alerts", new)
            content.categoryIdentifier = Self.batchCategory
            if config().sound.plays(for: new.map(\.alert.severity).min() ?? .none) { content.sound = .default }
            add(content, id: "batch-\(UUID().uuidString)", in: center)
            return
        }
        for (source, alert) in new {
            let content = alertContent(alert, in: source)
            content.title = alert.name
            content.body = alert.summary ?? (alert.severity == .none ? "Firing" : "\(alert.severity.label) · firing")
            add(content, id: id(source, alert), in: center)
        }
    }

    /// An alert that got worse under the same id, re-posted under its own id so it replaces the first
    /// notification, with the sound of its new severity.
    func postEscalated(_ worse: [(source: SourceSnapshot, alert: Alert)]) {
        guard Self.isEnabled, let center, !worse.isEmpty else { return }
        if worse.count > 3 {
            let content = batch(title: "\(worse.count) alerts got worse", worse)
            content.categoryIdentifier = Self.batchCategory
            if config().sound.plays(for: worse.map(\.alert.severity).min() ?? .none) { content.sound = .default }
            add(content, id: "escalated-\(UUID().uuidString)", in: center)
            return
        }
        for (source, alert) in worse {
            let content = alertContent(alert, in: source)
            content.title = alert.name
            content.body = "Now \(alert.severity.label.lowercased())" + (alert.summary.map { " · \($0)" } ?? "")
            add(content, id: id(source, alert), in: center)
        }
    }

    /// "Still firing": the same alert, re-posted under its own id so it replaces the first notification.
    func postReminders(_ due: [(source: SourceSnapshot, alert: Alert)]) {
        guard Self.isEnabled, let center, !due.isEmpty else { return }
        if due.count > 3 {
            let content = batch(title: "\(due.count) critical alerts still firing", due)
            content.categoryIdentifier = Self.batchCategory
            add(content, id: "reminder-batch-\(UUID().uuidString)", in: center)
            return
        }
        for (source, alert) in due {
            let content = alertContent(alert, in: source)
            content.title = "Still firing: \(alert.name)"
            let since = (alert.activeAt ?? alert.firstSeen).map { " for \(Format.duration(Date().timeIntervalSince($0)))" } ?? ""
            content.body = "Firing\(since)" + (alert.summary.map { " · \($0)" } ?? "")
            add(content, id: id(source, alert), in: center)
        }
    }

    func postResolved(_ ended: [(source: SourceSnapshot, alert: Alert)]) {
        guard Self.isEnabled, let center, !ended.isEmpty else { return }
        if ended.count > 3 {
            add(batch(title: "\(ended.count) alerts resolved", ended), id: "resolved-batch-\(UUID().uuidString)", in: center)
            return
        }
        for (source, alert) in ended {
            let content = UNMutableNotificationContent()
            content.title = "Resolved: \(alert.name)"
            content.subtitle = [source.name, alert.target].compactMap { $0 }.joined(separator: " · ")
            let lasted = alert.activeAt ?? alert.firstSeen
            content.body = lasted.map { "Stopped firing after \(Format.duration(Date().timeIntervalSince($0)))" } ?? "Stopped firing"
            content.threadIdentifier = source.id.uuidString
            content.userInfo = ["source": source.id.uuidString]
            add(content, id: "resolved-\(source.id.uuidString)-\(alert.id)", in: center)
        }
    }

    /// A resolved alert's "firing" notification is out of date: take it out of Notification Center.
    func withdraw(_ ended: [(source: SourceSnapshot, alert: Alert)]) {
        guard let center, !ended.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: ended.map { id($0.source, $0.alert) })
    }

    func postOutages(down: [SourceSnapshot], up: [SourceSnapshot]) {
        guard Self.isEnabled, let center else { return }
        for source in down {
            let content = UNMutableNotificationContent()
            content.title = "\(source.name) is unreachable"
            content.body = (source.error ?? "The last checks failed") + ". Showing cached alerts."
            content.threadIdentifier = source.id.uuidString
            content.userInfo = ["source": source.id.uuidString]
            if config().sound != .never { content.sound = .default }
            add(content, id: "outage-\(source.id.uuidString)", in: center)
        }
        for source in up {
            center.removeDeliveredNotifications(withIdentifiers: ["outage-\(source.id.uuidString)"])
            let content = UNMutableNotificationContent()
            content.title = "\(source.name) is back"
            content.body = source.attention() == 0 ? "Reachable again · all clear" : "Reachable again · \(source.attention()) firing"
            content.threadIdentifier = source.id.uuidString
            content.userInfo = ["source": source.id.uuidString]
            add(content, id: "recovered-\(source.id.uuidString)", in: center)
        }
    }

    /// From Settings: proves notifications reach the screen, with the sound the settings would use.
    /// Returns what happened, so a silent failure is never silent.
    func postTest() async -> String {
        guard let center else { return "Notifications need the installed app, not `swift run`." }
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
            catch { return "macOS refused the permission request: \(error.localizedDescription)" }
            status = await center.notificationSettings().authorizationStatus
        }
        switch status {
        case .denied: return "Blocked: allow Velto in System Settings → Notifications."
        case .notDetermined: return "macOS hasn't asked for permission yet. Try again, then choose Allow."
        default: break
        }
        let settings = await center.notificationSettings()
        let content = UNMutableNotificationContent()
        content.title = "Velto notifications work"
        content.body = "Alerts that start firing will look like this."
        if config().sound.plays(for: .critical) { content.sound = .default }
        do {
            try await center.add(UNNotificationRequest(identifier: "test-\(UUID().uuidString)", content: content, trigger: nil))
        } catch {
            return "Couldn't post: \(error.localizedDescription)"
        }
        if settings.alertStyle == .none {
            return "Sent, but the alert style is None: it goes straight to Notification Center. Choose Banners in System Settings → Notifications → Velto."
        }
        return "Sent. Nothing on screen? Check Focus / Do Not Disturb."
    }

    private func alertContent(_ alert: Alert, in source: SourceSnapshot) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.subtitle = [source.name, alert.target].compactMap { $0 }.joined(separator: " · ")
        content.threadIdentifier = source.id.uuidString
        var info: [String: String] = ["source": source.id.uuidString, "alert": alert.id, "name": alert.name]
        if let link = alert.safeURL ?? alert.runbookURL {
            info["link"] = link.absoluteString
            content.categoryIdentifier = Self.linkCategory
        } else {
            content.categoryIdentifier = Self.alertCategory
        }
        content.userInfo = info
        if config().sound.plays(for: alert.severity) { content.sound = .default }
        return content
    }

    /// "HighCPU, DiskFull and 3 more" over the source names.
    private func batch(title: String, _ items: [(source: SourceSnapshot, alert: Alert)]) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        var seen = Set<String>()
        let names = items.map(\.alert.name).filter { seen.insert($0).inserted }
        let shown = names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " and \(names.count - 2) more" : "")
        content.subtitle = Array(Set(items.map(\.source.name))).sorted().joined(separator: ", ")
        content.body = shown
        content.userInfo = ["source": items[0].source.id.uuidString]
        return content
    }

    private func id(_ source: SourceSnapshot, _ alert: Alert) -> String { "\(source.id.uuidString)-\(alert.id)" }

    private func add(_ content: UNMutableNotificationContent, id: String, in center: UNUserNotificationCenter) {
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let presets = Snooze.presets()
        switch action {
        case Self.pauseHour:
            await MainActor.run { onPause?(presets[0].until) }
            return
        case Self.snoozeAllHour:
            await MainActor.run { onSnoozeAll?(presets[0].until) }
            return
        case Self.openLink:
            if let link = Alert.web(info["link"] as? String) { await MainActor.run { _ = NSWorkspace.shared.open(link) } }
            return
        default: break
        }
        guard let id = (info["source"] as? String).flatMap(UUID.init(uuidString:)) else { return }
        let snooze = [Self.snoozeHour: 0, Self.snoozeFour: 1, Self.snoozeTomorrow: 2][action]
        if let snooze, let alertID = info["alert"] as? String, let name = info["name"] as? String {
            await MainActor.run { onSnooze?(id, alertID, name, presets[snooze].until) }
            return
        }
        if action == UNNotificationDismissActionIdentifier { return }
        await MainActor.run { onOpen?(id) }
    }
}
