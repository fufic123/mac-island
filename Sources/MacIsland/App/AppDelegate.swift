import AppKit
import IslandCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: IslandController?
    private let settings = SettingsWindowController()
    /// The menu bar icon: with no Dock icon, the way to Settings and Quit.
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Kept for its key equivalents (⌘, ⌘Q) while a window of ours is focused.
        NSApp.mainMenu = makeMainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "Mac Island")
        item.menu = makeAppMenu()
        statusItem = item
        controller = IslandController()
        controller?.show()
        settings.model = controller?.model
        settings.onReconnect = { [weak self] in self?.controller?.offerConnect() }
        settings.onCheckForUpdates = { [weak self] in self?.controller?.checkForUpdate(manual: true) }
        if !DemoMode.isOn { LoginItem.enableOnce() }
        // A second copy started from elsewhere quits and asks this one to show Settings.
        DistributedNotificationCenter.default().addObserver(forName: AppDelegate.openSettingsNotification,
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settings.show() }
        }
    }

    static let openSettingsNotification = Notification.Name("com.fufic123.macisland.openSettings")

    @objc private func checkForUpdates() {
        controller?.checkForUpdate(manual: true)
    }

    /// A background app isn't brought forward by the panel itself.
    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func openSettings() {
        settings.show()
    }

    @objc private func connectClaude() {
        controller?.offerConnect()
    }

    /// Opening the app again (Finder, Spotlight, Launchpad) while it runs opens Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings.show()
        return false
    }

    private func makeMainMenu() -> NSMenu {
        let appItem = NSMenuItem()
        appItem.submenu = makeAppMenu()
        let menu = NSMenu()
        menu.addItem(appItem)
        return menu
    }

    private func makeAppMenu() -> NSMenu {
        let name = "Mac Island"
        let appMenu = NSMenu(title: name)
        if DemoMode.isOn {
            appMenu.addItem(withTitle: "Demo Mode: Made-Up Data", action: nil, keyEquivalent: "")
            appMenu.addItem(.separator())
        }
        appMenu.addItem(withTitle: "About \(name)", action: #selector(showAbout), keyEquivalent: "")
        appMenu.items.last?.target = self
        let update = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        update.target = self
        appMenu.addItem(update)
        appMenu.addItem(.separator())
        let prefs = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        let connect = NSMenuItem(title: "Connect to Claude Code…", action: #selector(connectClaude), keyEquivalent: "")
        connect.target = self
        appMenu.addItem(connect)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return appMenu
    }
}

extension AppPresence {
    var activationPolicy: NSApplication.ActivationPolicy {
        switch self {
        case .regular: .regular
        case .accessory: .accessory
        }
    }
}
