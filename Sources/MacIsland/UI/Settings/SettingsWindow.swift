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
            // The window's size is ours: SwiftUI's ideal size would grow it to the whole tab.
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


/// Settings split into tabs, picked from a bar at the top like macOS's own Settings window.
/// Each tab is a grouped form that scrolls when it's taller than the window. The tab open is
/// kept in the preferences; `fixedTab` shows one tab without touching them (screenshots).
struct SettingsView: View {
    let prefs: Preferences
    var model: IslandModel? = nil
    var fixedTab: SettingsTab? = nil
    let onReconnect: () -> Void
    let onCheckForUpdates: () -> Void

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private var tab: SettingsTab { fixedTab ?? prefs.settingsTab }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            // An opaque hairline: the window is always dark, and a translucent one draws white offscreen.
            Rectangle().fill(Color(white: 0.06)).frame(height: 1)
            Form { content(for: tab) }
                .formStyle(.grouped)
                // A fresh form per tab, so each opens scrolled to its top.
                .id(tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: SettingsWindowLayout.minimumSize.width, maxWidth: .infinity,
               minHeight: SettingsWindowLayout.minimumSize.height - SettingsWindowLayout.titleBarHeight,
               maxHeight: .infinity)
    }

    // MARK: Tab bar

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(SettingsTab.allCases) { item in
                SettingsTabButton(tab: item, selected: item == tab) {
                    guard fixedTab == nil else { return }
                    prefs.settingsTab = item
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @ViewBuilder
    private func content(for tab: SettingsTab) -> some View {
        switch tab {
        case .general: general
        case .island: island
        case .sessions: sessions
        case .jobs: jobs
        case .usage: UsageSection()
        case .about: about
        }
    }

    // MARK: Tabs

    @ViewBuilder
    private var general: some View {
        Section("Look") {
            pickerRow("Design", Binding(get: { prefs.design }, set: { prefs.design = $0 }), segmented: true) {
                ForEach(Design.allCases) { Text($0.title).tag($0) }
            }
            note("Crystal is a black island lit at its rim. Liquid Glass is smoked glass over a blur of your desktop, with slow liquid color.")
        }
        Section("Startup") {
            toggleRow("Open at login", Binding(get: { prefs.openAtLogin }, set: { prefs.openAtLogin = $0 }))
        }
    }

    @ViewBuilder
    private var island: some View {
        Section("What the island shows") {
            pickerRow("Idle sessions", Binding(get: { prefs.idleMode }, set: { prefs.idleMode = $0 }), segmented: true) {
                ForEach(IdleMode.allCases) { Text($0.title).tag($0) }
            }
            note("Idle: Claude finished and you've seen it, or the terminal is just open. Collapse folds them into a “+N idle” row.")

            pickerRow("Hide Desktop chats idle longer than",
                      Binding(get: { prefs.desktopIdleLimit }, set: { prefs.desktopIdleLimit = $0 })) {
                ForEach(DesktopIdleLimit.allCases) { Text($0.title).tag($0) }
            }
            note("Claude Desktop keeps its Code chats running, so old ones would stay idle forever. A hidden chat comes back as soon as something happens in it.")

            pickerRow("Finished light", Binding(get: { prefs.finishedGlow }, set: { prefs.finishedGlow = $0 }), segmented: true) {
                ForEach(FinishedGlow.allCases) { Text($0.title).tag($0) }
            }
            note("Until opened keeps the purple light on until you open the session or jump to it.")

            toggleRow("Show plan limits", Binding(get: { prefs.showLimits }, set: { prefs.showLimits = $0 }))
            note("How much of your Claude plan's 5-hour and weekly limits is used, as Claude Code last reported it. Read on this Mac from Claude Code's status line; nothing is fetched.")

            toggleRow("Show cost", Binding(get: { prefs.showCost }, set: { prefs.showCost = $0 }))
            note("What sessions would cost at API prices. On a Pro, Max or Team plan nothing is billed per token.")
        }
        Section("Opening") {
            toggleRow("Open on hover", Binding(get: { prefs.openOnHover }, set: { prefs.openOnHover = $0 }))
            note("Off, the island opens only when you click it.")
            pickerRow("Hover delay", Binding(get: { prefs.hoverDelay }, set: { prefs.hoverDelay = $0 }), segmented: true,
                      enabled: prefs.openOnHover) {
                ForEach(HoverDelay.allCases) { Text($0.title).tag($0) }
            }
            note("How long the cursor rests on the island before it opens.")
            toggleRow("Hover area below island",
                      Binding(get: { prefs.hoverSlopBelow }, set: { prefs.hoverSlopBelow = $0 }),
                      enabled: prefs.openOnHover)
            note("Also opens a few points below the island. Easier to hit, but aiming at a browser tab right under the menu bar may open it.")
        }
    }

    @ViewBuilder
    private var sessions: some View {
        Section("Claude Code") {
            toggleRow("Find sessions the hooks missed",
                      Binding(get: { prefs.discoverSessions }, set: { prefs.discoverSessions = $0 }))
            note("Reads Claude Code's transcripts and running claude processes, so sessions started before the island, or in clients without hooks, show up too.")
            Button("Reconnect hooks…", action: onReconnect)
                .settingsPointer()
        }
        Section("More Claude work") {
            toggleRow("Show background agent jobs in the tree", Binding(get: { prefs.trackJobs }, set: { prefs.trackJobs = $0 }))
            note("Jobs started with claude --bg, nested under the session they came from (or under No parent), with what they need and the PRs they opened.")
            toggleRow("Cowork sessions", Binding(get: { prefs.trackCowork }, set: { prefs.trackCowork = $0 }))
            note("Cowork tasks in Claude Desktop, on the Desktop page; one waiting for you lights amber. Read from files on this Mac; clicking one opens it in Claude.")
            toggleRow("Claude chats", Binding(get: { prefs.trackChats }, set: { prefs.trackChats = $0 }))
            note("Regular chats in Claude Desktop, on the Desktop page: one replying, one whose reply you haven't read yet. Read from Claude Desktop's cache on this Mac, so a reply shows a few seconds late; clicking one opens it in Claude.")
        }
    }

    @ViewBuilder
    private var jobs: some View {
        Section("Claude jobs") {
            note("Jobs are scheduled tasks that repeat, from any of these sources. They fill the Jobs page and the clock on the collapsed island, which blinks while a run's response is unread; one-off tasks are left out.")
            toggleRow("Open job reports automatically", Binding(get: { prefs.openJobReports }, set: { prefs.openJobReports = $0 }))
            note("When a run finishes, the island opens on its response and stays open until you close it. It counts as read once you click or scroll in it.")
            toggleRow("Show upcoming jobs", Binding(get: { prefs.showUpcoming }, set: { prefs.showUpcoming = $0 }))
            toggleRow("Start with upcoming jobs expanded",
                      Binding(get: { prefs.upcomingExpanded }, set: { prefs.upcomingExpanded = $0 }),
                      enabled: prefs.showUpcoming)
            note("Upcoming lists every job's schedule on the Jobs page, folded into one row like idle sessions unless it starts expanded.")
            toggleRow("Show recent runs", Binding(get: { prefs.showRecentRuns }, set: { prefs.showRecentRuns = $0 }))
            LabeledContent("Recent runs to show") {
                HStack(spacing: 6) {
                    Text("\(prefs.recentRunsCount)").monospacedDigit()
                    Stepper("Recent runs to show",
                            value: Binding(get: { prefs.recentRunsCount }, set: { prefs.recentRunsCount = $0 }),
                            in: Preferences.recentRunsRange)
                        .labelsHidden()
                        .settingsPointer(prefs.showRecentRuns)
                }
            }
            .disabled(!prefs.showRecentRuns)
            note("Runs you've already read, the latest one of each job.")
        }
        Section("Sources") {
            toggleRow("Claude Desktop scheduled tasks", Binding(get: { prefs.trackScheduled }, set: { prefs.trackScheduled = $0 }))
            note("Scheduled tasks in Claude Desktop's Code tab, with their runs.")
            toggleRow("Cowork scheduled tasks", Binding(get: { prefs.trackCoworkScheduled }, set: { prefs.trackCoworkScheduled = $0 }))
            note("Scheduled tasks in Cowork, with their runs.")
            toggleRow("Claude Code crons", Binding(get: { prefs.trackCliCrons }, set: { prefs.trackCliCrons = $0 }))
            note("Recurring crons Claude Code saved in a project's .claude/scheduled_tasks.json. Crons kept only for one session can't be seen from outside it.")
        }
    }

    @ViewBuilder
    private var about: some View {
        Section("Mac Island") {
            LabeledContent("Version", value: version)
            toggleRow("Automatically install updates",
                      Binding(get: { prefs.autoInstallUpdates }, set: { prefs.autoInstallUpdates = $0 }))
            note("A new version must be installed before the island can be used again. Off, the island waits for you to click Update now. If it can't install here, the island stays usable and offers the download.")
            if let model, let update = model.update, model.updateGate != .open {
                updateStatus(model: model, update: update)
            }
            Button("Check for Updates…", action: onCheckForUpdates)
                .settingsPointer()
        }
    }

    @ViewBuilder
    private func updateStatus(model: IslandModel, update: ReleaseInfo) -> some View {
        let gate = model.updateGate
        LabeledContent("Mac Island \(update.version)") {
            if case .installing = gate {
                Text("Updating…").foregroundStyle(.secondary)
            } else if gate.offersDownload {
                Link("Download", destination: update.pageURL)
                    .settingsPointer()
            } else {
                Button("Update now") { model.installUpdate?() }
                    .settingsPointer()
            }
        }
    }

    // MARK: Rows

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    /// A switch whose pointing hand covers the switch, not the whole row.
    private func toggleRow(_ title: String, _ isOn: Binding<Bool>, enabled: Bool = true) -> some View {
        LabeledContent(title) {
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .settingsPointer(enabled)
        }
        .disabled(!enabled)
    }

    private func pickerRow<Value: Hashable, Options: View>(
        _ title: String, _ selection: Binding<Value>, segmented: Bool = false, enabled: Bool = true,
        @ViewBuilder options: () -> Options
    ) -> some View {
        LabeledContent(title) {
            let picker = Picker(title, selection: selection, content: options).labelsHidden()
            Group {
                if segmented {
                    picker.pickerStyle(.segmented).fixedSize()
                } else {
                    picker.pickerStyle(.menu).fixedSize()
                }
            }
            .settingsPointer(enabled)
        }
        .disabled(!enabled)
    }
}

/// One tab in the bar: its symbol over its name, filled while selected.
private struct SettingsTabButton: View {
    let tab: SettingsTab
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 17, weight: .regular))
                    .frame(height: 22)
                Text(tab.title)
                    .font(.system(size: 11))
            }
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            .frame(minWidth: 64)
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.primary.opacity(0.1) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .settingsPointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    /// Pointing hand over a clickable control in the Settings window. The window is a normal key
    /// window, so SwiftUI's hover runs there (unlike the island, which uses cursor regions).
    func settingsPointer(_ enabled: Bool = true) -> some View {
        onContinuousHover { phase in
            switch phase {
            case .active where enabled: NSCursor.pointingHand.set()
            case .active, .ended: NSCursor.arrow.set()
            }
        }
    }
}
