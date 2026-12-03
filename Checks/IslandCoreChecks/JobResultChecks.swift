// A job's run must reach the island as an unread report. Cloud scheduled tasks run on claude.ai
// and leave no session record on this Mac: Desktop's query cache keeps the task, its last run
// time and, for some runs, a Cowork session; the island showed none of them, and a run it first
// found already finished was marked read at once. Fixtures are cache blobs in Desktop's current
// format (Checks/Fixtures/desktop-cloud-runs): "first" as Desktop wrote it after 07:05Z on Dec 3,
// "later" after it fetched the 07:39 run of the morning task.
import Foundation
import IslandCore

@MainActor
func runJobResultChecks() {
    let fm = FileManager.default
    func at(_ s: String) -> Date {
        (try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))) ?? (try! Date(s, strategy: .iso8601))
    }
    let utc = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let vilnius = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Vilnius")!; return c }()
    let base = fixtures.appendingPathComponent("desktop-cloud-runs")
    let morningId = "trig_01MMMMMMMMMMMMMMMMMMMMMM", digestId = "trig_01DDDDDDDDDDDDDDDDDDDDDD"
    let digestRun = "cse_01DigestRunAAAAAAAAAAAA"
    let dec2 = JobRuns.runId(task: morningId, at: at("2026-12-02T07:39:00Z"))
    let dec3 = JobRuns.runId(task: morningId, at: at("2026-12-03T07:39:00Z"))
    let nowhere = fm.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")

    /// A blob folder as Desktop keeps it, the blob freshly written.
    func cacheDir(_ version: String, into root: URL? = nil) -> URL {
        let root = root ?? fm.temporaryDirectory.appendingPathComponent("runs-\(UUID().uuidString)")
        let file = version == "first" ? "c01" : "c02"
        let dir = root.appendingPathComponent("5/0b")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fm.removeItem(at: dir.appendingPathComponent(file))
        try! fm.copyItem(at: base.appendingPathComponent("\(version)/5/0b/\(file)"), to: dir.appendingPathComponent(file))
        // Newer than any blob already there, as Desktop's next write is.
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(version == "first" ? -5 : 0)],
                              ofItemAtPath: dir.appendingPathComponent(file).path)
        return root
    }
    func store(chats: URL, desktop: URL = nowhere) -> JobsStore {
        JobsStore(jobsRoot: nowhere, desktopBase: desktop, cronConfig: nowhere.appendingPathComponent("claude.json"),
                  transcriptsRoot: nowhere, chatsRoot: chats)
    }
    func load(_ s: JobsStore, _ now: Date) {
        s.refreshNow(backgroundJobs: false, scheduled: [.code, .cowork], cowork: true, chats: false, now: now)
    }

    // MARK: The cache: tasks plus their runs
    let cache = DesktopChatReader(root: cacheDir("first")).readCache()
    let morning = cache.tasks.first { $0.id == morningId }
    check(cache.tasks.count == 2 && morning?.isCloud == true && abs((morning?.createdAt ?? .distantPast).timeIntervalSince(at("2026-11-30T15:08:52.709Z"))) < 0.01,
          "cloud tasks in the current cache format are read as cloud tasks")
    check(cache.runs.map(\.id) == [digestRun] && cache.runs.first?.scheduledTaskId == digestId
          && cache.runs.first?.response == "Three PRs merged overnight.\n\nCI is green on main."
          && cache.runs.first?.status(at: at("2026-12-03T08:00:00Z")) == .finished,
          "a Cowork session tied to a task is its run, with the reply from its cached transcript; other sessions aren't runs")

    // MARK: Runs known from the task alone
    var real = ScheduledTask(id: "trig_019mReUv9Snq4c7WV8D4tbFq", name: "Morning music reminder", source: .cowork)
    real.cronExpression = "39 9 * * *"
    real.cron = CronSchedule("39 9 * * *")
    real.isCloud = true
    real.createdAt = at("2026-11-30T15:08:52Z")
    real.lastRunAt = at("2026-12-02T07:39:34.584Z")
    let realRuns = JobRuns.runs(of: [real], recorded: [], now: at("2026-12-03T11:28:00Z"), calendar: vilnius)
    check(realRuns.map(\.createdAt) == [at("2026-12-02T07:39:34.584Z"), at("2026-12-03T07:39:00Z")]
          && realRuns.map(\.evidence) == [.lastRun, .schedule],
          "a cloud task's last run and the slot gone by since are runs, in the Mac's time zone (9:39 in Vilnius)")
    check(JobRuns.runs(of: [real], recorded: [], now: at("2026-12-03T07:40:00Z"), calendar: vilnius).count == 1,
          "a slot isn't a run until the cloud has had a moment to run it")
    var paused = real
    paused.enabled = false
    check(JobRuns.runs(of: [paused], recorded: [], now: at("2026-12-03T11:28:00Z"), calendar: vilnius).map(\.evidence) == [.lastRun],
          "a paused cloud task has its last run, nothing inferred")
    var fresh = real
    fresh.lastRunAt = nil
    fresh.createdAt = at("2026-12-03T08:00:00Z")
    check(JobRuns.runs(of: [fresh], recorded: [], now: at("2026-12-03T11:28:00Z"), calendar: vilnius).isEmpty,
          "no run before the task was made")
    var minutely = real
    minutely.cron = CronSchedule("*/5 * * * *")
    minutely.lastRunAt = nil
    minutely.createdAt = at("2026-11-20T00:00:00Z")
    check(JobRuns.runs(of: [minutely], recorded: [], now: at("2026-12-03T11:28:00Z"), calendar: utc).map(\.createdAt) == [at("2026-12-03T11:25:00Z")],
          "a frequent job: only its newest slot, found without walking the week")
    var cron = ScheduledTask(id: "/Users/demo/repo#c1", name: "Check CI", source: .cli)
    cron.cron = CronSchedule("*/30 * * * *")
    cron.cwd = "/Users/demo/repo"
    cron.lastRunAt = at("2026-12-03T11:00:02Z")
    let cliRun = JobRuns.runs(of: [cron], recorded: [], now: at("2026-12-03T11:28:00Z"), calendar: utc).first
    check(cliRun?.id == JobRuns.runId(task: cron.id, at: at("2026-12-03T11:00:00Z")) && cliRun?.source == .cli
          && cliRun?.openURL == nil && cliRun?.summary?.contains("repo") == true,
          "a Claude Code cron's last firing is a run; it opens where the cron does, not as a Desktop session")
    let ranMorning = realRuns.last
    check(ranMorning?.openURL == nil
          && ranMorning?.openTarget(task: real) == .link(URL(string: "claude://claude.ai/scheduled-task/\(real.id)")!, .job),
          "a cloud run opens its task's page in Claude Desktop")

    // MARK: Fresh install: the run that landed today is an unread report
    let now = at("2026-12-03T07:45:00Z")
    let first = store(chats: cacheDir("first"))
    var reports: [[String]] = []
    first.onReport = { reports.append($0.map(\.key)) }
    load(first, now)
    let page = first.page(at: now)
    check(Set(page.unread.map(\.id)) == [dec3, digestRun] && first.light(at: now) == .unread && first.badge(at: now).unread == 2,
          "fresh install: today's cloud runs are unread and the clock blinks amethyst")
    check(page.recent.map(\.id) == [dec2], "yesterday's run is read, under Recent runs")
    check(reports.isEmpty, "runs found at launch don't open the island by themselves")
    check(first.response(for: first.run(digestRun)!) == "Three PRs merged overnight.\n\nCI is green on main.",
          "a run's reply shows in its response panel when the cache holds it")
    check(first.response(for: first.run(dec3)!)?.contains("open it") == true,
          "a run whose reply is only on claude.ai says where to read it")
    check(first.oldestUnreadRun(at: now)?.id == digestRun, "clicking the blinking clock opens the oldest unread report")
    check(IslandLists.duplicates(IslandLists.compose(sessions: SessionStore(), jobs: first, now: now)).isEmpty,
          "every run is listed once")

    // MARK: A new run turns up: unread, and reported
    let watching = store(chats: cacheDir("first"))
    var arrived: [[String]] = []
    watching.onReport = { arrived.append($0.map(\.key)) }
    load(watching, at("2026-12-03T07:30:00Z"))
    check(watching.run(dec3) == nil && arrived.isEmpty, "before the slot there's no run")
    load(watching, at("2026-12-03T07:42:00Z"))
    check(arrived == [["run:" + dec3]] && watching.light(at: at("2026-12-03T07:42:00Z")) == .unread,
          "a new cloud run is an unread report and opens the island, without waiting for Desktop")
    load(watching, at("2026-12-03T07:43:00Z"))
    check(arrived.count == 1, "it reports once")

    // MARK: A run already read stays read when Desktop's cache confirms it
    watching.markSeen("run:" + dec3, now: at("2026-12-03T07:50:00Z"))
    let confirmed = store(chats: cacheDir("later"))
    let seenFile = fm.temporaryDirectory.appendingPathComponent("seen-\(UUID().uuidString).json")
    watching.save(to: seenFile, now: at("2026-12-03T07:50:00Z"))
    confirmed.restore(from: seenFile)
    var again: [[String]] = []
    confirmed.onReport = { again.append($0.map(\.key)) }
    load(confirmed, at("2026-12-03T09:05:00Z"))
    check(confirmed.run(dec3)?.evidence == .lastRun && confirmed.run(dec3)?.createdAt == at("2026-12-03T07:39:41.200Z"),
          "Desktop's cache confirming the run keeps it the same run")
    check(!confirmed.page(at: at("2026-12-03T09:05:00Z")).unread.map(\.id).contains(dec3) && again.isEmpty,
          "a run already read stays read, across a restart and the confirmation")

    // MARK: File events on Desktop's IndexedDB lead to a re-read
    let roots = WatchedSource.roots(home: "/h", desktop: "/d")
    let idb = "/d/IndexedDB/https_claude.ai_0.indexeddb"
    check(RefreshScheduler.source(of: idb + ".blob/5/0b/c03", roots: roots) == .desktop
          && RefreshScheduler.source(of: idb + ".blob/5/0c", roots: roots) == .desktop
          && RefreshScheduler.source(of: idb + ".leveldb/000012.log", roots: roots) == .desktop
          && RefreshScheduler.source(of: idb + ".leveldb/000014.ldb", roots: roots) == .desktop,
          "a new cache blob, bucket or LevelDB write is a Desktop change")
    check(RefreshScheduler.source(of: idb + ".leveldb/LOG", roots: roots) == nil
          && RefreshScheduler.source(of: idb + ".leveldb/LOCK", roots: roots) == nil,
          "LevelDB's own log and lock files aren't")
    var scheduler = RefreshScheduler(now: now)
    _ = scheduler.take(now: now, busy: false)
    scheduler.noteChange(.desktop, paths: [idb + ".blob/5/0b/c03"], at: now)
    check(scheduler.take(now: now.addingTimeInterval(0.5), busy: false)?.sources == [.desktop],
          "the change is read within a second")
    // The reader picks the new blob up though the folder's other blobs are cached.
    let live = cacheDir("first")
    let reader = DesktopChatReader(root: live)
    let before = reader.readCache().tasks.first { $0.id == morningId }?.lastRunAt
    _ = cacheDir("later", into: live)
    let after = reader.readCache().tasks.first { $0.id == morningId }?.lastRunAt
    check(before == at("2026-12-02T07:39:34.584513Z") && after == at("2026-12-03T07:39:41.200Z"),
          "a newer blob is read though the older one is cached")

    // MARK: Upgrade from 0.3.28's state
    let desktop = fm.temporaryDirectory.appendingPathComponent("desktop-\(UUID().uuidString)")
    let org = desktop.appendingPathComponent("claude-code-sessions/acct/org")
    try! fm.createDirectory(at: org, withIntermediateDirectories: true)
    try! Data(#"{"scheduledTasks":[{"id":"nightly","displayName":"Nightly","cronExpression":"0 7 * * *"}]}"#.utf8)
        .write(to: org.appendingPathComponent("scheduled-tasks.json"))
    func record(_ id: String, finished: String) -> Data {
        Data(#"{"sessionId":"\#(id)","scheduledTaskId":"nightly","createdAt":"2026-12-03T05:00:00Z","lastActivityAt":"\#(finished)","lastTurnEdgeAt":"\#(finished)","completedTurns":1}"#.utf8)
    }
    try! record("local_autoread1", finished: "2026-12-03T05:10:00Z").write(to: org.appendingPathComponent("local_autoread1.json"))
    try! record("local_readbyhand", finished: "2026-12-03T05:20:00Z").write(to: org.appendingPathComponent("local_readbyhand.json"))
    let finishedAuto = at("2026-12-03T05:10:00Z").timeIntervalSinceReferenceDate
    let readByHand = at("2026-12-03T06:00:00Z").timeIntervalSinceReferenceDate
    let old = desktop.appendingPathComponent("jobs-seen.json")
    try! Data(#"{"seenAt":{"run:local_autoread1":\#(finishedAuto),"run:local_readbyhand":\#(readByHand),"run:\#(dec3)":\#(finishedAuto)},"active":["run:local_autoread1"],"dismissed":{"cowork:\#(morningId)":\#(readByHand),"task:\#(morningId)":\#(readByHand)}}"#.utf8)
        .write(to: old)
    let upgraded = store(chats: cacheDir("first"), desktop: desktop)
    upgraded.restore(from: old)
    load(upgraded, at("2026-12-03T07:45:00Z"))
    let unread = Set(upgraded.page(at: at("2026-12-03T07:45:00Z")).unread.map(\.id))
    check(unread.isSuperset(of: ["local_autoread1", dec3, digestRun]) && !unread.contains("local_readbyhand"),
          "after an upgrade, runs the old version marked read unseen are unread again; one read by hand stays read")
    upgraded.save(to: old, now: at("2026-12-03T07:45:00Z"))
    let relaunched = store(chats: cacheDir("first"), desktop: desktop)
    relaunched.restore(from: old)
    load(relaunched, at("2026-12-03T07:46:00Z"))
    check(relaunched.page(at: at("2026-12-03T07:46:00Z")).unread.count == unread.count, "the upgrade is done once; nothing changes on the next launch")
    let saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: old))) as? [String: Any]
    check(saved?["version"] as? Int == 2, "the read marks are saved in the new format")
}
