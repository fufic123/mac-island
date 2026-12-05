import AppKit
import SwiftUI
import IslandCore

/// Where an item comes from, beside its name: CLI, Desktop, Cowork, Scheduled.
struct SourceBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.2)
            .foregroundStyle(Crystal.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Crystal.button))
            .fixedSize()
    }
}

/// A list row for things that aren't Code sessions (Cowork sessions, scheduled runs and tasks,
/// background jobs), laid out like a session row: glyph, name and badge, what it's doing, time.
struct ItemRow<Glyph: View, Kids: View>: View {
    let id: String
    let title: String
    var titleColor: Color = Crystal.text
    var badge: String?
    /// The second line; plain text takes `subtitleColor`, rich text keeps its own colours.
    let subtitle: Text
    let time: String
    var timeColor: Color = Crystal.text
    var height: CGFloat = 52
    let isHovered: Bool
    let onTap: () -> Void
    /// The ✕ and right-click Remove; nil where the row can't be removed.
    var removal: RowRemoval?
    let glyph: Glyph
    let kids: Kids

    init(id: String, title: String, titleColor: Color = Crystal.text, badge: String? = nil, subtitle: String,
         subtitleColor: Color = Crystal.secondary, time: String, timeColor: Color = Crystal.text, height: CGFloat = 52,
         isHovered: Bool, onTap: @escaping () -> Void, removal: RowRemoval? = nil,
         @ViewBuilder glyph: () -> Glyph, @ViewBuilder kids: () -> Kids) {
        self.init(id: id, title: title, titleColor: titleColor, badge: badge,
                  richSubtitle: Text(subtitle).foregroundColor(subtitleColor), time: time, timeColor: timeColor,
                  height: height, isHovered: isHovered, onTap: onTap, removal: removal, glyph: glyph, kids: kids)
    }

    init(id: String, title: String, titleColor: Color = Crystal.text, badge: String? = nil, richSubtitle: Text,
         time: String, timeColor: Color = Crystal.text, height: CGFloat = 52,
         isHovered: Bool, onTap: @escaping () -> Void, removal: RowRemoval? = nil,
         @ViewBuilder glyph: () -> Glyph, @ViewBuilder kids: () -> Kids) {
        self.id = id
        self.title = title
        self.titleColor = titleColor
        self.badge = badge
        subtitle = richSubtitle
        self.time = time
        self.timeColor = timeColor
        self.height = height
        self.isHovered = isHovered
        self.onTap = onTap
        self.removal = removal
        self.glyph = glyph()
        self.kids = kids()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                glyph.frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(.system(size: 15, weight: .semibold))
                            .tracking(-0.15)
                            .foregroundStyle(titleColor)
                        if let badge { SourceBadge(text: badge) }
                    }
                    subtitle
                        .font(.system(size: 13))
                        .foregroundStyle(Crystal.secondary)
                        .truncationMode(.tail)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                Text(time)
                    .font(.system(size: 15).monospacedDigit())
                    .foregroundStyle(timeColor)
                    .lineLimit(1)
                    .fixedSize()
                if isHovered, let removal { RowRemoveButton(removal: removal) }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: height)
            kids
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(isHovered ? Crystal.rowHover : .clear))
        .glassEdge(RoundedRectangle(cornerRadius: 14, style: .continuous), strength: 0.6, visible: isHovered)
        .contentShape(Rectangle())
        .onTapGesture {
            // A row slid open on Remove: a click on a row just closes it again.
            if let removal, removal.isAnyRemoving { removal.close() } else { onTap() }
        }
        .pointingHand()
        .removable(removal, radius: 14)
        .reportsRowFrame(id)
    }
}

extension ItemRow where Kids == EmptyView {
    init(id: String, title: String, titleColor: Color = Crystal.text, badge: String? = nil, subtitle: String,
         subtitleColor: Color = Crystal.secondary, time: String, timeColor: Color = Crystal.text, height: CGFloat = 52,
         isHovered: Bool, onTap: @escaping () -> Void, removal: RowRemoval? = nil, @ViewBuilder glyph: () -> Glyph) {
        self.init(id: id, title: title, titleColor: titleColor, badge: badge, subtitle: subtitle, subtitleColor: subtitleColor,
                  time: time, timeColor: timeColor, height: height, isHovered: isHovered, onTap: onTap, removal: removal,
                  glyph: glyph, kids: { EmptyView() })
    }

    init(id: String, title: String, titleColor: Color = Crystal.text, badge: String? = nil, richSubtitle: Text, time: String,
         timeColor: Color = Crystal.text, height: CGFloat = 52, isHovered: Bool, onTap: @escaping () -> Void,
         removal: RowRemoval? = nil, @ViewBuilder glyph: () -> Glyph) {
        self.init(id: id, title: title, titleColor: titleColor, badge: badge, richSubtitle: richSubtitle, time: time, timeColor: timeColor,
                  height: height, isHovered: isHovered, onTap: onTap, removal: removal, glyph: glyph, kids: { EmptyView() })
    }
}

extension View {
    /// Reports the row's frame for hover highlighting, alongside the session rows.
    func reportsRowFrame(_ id: String) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(key: RowFramesKey.self, value: [id: geo.frame(in: .named(IslandModel.coordinateSpace))])
            }
        )
    }
}

/// What the tree can do with a job or a PR; filled in from the model.
struct TreeActions {
    var openJob: (BackgroundJob) -> Void = { _ in }
    var openURL: (URL) -> Void = { _ in }
    var sendReply: (BackgroundJob) -> Void = { _ in }
    var canSendReply: (BackgroundJob) -> Bool = { _ in false }

    @MainActor
    init(model: IslandModel) {
        openJob = { job in
            model.jobs.markSeen("job:\(job.id)")
            // Hand the suggested reply over to paste where the job runs.
            if let reply = job.suggestedReply, model.replyChannel(for: job) == nil {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(reply, forType: .string)
            }
            model.openJob?(job)
        }
        openURL = { model.openURL?($0) }
        sendReply = { job in
            model.jobs.markSeen("job:\(job.id)")
            model.sendSuggestedReply(job)
        }
        canSendReply = { model.replyChannel(for: $0) != nil }
    }

    init() {}
}

/// What hangs under a row: running subagents (nested by who launched them), background jobs
/// with what they need, and the PRs they opened. A thin line on the left joins them to the row.
struct TreeKids: View {
    let subagents: [Subagent]
    var workflows: [WorkflowRun] = []
    let jobs: [BackgroundJob]
    let now: Date
    let actions: TreeActions
    /// Under a job's own row only the needs and PRs show.
    var nested = false

    var body: some View {
        let tree = SubagentTree(subagents)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(tree.roots) { agent in agentNode(agent, depth: 0, tree: tree) }
            ForEach(workflows) { run in WorkflowNode(run: run, now: now) }
            ForEach(jobs) { job in JobNode(job: job, now: now, actions: actions) }
        }
        .modifier(TreeIndent(nested: nested))
    }

    private func agentNode(_ agent: Subagent, depth: Int, tree: SubagentTree) -> AnyView {
        let kids = depth < 4 ? tree.children(of: agent.id) : []
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            TreeLine(kind: "Agent", time: Clock.format((agent.finishedAt ?? now).timeIntervalSince(agent.startedAt))) {
                Equalizer().scaleEffect(0.7)
            } text: {
                Text(agent.title).foregroundStyle(Crystal.body)
                    + Text("  " + (agent.activity ?? "Starting…")).foregroundStyle(Crystal.tertiary)
            }
            if !kids.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(kids) { agentNode($0, depth: depth + 1, tree: tree) }
                }
                .modifier(TreeIndent(nested: true))
            }
        })
    }
}

/// A dynamic workflow in the tree: its name, phase and agents back ("Areas · 6/8") over a thin
/// bar, and the agents still at work, in one line rather than a row each.
struct WorkflowNode: View {
    let run: WorkflowRun
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TreeLine(kind: "Workflow", time: Clock.format((run.finishedAt ?? now).timeIntervalSince(run.startedAt))) {
                if run.isRunning {
                    Equalizer().scaleEffect(0.7)
                } else {
                    Glyph(symbol: "checkmark", color: Crystal.amethyst, size: 13, weight: .bold)
                }
            } text: {
                Text(run.name).foregroundStyle(run.isRunning ? Crystal.body : Crystal.secondary)
                    + Text("  " + (run.isRunning ? (run.detail.nilIfEmpty ?? "Starting…") : "done" + (run.total > 0 ? " · \(run.done)/\(run.total)" : "")))
                    .foregroundStyle(run.isRunning ? Crystal.tertiary : Crystal.amethystText)
            }
            if run.total > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Crystal.button)
                        Capsule()
                            .fill(run.isRunning ? Crystal.emerald : Crystal.amethyst)
                            .frame(width: max(run.progress > 0 ? 3 : 0, geo.size.width * (run.isRunning ? run.progress : 1)))
                    }
                }
                .frame(height: 3)
                .padding(.leading, 22)
                .padding(.trailing, 2)
                .padding(.bottom, run.isRunning && !run.runningLabels.isEmpty ? 4 : 7)
                .animation(.easeOut(duration: 0.35), value: run.progress)
            }
            if run.isRunning, !run.runningLabels.isEmpty {
                Text(run.runningLabels.joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Crystal.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 22)
                    .padding(.bottom, 6)
                    .help(run.runningLabels.joined(separator: "\n"))
            }
        }
    }
}

/// The tree's left rule and indent: under a row it starts at the row's text; inside the tree it
/// steps in a little more.
struct TreeIndent: ViewModifier {
    var nested: Bool

    func body(content: Content) -> some View {
        content
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                Rectangle().fill(Crystal.keyCap).frame(width: 1)
            }
            .padding(.leading, nested ? 6 : 32)
            .padding(.trailing, nested ? 0 : 12)
            .padding(.bottom, nested ? 2 : 6)
    }
}

/// One line of the tree: icon, KIND, text, time.
struct TreeLine<Icon: View>: View {
    let kind: String
    var time: String?
    var timeColor: Color = Crystal.secondary
    @ViewBuilder let icon: Icon
    let text: () -> Text

    init(kind: String, time: String? = nil, timeColor: Color = Crystal.secondary,
         @ViewBuilder icon: () -> Icon, text: @escaping () -> Text) {
        self.kind = kind
        self.time = time
        self.timeColor = timeColor
        self.icon = icon()
        self.text = text
    }

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 14, height: 14)
            Text(kind)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.4)
                .textCase(.uppercase)
                .foregroundStyle(Crystal.tertiary)
                .fixedSize()
            text()
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let time {
                Text(time)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(timeColor)
                    .fixedSize()
            }
        }
        .frame(height: 30)
    }
}

/// A background job in the tree, with what it waits for, its suggested reply and its PRs.
struct JobNode: View {
    let job: BackgroundJob
    let now: Date
    let actions: TreeActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { actions.openJob(job) } label: {
                TreeLine(kind: "Job", time: JobFormat.time(job, now: now), timeColor: job.needsYou ? Crystal.amberText : Crystal.secondary) {
                    JobGlyph(state: job.state, size: 13)
                } text: {
                    Text(job.title).foregroundStyle(job.state == .working || job.needsYou ? Crystal.text : Crystal.secondary)
                        + Text("  " + JobFormat.stateText(job)).foregroundStyle(JobFormat.stateColor(job))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            JobDetails(job: job, actions: actions)
        }
    }
}

/// Under a job: what it needs and its suggested reply (blocked), then its PRs.
struct JobDetails: View {
    let job: BackgroundJob
    let actions: TreeActions

    var body: some View {
        if job.needsYou || !job.prs.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if job.needsYou {
                    if let needs = job.needs {
                        Text(needs)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Crystal.amberText)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 5)
                    }
                    if let reply = job.suggestedReply {
                        JobReply(job: job, reply: reply, actions: actions)
                            .padding(.vertical, 4)
                    }
                }
                ForEach(job.prs) { pr in
                    Button { if let url = pr.url { actions.openURL(url) } } label: {
                        TreeLine(kind: "PR") {
                            Image(systemName: "arrow.triangle.pull")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Crystal.secondary)
                        } text: {
                            Text(pr.label).foregroundStyle(Crystal.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHand(pr.url != nil)
                    .help(pr.href)
                }
            }
            .modifier(TreeIndent(nested: true))
        }
    }
}

/// The reply Claude Code suggests for a blocked job. With the job's own session waiting for a
/// reply in the island it goes out in one click; otherwise the text is shown with Open, which
/// copies it and opens the job.
struct JobReply: View {
    let job: BackgroundJob
    let reply: String
    let actions: TreeActions

    var body: some View {
        let canSend = actions.canSendReply(job)
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(canSend ? "Suggested reply" : "Suggested reply · Open copies it")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.4)
                    .textCase(.uppercase)
                    .foregroundStyle(Crystal.tertiary)
                Text(reply)
                    .font(.system(size: 13))
                    .foregroundStyle(Crystal.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                canSend ? actions.sendReply(job) : actions.openJob(job)
            } label: {
                Text(canSend ? "Send" : "Open")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(canSend ? Color(hex: 0x2A1B00) : Crystal.text)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background {
                        if Theme.isGlass {
                            GlassCapsuleFill(background: canSend ? Crystal.amber : Crystal.keyCap)
                        } else {
                            Capsule().fill(canSend ? Crystal.amber : Crystal.keyCap)
                        }
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointingHand()
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Crystal.amber.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Crystal.amber.opacity(0.3), lineWidth: 1))
        .padding(.trailing, 4)
    }
}

/// A job's state as a glyph.
struct JobGlyph: View {
    let state: BackgroundJob.State
    var size: CGFloat = 17

    var body: some View {
        switch state {
        case .blocked: Glyph(symbol: "questionmark.bubble", color: Crystal.amber, size: size)
        case .working: Equalizer().scaleEffect(size < 15 ? 0.7 : 1)
        case .done: Glyph(symbol: "checkmark", color: Crystal.amethyst, size: size, weight: .bold)
        case .stopped: Glyph(symbol: "stop.fill", color: Crystal.tertiary, size: size * 0.8)
        }
    }
}

enum JobFormat {
    static func stateText(_ job: BackgroundJob) -> String {
        switch job.state {
        case .blocked: "needs you"
        case .working: job.detail ?? "working"
        case .done: "done"
        case .stopped: "stopped"
        }
    }

    static func stateColor(_ job: BackgroundJob) -> Color {
        switch job.state {
        case .blocked: Crystal.amberText
        case .working: Crystal.tertiary
        case .done: Crystal.amethystText
        case .stopped: Crystal.tertiary
        }
    }

    /// Waiting time while blocked, run time while working, how long it took once done.
    static func time(_ job: BackgroundJob, now: Date) -> String {
        job.state == .blocked ? Moment.waited(job.elapsed(at: now)) : Clock.format(job.elapsed(at: now))
    }

    /// The row's second line on the Jobs page and under "No parent".
    static func subtitle(_ job: BackgroundJob) -> String {
        switch job.state {
        case .blocked: "Waiting for you"
        case .working:
            [job.detail, job.tasks > 0 ? "\(job.tasks) running" : nil, job.queued > 0 ? "\(job.queued) queued" : nil]
                .compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? "Working"
        case .done: job.detail ?? "Done"
        case .stopped: job.detail ?? "Stopped"
        }
    }
}

/// Short times for rows.
enum Moment {
    /// A clock for short waits; days for long ones ("3 d"), so a job blocked for weeks reads right.
    static func waited(_ interval: TimeInterval) -> String {
        if interval >= 86400 { return "\(Int(interval / 86400)) d" }
        return Clock.format(interval)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    nonisolated(unsafe) private static let time = formatter("HH:mm")
    nonisolated(unsafe) private static let dayTime = formatter("EEE HH:mm")
    nonisolated(unsafe) private static let dateTime = formatter("d MMM HH:mm")
    nonisolated(unsafe) private static let weekday = formatter("EEE")
    nonisolated(unsafe) private static let date = formatter("d MMM")
    nonisolated(unsafe) private static let longDate = formatter("EEEE, d MMMM")

    /// "22:00" today, "Mon 08:00" within a week, "8 Dec 10:00" further.
    static func when(_ date: Date, now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return time.string(from: date) }
        if abs(date.timeIntervalSince(now)) < 6 * 86400 { return dayTime.string(from: date) }
        return dateTime.string(from: date)
    }

    /// "today", "Sat", "8 Nov".
    static func day(_ date: Date, now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return "today" }
        if abs(date.timeIntervalSince(now)) < 6 * 86400 { return weekday.string(from: date) }
        return self.date.string(from: date)
    }

    static func clockTime(_ date: Date) -> String { time.string(from: date) }
    static func weekdayName(_ date: Date) -> String { weekday.string(from: date) }
    /// "Sunday, 29 November".
    static func longDay(_ date: Date) -> String { longDate.string(from: date) }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
