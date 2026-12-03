import Foundation

/// Where a record comes from: Claude Desktop's Code tab (claude-code-sessions), Cowork
/// (local-agent-mode-sessions), or a cron Claude Code saved in a project.
public enum DesktopSource: String, Sendable, CaseIterable {
    case code, cowork, cli

    /// The short badge next to a job.
    public var badge: String {
        switch self {
        case .code: "Desktop"
        case .cowork: "Cowork"
        case .cli: "CLI"
        }
    }
}

/// A scheduled task: from Claude Desktop's scheduled-tasks.json, its query cache (the tasks that
/// run in the cloud, which Desktop keeps nowhere else on this Mac), or a Claude Code cron.
public struct ScheduledTask: Identifiable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var cron: CronSchedule?
    public var cronExpression: String?
    /// One-off tasks run once at this time.
    public var fireAt: Date?
    public var enabled = true
    public var lastRunAt: Date?
    public var lastScheduledFor: Date?
    public var model: String?
    public var cwd: String?
    public var source: DesktopSource
    /// Runs the scheduler skipped (asleep, offline, a limit), newest last.
    public var skips: [Date] = []
    /// A run that failed to start is being retried.
    public var retrying = false
    /// The next run as the scheduler announced it (cloud tasks carry one).
    public var nextRunAt: Date?
    /// The cron is in UTC rather than this Mac's time zone.
    public var cronIsUtc = false
    /// Runs on claude.ai's servers (Desktop's query cache says "remote"): its runs leave no
    /// record on this Mac, so they are known from the task itself (see JobRuns).
    public var isCloud = false
    /// When the task was made; no run of it comes before.
    public var createdAt: Date?

    public init(id: String, name: String, source: DesktopSource) {
        self.id = id
        self.name = name
        self.source = source
    }

    /// The next run, or nil while paused or once a one-off task is past.
    public func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        guard enabled else { return nil }
        if let cron { return cron.next(after: date, calendar: cronCalendar(calendar)) }
        if let fireAt, fireAt > date { return fireAt }
        if let nextRunAt, nextRunAt > date { return nextRunAt }
        return nil
    }

    /// Upcoming runs in a time range, for the week strip.
    public func runs(after start: Date, until end: Date, calendar: Calendar = .current) -> [Date] {
        guard enabled else { return [] }
        if let cron { return cron.occurrences(after: start, until: end, limit: 50, calendar: cronCalendar(calendar)) }
        if let fireAt, fireAt > start, fireAt <= end { return [fireAt] }
        return []
    }

    private func cronCalendar(_ calendar: Calendar) -> Calendar {
        guard cronIsUtc else { return calendar }
        var utc = calendar
        utc.timeZone = TimeZone(identifier: "UTC")!
        return utc
    }

    public var scheduleSummary: String {
        if let cron { return cron.summary }
        if fireAt != nil { return "Once" }
        return cronExpression ?? "No schedule"
    }

    /// A job: a task that runs again and again. One-off tasks are reminders, not jobs.
    public var isRecurring: Bool { cron != nil }

    /// Claude Desktop's page for the task: Cowork's at /scheduled-task, Code's at /epitaxy/scheduled
    /// (the routes its own notifications use).
    public var openURL: URL? {
        guard source != .cli, id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil else { return nil }
        return URL(string: "claude://claude.ai/\(Self.listPath(source))/\(id)")
    }

    /// Claude Desktop's list of scheduled tasks for a source (its own routes for them).
    static func listPath(_ source: DesktopSource) -> String {
        source == .cowork ? "scheduled-task" : "epitaxy/scheduled"
    }

    /// Where the job opens, most exact first: Claude Desktop's page for it, else its list of
    /// scheduled tasks; a Claude Code cron, the newest open session in its project (the session
    /// it fires in), or nowhere when none is open.
    public func openTarget(sessions: [AgentSession]) -> OpenTarget? {
        guard source == .cli else {
            if let url = openURL { return .link(url, .job) }
            return URL(string: "claude://claude.ai/\(Self.listPath(source))").map { .link($0, .list) }
        }
        guard let cwd else { return nil }
        return sessions.filter { $0.cwd == cwd }.max { $0.lastEventAt < $1.lastEventAt }.map { .session(id: $0.id) }
    }
}

/// Where "open in the app" takes a job or a run, and how exactly.
public enum OpenTarget: Equatable, Sendable {
    public enum Precision: String, Sendable {
        /// The run's own conversation.
        case run
        /// The job's page.
        case job
        /// The app's list of scheduled tasks.
        case list
    }

    /// A claude:// link into Claude Desktop.
    case link(URL, Precision)
    /// A Claude Code session, opened as a click on its row does (its terminal tab or chat).
    case session(id: String)
}

/// A Claude Desktop session record (local_*.json): a Cowork task or a scheduled task's run.
public struct DesktopSession: Identifiable, Sendable, Equatable {
    public enum Status: Sendable, Equatable { case running, needsYou, finished, stopped }

    public let id: String
    public var source: DesktopSource
    public var title: String?
    public var sessionType: String?
    public var spaceId: String?
    public var scheduledTaskId: String?
    /// The Claude Code session behind it, when there is one.
    public var cliSessionId: String?
    public var createdAt: Date?
    public var lastActivityAt: Date?
    /// When a turn last started or ended.
    public var lastTurnEdgeAt: Date?
    /// The app stopped while a permission prompt or question waited for the person.
    public var needsInput = false
    public var isArchived = false
    public var completedTurns: Int?
    /// Claude Desktop's one-line summary of the last turn (postTurnSummary.status_detail).
    public var summary: String?
    /// What the summary says the person should do, when anything (postTurnSummary.needs_action).
    public var needsAction: String?
    /// Claude Desktop's wrap-up of the last turn (turnWrapUp.description).
    public var wrapUp: String?
    /// Claude's final message, when the record carries it (the demo's runs do); real runs have
    /// it read from their transcript (see JobsStore.response(for:)).
    public var response: String?
    /// How the island knows of the run.
    public var evidence: Evidence = .record

    public enum Evidence: Sendable, Equatable {
        /// A session record of its own: a local_*.json file, or a Cowork session in Desktop's cache.
        case record
        /// Its job's last run time (a cloud task's lastRunAt, a Claude Code cron's lastFiredAt):
        /// it ran, and what it said is in Claude.
        case lastRun
        /// Its job's schedule: a cloud task runs on claude.ai whether or not this Mac or Claude
        /// Desktop is awake, so a time slot gone by is a run, until Desktop's cache says more.
        case schedule
    }

    public init(id: String, source: DesktopSource) {
        self.id = id
        self.source = source
    }

    /// Activity this long after the turn's last edge, recently, means a turn is under way: the
    /// app moves the edge when a turn starts and again when it ends, and bumps the activity time
    /// as the turn works.
    static let busyGap: TimeInterval = 3
    static let quietLimit: TimeInterval = 10 * 60

    public func status(at now: Date) -> Status {
        if needsInput { return .needsYou }
        let activity = lastActivityAt ?? createdAt ?? .distantPast
        if now.timeIntervalSince(activity) < Self.quietLimit {
            if let edge = lastTurnEdgeAt, activity.timeIntervalSince(edge) > Self.busyGap { return .running }
            // Just started: nothing finished yet.
            if (completedTurns ?? 0) == 0, lastTurnEdgeAt == nil || lastTurnEdgeAt == createdAt { return .running }
        }
        if completedTurns == 0 { return .stopped }
        return .finished
    }

    public var displayTitle: String {
        guard let title, !title.isEmpty else { return source == .cowork ? "Cowork task" : "Scheduled run" }
        return title
    }

    /// Opens the session's own conversation in Claude Desktop: a Code session the way the app's
    /// own menus do (claude://code/continue), a Cowork one at /cowork/<id>, the route the app's
    /// own notifications for it take.
    public var openURL: URL? {
        guard evidence == .record, source != .cli else { return nil }
        return (source == .cowork ? SessionSource.cowork(id: id) : .desktopCode(sessionId: id)).claudeURL
    }

    /// Where the run opens, most exact first: its own conversation (a Cowork run's session on
    /// this Mac or in the cloud, a Code run's chat), else its job's page (a cloud task's, which
    /// lists its runs; a Claude Code cron's session in `sessions`), else the app's list of
    /// scheduled tasks. A cron's run with no open session opens nowhere.
    public func openTarget(task: ScheduledTask?, sessions: [AgentSession] = []) -> OpenTarget? {
        if let openURL { return .link(openURL, .run) }
        if let task { return task.openTarget(sessions: sessions) }
        guard source != .cli else { return nil }
        return URL(string: "claude://claude.ai/\(ScheduledTask.listPath(source))").map { .link($0, .list) }
    }

    /// What Claude said in this run is only in Claude (a cloud run, a cron's session): the island
    /// knows the run from its job, not from a record of its own.
    public var resultIsElsewhere: Bool { evidence != .record }
}

public struct DesktopSnapshot: Sendable, Equatable {
    public var tasks: [ScheduledTask] = []
    public var sessions: [DesktopSession] = []
    /// Regular chats (claude.ai's chat mode), read by DesktopChatReader.
    public var chats: [DesktopChat] = []
    public init(tasks: [ScheduledTask] = [], sessions: [DesktopSession] = [], chats: [DesktopChat] = []) {
        self.tasks = tasks
        self.sessions = sessions
        self.chats = chats
    }

    /// One record per task, session and chat: the same one found twice (under two accounts or
    /// orgs, or in two caches) keeps its freshest copy, or a task its first.
    public func unique() -> DesktopSnapshot {
        var copy = self
        // By id alone: Desktop's cache may tag a task on this Mac differently from its own file
        // (Cowork's without the tag reads as Code's), and ids never repeat across sources.
        var seenTasks = Set<String>()
        copy.tasks = tasks.filter { seenTasks.insert($0.id).inserted }
        var freshest: [String: DesktopSession] = [:]
        for s in sessions {
            let at = s.lastActivityAt ?? s.createdAt ?? .distantPast
            if let kept = freshest[s.id], (kept.lastActivityAt ?? kept.createdAt ?? .distantPast) >= at { continue }
            freshest[s.id] = s
        }
        var placed = Set<String>()
        copy.sessions = sessions.compactMap { s in placed.insert(s.id).inserted ? freshest[s.id] : nil }
        var freshestChat: [String: DesktopChat] = [:]
        for c in chats where (freshestChat[c.id]?.lastActivityAt).map({ $0 < c.lastActivityAt }) ?? true { freshestChat[c.id] = c }
        var placedChats = Set<String>()
        copy.chats = chats.compactMap { c in placedChats.insert(c.id).inserted ? freshestChat[c.id] : nil }
        return copy
    }
}

/// Reads Claude Desktop's Cowork sessions, scheduled tasks and their runs from
/// ~/Library/Application Support/Claude, re-parsing only files that changed. The format is the
/// app's private one, so every field is optional and anything unreadable is skipped.
public final class DesktopActivityReader: @unchecked Sendable {
    public static let base = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude")
    private let roots: [(URL, DesktopSource)]
    private var cache: [URL: (Date, DesktopSession?)] = [:]
    private let lock = NSLock()
    /// Session records untouched for longer are past the week strip and Recent runs.
    public static let sessionWindow: TimeInterval = 8 * 24 * 3600

    public init(base: URL = base) {
        roots = [(base.appendingPathComponent("claude-code-sessions"), .code),
                 (base.appendingPathComponent("local-agent-mode-sessions"), .cowork)]
    }

    /// `tasks`: whose scheduled tasks (and their runs) to read; `cowork`: Cowork's own sessions.
    public func read(now: Date = .now, tasks sources: Set<DesktopSource> = [.code, .cowork],
                     cowork wantCowork: Bool = true) -> DesktopSnapshot {
        lock.lock()
        defer { lock.unlock() }
        var snapshot = DesktopSnapshot()
        let fm = FileManager.default
        for (root, source) in roots {
            let wantTasks = sources.contains(source)
            // <root>/<account>/<org>/… two levels down; deeper folders are the app's own stores.
            for account in Self.children(root) where account.lastPathComponent != "skills-plugin" {
                for org in Self.children(account) {
                    if wantTasks, let data = fm.contents(atPath: org.appendingPathComponent("scheduled-tasks.json").path) {
                        snapshot.tasks += Self.parseTasks(data, source: source)
                    }
                    guard wantTasks || (wantCowork && source == .cowork) else { continue }
                    let files = (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: [.contentModificationDateKey],
                                                             options: [.skipsHiddenFiles])) ?? []
                    for file in files where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                        guard let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                              now.timeIntervalSince(modified) < Self.sessionWindow else { continue }
                        let session: DesktopSession?
                        if let cached = cache[file], cached.0 == modified {
                            session = cached.1
                        } else {
                            session = fm.contents(atPath: file.path).flatMap { Self.parseSession($0, source: source) }
                            cache[file] = (modified, session)
                        }
                        guard let session, !session.isArchived else { continue }
                        // Code sessions reach the island through hooks; only their scheduled runs count here.
                        if session.scheduledTaskId != nil ? wantTasks : (source == .cowork && wantCowork) {
                            snapshot.sessions.append(session)
                        }
                    }
                }
            }
        }
        return snapshot.unique()
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func children(_ url: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }

    public static func parseTasks(_ data: Data, source: DesktopSource) -> [ScheduledTask] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["scheduledTasks"] as? [Any] else { return [] }
        let skips = json["recordedSkips"] as? [String: Any] ?? [:]
        let retries = json["runRetries"] as? [String: Any] ?? [:]
        // One odd entry is skipped, not the whole file.
        return list.compactMap { entry in
            guard let item = entry as? [String: Any], let id = item["id"] as? String, !id.isEmpty else { return nil }
            let name = nonEmpty(item["displayName"]) ?? nonEmpty(item["name"]) ?? id
            var task = ScheduledTask(id: id, name: name, source: source)
            task.cronExpression = nonEmpty(item["cronExpression"])
            task.cron = task.cronExpression.flatMap(CronSchedule.init)
            task.fireAt = DesktopDate.parse(item["fireAt"])
            task.enabled = (item["enabled"] as? NSNumber)?.boolValue ?? true
            task.lastRunAt = DesktopDate.parse(item["lastRunAt"])
            task.lastScheduledFor = DesktopDate.parse(item["lastScheduledFor"])
            task.model = item["model"] as? String
            task.cwd = item["cwd"] as? String
            task.skips = (skips[id] as? [Any] ?? []).compactMap { DesktopDate.parse(($0 as? [String: Any])?["at"]) }.sorted()
            task.retrying = retries[id] != nil
            return task
        }
    }

    public static func parseSession(_ data: Data, source: DesktopSource) -> DesktopSession? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["sessionId"] as? String else { return nil }
        var s = DesktopSession(id: id, source: source)
        s.title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        s.sessionType = json["sessionType"] as? String
        s.spaceId = json["spaceId"] as? String
        s.scheduledTaskId = (json["scheduledTaskId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        s.cliSessionId = json["cliSessionId"] as? String
        s.createdAt = DesktopDate.parse(json["createdAt"])
        s.lastActivityAt = DesktopDate.parse(json["lastActivityAt"])
        s.lastTurnEdgeAt = DesktopDate.parse(json["lastTurnEdgeAt"])
        s.needsInput = json["interruptedAwaitingPerson"] as? Bool ?? false
        s.isArchived = json["isArchived"] as? Bool ?? false
        s.completedTurns = (json["completedTurns"] as? NSNumber)?.intValue
        let summary = json["postTurnSummary"] as? [String: Any]
        s.summary = nonEmpty(summary?["status_detail"])
        s.needsAction = nonEmpty(summary?["needs_action"])
        s.wrapUp = nonEmpty((json["turnWrapUp"] as? [String: Any])?["description"])
        return s
    }
}
