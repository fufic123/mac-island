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
        for design in Design.allCases {
            Theme.design = design
            var all = shots()
            if design == .liquidGlass {
                let compact = IslandModel(store: demoStore())
                all.append(Shot(name: "feature-compact", model: compact))
                let send = demoStore()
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
    }

    private struct Shot {
        let name: String
        let model: IslandModel
    }

    private static let now = Date()

    private static func shots() -> [Shot] {
        var shots: [Shot] = []

        let list = demoStore()
        let listModel = expanded(list)
        listModel.limits = UsageLimits(
            fiveHour: .init(usedPercent: 64, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
            sevenDay: .init(usedPercent: 23, resetsAt: now.addingTimeInterval(4 * 86400 + 3 * 3600)),
            updatedAt: now
        )
        shots.append(Shot(name: "feature-sessions", model: listModel))

        let permission = demoStore()
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        let responder = PermissionResponder(connection: HookConnection(fd: fds[0]), suggestions: [[
            "type": "addRules", "behavior": "allow", "destination": "localSettings",
            "rules": [["toolName": "Bash", "ruleContent": "npm run migrate:*"]],
        ]])
        apply(permission, "api", ["hook_event_name": "PermissionRequest", "tool_name": "Bash",
                                  "tool_input": ["command": "npm run migrate -- --env staging",
                                                 "description": "Run the database migrations on staging"]],
              ago: 6, reply: .permission(responder))
        shots.append(Shot(name: "feature-permission", model: expanded(permission)))

        let reply = demoStore()
        waitForReply(reply, "docs")
        shots.append(Shot(name: "feature-reply", model: expanded(reply, selected: "docs")))

        let queued = demoStore()
        queued.reply(sessionId: "web", text: "Also run the e2e tests before you open the PR")
        shots.append(Shot(name: "feature-queued", model: expanded(queued, selected: "web")))

        let swipe = demoStore()
        let swipeModel = expanded(swipe)
        swipeModel.swipeSessionId = "docs"
        swipeModel.swipeOffset = -IslandModel.swipeRevealWidth
        shots.append(Shot(name: "feature-swipe", model: swipeModel))

        let update = demoStore()
        let updateModel = expanded(update)
        updateModel.update = AvailableUpdate(version: "0.4.0", notes: "", zipURL: URL(string: "https://example.com")!)
        shots.append(Shot(name: "feature-update", model: updateModel))

        let open = demoStore()
        waitForReply(open, "docs")
        let openModel = expanded(open, selected: "docs")
        openModel.hoversOpenButton = true
        openModel.showsOpenHint = true
        shots.append(Shot(name: "feature-open", model: openModel))

        let done = demoStore()
        let doneModel = IslandModel(store: done)
        doneModel.peek = Peek(.done(sessionId: "docs", project: "docs", duration: 222,
                                    summary: "Rewrote the install guide and fixed 4 broken links."))
        shots.append(Shot(name: "feature-done", model: doneModel))

        // Claude work beyond Code: the tree on All (background agent jobs under their session),
        // the Cowork page, the Jobs page.
        let tree = treeStore()
        shots.append(Shot(name: "feature-tree", model: expanded(tree, jobs: demoJobs())))
        let coworkModel = expanded(demoStore(), jobs: demoJobs())
        coworkModel.page = .cowork
        shots.append(Shot(name: "feature-pages", model: coworkModel))
        // The collapsed island's jobs badges: no jobs, two runs under way, one run needing you,
        // two unread runs (two frames of the blink), twelve unread.
        for (name, jobs, level) in [("none", badgeJobs(), 1.0), ("running", badgeJobs(running: 2), 1),
                                    ("blocked", badgeJobs(blocked: true), 1),
                                    ("unread-dim", badgeJobs(unread: 2), 0), ("unread-bright", badgeJobs(unread: 2), 1),
                                    ("unread-12", badgeJobs(unread: 12), 1)] {
            let model = IslandModel(store: demoStore(), jobs: jobs)
            model.staticBlinkLevel = level
            shots.append(Shot(name: "compact-jobs-\(name)", model: model))
        }
        let jobsModel = expanded(demoStore(), jobs: demoJobs())
        jobsModel.page = .jobs
        shots.append(Shot(name: "feature-jobs", model: jobsModel))

        return shots
    }

    /// Recurring jobs and runs for the collapsed badges. A background agent job rides along in
    /// every state to show it never counts.
    private static func badgeJobs(running: Int = 0, unread: Int = 0, blocked: Bool = false) -> JobsStore {
        let store = JobsStore(jobsRoot: URL(fileURLWithPath: "/nonexistent"), desktopBase: URL(fileURLWithPath: "/nonexistent"))
        var background = BackgroundJob(id: "bg000001")
        background.state = .blocked
        background.updatedAt = now.addingTimeInterval(-60)
        let any = running + unread > 0 || blocked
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

    /// The demo sessions plus a subagent launched by another subagent, from its metadata.
    private static func treeStore() -> SessionStore {
        let store = demoStore()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("island-demo-\(UUID().uuidString)")
        let subagents = dir.appendingPathComponent("web/subagents")
        try? FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try? #"{"description":"Check contrast ratios","agentType":"Explore","parentAgentId":"w1","spawnDepth":2}"#
            .write(to: subagents.appendingPathComponent("agent-w3.meta.json"), atomically: true, encoding: .utf8)
        apply(store, "web", ["hook_event_name": "PreToolUse", "tool_name": "Read", "agent_id": "w3", "agent_type": "Explore",
                             "transcript_path": dir.appendingPathComponent("web.jsonl").path,
                             "tool_input": ["file_path": "/Users/me/web/src/tokens.css"]], ago: 40)
        apply(store, "web", ["hook_event_name": "PreToolUse", "tool_name": "Grep", "agent_id": "w1",
                             "tool_input": ["pattern": "--color-"]], ago: 30)
        return store
    }

    /// Jobs, Cowork sessions and scheduled tasks for the demo.
    private static func demoJobs() -> JobsStore {
        func ms(_ ago: TimeInterval) -> Date { now.addingTimeInterval(-ago) }
        var notes = BackgroundJob(id: "a1b2c3d4")
        notes.name = "release-notes-0.3.20"
        notes.state = .blocked
        notes.needs = "Publish the notes as a draft release, or wait for #141?"
        notes.suggestedReply = "Publish as a draft"
        notes.sessionId = "job-notes"
        notes.resumeSessionId = "web"
        notes.createdAt = ms(1400)
        notes.updatedAt = ms(362)
        notes.prs = [LinkedPR(id: "142", href: "https://github.com/acme/web/pull/142")]
        var bump = BackgroundJob(id: "b2c3d4e5")
        bump.name = "bump-swift-tools"
        bump.detail = "updating Package.swift"
        bump.sessionId = "job-bump"
        bump.resumeSessionId = "web"
        bump.createdAt = ms(231)
        bump.updatedAt = ms(5)
        bump.prs = [LinkedPR(id: "143", href: "https://github.com/acme/web/pull/143")]
        var cache = BackgroundJob(id: "c3d4e5f6")
        cache.name = "migrate-ci-cache"
        cache.state = .done
        cache.detail = "Cached node_modules in CI"
        cache.resumeSessionId = "api"
        cache.createdAt = ms(1900)
        cache.updatedAt = ms(1380)
        cache.prs = [LinkedPR(id: "57", href: "https://github.com/acme/api/pull/57")]

        func session(_ id: String, _ source: DesktopSource, _ title: String, created: TimeInterval, activity: TimeInterval,
                     edge: TimeInterval, turns: Int, needs: Bool = false, task: String? = nil) -> DesktopSession {
            var s = DesktopSession(id: "local_\(id)-0000-4000-8000-000000000000", source: source)
            s.title = title
            s.createdAt = ms(created)
            s.lastActivityAt = ms(activity)
            s.lastTurnEdgeAt = ms(edge)
            s.completedTurns = turns
            s.needsInput = needs
            s.scheduledTaskId = task
            return s
        }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        func at(_ day: Int, _ hour: Int) -> TimeInterval {
            now.timeIntervalSince(cal.date(byAdding: .hour, value: day * 24 + hour, to: today)!)
        }
        let sessions = [
            session("c0000001", .cowork, "Q4 vendor contracts review", created: 900, activity: 195, edge: 400, turns: 2, needs: true),
            session("c0000002", .cowork, "Competitor pricing table", created: 430, activity: 4, edge: 430, turns: 0),
            session("c0000003", .cowork, "Clean up Downloads", created: 400, activity: 60, edge: 348, turns: 1),
            session("c0000004", .cowork, "Draft launch FAQ", created: 9000, activity: 8758, edge: 8758, turns: 3),
            session("r0000001", .code, "Weekend dependency audit", created: 150, activity: 3, edge: 150, turns: 0, task: "audit"),
            session("r0000002", .code, "Nightly changelog draft", created: at(-1, 22), activity: at(-1, 22) - 192,
                    edge: at(-1, 22) - 192, turns: 1, task: "changelog"),
            session("r0000003", .code, "Nightly changelog draft", created: at(-3, 22), activity: at(-3, 22) - 20,
                    edge: at(-3, 22) - 20, turns: 0, task: "changelog"),
            session("r0000004", .code, "Morning inbox triage", created: at(-3, 8), activity: at(-3, 8) - 300,
                    edge: at(-3, 8) - 300, turns: 2, task: "triage"),
            session("r0000005", .code, "Morning inbox triage", created: at(-2, 8), activity: at(-2, 8) - 260,
                    edge: at(-2, 8) - 260, turns: 2, task: "triage"),
        ]
        var runs = sessions
        runs[7].needsInput = false
        var audit = ScheduledTask(id: "audit", name: "Weekend dependency audit", source: .code)
        audit.cronExpression = "0 14 * * 0"
        audit.cron = CronSchedule("0 14 * * 0")
        var changelog = ScheduledTask(id: "changelog", name: "Nightly changelog draft", source: .code)
        changelog.cronExpression = "0 22 * * *"
        changelog.cron = CronSchedule("0 22 * * *")
        var triage = ScheduledTask(id: "triage", name: "Morning inbox triage", source: .cowork)
        triage.cronExpression = "0 8 * * 1-5"
        triage.cron = CronSchedule("0 8 * * 1-5")
        var quarterly = ScheduledTask(id: "quarterly", name: "Quarterly report reminder", source: .cowork)
        quarterly.fireAt = cal.date(byAdding: .hour, value: 2 * 24 + 10, to: today)
        var backup = ScheduledTask(id: "backup", name: "Sunday backup check", source: .code)
        backup.cronExpression = "0 9 * * 0"
        backup.cron = CronSchedule("0 9 * * 0")
        backup.enabled = false
        backup.lastRunAt = cal.date(byAdding: .day, value: -22, to: today)
        var flakes = ScheduledTask(id: "/Users/me/api#3f9a1c2e", name: "Check CI for flaky tests", source: .cli)
        flakes.cronExpression = "0 */2 * * *"
        flakes.cron = CronSchedule("0 */2 * * *")
        flakes.lastRunAt = cal.date(byAdding: .minute, value: -50, to: now)

        let store = JobsStore(jobsRoot: URL(fileURLWithPath: "/nonexistent"), desktopBase: URL(fileURLWithPath: "/nonexistent"))
        store.load(jobs: [notes, bump, cache], snapshot: DesktopSnapshot(tasks: [audit, changelog, triage, quarterly, backup, flakes],
                                                                         sessions: runs))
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

    /// Three sessions: one working with two subagents, one finished, one idle.
    private static func demoStore() -> SessionStore {
        let store = SessionStore()
        apply(store, "web", ["hook_event_name": "UserPromptSubmit", "prompt": "Plan dark mode"], ago: 1500)
        apply(store, "web", ["hook_event_name": "Stop",
                             "last_assistant_message": "Plan ready: swap the color tokens for semantic ones, then update the snapshot tests. Start?"], ago: 760)
        apply(store, "web", ["hook_event_name": "UserPromptSubmit", "prompt": "Add dark mode"], ago: 754)
        apply(store, "web", ["hook_event_name": "PreToolUse", "tool_name": "Agent",
                             "tool_input": ["description": "Audit color tokens", "subagent_type": "Explore"]], ago: 300)
        apply(store, "web", ["hook_event_name": "SubagentStart", "agent_id": "w1", "agent_type": "Explore"], ago: 300)
        apply(store, "web", ["hook_event_name": "PreToolUse", "tool_name": "Agent",
                             "tool_input": ["description": "Update snapshot tests", "subagent_type": "general-purpose"]], ago: 120)
        apply(store, "web", ["hook_event_name": "SubagentStart", "agent_id": "w2", "agent_type": "general-purpose"], ago: 120)
        apply(store, "web", ["hook_event_name": "PreToolUse", "tool_name": "Edit",
                             "tool_input": ["file_path": "/Users/me/web/src/theme.ts"]], ago: 4)

        apply(store, "api", ["hook_event_name": "UserPromptSubmit", "prompt": "Ship the migration"], ago: 95)
        apply(store, "api", ["hook_event_name": "PreToolUse", "tool_name": "Bash",
                             "tool_input": ["command": "npm test"]], ago: 10)

        apply(store, "docs", ["hook_event_name": "UserPromptSubmit", "prompt": "Fix the install guide"], ago: 400)
        apply(store, "docs", ["hook_event_name": "Stop",
                              "last_assistant_message": "Rewrote the install guide and fixed 4 broken links. Want me to add a troubleshooting section for Apple silicon too?"], ago: 178)

        apply(store, "cli", ["hook_event_name": "SessionStart"], ago: 3600)
        return store
    }

    private static func apply(_ store: SessionStore, _ project: String, _ payload: [String: Any], ago: TimeInterval,
                              reply: HookReply? = nil) {
        var full: [String: Any] = ["session_id": project, "cwd": "/Users/me/\(project)"]
        full.merge(payload) { _, new in new }
        guard let data = try? JSONSerialization.data(withJSONObject: ["source": "claude", "term_program": "iTerm.app",
                                                                      "git_branch": "main", "payload": full]),
              let envelope = try? HookEnvelope.decode(data) else { return }
        store.apply(envelope, reply: reply, at: now.addingTimeInterval(-ago))
    }

    /// A reply hook waiting on a socket pair, so the session shows its reply field.
    private static func waitForReply(_ store: SessionStore, _ project: String) {
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        let data = try! JSONSerialization.data(withJSONObject: [
            "source": "claude", "await_reply": true, "hook_pid": getpid(),
            "payload": ["session_id": project, "cwd": "/Users/me/\(project)", "hook_event_name": "Stop"],
        ])
        store.apply(try! HookEnvelope.decode(data), reply: .awaitReply(HookConnection(fd: fds[0])))
    }

    private static func expanded(_ store: SessionStore, selected: String? = nil,
                                 jobs: JobsStore = JobsStore(jobsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                             desktopBase: URL(fileURLWithPath: "/nonexistent"))) -> IslandModel {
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
