import Foundation

/// Runs the island knows of only from their job, for the jobs whose runs leave no session record
/// on this Mac: cloud scheduled tasks (they run on claude.ai; Desktop's cache keeps the task and
/// its last run time, not the run) and Claude Code crons (they fire inside a session; their file
/// keeps lastFiredAt). Each run is named after the slot it ran in, so the same run read again,
/// first from the schedule and later from the task's last run time, stays one run, read or not.
public enum JobRuns {
    /// A cloud run counts as done this long after its slot: it has had time to run.
    public static let cloudGrace: TimeInterval = 2 * 60
    /// A last run this long after a slot of the cron still belongs to that slot (the scheduler's
    /// jitter and start-up).
    static let slotTolerance: TimeInterval = 15 * 60

    /// The runs of `tasks` known from the tasks themselves, skipping those `recorded` (runs with
    /// their own record) already cover: per task its last run, and for a cloud task the newest
    /// slot of its schedule gone by since then.
    public static func runs(of tasks: [ScheduledTask], recorded: [DesktopSession], now: Date,
                            window: TimeInterval = DesktopActivityReader.sessionWindow,
                            calendar: Calendar = .current) -> [DesktopSession] {
        var result: [DesktopSession] = []
        var ids = Set(recorded.map(\.id))
        for task in tasks where task.isCloud || task.source == .cli {
            // A run with its own record (a Cowork session tied to the task) speaks for itself.
            let own = recorded.filter { $0.scheduledTaskId == task.id }.compactMap { $0.createdAt ?? $0.lastActivityAt }
            func covered(_ at: Date) -> Bool { own.contains { abs($0.timeIntervalSince(at)) < slotTolerance } }
            func add(_ run: DesktopSession) {
                guard let at = run.createdAt, now.timeIntervalSince(at) < window, !covered(at),
                      ids.insert(run.id).inserted else { return }
                result.append(run)
            }
            var last: Date?
            if let ran = task.lastRunAt, ran <= now.addingTimeInterval(60) {
                last = ran
                add(run(of: task, at: ran, slot: slot(of: task, containing: ran, calendar: calendar), evidence: .lastRun))
            }
            // A cloud task's newest slot gone by since: claude.ai ran it with this Mac asleep or
            // Desktop closed, and Desktop's cache will say so only once it next fetches.
            guard task.isCloud, task.enabled, task.cron != nil else { continue }
            let from = [last.map { $0.addingTimeInterval(1) }, task.createdAt, now.addingTimeInterval(-window)]
                .compactMap { $0 }.max() ?? now.addingTimeInterval(-window)
            if let slot = latestSlot(of: task, after: from, until: now.addingTimeInterval(-cloudGrace), calendar: calendar), last.map({ slot.timeIntervalSince($0) > slotTolerance }) ?? true {
                add(run(of: task, at: slot, slot: slot, evidence: .schedule))
            }
        }
        return result
    }

    /// The newest slot of the task's schedule in (start, end]: looked for close to `end` first,
    /// so a frequent cron isn't walked from a week back.
    static func latestSlot(of task: ScheduledTask, after start: Date, until end: Date, calendar: Calendar) -> Date? {
        guard end > start else { return nil }
        for span: TimeInterval in [15 * 60, 3 * 3600, 86400, 8 * 86400, 40 * 86400] {
            let from = max(start, end.addingTimeInterval(-span))
            if let last = task.runs(after: from, until: end, calendar: calendar).last { return last }
            if from == start { return nil }
        }
        return nil
    }

    /// The cron slot a run that started at `at` belongs to: the last one at most a little before.
    static func slot(of task: ScheduledTask, containing at: Date, calendar: Calendar) -> Date? {
        guard task.cron != nil else { return nil }
        var paused = task
        paused.enabled = true
        return paused.runs(after: at.addingTimeInterval(-slotTolerance), until: at.addingTimeInterval(1), calendar: calendar).last
    }

    /// The run's id: its job and the minute of its slot (or of the run, off the schedule).
    public static func runId(task: String, at: Date) -> String {
        "\(task)@\(Int((at.timeIntervalSince1970 / 60).rounded(.down)))"
    }

    static func run(of task: ScheduledTask, at: Date, slot: Date?, evidence: DesktopSession.Evidence) -> DesktopSession {
        var s = DesktopSession(id: runId(task: task.id, at: slot ?? at), source: task.source)
        s.title = task.name
        s.scheduledTaskId = task.id
        s.createdAt = at
        s.lastActivityAt = at
        s.lastTurnEdgeAt = at
        s.completedTurns = 1
        s.evidence = evidence
        s.summary = summary(task: task, evidence: evidence)
        return s
    }

    static func summary(task: ScheduledTask, evidence: DesktopSession.Evidence) -> String {
        switch (task.source, evidence) {
        case (.cli, _):
            let project = task.cwd.map { " in " + URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            return "Fired\(project). Its reply is in that project's Claude Code session."
        case (_, .schedule):
            return "Ran in the cloud on schedule. Its result is in Claude: open it to read."
        default:
            return "Ran in the cloud. Its result is in Claude: open it to read."
        }
    }
}
