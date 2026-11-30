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
                else { model.cantOpen?(session.displayTitle, "Cowork session \(session.id) has no link") }
            },
            removal: RowRemoval(model: model, id: id) { model.jobs.dismiss(id) }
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

/// A regular chat in Claude Desktop: replying, waiting for you (amber), an unread reply
/// (amethyst), or read.
struct ChatRow: View {
    let model: IslandModel
    let chat: DesktopChat
    let now: Date

    var body: some View {
        let status = model.jobs.chatStatus(chat, at: now)
        let unread = model.jobs.isUnread(chat, at: now)
        let id = "chat:\(chat.id)"
        ItemRow(
            id: id,
            title: chat.displayTitle,
            titleColor: status == .finished && !unread ? Crystal.secondary : Crystal.text,
            badge: "Chat",
            subtitle: subtitle(status, unread: unread),
            subtitleColor: status == .needsYou ? Crystal.amberText : unread ? Crystal.amethystText : Crystal.secondary,
            time: time(status),
            timeColor: status == .needsYou ? Crystal.amberText : status == .running ? Crystal.text : Crystal.secondary,
            isHovered: model.hoveredSessionId == id,
            onTap: {
                model.jobs.markSeen(id)
                if let url = chat.openURL { model.openURL?(url) }
                else { model.cantOpen?(chat.displayTitle, "chat \(chat.id) has no link") }
            },
            removal: RowRemoval(model: model, id: id) { model.jobs.dismiss(id) }
        ) {
            switch status {
            case .needsYou: Glyph(symbol: "questionmark.bubble", color: Crystal.amber, size: 17)
            case .running: Equalizer()
            case .finished:
                if unread { Glyph(symbol: "checkmark", color: Crystal.amethyst, size: 17, weight: .bold) }
                else { Glyph(symbol: "moon", color: Crystal.tertiary, size: 15, weight: .medium) }
            }
        }
    }

    private func subtitle(_ status: DesktopChat.Status, unread: Bool) -> String {
        switch status {
        case .needsYou: return "Waiting for you"
        case .running: return "Replying…"
        case .finished:
            if unread, let reply = chat.lastReply { return reply }
            let at = chat.settledAt ?? chat.lastActivityAt
            let ago = now.timeIntervalSince(at)
            return "Replied " + (ago < 3600 ? Clock.ago(ago) : Moment.when(at, now: now))
        }
    }

    private func time(_ status: DesktopChat.Status) -> String {
        switch status {
        case .needsYou: return Moment.waited(now.timeIntervalSince(chat.settledAt ?? chat.lastActivityAt))
        case .running: return Clock.format(now.timeIntervalSince(chat.startedAt ?? now))
        case .finished: return Moment.when(chat.settledAt ?? chat.lastActivityAt, now: now)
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
                // Its own conversation, else its job's page, else Desktop's scheduled tasks.
                if let target = model.target(for: run) { model.openTarget?(target) }
                else { model.cantOpen?(task?.name ?? run.displayTitle, "run \(run.id) has nowhere to open") }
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
            onTap: { actions.openJob(job) },
            removal: RowRemoval(model: model, id: id) { model.jobs.dismiss(id) }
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
