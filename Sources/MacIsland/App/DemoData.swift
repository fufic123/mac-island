import Foundation
import IslandCore

/// Made-up sessions, background jobs, Cowork sessions and scheduled tasks, shared by the
/// screenshot renderer and the live demo mode (`--demo`). Everything lives in memory; the only
/// file written is a subagent's metadata in a temporary folder, so the tree can nest it.
@MainActor
enum DemoData {
    /// The moment the demo is set at; ages and times are counted back from it.
    static let now = Date()

    /// No folder to read: a store only `load` fills.
    static let nowhere = URL(fileURLWithPath: "/nonexistent")

    static func emptyJobsStore() -> JobsStore {
        JobsStore(jobsRoot: nowhere, desktopBase: nowhere, cronConfig: nowhere)
    }

    /// Three sessions: one working with two subagents, one finished, one idle.
    static func demoStore() -> SessionStore {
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

    /// The demo sessions plus a subagent launched by another subagent, from its metadata.
    static func treeStore() -> SessionStore {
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
    static func demoJobs() -> JobsStore {
        let (jobs, snapshot) = jobsSnapshot()
        let store = emptyJobsStore()
        store.load(jobs: jobs, snapshot: snapshot)
        // The CI cron's earlier run today was read.
        store.markSeen("run:local_r0000007-0000-4000-8000-000000000000")
        return store
    }

    /// Claude Desktop chats (replying, waiting, read) and a background job whose own session
    /// isn't listed: the chats on the Desktop page, the job under Code's "No parent".
    static func chatJobs() -> JobsStore {
        func ms(_ ago: TimeInterval) -> Date { now.addingTimeInterval(-ago) }
        var replying = DesktopChat(id: "00000000-0000-4000-8000-0000000000c1")
        replying.title = "Trip to Lisbon: 4-day plan"
        replying.isLive = true
        replying.liveSince = ms(14)
        replying.updatedAt = ms(14)
        var waiting = DesktopChat(id: "00000000-0000-4000-8000-0000000000c2")
        waiting.title = "Pick a name for the bakery"
        waiting.needsInput = true
        waiting.settledAt = ms(240)
        waiting.updatedAt = ms(240)
        var read = DesktopChat(id: "00000000-0000-4000-8000-0000000000c3")
        read.title = "Explain Swift actors"
        read.settledAt = ms(900)
        read.readAt = ms(850)
        read.updatedAt = ms(900)
        var nightly = BackgroundJob(id: "d4e5f6a7")
        nightly.name = "flaky-test-hunt"
        nightly.detail = "rerunning the UI suite"
        nightly.sessionId = "job-flaky"
        nightly.createdAt = ms(600)
        nightly.updatedAt = ms(8)
        let store = emptyJobsStore()
        store.load(jobs: [nightly], snapshot: DesktopSnapshot(chats: [replying, waiting, read]))
        return store
    }

    /// Background agent jobs, and the scheduled tasks with their runs and Cowork sessions.
    static func jobsSnapshot() -> (jobs: [BackgroundJob], snapshot: DesktopSnapshot) {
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
            // Today: the CI cron's last two runs, the newer one not read yet.
            session("r0000006", .cli, "Check CI for flaky tests", created: 3000, activity: 2860, edge: 2860, turns: 1,
                    task: "/Users/me/api#3f9a1c2e"),
            session("r0000007", .cli, "Check CI for flaky tests", created: 10200, activity: 10105, edge: 10105, turns: 1,
                    task: "/Users/me/api#3f9a1c2e"),
        ]
        var runs = sessions
        runs[7].needsInput = false
        // What Claude said at the end of each finished run.
        for i in runs.indices where runs[i].scheduledTaskId != nil && (runs[i].completedTurns ?? 0) > 0 {
            runs[i].response = runResponse(task: runs[i].scheduledTaskId ?? "", index: i)
        }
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

        return ([notes, bump, cache], DesktopSnapshot(tasks: [audit, changelog, triage, quarterly, backup, flakes], sessions: runs))
    }

    /// A made-up final message for a run of one of the demo's recurring jobs.
    static func runResponse(task: String, index: Int) -> String {
        let replies: [String: [String]] = [
            "changelog": [
                "Drafted the changelog for **v0.3.21**: 6 features, 4 fixes and 1 breaking change (the `--json` flag now prints one object per line). The draft is in `CHANGELOG.md` under *Unreleased*; nothing was published.",
                "No merged PRs since yesterday's draft, so the changelog is unchanged. Next run tonight at 22:00.",
            ],
            "triage": [
                "Triaged 23 new emails: 4 need a reply today (two from the Q4 vendor thread, the security review invite, Dana's offsite question), 11 archived as newsletters, 8 labelled *Later*. Drafts for the four replies are in Gmail.",
                "Inbox is quiet: 5 new emails, all newsletters, archived. Nothing needs you this morning.",
            ],
            "audit": [
                "Audited 214 dependencies across 3 repos. **2 need attention**: `lodash` 4.17.20 in web has a prototype-pollution advisory (fix: 4.17.21), and `left-pad` is unmaintained. Opened https://github.com/acme/web/pull/151 with the lodash bump.",
            ],
            "/Users/me/api#3f9a1c2e": [
                "Checked the last 40 CI runs: `test_retry_backoff` failed 3 times on Linux only, always on a 2 s timeout. Marked it flaky in `tests/flaky.txt` and opened an issue with the logs.",
                "No flaky tests in the last 2 hours: 12 CI runs, all green.",
            ],
        ]
        let list = replies[task] ?? ["Run finished. Everything went as planned."]
        return list[index % list.count]
    }

    /// Feeds a made-up hook event to the store, `ago` seconds before `now`.
    static func apply(_ store: SessionStore, _ project: String, _ payload: [String: Any], ago: TimeInterval,
                      reply: HookReply? = nil, term: String = "iTerm.app") {
        var full: [String: Any] = ["session_id": project, "cwd": "/Users/me/\(project)"]
        full.merge(payload) { _, new in new }
        guard let data = try? JSONSerialization.data(withJSONObject: ["source": "claude", "term_program": term,
                                                                      "git_branch": "main", "payload": full]),
              let envelope = try? HookEnvelope.decode(data) else { return }
        store.apply(envelope, reply: reply, at: now.addingTimeInterval(-ago))
    }
}
