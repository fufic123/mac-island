import Foundation
import ServiceManagement
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "setup")

/// Starts the app at login: on by default, and switchable in Settings.
@MainActor
enum LoginItem {
    /// Set once opening at login has been turned on by default.
    private static let enabledOnceKey = "enabledOpenAtLoginByDefault"

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Registers or unregisters the app as a login item. Errors are logged, never thrown.
    static func setEnabled(_ enabled: Bool) {
        let service = SMAppService.mainApp
        guard enabled != (service.status == .enabled) else { return }
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            log.error("Login item \(enabled ? "registration" : "removal", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Turns opening at login on once, for new installs and for updates alike. Never again after
    /// that, so turning it off in Settings sticks.
    static func enableOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: enabledOnceKey) else { return }
        setEnabled(true)
        defaults.set(true, forKey: enabledOnceKey)
        Preferences.shared.openAtLogin = isEnabled
    }
}
