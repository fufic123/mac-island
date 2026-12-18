// Opening a job or run in Claude: the cloud Cowork task "Morning music reminder" showed its run
// with "Its result is in Claude: open it to read.", but only the small ↗ button opened it; the
// text, rows and "Show more" did nothing, and a cloud run's own session (cse_…) was refused as
// a link. Every control's click is decided in JobClicks, checked here per job kind. Then job
// pickup: odd entries, cache variants, edits and deletions, per source.
import Foundation
import IslandCore

@MainActor
func runJobLinkChecks() {
    let fm = FileManager.default
    let now = try! Date("2026-12-03T12:19:00Z", strategy: .iso8601)
    func url(_ s: String) -> URL { URL(string: s)! }

    // MARK: Linked PRs
    let manyPRs = (1...20).map { LinkedPR(id: "\($0)", href: "https://github.com/hostinger/chatbot-widget/pull/\($0)") }
        + [LinkedPR(id: "1", href: "https://github.com/hostinger/chatbot-widget/pull/1")]
    check(LinkedPR.deduped(manyPRs).count == 20, "the same PR (number and repo) is listed once")
    let collapsed = LinkedPR.visible(manyPRs, expanded: false)
    check(collapsed.shown.count == 3 && collapsed.hidden == 17 && collapsed.shown.first?.id == "1",
          "a job's PRs show the first three and count the rest")
    check(LinkedPR.visible(manyPRs, expanded: true).shown.count == 20 && LinkedPR.visible(manyPRs, expanded: true).hidden == 0,
          "expanded, every PR shows")
    check(LinkedPR.visible(Array(manyPRs.prefix(3)), expanded: false).hidden == 0, "three PRs need no fold")

    // MARK: Links per job kind
    var cloud = ScheduledTask(id: "trig_019mReUv9Snq4c7WV8D4tbFq", name: "Morning music reminder", source: .cowork)
    cloud.cron = CronSchedule("39 9 * * *")
    cloud.cronExpression = "39 9 * * *"
    cloud.isCloud = true
    let cloudPage = url("claude://claude.ai/scheduled-task/trig_019mReUv9Snq4c7WV8D4tbFq")
    let scheduled = JobRuns.runs(of: [cloud], recorded: [], now: now).first!
    check(scheduled.resultIsElsewhere && scheduled.openTarget(task: cloud) == .link(cloudPage, .job),
          "a cloud Cowork run known from its schedule opens its task's page, which lists its runs")

    var cse = DesktopSession(id: "cse_01DigestRunAAAAAAAAAAAA", source: .cowork)
    cse.scheduledTaskId = cloud.id
    cse.createdAt = now.addingTimeInterval(-3600)
    cse.lastActivityAt = now.addingTimeInterval(-3500)
    cse.lastTurnEdgeAt = cse.lastActivityAt
    cse.completedTurns = 1
    let cseLink = url("claude://claude.ai/cowork/cse_01DigestRunAAAAAAAAAAAA")
    check(cse.openURL == cseLink && cse.openTarget(task: cloud) == .link(cseLink, .run),
          "a cloud run with its session id opens that session in Cowork")
    check(ClaudeDesktopLink.cowork(id: "session_01AbcdefghIJ") != nil && ClaudeDesktopLink.cowork(id: "cse_x; rm -rf") == nil
          && ClaudeDesktopLink.cowork(id: "cse_../../x") == nil && ClaudeDesktopLink.code(sessionId: "cse_01DigestRunAAAA") == nil,
          "cloud session ids are taken in Desktop's own shape only")

    var localCowork = DesktopSession(id: "local_0123456789ab", source: .cowork)
    localCowork.scheduledTaskId = "inbox-triage"
    check(localCowork.openTarget(task: ScheduledTask(id: "inbox-triage", name: "Inbox", source: .cowork))
          == .link(url("claude://claude.ai/cowork/local_0123456789ab"), .run), "a local Cowork run opens its Cowork session")

    let code = ScheduledTask(id: "nightly-changelog", name: "Nightly", source: .code)
    var codeRun = DesktopSession(id: "local_aaaabbbbcccc", source: .code)
    codeRun.scheduledTaskId = code.id
    check(code.openTarget(sessions: []) == .link(url("claude://claude.ai/epitaxy/scheduled/nightly-changelog"), .job)
          && codeRun.openTarget(task: code) == .link(url("claude://code/continue?session=local_aaaabbbbcccc"), .run),
          "a Code task opens its page; its run opens its Code session")

    var cron = ScheduledTask(id: "/p#c1", name: "Check CI", source: .cli)
    cron.cron = CronSchedule("*/30 * * * *")
    cron.cwd = "/p"
    cron.lastRunAt = now.addingTimeInterval(-600)
    var there = AgentSession(id: "sess-p", startedAt: now.addingTimeInterval(-7200), lastEventAt: now.addingTimeInterval(-60))
    there.cwd = "/p"
    let cronRun = JobRuns.runs(of: [cron], recorded: [], now: now).first!
    check(cronRun.openTarget(task: cron, sessions: [there]) == .session(id: "sess-p")
          && cronRun.openTarget(task: cron, sessions: []) == nil,
          "a CLI cron's run opens the session it fires in, or nowhere when none is open")

    // MARK: Every control of a run
    func click(_ run: DesktopSession, _ task: ScheduledTask?, _ control: JobClicks.RunControl,
               local: Bool = false, sessions: [AgentSession] = []) -> JobClick {
        JobClicks.run(run, task: task, sessions: sessions, control: control, localResponse: local, now: now)
    }
    let openCloud = JobClick.open(.link(cloudPage, .job))
    check(click(scheduled, cloud, .openButton) == openCloud, "cloud run: the ↗ button opens the task in Claude")
    check(click(scheduled, cloud, .text) == openCloud, "cloud run: clicking its text opens the task in Claude")
    check(click(scheduled, cloud, .showMore) == openCloud, "cloud run: \"Show more\" opens the task in Claude")
    check(click(scheduled, cloud, .row) == openCloud,
          "cloud run: its row (Unread, Recent runs, a day's runs) opens the task in Claude straight away")

    let openCse = JobClick.open(.link(cseLink, .run))
    check(click(cse, cloud, .openButton, local: true) == openCse && click(cse, cloud, .answer) == openCse,
          "cloud run with a session: ↗ and Answer open its session")
    check(click(cse, cloud, .row, local: true) == .showRun(cse.id) && click(cse, cloud, .row) == .showRun(cse.id),
          "a run with a record of its own opens its report in the island from its row")
    check(click(cse, cloud, .showMore, local: true) == .expand("response:\(cse.id)") && click(cse, cloud, .showMore) == openCse,
          "\"Show more\" unfolds a response kept here, and opens the session when there's none")
    check(click(cse, cloud, .text, local: true) == .showRun(cse.id), "a response kept here stays here when its text is clicked")

    check(click(localCowork, nil, .openButton) == .open(.link(url("claude://claude.ai/cowork/local_0123456789ab"), .run)),
          "local Cowork run: ↗ opens its session")
    check(click(codeRun, code, .openButton) == .open(.link(url("claude://code/continue?session=local_aaaabbbbcccc"), .run)),
          "Code run: ↗ opens its Code session")
    check(click(cronRun, cron, .row, sessions: [there]) == .open(.session(id: "sess-p"))
          && click(cronRun, cron, .openButton, sessions: [there]) == .open(.session(id: "sess-p")),
          "CLI cron run: its row and ↗ open its Claude Code session")
    if case .cantOpen = click(cronRun, cron, .openButton) {
        check(true, "CLI cron run with no session open says it can't open")
    } else {
        check(false, "CLI cron run with no session open says it can't open")
    }
    var running = cse
    running.lastActivityAt = now.addingTimeInterval(-10)
    running.lastTurnEdgeAt = now.addingTimeInterval(-60)
    running.completedTurns = 0
    check(click(running, cloud, .row) == .showRun(cse.id), "a run under way opens its report in the island")

    // MARK: Every control of a job, the week strip and the clock
    check(JobClicks.task(cloud, control: .openButton) == openCloud
          && JobClicks.task(code, control: .openButton) == .open(.link(url("claude://claude.ai/epitaxy/scheduled/nightly-changelog"), .job))
          && JobClicks.task(cron, sessions: [there], control: .openButton) == .open(.session(id: "sess-p")),
          "a job's ↗ and \"Open in Claude Desktop\" open its page (a cron: its session)")
    check(JobClicks.task(cloud, control: .row) == .showTask(cloud.id), "a job's row (Upcoming, a day's slot) opens the job in the island")
    let cal = Calendar.current
    let today = Date.now, other = cal.date(byAdding: .day, value: -2, to: today)!
    check(JobClicks.weekDay(other, picked: nil) == .showDay(other) && JobClicks.weekDay(other, picked: other) == .showDay(nil)
          && JobClicks.weekDay(today, picked: other) == .showDay(nil) && JobClicks.weekDay(today, picked: nil) == .showDay(today),
          "a week strip day opens that day; again, or Today, goes back to the lists")
    check(JobClicks.clock(blinks: true, oldestUnread: scheduled) == .showRun(scheduled.id)
          && JobClicks.clock(blinks: false, oldestUnread: scheduled) == .showJobs
          && JobClicks.clock(blinks: true, oldestUnread: nil) == .showJobs,
          "the compact clock opens the oldest unread report when it blinks, else the Jobs page")

    // MARK: Pickup: odd entries fail one item, not the source
    let tasksJson = Data(#"{"scheduledTasks":["junk",{"id":"a","displayName":"A","cronExpression":"0 7 * * *","enabled":1},{"name":"no id"}],"recordedSkips":{"a":["x",{"at":"2026-12-02T07:00:00Z"}]}}"#.utf8)
    let parsed = DesktopActivityReader.parseTasks(tasksJson, source: .code)
    check(parsed.map(\.id) == ["a"] && parsed.first?.enabled == true && parsed.first?.skips.count == 1,
          "Desktop's task file: an odd entry is skipped, the rest read")
    let crons = ClaudeCodeCronReader.parse(Data(#"{"tasks":[7,{"id":"c","cron":"0 9 * * *","recurring":true,"permanent":true,"createdAt":1764000000000,"prompt":"Daily digest"}]}"#.utf8),
                                           project: "/p", now: now)
    check(crons.map(\.id) == ["/p#c"], "a project's cron file: an odd entry is skipped, the rest read")
    func cache(_ data: Any?) -> [String: Any] {
        ["clientState": ["queries": [["queryKey": ["saved-scheduled-tasks", "org"], "state": ["data": data ?? NSNull()]]]]]
    }
    let row: [String: Any] = ["id": "trig_x", "displayName": "X", "cronExpression": "0 8 * * *", "source": "remote", "tags": ["cowork-remote"]]
    check(DesktopChatReader.parseScheduledTasks(cache([row, "junk"])).map(\.id) == ["trig_x"]
          && DesktopChatReader.parseScheduledTasks(cache(["pages": [["data": [row]]]])).map(\.id) == ["trig_x"]
          && DesktopChatReader.parseScheduledTasks(cache(["tasks": [row]])).map(\.id) == ["trig_x"],
          "the cache's task list is read as a list, as pages, or under its own key")
    check(DesktopChatReader.hasScheduledTasksQuery(cache([Any]())) && !DesktopChatReader.hasScheduledTasksQuery(cache(nil))
          && !DesktopChatReader.hasScheduledTasksQuery(cache(["shape": "new"]))
          && !DesktopChatReader.hasScheduledTasksQuery(["clientState": ["queries": [Any]()]]),
          "an empty list counts as loaded; no list, an unknown shape or no query doesn't")

    // A cache saved before its task list loaded keeps the tasks known.
    let blobs = fm.temporaryDirectory.appendingPathComponent("pickup-\(UUID().uuidString)")
    let dir = blobs.appendingPathComponent("5/0a")
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try! fm.copyItem(at: fixtures.appendingPathComponent("desktop-cloud-tasks/5/0a/b12"), to: dir.appendingPathComponent("b12"))
    // Desktop closed for weeks: its last cache is still what there is.
    try! fm.setAttributes([.modificationDate: Date().addingTimeInterval(-40 * 86400)], ofItemAtPath: dir.appendingPathComponent("b12").path)
    let reader = DesktopChatReader(root: blobs)
    check(reader.readCache().tasks.count == 3, "with Desktop closed for weeks, its last cache still lists the cloud jobs")
    try! fm.copyItem(at: fixtures.appendingPathComponent("desktop-chats/5/0a/a68"), to: dir.appendingPathComponent("a68"))
    check(reader.readCache().tasks.count == 3, "a newer cache saved before the task list loaded keeps the jobs")
    check(DesktopChatReader(root: blobs).readCache().tasks.count == 3,
          "a fresh start on that cache finds the jobs in the older blob")

    // MARK: Pickup: Desktop's own files, new, edited, paused, deleted, each run unread
    let desktop = fm.temporaryDirectory.appendingPathComponent("pickup-desktop-\(UUID().uuidString)")
    let org = desktop.appendingPathComponent("local-agent-mode-sessions/acct/org")
    try! fm.createDirectory(at: org, withIntermediateDirectories: true)
    let nowhere = fm.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")
    let store = JobsStore(jobsRoot: nowhere, desktopBase: desktop, cronConfig: nowhere.appendingPathComponent("claude.json"),
                          transcriptsRoot: nowhere, chatsRoot: nowhere)
    func write(_ json: String) { try! Data(json.utf8).write(to: org.appendingPathComponent("scheduled-tasks.json")) }
    func refresh() { store.refreshNow(backgroundJobs: false, scheduled: [.code, .cowork], cowork: true, chats: false, now: Date.now) }
    refresh()
    check(store.recurringTasks.isEmpty, "a fresh install with no tasks lists none")
    write(#"{"scheduledTasks":[{"id":"t1","displayName":"Inbox triage","cronExpression":"0 8 * * *","enabled":true}]}"#)
    refresh()
    check(store.recurringTasks.map(\.name) == ["Inbox triage"], "a new task appears on the next read")
    write(#"{"scheduledTasks":[{"id":"t1","displayName":"Inbox sweep","cronExpression":"30 9 * * 1-5","enabled":false}]}"#)
    refresh()
    check(store.task("t1")?.name == "Inbox sweep" && store.task("t1")?.cronExpression == "30 9 * * 1-5"
          && store.task("t1")?.enabled == false && store.page(at: .now).paused.map(\.id) == ["t1"],
          "a rename, a schedule change and a pause show")
    write(#"{"scheduledTasks":[{"id":"t1","displayName":"Inbox sweep","cronExpression":"30 9 * * 1-5"}]}"#)
    let finished = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-120))
    try! Data(#"{"sessionId":"local_run000000001","scheduledTaskId":"t1","createdAt":"\#(finished)","lastActivityAt":"\#(finished)","lastTurnEdgeAt":"\#(finished)","completedTurns":1}"#.utf8)
        .write(to: org.appendingPathComponent("local_run000000001.json"))
    var reports: [String] = []
    store.onReport = { reports += $0.map(\.key) }
    refresh()
    check(store.page(at: .now).unread.map(\.id) == ["local_run000000001"] && reports == ["run:local_run000000001"],
          "a run that lands is an unread report")
    refresh()
    check(reports.count == 1, "the same run read again doesn't report twice")
    let rows = IslandLists.compose(sessions: SessionStore(), jobs: store, now: .now)
    check(IslandLists.duplicates(rows).isEmpty && rows.filter { $0.id.contains("t1") }.count == 1, "the job is listed once")
    write(#"{"scheduledTasks":[]}"#)
    refresh()
    check(store.recurringTasks.isEmpty, "a deleted task leaves the page, no ghost")

    // The same task in Desktop's file and in its cache, tagged differently, shows once.
    var asCached = ScheduledTask(id: "t1", name: "Inbox sweep", source: .code)
    asCached.isCloud = false
    let both = DesktopSnapshot(tasks: [ScheduledTask(id: "t1", name: "Inbox sweep", source: .cowork), asCached]).unique()
    check(both.tasks.count == 1 && both.tasks.first?.source == .cowork, "a task in both Desktop's file and its cache shows once, as the file says")

    // MARK: Pickup: background jobs fail soft per job
    let jobsRoot = fm.temporaryDirectory.appendingPathComponent("pickup-jobs-\(UUID().uuidString)")
    for (id, json) in [("good", #"{"name":"Fix CI","state":"working","updatedAt":"\#(finished)","children":["x",{"kind":"pr","href":"https://github.com/o/r/pull/1"}]}"#),
                       ("bad", "{not json")] {
        try! fm.createDirectory(at: jobsRoot.appendingPathComponent(id), withIntermediateDirectories: true)
        try! Data(json.utf8).write(to: jobsRoot.appendingPathComponent("\(id)/state.json"))
    }
    let bg = BackgroundJobs.read(root: jobsRoot)
    check(bg.map(\.id) == ["good"] && bg.first?.prs.count == 1, "a broken background job is skipped, the rest read")
}
