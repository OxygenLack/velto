import ServiceManagement
import VeltoCore

/// Reads SMAppService every time: the user can change login items in System Settings, so a stored flag would drift.
/// Each read also copies the answer to UserDefaults, only so `velto settings` can show it.
enum LoginItem {
    static var isEnabled: Bool {
        let enabled = SMAppService.mainApp.status == .enabled
        UserDefaults.standard.set(enabled, forKey: Control.Preference.launchAtLogin.defaultsKey)
        return enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        defer { _ = isEnabled }
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
