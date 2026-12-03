import Foundation

/// What a click on a job or a run does, decided here (not in the views) so every control is
/// checked: the run panel's ↗ button, its text and "Show more", the job panel's ↗ and its
/// "Open in Claude Desktop", the Jobs page's rows, the week strip's days and the collapsed
/// clock. Opening in Claude takes the most exact place known (see `OpenTarget`).
public enum JobClick: Equatable, Sendable {
    /// Open in Claude Desktop (or a cron's Claude Code session); a run opened this way is read.
    case open(OpenTarget)
    /// Show the run's report in the island.
    case showRun(String)
    /// Show the job in the island.
    case showTask(String)
    /// Show a day of the week strip (nil: back to the lists).
    case showDay(Date?)
    /// Unfold the rest of a long response in the island.
    case expand(String)
    /// The Jobs page (the clock with nothing unread).
    case showJobs
    /// Nowhere to open it: says so (what, why).
    case cantOpen(String, String)

    /// The click goes to Claude rather than showing something in the island.
    public var leavesIsland: Bool {
        switch self {
        case .open, .cantOpen: true
        default: false
        }
    }
}

public enum JobClicks {
    /// The controls that show one run.
    public enum RunControl: Sendable {
        /// The ↗ button in the run panel's header.
        case openButton
        /// The run's text in the panel: a result that is only in Claude opens there.
        case text
        /// "Show more" under the response: unfolds (or folds again) a long response kept here;
        /// a result that is only in Claude is read there.
        case showMore
        /// "Answer in Claude Desktop" on a run waiting for the person.
        case answer
        /// The run's row on the Jobs page (Unread, Running, Action required, Recent runs, a
        /// day's runs) or the Desktop page.
        case row
    }

    /// What a click on `control` of `run` does. `localResponse`: Claude's reply is in the
    /// island (from its record or transcript), so its row opens the report here; a run whose
    /// result is only in Claude (a cloud run, a cron's) opens there straight away.
    public static func run(_ run: DesktopSession, task: ScheduledTask?, sessions: [AgentSession] = [],
                           control: RunControl, localResponse: Bool, now: Date) -> JobClick {
        let open: JobClick = run.openTarget(task: task, sessions: sessions).map(JobClick.open)
            ?? .cantOpen(task?.name ?? run.displayTitle, "run \(run.id) has nowhere to open")
        switch control {
        case .openButton, .answer:
            return open
        case .text:
            return run.resultIsElsewhere || !localResponse ? open : .showRun(run.id)
        case .showMore:
            return localResponse && !run.resultIsElsewhere ? .expand("response:\(run.id)") : open
        case .row:
            let status = run.status(at: now)
            let settled = status == .finished || status == .stopped
            return settled && run.resultIsElsewhere ? open : .showRun(run.id)
        }
    }

    /// The controls that show one job.
    public enum TaskControl: Sendable {
        /// The ↗ button and "Open in Claude Desktop" in the job panel.
        case openButton
        /// The job's row (Upcoming, a day's slots).
        case row
    }

    public static func task(_ task: ScheduledTask, sessions: [AgentSession] = [], control: TaskControl) -> JobClick {
        switch control {
        case .row:
            return .showTask(task.id)
        case .openButton:
            return task.openTarget(sessions: sessions).map(JobClick.open)
                ?? .cantOpen(task.name, task.source == .cli ? "no Claude Code session is open in \(task.cwd ?? "its project")"
                                                           : "job \(task.id) has no link")
        }
    }

    /// A day in the week strip: that day's runs, or back to the lists when it's picked again or
    /// is today.
    public static func weekDay(_ day: Date, picked: Date?, calendar: Calendar = .current) -> JobClick {
        if let picked, calendar.isDate(picked, inSameDayAs: day) || calendar.isDateInToday(day) { return .showDay(nil) }
        return .showDay(day)
    }

    /// The collapsed clock: the unread report that waited longest when it blinks, else the Jobs page.
    public static func clock(blinks: Bool, oldestUnread: DesktopSession?) -> JobClick {
        guard blinks, let run = oldestUnread else { return .showJobs }
        return .showRun(run.id)
    }
}
