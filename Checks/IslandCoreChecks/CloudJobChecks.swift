// Scheduled tasks that run in the cloud: Claude Desktop keeps them only in its query cache
// ("saved-scheduled-tasks"), never in scheduled-tasks.json, and the Jobs page stayed empty.
// Read from a cache blob in Desktop's current format, on a fresh install and after an upgrade.
import Foundation
import IslandCore

@MainActor
func runCloudJobChecks() {
    let fm = FileManager.default
    let utc = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let vilnius = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Vilnius")!; return c }()
    let now = try! Date("2026-11-30T12:00:00Z", strategy: .iso8601)
    let fixture = fixtures.appendingPathComponent("desktop-cloud-tasks")
    let morningId = "trig_01AAAAAAAAAAAAAAAAAAAAAA"

    // MARK: The cache itself
    let cache = DesktopChatReader(root: fixture).readCache(now: now)
    let morning = cache.tasks.first { $0.id == morningId }
    let health = cache.tasks.first { $0.name == "Repo health check" }
    let invoices = cache.tasks.first { $0.name == "Weekly invoices" }
    check(cache.tasks.count == 3 && cache.chats.isEmpty, "cloud scheduled tasks are read from Desktop's query cache")
    check(morning?.name == "Morning music reminder" && morning?.source == .cowork && morning?.isRecurring == true
          && morning?.enabled == true
          && abs((morning?.lastRunAt ?? .distantPast).timeIntervalSince(try! Date("2026-11-30T07:39:34Z", strategy: .iso8601)) - 0.5845) < 0.01,
          "a Cowork cloud task keeps its name, schedule and last run")
    check(morning?.nextRun(after: now, calendar: utc) == now.addingTimeInterval(21 * 3600 + 39 * 60),
          "a cloud task's cron runs in this Mac's time zone")
    check(morning?.openURL?.absoluteString == "claude://claude.ai/scheduled-task/\(morningId)",
          "a Cowork cloud task opens its page in Claude Desktop")
    check(health?.source == .code && health?.cwd == "/Users/demo/repo"
          && health?.nextRun(after: now, calendar: vilnius) == (try! Date("2026-12-01T06:00:00Z", strategy: .iso8601)),
          "a UTC cron runs at its UTC time wherever the Mac is")
    check(invoices?.enabled == false && invoices?.nextRun(after: now) == nil, "a task the scheduler suspended counts as paused")
    check(DesktopChatReader.parseScheduledTasks(["clientState": ["queries": [["queryKey": ["saved-scheduled-tasks"],
                                                                              "state": ["data": [["name": "no id"]]]]]]]).isEmpty,
          "a task without an id is skipped")

    // A copy with a fresh date, as Desktop rewrites it: the store reads blobs from the last two weeks.
    func freshCache() -> URL {
        let dir = fm.temporaryDirectory.appendingPathComponent("cloud-\(UUID().uuidString)/5/0a")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try! fm.copyItem(at: fixture.appendingPathComponent("5/0a/b12"), to: dir.appendingPathComponent("b12"))
        return dir.deletingLastPathComponent().deletingLastPathComponent()
    }
    let nowhere = fm.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")
    func store(desktop: URL = nowhere, chats: URL) -> JobsStore {
        JobsStore(jobsRoot: nowhere.appendingPathComponent("jobs"), desktopBase: desktop,
                  cronConfig: nowhere.appendingPathComponent("claude.json"), transcriptsRoot: nowhere, chatsRoot: chats)
    }

    // MARK: Fresh install: no island state, no Desktop task files, chats switched off
    let fresh = store(chats: freshCache())
    fresh.refreshNow(backgroundJobs: true, scheduled: [.code, .cowork, .cli], cowork: true, chats: false, now: now)
    let page = fresh.page(at: now)
    check(fresh.recurringTasks.count == 3 && page.upcoming.map(\.id).contains(morningId)
          && page.paused.map(\.name) == ["Weekly invoices"],
          "a fresh install lists cloud jobs on the Jobs page, with chats switched off")
    check(fresh.badge(at: now).count == 3, "the collapsed jobs clock counts cloud jobs")
    let rows = IslandLists.compose(sessions: SessionStore(), jobs: fresh, now: now).filter { $0.page == "Jobs" }
    check(rows.filter { $0.kind == "task" }.count == 3 && IslandLists.duplicates(rows).isEmpty, "the list dump shows each cloud job once")
    check(rows.filter { $0.kind == "run" }.map(\.id) == [JobRuns.runId(task: morningId, at: try! Date("2026-11-30T07:39:00Z", strategy: .iso8601))]
          && ["Today", "Earlier"].contains(rows.first { $0.kind == "run" }?.group ?? "")
          && page.unread.map(\.id) == rows.filter { $0.kind == "run" }.map(\.id),
          "its last run this morning is an unread report")
    check(fresh.blockedFolder == nil, "nothing is reported blocked when Desktop's folder is simply missing")
    let off = store(chats: freshCache())
    off.refreshNow(backgroundJobs: true, scheduled: [.cli], cowork: false, chats: true, now: now)
    check(off.tasks.isEmpty, "cloud jobs follow their source's switch")

    // MARK: Upgrade: state saved by 0.3.2x, and the same task also in a local file
    let desktop = fm.temporaryDirectory.appendingPathComponent("desktop-\(UUID().uuidString)")
    let org = desktop.appendingPathComponent("local-agent-mode-sessions/acct/org")
    try! fm.createDirectory(at: org, withIntermediateDirectories: true)
    try! Data(#"{"scheduledTasks":[{"id":"\#(morningId)","displayName":"Morning music reminder","cronExpression":"39 9 * * *"}],"recordedSkips":{}}"#.utf8)
        .write(to: org.appendingPathComponent("scheduled-tasks.json"))
    let seen = desktop.appendingPathComponent("jobs-seen.json")
    try! Data(#"{"dismissed":{"job:6f7d709c":817745620.44,"task:\#(morningId)":817745620.44,"cowork:\#(morningId)":817745620.44},"seenAt":{"job:6f7d709c":817742504.6,"run:\#(morningId)":817742504.6},"active":["job:6f7d709c"]}"#.utf8)
        .write(to: seen)
    let upgraded = store(desktop: desktop, chats: freshCache())
    upgraded.restore(from: seen)
    upgraded.restoreReportedCrons(from: desktop.appendingPathComponent("reported-crons.json"))
    upgraded.refreshNow(backgroundJobs: true, scheduled: [.code, .cowork, .cli], cowork: true, chats: true, now: now)
    check(upgraded.tasks.filter { $0.id == morningId }.count == 1 && upgraded.page(at: now).upcoming.map(\.id).contains(morningId),
          "state saved by an older version doesn't hide a cloud job, and one in two places shows once")

    // MARK: macOS keeping the island out
    let locked = fm.temporaryDirectory.appendingPathComponent("locked-\(UUID().uuidString)")
    let sessions = locked.appendingPathComponent("local-agent-mode-sessions")
    try! fm.createDirectory(at: sessions, withIntermediateDirectories: true)
    check(DesktopAccess.blocked(locked) == nil, "a readable Desktop folder isn't blocked")
    try! fm.setAttributes([.posixPermissions: 0], ofItemAtPath: sessions.path)
    if getuid() != 0 {
        check(DesktopAccess.blocked(locked)?.lastPathComponent == "local-agent-mode-sessions",
              "a Desktop folder the island can't read is reported, not passed over")
        let blocked = store(desktop: locked, chats: nowhere)
        blocked.refreshNow(backgroundJobs: false, scheduled: [.cowork], cowork: true, chats: false, now: now)
        check(blocked.blockedFolder != nil, "the store says when Desktop's folder is blocked")
    }
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sessions.path)
}
