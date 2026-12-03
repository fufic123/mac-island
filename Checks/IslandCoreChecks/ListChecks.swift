// What the island lists and where: session groups, the Jobs page's sections, the week strip's
// days, reports opening by themselves, where things open, and nothing listed twice on a page.
import Foundation
import IslandCore

private let nowhere = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")

@MainActor
private func emptyJobs() -> JobsStore {
    JobsStore(jobsRoot: nowhere, desktopBase: nowhere, cronConfig: nowhere, transcriptsRoot: nowhere, chatsRoot: nowhere)
}

/// A scheduled run of `task`, started `started` seconds before `now`.
private func run(_ id: String, task: String?, now: Date, started: TimeInterval = 600,
                 finished: Bool = false, needs: Bool = false, cli: String? = nil, source: DesktopSource = .code,
                 finishedAgo: TimeInterval = 30) -> DesktopSession {
    var s = DesktopSession(id: id, source: source)
    s.scheduledTaskId = task
    s.cliSessionId = cli
    s.createdAt = now.addingTimeInterval(-started)
    s.lastTurnEdgeAt = finished ? now.addingTimeInterval(-finishedAgo) : s.createdAt
    s.lastActivityAt = finished ? now.addingTimeInterval(-finishedAgo) : now.addingTimeInterval(-2)
    s.completedTurns = finished ? 1 : 0
    s.needsInput = needs
    return s
}

private func recurring(_ id: String, _ cron: String = "0 22 * * *", enabled: Bool = true) -> ScheduledTask {
    var t = ScheduledTask(id: id, name: id.capitalized, source: .code)
    t.cron = CronSchedule(cron)
    t.cronExpression = cron
    t.enabled = enabled
    return t
}

@MainActor
func runListChecks() {
    let now = Date()

    // MARK: Session groups
    do {
        let store = SessionStore()
        store.apply(envelope(["session_id": "idle-old", "hook_event_name": "SessionStart"]), at: now.addingTimeInterval(-50))
        store.apply(envelope(["session_id": "done", "hook_event_name": "UserPromptSubmit"]), at: now.addingTimeInterval(-40))
        store.apply(envelope(["session_id": "done", "hook_event_name": "Stop", "last_assistant_message": "Done."]), at: now.addingTimeInterval(-30))
        store.apply(envelope(["session_id": "work", "hook_event_name": "UserPromptSubmit"]), at: now.addingTimeInterval(-20))
        store.apply(envelope(["session_id": "ask", "hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion",
                              "tool_input": ["questions": [["question": "Which?"]]]]), at: now.addingTimeInterval(-10))
        let s = store.sessions
        check(s["ask"]?.displayGroup == .needsYou && s["work"]?.displayGroup == .running && s["done"]?.displayGroup == .finished
              && s["idle-old"]?.displayGroup == .idle, "sessions fall into needs you, running, finished and idle")
        check(store.sorted.map(\.id) == ["ask", "work", "done", "idle-old"], "the idle fold comes last, after every other group")
        store.markSeen(sessionId: "done", now: now)
        check(store.sessions["done"]?.displayGroup == .idle && store.sorted.map(\.id).suffix(2) == ["idle-old", "done"],
              "a read finish joins the idle fold in its start order")
        store.apply(envelope(["session_id": "done", "hook_event_name": "Notification", "notification_type": "idle_prompt",
                              "message": "Claude is waiting for your input"]), at: now.addingTimeInterval(1))
        check(store.sessions["done"]?.isQuiet == true, "the idle prompt after a read finish is quiet")
        check(store.needsAttention && store.isAnyWorking, "a question needs the person; a prompt in flight is working")
    }

    // MARK: Jobs page sections
    do {
        let jobs = emptyJobs()
        let tasks = [recurring("alpha"), recurring("beta"), recurring("gamma"), recurring("delta", enabled: false), {
            var once = ScheduledTask(id: "once", name: "Once", source: .code)
            once.fireAt = now.addingTimeInterval(3600)
            return once
        }()]
        // Loaded first unfinished, so the finishes are seen and stay unread; the old runs
        // finished days ago, long enough to count as read.
        let day: TimeInterval = 86400
        let first = [run("wait", task: "alpha", now: now, started: 100, needs: true),
                     run("fresh", task: "beta", now: now, started: 200),
                     run("go", task: "gamma", now: now, started: 300),
                     run("old-beta", task: "beta", now: now, started: 2 * day + 5000, finished: true, finishedAgo: 2 * day + 4000),
                     run("older-beta", task: "beta", now: now, started: 2 * day + 9000, finished: true, finishedAgo: 2 * day + 8000),
                     run("old-gamma", task: "gamma", now: now, started: 2 * day + 7000, finished: true, finishedAgo: 2 * day + 6000),
                     run("one-off", task: "once", now: now, started: 50, finished: true)]
        jobs.load(jobs: [], snapshot: DesktopSnapshot(tasks: tasks, sessions: first), now: now)
        var second = first
        second[1] = run("fresh", task: "beta", now: now, started: 200, finished: true)
        jobs.load(jobs: [], snapshot: DesktopSnapshot(tasks: tasks, sessions: second), now: now.addingTimeInterval(1))
        let page = jobs.page(at: now)
        check(page.waiting.map(\.id) == ["wait"], "a run waiting for the person is under Action required")
        check(page.unread.map(\.id) == ["fresh"], "a run that finished while watched is Unread")
        check(page.running.map(\.id) == ["go"], "a run under way is Running now")
        check(page.recent.map(\.id) == ["old-beta", "old-gamma"], "Recent runs: one read run per job, newest first, none unread")
        let sections = page.waiting + page.unread + page.running + page.recent
        check(Set(sections.map(\.id)).count == sections.count, "no run sits in two sections")
        check(!sections.contains { $0.id == "one-off" }, "a one-off task's run isn't on the Jobs page")
        check(page.upcoming.map(\.id) == ["alpha", "beta", "gamma"] && page.paused.map(\.id) == ["delta"],
              "enabled jobs are upcoming, soonest then by name; paused ones apart; a one-off isn't a job")
        jobs.markSeen("run:fresh", now: now.addingTimeInterval(2))
        let read = jobs.page(at: now)
        check(read.unread.isEmpty && read.recent.first?.id == "fresh", "opening an unread run moves it to Recent runs, replacing its job's older run")
        check(JobsStore.latestPerJob(read.recent, limit: 1).map(\.id) == ["fresh"], "Recent runs stop at the limit")
    }

    // MARK: Week strip days
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let noon = cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!
        let dayStart = cal.startOfDay(for: noon)
        var early = DesktopSession(id: "early", source: .code)
        early.createdAt = dayStart
        var late = DesktopSession(id: "late", source: .code)
        late.createdAt = dayStart.addingTimeInterval(86400 - 1)
        var next = DesktopSession(id: "next", source: .code)
        next.createdAt = dayStart.addingTimeInterval(86400)
        var before = DesktopSession(id: "before", source: .code)
        before.createdAt = dayStart.addingTimeInterval(-1)
        let undated = DesktopSession(id: "undated", source: .code)
        var task = recurring("hourly", "0 * * * *")
        task.skips = [dayStart.addingTimeInterval(3600), dayStart.addingTimeInterval(-3600)]
        let day = JobsDay(tasks: [task], runs: [late, next, early, before, undated], date: noon, now: noon, calendar: cal)
        check(day.runs.map(\.id) == ["early", "late"], "a day holds the runs that started from its midnight up to the next, earliest first")
        check(day.skipped.map(\.at) == [dayStart.addingTimeInterval(3600)], "only that day's skipped slots")
        check(day.upcoming.first?.at == dayStart.addingTimeInterval(13 * 3600) && day.upcoming.count == 11,
              "what's still to come starts after now and stops at midnight")
        let past = JobsDay(tasks: [task], runs: [early], date: noon.addingTimeInterval(-86400), now: noon, calendar: cal)
        check(past.upcoming.isEmpty && past.runs.isEmpty, "a past day has nothing to come")
    }

    // MARK: Reports opening by themselves
    do {
        let items = [JobsStore.Item(key: "run:a", finished: true, finishedAt: now.addingTimeInterval(-9), needsYou: false),
                     JobsStore.Item(key: "run:b", finished: true, finishedAt: now, needsYou: false)]
        check(ReportOpening.runToOpen(items) == "b", "of the reports that arrived together the newest opens")
        check(ReportOpening.runToOpen([]) == nil, "no report, nothing opens")
        let free = ReportOpening.canOpen(enabled: true, islandOpen: false, sessionNeedsYou: false, pendingDecisions: false,
                                         urgentPeek: false, onboardingShowing: false)
        check(free, "a report opens the island when nothing else is on")
        let blocked = [
            ReportOpening.canOpen(enabled: false, islandOpen: false, sessionNeedsYou: false, pendingDecisions: false, urgentPeek: false, onboardingShowing: false),
            ReportOpening.canOpen(enabled: true, islandOpen: true, sessionNeedsYou: false, pendingDecisions: false, urgentPeek: false, onboardingShowing: false),
            ReportOpening.canOpen(enabled: true, islandOpen: false, sessionNeedsYou: true, pendingDecisions: false, urgentPeek: false, onboardingShowing: false),
            ReportOpening.canOpen(enabled: true, islandOpen: false, sessionNeedsYou: false, pendingDecisions: true, urgentPeek: false, onboardingShowing: false),
            ReportOpening.canOpen(enabled: true, islandOpen: false, sessionNeedsYou: false, pendingDecisions: false, urgentPeek: true, onboardingShowing: false),
            ReportOpening.canOpen(enabled: true, islandOpen: false, sessionNeedsYou: false, pendingDecisions: false, urgentPeek: false, onboardingShowing: true),
        ]
        check(!blocked.contains(true), "a report doesn't open when off, already open, someone needs you, a decision waits, an amber peek or setup shows")
        check(ReportOpening.opensResponse(light: .unread, sessionNeedsYou: false, pendingDecisions: false, onboardingShowing: false)
              && !ReportOpening.opensResponse(light: .needsYou, sessionNeedsYou: false, pendingDecisions: false, onboardingShowing: false)
              && !ReportOpening.opensResponse(light: .unread, sessionNeedsYou: true, pendingDecisions: false, onboardingShowing: false)
              && !ReportOpening.opensResponse(light: .running, sessionNeedsYou: false, pendingDecisions: false, onboardingShowing: false),
              "opening the island goes to an unread report only when that's what the clock shows and no one waits")

        // A report arrives while a run waits for the person: the clock stays amber.
        let jobs = emptyJobs()
        let tasks = [recurring("alpha"), recurring("beta")]
        jobs.load(jobs: [], snapshot: DesktopSnapshot(tasks: tasks, sessions: [run("w", task: "alpha", now: now, needs: true), run("r", task: "beta", now: now)]), now: now)
        var reported: [String] = []
        jobs.onReport = { reported += $0.map(\.key) }
        jobs.load(jobs: [], snapshot: DesktopSnapshot(tasks: tasks, sessions: [run("w", task: "alpha", now: now, needs: true),
                                                                              run("r", task: "beta", now: now, finished: true)]), now: now.addingTimeInterval(1))
        check(reported == ["run:r"] && jobs.light(at: now) == .needsYou, "a report under a run that needs you still reports, but the clock stays amber")
        // A run read before it finished is unread again once it does.
        jobs.markSeen("run:w", now: now.addingTimeInterval(-100))
        jobs.load(jobs: [], snapshot: DesktopSnapshot(tasks: tasks, sessions: [run("w", task: "alpha", now: now, finished: true),
                                                                              run("r", task: "beta", now: now, finished: true)]), now: now.addingTimeInterval(2))
        check(jobs.page(at: now).unread.map(\.id).contains("w"), "a run looked at before it finished is unread once it finishes")
    }

    // MARK: Where things open
    do {
        let store = SessionStore()
        store.apply(envelope(["session_id": "older", "hook_event_name": "SessionStart", "cwd": "/tmp/proj"]), at: now.addingTimeInterval(-100))
        store.apply(envelope(["session_id": "newer", "hook_event_name": "SessionStart", "cwd": "/tmp/proj"]), at: now.addingTimeInterval(-50))
        store.apply(envelope(["session_id": "other", "hook_event_name": "SessionStart", "cwd": "/tmp/else"]), at: now)
        var cron = ScheduledTask(id: "/tmp/proj#c1", name: "Cron", source: .cli)
        cron.cwd = "/tmp/proj"
        check(cron.openTarget(sessions: Array(store.sessions.values)) == .session(id: "newer"),
              "a cron opens its project's most recently active session, not another folder's")
        var linked = run("local_00000000-0000-4000-8000-000000000001", task: "t", now: now)
        linked.cliSessionId = "cli"
        let task = ScheduledTask(id: "t", name: "T", source: .code)
        if case .link(_, .run)? = linked.openTarget(task: task) {
            check(true, "a run with its own conversation opens that")
        } else {
            check(false, "a run with its own conversation opens that")
        }
    }

    // MARK: Nothing twice
    do {
        // The invariant itself finds a thing listed twice on a page, not across pages.
        let twice = IslandLists.duplicates([
            IslandRow(page: "Code", group: "Running", kind: "session", id: "a", identities: ["claude:x"]),
            IslandRow(page: "Code", group: "No parent", kind: "run", id: "r", identities: ["desktop:r", "claude:x"]),
            IslandRow(page: "Jobs", group: "Running now", kind: "run", id: "r", identities: ["desktop:r", "claude:x"]),
        ])
        check(twice.count == 1 && twice.first?.page == "Code" && twice.first?.identity == "claude:x",
              "the duplicate check catches one thing shown twice on a page, and only on that page")

        let store = SessionStore()
        // A Claude Desktop Code-tab session (restored with its Desktop record) with a scheduled
        // run behind it, and a terminal session.
        var desk = AgentSession(id: "desk", startedAt: now.addingTimeInterval(-60), lastEventAt: now.addingTimeInterval(-60))
        desk.status = .working
        desk.cwd = "/tmp/desk"
        desk.desktopSessionId = "local_desk-record"
        let saved = FileManager.default.temporaryDirectory.appendingPathComponent("desk-\(UUID().uuidString).json")
        try! JSONEncoder().encode([desk]).write(to: saved)
        store.restore(from: saved, probe: ProcessProbe(facts: { _ in ProcessFacts(alive: true) }, records: { [] }))
        store.apply(envelope(["session_id": "term", "hook_event_name": "UserPromptSubmit", "cwd": "/tmp/term"]), at: now.addingTimeInterval(-50))
        // Subagents: one launched by another, one listed twice, one claiming itself as parent, two
        // naming each other.
        func agent(_ id: String, _ parent: String?, _ at: TimeInterval) -> Subagent {
            Subagent(id: id, task: id, startedAt: now.addingTimeInterval(at), parentId: parent)
        }
        let tree = SubagentTree([agent("p", nil, -9), agent("kid", "p", -8), agent("kid", "p", -8), agent("self", "self", -7),
                                 agent("x", "y", -6), agent("y", "x", -5), agent("lost", "gone", -4)])
        let flat = tree.flattened.map(\.agent.id)
        check(flat.sorted() == ["kid", "lost", "p", "self", "x", "y"] && Set(flat).count == flat.count,
              "every subagent shows once: nested under its parent, never also at the top, whatever its parent link says")
        check(tree.children(of: "p").map(\.id) == ["kid"] && tree.roots.contains { $0.id == "lost" },
              "a subagent whose parent isn't listed shows at the top")

        let jobs = emptyJobs()
        var bgJob = BackgroundJob(id: "bg1")
        bgJob.state = .working
        bgJob.createdAt = now.addingTimeInterval(-30)
        bgJob.sessionId = "desk"
        bgJob.resumeSessionId = "term"
        var orphan = BackgroundJob(id: "bg2")
        orphan.state = .blocked
        orphan.createdAt = now.addingTimeInterval(-20)
        var deskRun = run("local_desk-run", task: "nightly", now: now, cli: "desk")
        deskRun.title = "Nightly"
        let deskByRecord = run("local_desk-record", task: "nightly", now: now)
        let coworkHooked = run("local_cowork-hooked", task: nil, now: now, cli: "term", source: .cowork)
        let coworkAlone = run("local_cowork-alone", task: nil, now: now, source: .cowork)
        var twinChat = DesktopChat(id: "0000000a-0000-4000-8000-00000000000a")
        twinChat.isLive = true
        twinChat.liveSince = now
        twinChat.createdAt = now.addingTimeInterval(-90)
        var staleTwin = twinChat
        staleTwin.liveSince = now.addingTimeInterval(-60)
        staleTwin.updatedAt = now.addingTimeInterval(-60)
        let nightly = recurring("nightly")
        // A Cowork run recorded under both Claude Desktop's folders.
        let coworkRun = run("local_twin-run", task: "nightly", now: now, started: 900, source: .cowork)
        let codeCopy = run("local_twin-run", task: "nightly", now: now, started: 900, source: .code)
        jobs.load(jobs: [bgJob, orphan, orphan], snapshot: DesktopSnapshot(
            tasks: [nightly, nightly],
            sessions: [deskRun, deskByRecord, coworkHooked, coworkAlone, coworkRun, codeCopy],
            chats: [staleTwin, twinChat]), now: now)
        check(jobs.jobs.count == 2 && jobs.chats.count == 1 && jobs.tasks.count == 1 && jobs.desktop.filter { $0.id == "local_twin-run" }.count == 1,
              "a job, chat, task or run read twice is kept once")
        check(jobs.chats.first?.liveSince == now, "of a chat found in two caches the fresher copy is kept")
        let listed = Set(store.listed.map(\.id))
        check(jobs.jobs(of: "desk", listed: listed).map(\.id) == ["bg1"] && jobs.jobs(of: "term", listed: listed).isEmpty,
              "a job naming two listed sessions hangs off the one it came from only")
        let noParent = NoParentItem.items(sessions: store.listed, jobs: jobs, now: now, on: .code).map(\.id)
        let desktop = NoParentItem.items(sessions: store.listed, jobs: jobs, now: now, on: .desktop).map(\.id)
        check(!desktop.contains("run:local_desk-run") && !desktop.contains("run:local_desk-record"),
              "a scheduled run the hooks list as a session isn't also on Desktop (by its Claude Code id or Desktop record)")
        check(desktop.contains("cowork:local_cowork-alone") && desktop.contains("chat:0000000a-0000-4000-8000-00000000000a"),
              "the Desktop page holds Cowork sessions and Claude Desktop chats")
        check(noParent.allSatisfy { $0.hasPrefix("job:") } && !desktop.contains { $0.hasPrefix("job:") },
              "Code's No parent holds only background jobs; Cowork and chats are on Desktop")
        check(noParent.contains("job:bg2") && !noParent.contains("job:bg1"), "a job hanging off a session isn't also under No parent")
        let rows = IslandLists.compose(sessions: store, jobs: jobs, now: now)
        let dups = IslandLists.duplicates(rows)
        check(dups.isEmpty, "nothing is listed twice on any page (got \(dups.map { "\($0.page) \($0.identity)" }))")
        check(rows.contains { $0.page == "Jobs" && $0.id == "local_twin-run" } && rows.filter { $0.page == "Code" && $0.kind == "session" }.count == 2
                && !rows.contains { $0.page == "All" || $0.page == "Cowork" } && rows.contains { $0.page == "Desktop" && $0.kind == "cowork" },
              "the composed pages hold the sessions and the jobs' runs")
    }

    // MARK: Sessions after a restart
    do {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dup-\(UUID().uuidString).json")
        let before = SessionStore()
        before.apply(envelope(["session_id": "again", "hook_event_name": "UserPromptSubmit", "cwd": "/tmp/again"]), at: now)
        before.save(to: url)
        let after = SessionStore()
        let alive = ProcessProbe(facts: { _ in ProcessFacts(alive: true) }, records: { [] })
        after.restore(from: url, probe: alive)
        after.apply(envelope(["session_id": "again", "hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": "/tmp/again"]), at: now)
        after.applyDiscovery([TranscriptState(sessionId: "again", path: "/x/again", modified: now, cwd: "/tmp/again", phase: .working)],
                             processes: [], now: now)
        after.restore(from: url, probe: alive)
        check(after.listed.filter { $0.id == "again" }.count == 1 && after.listed.count == 1,
              "a session restored, then reported by hooks and found again in its transcript, is listed once")
    }

    // MARK: Crons found twice
    do {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("cron-home-\(UUID().uuidString)").resolvingSymlinksInPath()
        let project = home.appendingPathComponent("code/app")
        let link = home.appendingPathComponent("app-link")
        let created = Int(now.timeIntervalSince1970 * 1000)
        let crons = #"{"tasks":[{"id":"c0ffee01","cron":"0 9 * * *","prompt":"Morning","createdAt":\#(created),"recurring":true}]}"#
        try! fm.createDirectory(at: project.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try! crons.write(to: project.appendingPathComponent(".claude/scheduled_tasks.json"), atomically: true, encoding: .utf8)
        try! fm.createSymbolicLink(at: link, withDestinationURL: project)
        let config = home.appendingPathComponent(".claude.json")
        let projects = [project.path, project.path + "/", link.path]
        try! JSONSerialization.data(withJSONObject: ["projects": Dictionary(uniqueKeysWithValues: projects.map { ($0, [String: Any]()) })])
            .write(to: config)
        let reported = ReportedCrons()
        reported.apply(ScheduledTasksReport(project: project.path + "/", contents: crons))
        let tasks = ClaudeCodeCronReader(config: config, home: home, reported: reported).read(now: now)
        check(tasks.count == 1 && tasks.first?.cwd == project.path,
              "a cron found through a trailing slash, a symlink and a hook report is listed once, at its project")
        let docs = ReportedCrons()
        docs.apply(ScheduledTasksReport(project: "/Users/x/Documents/app/", contents: crons))
        docs.apply(ScheduledTasksReport(project: "/Users/x/Documents/app/./sub/..", contents: crons))
        check(docs.files().map(\.project) == ["/Users/x/Documents/app"], "a project reported under two spellings is one project")
        check(ClaudeCodeCronReader.canonical("/Users/x/Documents/app/", home: "/Users/x") == "/Users/x/Documents/app",
              "a protected folder's path is tidied without looking inside it")
    }
}
