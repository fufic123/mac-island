import AppKit
import IslandCore
import SwiftUI

/// Renders the island's screens with demo sessions to PNGs for the README:
/// `MacIsland --render-screenshots <folder>`. Draws offscreen, so it needs no screen-recording
/// permission and never touches real sessions or hooks. Each shot is drawn in Crystal and again
/// in Liquid Glass (`-glass`), the latter over a colourful wallpaper that its glass blurs.
@MainActor
enum ScreenshotRenderer {
    static func run(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Load the saved preferences first: they set the design, which each pass then overrides.
        let saved = Preferences.shared.design
        // Today's total shows in the footer shots; the setting goes back as it was.
        let savedShowCost = Preferences.shared.showCost
        if !savedShowCost { Preferences.shared.showCost = true }
        defer { if Preferences.shared.showCost != savedShowCost { Preferences.shared.showCost = savedShowCost } }
        for design in Design.allCases {
            Theme.design = design
            var all = shots()
            if design == .liquidGlass {
                let compact = IslandModel(store: DemoData.demoStore())
                all.append(Shot(name: "feature-compact", model: compact))
                let send = DemoData.demoStore()
                waitForReply(send, "docs")
                let sendModel = expanded(send, selected: "docs")
                sendModel.replyDraft = "Yes, add it"
                all.append(Shot(name: "feature-send", model: sendModel))
            }
            for shot in all {
                let suffix = design == .liquidGlass ? "-glass" : ""
                let url = folder.appendingPathComponent("\(shot.name)\(suffix).png")
                if let png = render(shot.model, design: design) {
                    try? png.write(to: url)
                    print("wrote \(url.path)")
                }
            }
        }
        Theme.design = saved
        renderSettings(into: folder)
    }

    /// The Settings window's content at the size it opens at on a screen with room for it, once
    /// per tab (`settings.png` for General, which the README shows, `settings-<tab>.png` for the
    /// rest; each scrolls inside). The saved tab isn't changed.
    private static func renderSettings(into folder: URL) {
        let size = SettingsWindowLayout.terminalContentSize
        for tab in SettingsTab.allCases {
            let host = NSHostingView(rootView: SettingsView(prefs: .shared, fixedTab: tab, onReconnect: {}, onCheckForUpdates: {})
                .environment(\.colorScheme, .dark))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.orderFrontRegardless()
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            }
            defer { window.orderOut(nil) }
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let name = tab == .general ? "settings" : "settings-\(tab.rawValue)"
            let url = folder.appendingPathComponent("\(name).png")
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: url)
                print("wrote \(url.path)")
            }
        }
    }

    private struct Shot {
        let name: String
        let model: IslandModel
    }

    private static var now: Date { DemoData.now }

    private static func shots() -> [Shot] {
        var shots: [Shot] = []

        let list = DemoData.demoStore()
        let listModel = withFooter(expanded(list))
        shots.append(Shot(name: "feature-sessions", model: listModel))
        // The same footer on every page: Code, Desktop and Jobs, all with the same jobs.
        for page in PanelPage.allCases {
            let model = withFooter(expanded(DemoData.demoStore(), jobs: DemoData.demoJobs()))
            model.page = page
            shots.append(Shot(name: "footer-\(page.rawValue)", model: model))
        }
        // A finished run hovered on Jobs: the session row's hint, ↩ and ✕.
        let hoverRun = withFooter(expanded(DemoData.demoStore(), jobs: DemoData.demoJobs()))
        hoverRun.page = .jobs
        hoverRun.hoveredSessionId = "run:local_r0000007-0000-4000-8000-000000000000"
        shots.append(Shot(name: "footer-jobs-hover", model: hoverRun))

        let permission = DemoData.demoStore()
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        let responder = PermissionResponder(connection: HookConnection(fd: fds[0]), suggestions: [[
            "type": "addRules", "behavior": "allow", "destination": "localSettings",
            "rules": [["toolName": "Bash", "ruleContent": "npm run migrate:*"]],
        ]])
        DemoData.apply(permission, "api", ["hook_event_name": "PermissionRequest", "tool_name": "Bash",
                                  "tool_input": ["command": "npm run migrate -- --env staging",
                                                 "description": "Run the database migrations on staging"]],
              ago: 6, reply: .permission(responder))
        shots.append(Shot(name: "feature-permission", model: expanded(permission)))

        let reply = DemoData.demoStore()
        waitForReply(reply, "docs")
        shots.append(Shot(name: "feature-reply", model: expanded(reply, selected: "docs")))

        // Where replies go is decided by where the session runs: a terminal session gets the
        // reply field, a Claude Desktop one only "Open in Claude".
        let terminal = DemoData.demoStore()
        waitForReply(terminal, "docs")
        shots.append(Shot(name: "reply-terminal", model: expanded(terminal, selected: "docs")))
        let desktop = DemoData.demoStore()
        DemoData.apply(desktop, "landing", ["hook_event_name": "UserPromptSubmit", "prompt": "Tighten the hero copy"], ago: 300, term: "claude-desktop")
        DemoData.apply(desktop, "landing", ["hook_event_name": "Stop",
                                            "last_assistant_message": "Shortened the hero to one line and moved the pricing link up. Want a variant with the customer quote first?"],
                       ago: 90, term: "claude-desktop")
        waitForReply(desktop, "landing", term: "claude-desktop")
        shots.append(Shot(name: "reply-desktop", model: expanded(desktop, selected: "landing")))

        let queued = DemoData.demoStore()
        queued.reply(sessionId: "web", text: "Also run the e2e tests before you open the PR")
        shots.append(Shot(name: "feature-queued", model: expanded(queued, selected: "web")))

        let remove = DemoData.demoStore()
        let removeModel = expanded(remove)
        removeModel.hoveredSessionId = "docs"
        shots.append(Shot(name: "feature-remove", model: removeModel))
        // Its ✕ clicked: slid open on Remove.
        let confirmModel = expanded(DemoData.demoStore())
        confirmModel.hoveredSessionId = "docs"
        confirmModel.removingSessionId = "docs"
        shots.append(Shot(name: "feature-remove-confirm", model: confirmModel))

        // A newer release holds the island until it's installed: open on "Update now", collapsed,
        // installing, and the non-blocking download banner when it can't install.
        let release = ReleaseInfo(version: "0.4.0", zipURL: URL(string: "https://example.com/MacIsland.zip")!)
        for (name, open, installing, error) in [("feature-update", true, false, nil as String?),
                                                ("update-compact", false, false, nil),
                                                ("update-installing", true, true, nil),
                                                ("update-available", true, false, "The download failed: The Internet connection appears to be offline.")] {
            let model = open ? expanded(DemoData.demoStore()) : IslandModel(store: DemoData.demoStore())
            model.currentVersion = "0.3.23"
            model.update = release
            model.isUpdating = installing
            model.updateError = error
            shots.append(Shot(name: name, model: model))
        }

        let open = DemoData.demoStore()
        waitForReply(open, "docs")
        let openModel = expanded(open, selected: "docs")
        openModel.hoversOpenButton = true
        openModel.showsOpenHint = true
        shots.append(Shot(name: "feature-open", model: openModel))

        let done = DemoData.demoStore()
        let doneModel = IslandModel(store: done)
        doneModel.peek = Peek(.done(sessionId: "docs", project: "docs", duration: 222,
                                    summary: "Rewrote the install guide and fixed 4 broken links."))
        shots.append(Shot(name: "feature-done", model: doneModel))

        // Claude work beyond Code: the tree on Code (background agent jobs under their session),
        // the Desktop page (chats and Cowork), the Jobs page.
        let tree = DemoData.treeStore()
        shots.append(Shot(name: "feature-tree", model: expanded(tree, jobs: DemoData.demoJobs())))
        // Claude Desktop chats on the Desktop page.
        let chatsModel = expanded(DemoData.demoStore(), jobs: DemoData.chatJobs())
        chatsModel.page = .desktop
        shots.append(Shot(name: "feature-chats", model: chatsModel))
        let coworkModel = withFooter(expanded(DemoData.demoStore(), jobs: DemoData.demoJobs()))
        coworkModel.page = .desktop
        shots.append(Shot(name: "feature-pages", model: coworkModel))
        // The collapsed island's jobs clock: no jobs, jobs at rest, two runs under way, one run
        // needing you, an unread response (two frames of the blink), and needing you over unread.
        for (name, jobs, level) in [("none", badgeJobs(), 1.0), ("idle", badgeJobs(idle: true), 1),
                                    ("running", badgeJobs(running: 2), 1),
                                    ("blocked", badgeJobs(blocked: true), 1),
                                    ("unread-dim", badgeJobs(unread: 2), 0), ("unread-bright", badgeJobs(unread: 2), 1),
                                    ("blocked-over-unread", badgeJobs(unread: 1, blocked: true), 1)] {
            let model = IslandModel(store: DemoData.demoStore(), jobs: jobs)
            model.staticBlinkLevel = level
            shots.append(Shot(name: "compact-jobs-\(name)", model: model))
        }
        let jobsModel = withFooter(expanded(DemoData.demoStore(), jobs: DemoData.demoJobs()))
        jobsModel.page = .jobs
        shots.append(Shot(name: "feature-jobs", model: jobsModel))
        // Upcoming unfolded.
        let upcomingModel = expanded(DemoData.demoStore(), jobs: DemoData.demoJobs())
        upcomingModel.page = .jobs
        upcomingModel.showsUpcoming = true
        shots.append(Shot(name: "feature-jobs-upcoming", model: upcomingModel))
        // Upcoming unfolded and shown in full ("Show more").
        let moreModel = expanded(DemoData.demoStore(), jobs: DemoData.demoJobs())
        moreModel.page = .jobs
        moreModel.showsUpcoming = true
        moreModel.expandedLists = ["jobs.upcoming"]
        shots.append(Shot(name: "feature-jobs-more", model: moreModel))
        // A day picked in the week strip: one gone by, one ahead.
        for (name, offset) in [("feature-jobs-day", -1), ("feature-jobs-day-ahead", 1)] {
            let dayModel = expanded(DemoData.demoStore(), jobs: DemoData.demoJobs())
            dayModel.page = .jobs
            dayModel.selectedJobsDay = Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: now))
            shots.append(Shot(name: name, model: dayModel))
        }
        // A run opened on its response, as the collapsed clock opens it.
        let responseModel = expanded(DemoData.demoStore(), jobs: DemoData.demoJobs())
        responseModel.page = .jobs
        responseModel.selectedRunId = "local_r0000002-0000-4000-8000-000000000000"
        shots.append(Shot(name: "feature-job-response", model: responseModel))
        // A job opened on its own page from its row.
        let jobModel = expanded(DemoData.demoStore(), jobs: DemoData.demoJobs())
        jobModel.page = .jobs
        jobModel.selectedTaskId = "changelog"
        shots.append(Shot(name: "feature-job-detail", model: jobModel))
        // A run waiting for you, opened from Action required.
        let waitingModel = expanded(DemoData.demoStore(), jobs: badgeJobs(blocked: true))
        waitingModel.page = .jobs
        waitingModel.selectedRunId = "local_b0000000-0000-4000-8000-000000000000"
        shots.append(Shot(name: "feature-job-waiting", model: waitingModel))
        // A report the island opened by itself: unread, with a close button, until engaged.
        let reportModel = IslandModel(store: DemoData.demoStore(), jobs: DemoData.demoJobs())
        reportModel.autoOpen(runId: "local_r0000002-0000-4000-8000-000000000000")
        shots.append(Shot(name: "feature-job-report", model: reportModel))

        return shots
    }

    /// Recurring jobs and runs for the collapsed clock. A background agent job rides along in
    /// every state to show it never counts.
    private static func badgeJobs(running: Int = 0, unread: Int = 0, blocked: Bool = false, idle: Bool = false) -> JobsStore {
        let store = DemoData.emptyJobsStore()
        var background = BackgroundJob(id: "bg000001")
        background.state = .blocked
        background.updatedAt = now.addingTimeInterval(-60)
        let any = running + unread > 0 || blocked || idle
        var task = ScheduledTask(id: "nightly", name: "Nightly changelog", source: .code)
        task.cron = CronSchedule("0 22 * * *")
        func run(_ i: Int, _ prefix: String) -> DesktopSession {
            var s = DesktopSession(id: "local_\(prefix)\(String(format: "%07d", i))-0000-4000-8000-000000000000", source: .code)
            s.scheduledTaskId = task.id
            s.createdAt = now.addingTimeInterval(-600)
            s.lastActivityAt = now.addingTimeInterval(-2)
            s.lastTurnEdgeAt = now.addingTimeInterval(-600)
            s.completedTurns = 0
            return s
        }
        var runs = (0..<running).map { run($0, "r") }
        if blocked {
            var s = run(0, "b")
            s.needsInput = true
            runs.append(s)
        }
        // Seen running first, then finished: unread.
        var finishing = (0..<unread).map { run($0, "f") }
        let tasks = any ? [task] : []
        if unread > 0 {
            store.load(jobs: [background], snapshot: DesktopSnapshot(tasks: tasks, sessions: runs + finishing),
                       now: now.addingTimeInterval(-60))
            for i in finishing.indices {
                finishing[i].completedTurns = 1
                finishing[i].lastTurnEdgeAt = now.addingTimeInterval(-30)
                finishing[i].lastActivityAt = now.addingTimeInterval(-30)
            }
        }
        store.load(jobs: [background], snapshot: DesktopSnapshot(tasks: tasks, sessions: runs + finishing), now: now)
        return store
    }

    /// A wallpaper in the spirit of macOS's: soft, saturated colour fields under a light menu bar.
    private static func wallpaper(_ size: CGSize, menuBarHeight: CGFloat) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(hex: 0x1B3B8F), Color(hex: 0x5A2A86), Color(hex: 0xD0577A)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // Radial fields rather than blurred shapes: offscreen captures skip blur filters.
            RadialGradient(colors: [Color(hex: 0x3FB6FF), Color(hex: 0x3FB6FF, opacity: 0)],
                           center: UnitPoint(x: 0.18, y: 0.45), startRadius: 0, endRadius: 330)
            RadialGradient(colors: [Color(hex: 0xFF9A4D), Color(hex: 0xFF9A4D, opacity: 0)],
                           center: UnitPoint(x: 0.85, y: 0.95), startRadius: 0, endRadius: 320)
            RadialGradient(colors: [Color(hex: 0x7CF2C8, opacity: 0.9), Color(hex: 0x7CF2C8, opacity: 0)],
                           center: UnitPoint(x: 0.62, y: 0.22), startRadius: 0, endRadius: 220)
            Rectangle().fill(Color.white.opacity(0.28)).frame(height: menuBarHeight)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// A reply hook waiting on a socket pair, so the session shows its reply field.
    private static func waitForReply(_ store: SessionStore, _ project: String, term: String = "iTerm.app") {
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        let data = try! JSONSerialization.data(withJSONObject: [
            "source": "claude", "await_reply": true, "hook_pid": getpid(), "term_program": term,
            "payload": ["session_id": project, "cwd": "/Users/me/\(project)", "hook_event_name": "Stop"],
        ])
        store.apply(try! HookEnvelope.decode(data), reply: .awaitReply(HookConnection(fd: fds[0])))
    }

    /// The plan's limits and today's total, as the footer under every page shows them.
    private static func withFooter(_ model: IslandModel) -> IslandModel {
        model.limits = UsageLimits(
            fiveHour: .init(usedPercent: 64, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
            sevenDay: .init(usedPercent: 23, resetsAt: now.addingTimeInterval(4 * 86400 + 3 * 3600)),
            updatedAt: now
        )
        model.store.setTodayCost(18.42)
        return model
    }

    private static func expanded(_ store: SessionStore, selected: String? = nil,
                                 jobs: JobsStore = DemoData.emptyJobsStore()) -> IslandModel {
        let model = IslandModel(store: store, jobs: jobs)
        model.isExpanded = true
        model.selectedSessionId = selected
        return model
    }

    /// The island over a desktop with a menu bar, cropped to the island: dark for Crystal, a
    /// colourful wallpaper for Liquid Glass so its glass has something to show.
    private static func render(_ model: IslandModel, design: Design) -> Data? {
        let island = IslandView(model: model, onFocus: { _ in }, onDecide: { _, _, _ in }, onReply: { _, _ in },
                                onOnboarding: { _ in })
        let width = IslandModel.panelWidth + 160
        let size = CGSize(width: width, height: model.windowSize.height)
        let desktop = design == .liquidGlass
            ? AnyView(wallpaper(size, menuBarHeight: model.notchHeight))
            : AnyView(ZStack(alignment: .top) {
                LinearGradient(colors: [Color(hex: 0x2B2F45), Color(hex: 0x15161D)], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(Color(hex: 0x1D1E26)).frame(height: model.notchHeight)
            })
        let host = NSHostingView(rootView: AnyView(
            ZStack(alignment: .top) {
                desktop
                island.frame(width: model.windowSize.width, height: model.windowSize.height)
                    .environment(\.drawsStatically, true)
                    // Offscreen there is no window server blur; the glass blurs the wallpaper itself.
                    .environment(\.glassBackdrop, design == .liquidGlass ? AnyView(desktop.frame(width: size.width, height: size.height)) : nil)
            }
            .frame(width: width, height: model.windowSize.height)
            .environment(\.colorScheme, .dark)
        ))
        host.frame = NSRect(x: 0, y: 0, width: width, height: model.windowSize.height)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: model.windowSize.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        // Let measured heights and preferences settle.
        for _ in 0..<6 {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        let shown = model.currentSize
        let cropHeight = min(model.windowSize.height, shown.height + 70)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        guard let full = rep.cgImage,
              let cropped = full.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(full.width),
                                                     height: cropHeight * CGFloat(full.height) / host.bounds.height))
        else { return nil }
        return NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:])
    }
}
