import SwiftUI
import IslandCore

/// A Cowork session: waiting for you (amber), working, or quiet.
struct CoworkRow: View {
    let model: IslandModel
    let session: DesktopSession
    let now: Date
    var badge: String?

    var body: some View {
        let status = session.status(at: now)
        let id = "cowork:\(session.id)"
        ItemRow(
            id: id,
            title: session.displayTitle,
            titleColor: status == .finished || status == .stopped ? Crystal.secondary : Crystal.text,
            badge: badge,
            subtitle: subtitle(status),
            subtitleColor: status == .needsYou ? Crystal.amberText : Crystal.secondary,
            time: time(status),
            timeColor: status == .needsYou ? Crystal.amberText : status == .running ? Crystal.text : Crystal.secondary,
            isHovered: model.hoveredSessionId == id,
            onTap: {
                model.jobs.markSeen("cowork:\(session.id)")
                if let url = session.openURL { model.openURL?(url) }
            }
        ) {
            DesktopGlyph(status: status)
        }
    }

    private func subtitle(_ status: DesktopSession.Status) -> String {
        if status == .needsYou { return "Waiting for you" }
        let at = session.lastActivityAt ?? session.createdAt ?? now
        let ago = now.timeIntervalSince(at)
        return "Last activity " + (ago < 3600 ? Clock.ago(ago) : Moment.when(at, now: now))
    }

    private func time(_ status: DesktopSession.Status) -> String {
        let activity = session.lastActivityAt ?? session.createdAt ?? now
        switch status {
        case .needsYou: return Moment.waited(now.timeIntervalSince(activity))
        case .running: return Clock.format(now.timeIntervalSince(session.lastTurnEdgeAt ?? session.createdAt ?? now))
        case .finished, .stopped: return Clock.format(activity.timeIntervalSince(session.createdAt ?? activity))
        }
    }
}

/// A run of a scheduled task, in the All page's "No parent" group.
struct ScheduledRunRow: View {
    let model: IslandModel
    let run: DesktopSession
    let now: Date

    var body: some View {
        let status = run.status(at: now)
        let id = "run:\(run.id)"
        let task = model.jobs.task(run.scheduledTaskId)
        ItemRow(
            id: id,
            title: task?.name ?? run.displayTitle,
            badge: "Scheduled",
            subtitle: status == .needsYou ? "Waiting for you"
                : "Run of \(Moment.clockTime(run.createdAt ?? now))" + (status == .running ? "" : " · \(ScheduleFormat.result(status))"),
            subtitleColor: status == .needsYou ? Crystal.amberText : Crystal.secondary,
            time: ScheduleFormat.duration(run, now: now),
            timeColor: status == .needsYou ? Crystal.amberText : status == .running ? Crystal.text : Crystal.secondary,
            isHovered: model.hoveredSessionId == id,
            onTap: {
                model.jobs.markSeen("run:\(run.id)")
                if let url = run.openURL { model.openURL?(url) }
            }
        ) {
            DesktopGlyph(status: status)
        }
    }
}

/// A background job as a row of its own (Jobs page, or "No parent"), with its needs, suggested
/// reply and PRs under it.
struct JobRow: View {
    let model: IslandModel
    let job: BackgroundJob
    let now: Date
    var badge: String?

    var body: some View {
        let id = "job:\(job.id)"
        let actions = TreeActions(model: model)
        ItemRow(
            id: id,
            title: job.title,
            titleColor: job.state == .done || job.state == .stopped ? Crystal.secondary : Crystal.text,
            badge: badge,
            subtitle: JobFormat.subtitle(job),
            subtitleColor: job.needsYou ? Crystal.amberText : job.state == .done ? Crystal.amethystText : Crystal.secondary,
            time: JobFormat.time(job, now: now),
            timeColor: job.needsYou ? Crystal.amberText : job.state == .working ? Crystal.text : Crystal.secondary,
            isHovered: model.hoveredSessionId == id,
            onTap: { actions.openJob(job) }
        ) {
            JobGlyph(state: job.state)
        } kids: {
            if job.needsYou && (job.needs != nil || job.suggestedReply != nil) || !job.prs.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if job.needsYou, let needs = job.needs {
                        Text(needs)
                            .font(.system(size: 13))
                            .foregroundStyle(Crystal.amberText)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 4)
                    }
                    if job.needsYou, let reply = job.suggestedReply {
                        JobReply(job: job, reply: reply, actions: actions)
                            .padding(.vertical, 4)
                    }
                    JobDetails(job: BackgroundJob.prsOnly(job), actions: actions)
                }
                .padding(.leading, 12 + 18 + 14)
                .padding(.trailing, 12)
                .padding(.bottom, 8)
            }
        }
    }
}

extension BackgroundJob {
    /// The job with only its PRs left, for rows that show its needs in their own line.
    static func prsOnly(_ job: BackgroundJob) -> BackgroundJob {
        var copy = job
        copy.state = job.state == .blocked ? .working : job.state
        return copy
    }
}

/// Glyph for a Cowork session or scheduled run.
struct DesktopGlyph: View {
    let status: DesktopSession.Status

    var body: some View {
        switch status {
        case .needsYou: Glyph(symbol: "questionmark.bubble", color: Crystal.amber, size: 17)
        case .running: Equalizer()
        case .finished: Glyph(symbol: "moon", color: Crystal.tertiary, size: 15, weight: .medium)
        case .stopped: Glyph(symbol: "stop.circle", color: Crystal.tertiary, size: 15, weight: .medium)
        }
    }
}
