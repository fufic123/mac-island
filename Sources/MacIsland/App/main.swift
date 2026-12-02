import AppKit
import IslandCore

MainActor.assumeIsolated {
    // README screenshots: MacIsland --render-screenshots <folder>
    if let i = CommandLine.arguments.firstIndex(of: "--render-screenshots"), i + 1 < CommandLine.arguments.count {
        _ = NSApplication.shared
        ScreenshotRenderer.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        exit(0)
    }
    // Hidden: the lists the island composes from this Mac's data, written to a file and
    // checked for anything listed twice. No window, nothing saved. MacIsland --dump-lists <file>
    if let i = CommandLine.arguments.firstIndex(of: "--dump-lists"), i + 1 < CommandLine.arguments.count {
        exit(ListDump.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1])))
    }
    // Hidden: types a reply into a running session as the island would, no window.
    // MacIsland --deliver-reply <session-id> <text>
    if let i = CommandLine.arguments.firstIndex(of: "--deliver-reply"), i + 2 < CommandLine.arguments.count {
        let pane = CommandLine.arguments.firstIndex(of: "--tmux-pane").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
        ReplyCLI.run(sessionId: CommandLine.arguments[i + 1], text: CommandLine.arguments[i + 2], tmuxPane: pane)
    }
    // Only one island: if another copy is already running (say, one started at login and
    // one from /Applications), have that one show Settings and quit this one.
    let me = ProcessInfo.processInfo.processIdentifier
    if let id = Bundle.main.bundleIdentifier,
       NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != me }) {
        DistributedNotificationCenter.default().postNotificationName(AppDelegate.openSettingsNotification,
                                                                     object: nil, deliverImmediately: true)
        exit(0)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // A background app, like a menu bar app: no Dock icon and not in ⌘-Tab, even while Settings
    // is open. The menu bar icon opens Settings.
    app.setActivationPolicy(AppPresence.policy(settingsOpen: false).activationPolicy)
    app.run()
}
