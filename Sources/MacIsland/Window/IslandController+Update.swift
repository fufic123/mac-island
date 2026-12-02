import AppKit
import IslandCore
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "update")

/// Looks for a newer release shortly after launch and every few hours. A newer release must be
/// installed before the island is usable again (see UpdateGate): it installs by itself unless
/// "Automatically install updates" is off, in which case the island offers "Update now".
extension IslandController {
    func startUpdateChecks() {
        model.installUpdate = { [weak self] in self?.installUpdate() }
        if let skip = Updater.skipReason {
            log.info("Update checks off: \(String(describing: skip), privacy: .public)")
            return
        }
        scheduleUpdateCheck(lastCheckSucceeded: nil)
    }

    private func scheduleUpdateCheck(lastCheckSucceeded: Bool?) {
        updateTimer?.invalidate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: UpdateSchedule.delay(lastCheckSucceeded: lastCheckSucceeded),
                                           repeats: false) { _ in
            MainActor.assumeIsolated { [weak self] in self?.checkForUpdate() }
        }
    }

    /// `manual`: from the app menu or Settings, so say so when there's nothing new.
    func checkForUpdate(manual: Bool = false) {
        if let skip = Updater.skipReason {
            if manual { alert("Updates are off in this copy of Mac Island (\(String(describing: skip))).") }
            return
        }
        Task {
            var succeeded = false
            do {
                let update = try await Updater.check()
                succeeded = true
                if model.update != update {
                    model.update = update
                    // Can't install here: offer the download instead of holding the island.
                    model.updateError = update == nil ? nil : Updater.cannotInstallReason()
                    if let reason = model.updateError { log.error("Update can't install by itself: \(reason, privacy: .public)") }
                }
                if manual && update == nil { alert("Mac Island \(Updater.currentVersion) is the latest version.") }
                if update != nil {
                    if manual { model.isExpanded = true }
                    if model.updateGate.shouldAutoInstall(enabled: model.prefs.autoInstallUpdates) { installUpdate() }
                }
            } catch {
                log.error("Update check failed: \(error.localizedDescription, privacy: .public)")
                if manual { alert("Couldn't check for updates: \(error.localizedDescription)") }
            }
            scheduleUpdateCheck(lastCheckSucceeded: succeeded)
        }
    }

    private func installUpdate() {
        guard let update = model.update, !model.isUpdating, Updater.skipReason == nil,
              model.updateError == nil else { return }
        model.isUpdating = true
        model.updateError = nil
        Task {
            do {
                try await Updater.install(update)
            } catch {
                log.error("Update failed: \(error.localizedDescription, privacy: .public)")
                model.isUpdating = false
                model.updateError = error.localizedDescription
            }
        }
    }

    private func alert(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
