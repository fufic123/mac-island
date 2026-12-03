import Foundation

/// What a list row shows: glyph, name and badge, the line under it, the time on the right and the
/// hint that replaces the time on hover. The Code page's session rows and the Jobs page's finished
/// runs (Today, Earlier) are both drawn from one of these by the same row view, so a finished run
/// looks and behaves exactly like a finished session.
public struct RowLook: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        case permission, question, working
        /// Finished, the amethyst check.
        case finished
        case idle
        /// Stopped by the person (or a run that never finished a turn).
        case stopped
    }

    public enum Tone: Equatable, Sendable {
        case primary, secondary, tertiary
        /// Amber: waiting for the person.
        case attention
        /// Amethyst: finished and not read yet.
        case unread
    }

    public var mark: Mark
    public var title: String
    public var badge: String?
    public var subtitle: String
    public var subtitleTone: Tone
    public var time: String
    public var timeTone: Tone
    /// Shown instead of the time while hovered, beside ↩ and the ✕.
    public var hint: String

    public init(mark: Mark, title: String, badge: String? = nil, subtitle: String, subtitleTone: Tone,
                time: String, timeTone: Tone, hint: String) {
        self.mark = mark
        self.title = title
        self.badge = badge
        self.subtitle = subtitle
        self.subtitleTone = subtitleTone
        self.time = time
        self.timeTone = timeTone
        self.hint = hint
    }
}

extension RowLook {
    /// A Claude Code session on the Code page.
    public static func session(_ session: AgentSession, now: Date) -> RowLook {
        let mark: Mark
        if session.wasInterrupted {
            mark = .stopped
        } else {
            // An unread finish keeps the amethyst glyph after Claude's idle prompt. Subagents
            // still at work after the turn: working, like the group it's under.
            let status: SessionStatus = session.hasRunningSubagents && !session.status.needsAttention ? .working
                : session.isUnseen ? .done : session.status
            mark = switch status {
            case .needsPermission: .permission
            case .question: .question
            case .working: .working
            case .done: .finished
            case .waitingForInput, .idle: .idle
            }
        }
        let subtitle: String
        if session.wasInterrupted {
            subtitle = "Stopped by you"
        } else {
            subtitle = switch session.status {
            case .needsPermission: session.pendingPermission ?? "Needs permission"
            case .question: session.question.map { "Asks: \($0)" } ?? "Asks a question"
            case .working: session.activity ?? "Thinking…"
            case .done, .waitingForInput, .idle:
                // Claude's closing line stays in the row until the next action.
                ToolDescriber.summary(session.lastMessage)
                    ?? (session.status == .done
                        ? "Finished \(Clock.ago(now.timeIntervalSince(session.finishedAt ?? session.lastEventAt)))"
                        : "Waiting for your next prompt")
            }
        }
        let subtitleTone: Tone = session.status.needsAttention ? .attention
            : session.isUnseen && session.lastMessage != nil ? .unread : .secondary
        // Waiting time for blocked sessions, turn time while running, last turn once done.
        let time: String, timeTone: Tone
        switch session.status {
        case .needsPermission, .question:
            time = Clock.format(now.timeIntervalSince(session.permissionRequestedAt ?? session.lastEventAt))
            timeTone = .attention
        case .working:
            time = Clock.format(now.timeIntervalSince(session.turnStartedAt ?? session.startedAt))
            timeTone = .primary
        case .done, .waitingForInput, .idle:
            // Nothing is running, so the clock stands still on the last turn's length.
            time = Clock.format(session.stoppedTime)
            timeTone = .secondary
        }
        // What a click does. A Claude Desktop session never says "Reply": it opens in Claude.
        let hint = session.takesReplyNow ? "Reply" : session.opensDetail ? "Details"
            : session.replyCapability.opensInClaude ? "Open in Claude" : "Open terminal"
        return RowLook(mark: mark, title: session.projectName, subtitle: subtitle, subtitleTone: subtitleTone,
                       time: time, timeTone: timeTone, hint: hint)
    }

    /// A finished (or stopped) run of a job on the Jobs page, as a finished session shows: the
    /// job's name and source, "Run of 22:00 · Daily 22:00" under it (amethyst until read), how
    /// long it took. `opensInClaude`: its result is only in Claude, so a click opens it there;
    /// otherwise the report opens in the island (see JobClicks.run).
    public static func run(_ run: DesktopSession, task: ScheduledTask?, unread: Bool, opensInClaude: Bool,
                           now: Date, calendar: Calendar = .current) -> RowLook {
        let status = run.status(at: now)
        let start = run.createdAt ?? now
        let end = status == .running || status == .needsYou ? now : (run.lastActivityAt ?? start)
        let subtitle = (["Run of \(Self.when(start, now: now, calendar: calendar))", task?.scheduleSummary].compactMap { $0 })
            .joined(separator: " · ")
        return RowLook(mark: status == .stopped ? .stopped : .finished,
                       title: task?.name ?? run.displayTitle,
                       badge: (task?.source ?? run.source).badge,
                       subtitle: subtitle,
                       subtitleTone: unread ? .unread : .secondary,
                       time: Clock.format(end.timeIntervalSince(start)),
                       timeTone: .secondary,
                       hint: opensInClaude ? "Open in Claude" : "Details")
    }

    /// "22:00" today, "Mon 22:00" within a week, "8 Dec 22:00" further back.
    static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let format = calendar.isDate(date, inSameDayAs: now) ? "HH:mm"
            : abs(date.timeIntervalSince(now)) < 6 * 86400 ? "EEE HH:mm" : "d MMM HH:mm"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
