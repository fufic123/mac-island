import AppKit
import IslandCore
import SwiftUI

/// The Settings window: opened from the menu bar icon, ⌘, and by opening the app again.
/// The app stays a background app while it's open; it only comes forward and takes focus.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    var onReconnect: () -> Void = {}
    var onCheckForUpdates: () -> Void = {}
    /// The island's model, for the update's state and "Update now".
    var model: IslandModel?

    func show() {
        if window == nil {
            let view = SettingsView(
                prefs: Preferences.shared,
                model: model,
                onReconnect: { [weak self] in self?.onReconnect() },
                onCheckForUpdates: { [weak self] in self?.onCheckForUpdates() }
            )
            let hosting = NSHostingController(rootView: view)
            // The window's size is ours: SwiftUI's ideal size would grow it to the whole form.
            hosting.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsWindowLayout.preferredSize),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.contentViewController = hosting
            window.title = "Mac Island Settings"
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentMinSize = SettingsWindowLayout.minimumSize
            window.collectionBehavior.insert(.moveToActiveSpace)
            self.window = window
            place(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Opens at its preferred size, shrunk to fit the screen with the mouse (or the main one).
    private func place(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return window.center() }
        window.setFrame(SettingsWindowLayout.frame(for: SettingsWindowLayout.preferredSize, in: visible), display: false)
    }
}


struct SettingsView: View {
    let prefs: Preferences
    var model: IslandModel? = nil
    let onReconnect: () -> Void
    let onCheckForUpdates: () -> Void

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    var body: some View {
        Form {
            Section("Look") {
                Picker("Design", selection: Binding(get: { prefs.design }, set: { prefs.design = $0 })) {
                    ForEach(Design.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Crystal is a black island lit at its rim. Liquid Glass is smoked glass over a blur of your desktop, with slow liquid color.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("What the island shows") {
                Picker("Idle sessions", selection: Binding(get: { prefs.idleMode }, set: { prefs.idleMode = $0 })) {
                    ForEach(IdleMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Idle: Claude finished and you've seen it, or the terminal is just open. Collapse folds them into a “+N idle” row.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Hide Desktop chats idle longer than",
                       selection: Binding(get: { prefs.desktopIdleLimit }, set: { prefs.desktopIdleLimit = $0 })) {
                    ForEach(DesktopIdleLimit.allCases) { Text($0.title).tag($0) }
                }
                Text("Claude Desktop keeps its Code chats running, so old ones would stay idle forever. A hidden chat comes back as soon as something happens in it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Finished light", selection: Binding(get: { prefs.finishedGlow }, set: { prefs.finishedGlow = $0 })) {
                    ForEach(FinishedGlow.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Until opened keeps the purple light on until you open the session or jump to it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Show plan limits", isOn: Binding(get: { prefs.showLimits }, set: { prefs.showLimits = $0 }))
                Text("How much of your Claude plan's 5-hour and weekly limits is used, as Claude Code last reported it. Read on this Mac from Claude Code's status line; nothing is fetched.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Show cost", isOn: Binding(get: { prefs.showCost }, set: { prefs.showCost = $0 }))
                Text("What sessions would cost at API prices. On a Pro, Max or Team plan nothing is billed per token.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Claude jobs") {
                Text("Jobs are scheduled tasks that repeat, from any of these sources. They fill the Jobs page and the clock on the collapsed island, which blinks while a run's response is unread; one-off tasks are left out.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Open job reports automatically", isOn: Binding(get: { prefs.openJobReports }, set: { prefs.openJobReports = $0 }))
                Text("When a run finishes, the island opens on its response and stays open until you close it. It counts as read once you click or scroll in it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Show upcoming jobs", isOn: Binding(get: { prefs.showUpcoming }, set: { prefs.showUpcoming = $0 }))
                Toggle("Start with upcoming jobs expanded",
                       isOn: Binding(get: { prefs.upcomingExpanded }, set: { prefs.upcomingExpanded = $0 }))
                    .disabled(!prefs.showUpcoming)
                Text("Upcoming lists every job's schedule on the Jobs page, folded into one row like idle sessions unless it starts expanded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Show recent runs", isOn: Binding(get: { prefs.showRecentRuns }, set: { prefs.showRecentRuns = $0 }))
                Stepper(value: Binding(get: { prefs.recentRunsCount }, set: { prefs.recentRunsCount = $0 }),
                        in: Preferences.recentRunsRange) {
                    LabeledContent("Recent runs to show", value: "\(prefs.recentRunsCount)")
                }
                .disabled(!prefs.showRecentRuns)
                Text("Runs you've already read, the latest one of each job.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Claude Desktop scheduled tasks", isOn: Binding(get: { prefs.trackScheduled }, set: { prefs.trackScheduled = $0 }))
                Text("Scheduled tasks in Claude Desktop's Code tab, with their runs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Cowork scheduled tasks", isOn: Binding(get: { prefs.trackCoworkScheduled }, set: { prefs.trackCoworkScheduled = $0 }))
                Text("Scheduled tasks in Cowork, with their runs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Claude Code crons", isOn: Binding(get: { prefs.trackCliCrons }, set: { prefs.trackCliCrons = $0 }))
                Text("Recurring crons Claude Code saved in a project's .claude/scheduled_tasks.json. Crons kept only for one session can't be seen from outside it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("More Claude work") {
                Toggle("Show background agent jobs in the tree", isOn: Binding(get: { prefs.trackJobs }, set: { prefs.trackJobs = $0 }))
                Text("Jobs started with claude --bg, nested under the session they came from (or under No parent), with what they need and the PRs they opened.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Cowork sessions", isOn: Binding(get: { prefs.trackCowork }, set: { prefs.trackCowork = $0 }))
                Text("Cowork tasks in Claude Desktop, on their own page; one waiting for you lights amber. Read from files on this Mac; clicking one opens it in Claude.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Claude chats", isOn: Binding(get: { prefs.trackChats }, set: { prefs.trackChats = $0 }))
                Text("Regular chats in Claude Desktop, on the All page: one replying, one whose reply you haven't read yet. Read from Claude Desktop's cache on this Mac, so a reply shows a few seconds late; clicking one opens it in Claude.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Claude Code") {
                Toggle("Find sessions the hooks missed",
                       isOn: Binding(get: { prefs.discoverSessions }, set: { prefs.discoverSessions = $0 }))
                Text("Reads Claude Code's transcripts and running claude processes, so sessions started before the island, or in clients without hooks, show up too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Reconnect hooks…", action: onReconnect)
            }

            Section("Startup") {
                Toggle("Open at login", isOn: Binding(get: { prefs.openAtLogin }, set: { prefs.openAtLogin = $0 }))
            }

            Section("Updates") {
                LabeledContent("Version", value: version)
                Toggle("Automatically install updates",
                       isOn: Binding(get: { prefs.autoInstallUpdates }, set: { prefs.autoInstallUpdates = $0 }))
                Text("A new version must be installed before the island can be used again. Off, the island waits for you to click Update now.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let model, let update = model.update, model.updateGate.blocksIsland {
                    updateStatus(model: model, update: update)
                }
                Button("Check for Updates…", action: onCheckForUpdates)
            }
        }
        .formStyle(.grouped)
        // A grouped form scrolls itself; it fills whatever size the window is.
        .frame(minWidth: SettingsWindowLayout.minimumSize.width, maxWidth: .infinity,
               minHeight: SettingsWindowLayout.minimumSize.height, maxHeight: .infinity)
    }

    @ViewBuilder
    private func updateStatus(model: IslandModel, update: ReleaseInfo) -> some View {
        let gate = model.updateGate
        LabeledContent("Mac Island \(update.version)") {
            if case .installing = gate {
                Text("Updating…").foregroundStyle(.secondary)
            } else {
                Button("Update now") { model.installUpdate?() }
            }
        }
        if case .failed(_, let message) = gate {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
            Link("Download manually", destination: update.pageURL)
                .font(.caption)
        }
    }
}
