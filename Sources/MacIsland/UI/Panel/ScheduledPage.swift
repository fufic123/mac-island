import SwiftUI
import IslandCore

/// Jobs: recurring scheduled tasks from every source (Claude Desktop's Code tab, Cowork, Claude
/// Code crons), each with a small badge for its source. What needs the person comes first: runs
/// waiting for them, finished runs not opened yet, then what runs now. Below that a week strip of
/// past results and upcoming runs, what's next (folded by default, paused jobs dimmed), and the
/// last few runs already read. One-off tasks are reminders, not jobs, and stay out.
struct ScheduledPage: View {
    let model: IslandModel
    let now: Date

    /// Row id the Upcoming header reports for hover highlighting.
    static let upcomingToggleId = "__upcoming-toggle"

    var body: some View {
        let tasks = model.jobs.recurringTasks
        let runs = model.jobs.recurringRuns
        let unreadKeys = Set(model.jobs.items(at: now).filter(model.jobs.isUnseen).map(\.key))
        let waiting = runs.filter { $0.status(at: now) == .needsYou }
        let done = runs.filter { $0.status(at: now) == .finished || $0.status(at: now) == .stopped }
        let unread = done.filter { unreadKeys.contains("run:" + $0.id) }
        let running = runs.filter { $0.status(at: now) == .running }
        let upcoming = tasks.filter(\.enabled)
            .sorted { ($0.nextRun(after: now) ?? .distantFuture) < ($1.nextRun(after: now) ?? .distantFuture) }
        let paused = tasks.filter { !$0.enabled }
        let recent = done.filter { !unreadKeys.contains("run:" + $0.id) }.prefix(5)
        let attention = !waiting.isEmpty || !unread.isEmpty || !running.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            if !waiting.isEmpty {
                section("Action required", color: Crystal.amberText)
                ForEach(waiting) { runRow($0) }
            }
            if !unread.isEmpty {
                section("Unread", color: Crystal.amethystText)
                ForEach(unread) { unreadRow($0) }
            }
            if !running.isEmpty {
                section("Running now", color: Crystal.emerald)
                ForEach(running) { runRow($0) }
            }
            WeekStrip(tasks: tasks, runs: runs, now: now)
                .padding(.horizontal, 4)
                .padding(.top, attention ? 12 : 4)
            if !upcoming.isEmpty || !paused.isEmpty {
                upcomingHeader(count: upcoming.count + paused.count, next: upcoming.first?.nextRun(after: now))
                if model.showsUpcoming {
                    ForEach(upcoming) { taskRow($0) }
                    ForEach(paused) { taskRow($0).opacity(0.6) }
                }
            }
            if !recent.isEmpty {
                section("Recent runs", color: Crystal.secondary)
                ForEach(Array(recent)) { pastRow($0) }
            }
        }
    }

    /// "Upcoming 4 · next 22:00 ⌄": folds the schedules away; the week strip already shows when
    /// they run. Open or shut stays as left until the app quits.
    private func upcomingHeader(count: Int, next: Date?) -> some View {
        let hovered = model.hoveredSessionId == Self.upcomingToggleId
        let open = model.showsUpcoming
        return HStack(spacing: 7) {
            Text("Upcoming")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovered ? Crystal.text : Crystal.secondary)
            Text("\(count)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(Crystal.tertiary)
            Spacer(minLength: 8)
            if !open, let next {
                Text("next \(Moment.when(next, now: now))")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Crystal.tertiary)
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovered ? Crystal.secondary : Crystal.tertiary)
                .rotationEffect(.degrees(open ? 180 : 0))
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovered ? Crystal.rowHover : .clear))
        .glassEdge(RoundedRectangle(cornerRadius: 10, style: .continuous), strength: 0.6, visible: hovered)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(Crystal.expand) { model.showsUpcoming.toggle() }
        }
        .pointingHand()
        .reportsRowFrame(Self.upcomingToggleId)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Upcoming, \(count) jobs, \(open ? "expanded" : "collapsed")")
    }

    private func section(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 2)
    }

    private func runRow(_ run: DesktopSession) -> some View {
        let status = run.status(at: now)
        let task = model.jobs.task(run.scheduledTaskId)
        let id = "run:\(run.id)"
        let started = "run started \(Moment.clockTime(run.createdAt ?? now))"
        return ItemRow(
            id: id,
            title: task?.name ?? run.displayTitle,
            badge: (task?.source ?? run.source).badge,
            subtitle: status == .needsYou ? "Waiting for you" : [task?.scheduleSummary, started].compactMap { $0 }.joined(separator: " · "),
            subtitleColor: status == .needsYou ? Crystal.amberText : Crystal.secondary,
            time: ScheduleFormat.duration(run, now: now),
            timeColor: status == .needsYou ? Crystal.amberText : Crystal.text,
            height: 46,
            isHovered: model.hoveredSessionId == id,
            onTap: { model.jobs.markSeen("run:\(run.id)"); if let url = run.openURL { model.openURL?(url) } }
        ) {
            DesktopGlyph(status: status)
        }
    }

    /// A finished run not opened yet: its result and when, bright until it's read. Tapping it
    /// opens its response, which reads it.
    private func unreadRow(_ run: DesktopSession) -> some View {
        let status = run.status(at: now)
        let task = model.jobs.task(run.scheduledTaskId)
        let id = "run:\(run.id)"
        let at = run.lastActivityAt ?? run.createdAt ?? now
        return ItemRow(
            id: id,
            title: task?.name ?? run.displayTitle,
            badge: (task?.source ?? run.source).badge,
            richSubtitle: Text(ScheduleFormat.result(status).capitalized).foregroundColor(ScheduleFormat.color(status))
                + Text(" · \(Moment.when(at, now: now))"),
            time: ScheduleFormat.duration(run, now: now),
            height: 46,
            isHovered: model.hoveredSessionId == id,
            onTap: { model.selectedRunId = run.id }
        ) {
            if status == .finished {
                Glyph(symbol: "checkmark", color: Crystal.amethyst, size: 17, weight: .bold)
            } else {
                DesktopGlyph(status: status)
            }
        }
    }

    private func taskRow(_ task: ScheduledTask) -> some View {
        let id = "task:\(task.id)"
        let next = task.nextRun(after: now)
        return ItemRow(
            id: id,
            title: task.name,
            badge: task.source.badge,
            richSubtitle: subtitle(task),
            time: task.enabled ? next.map { Moment.when($0, now: now) } ?? "—" : "off",
            timeColor: task.enabled ? Crystal.text : Crystal.tertiary,
            height: 46,
            isHovered: model.hoveredSessionId == id,
            onTap: { if let url = task.openURL { model.openURL?(url) } }
        ) {
            if !task.enabled {
                Glyph(symbol: "pause", color: Crystal.tertiary, size: 15)
            } else {
                Glyph(symbol: "clock", color: Crystal.secondary, size: 16, weight: .medium)
            }
        }
    }

    /// "Daily 22:00 · last run Sat, finished", "Once · never run yet", "Paused · last run 8 Nov".
    private func subtitle(_ task: ScheduledTask) -> Text {
        let lead = task.enabled ? task.scheduleSummary : "Paused"
        let lastRun = model.jobs.runs(of: task.id).first
        guard let at = lastRun?.createdAt ?? task.lastRunAt else {
            return Text("\(lead) · never run yet")
        }
        let base = Text("\(lead) · last run \(Moment.day(at, now: now))")
        guard let lastRun else { return base }
        let status = lastRun.status(at: now)
        return base + Text(", ") + Text(ScheduleFormat.result(status)).foregroundColor(ScheduleFormat.color(status))
    }

    /// A run already read; tapping it opens its response again.
    private func pastRow(_ run: DesktopSession) -> some View {
        let status = run.status(at: now)
        let at = run.createdAt ?? now
        let id = "past:\(run.id)"
        let hovered = model.hoveredSessionId == id
        return HStack(spacing: 9) {
            Circle().fill(ScheduleFormat.dotColor(status)).frame(width: 7, height: 7)
            Text("\(Moment.weekdayName(at)) \(Moment.clockTime(at))")
                .foregroundStyle(Crystal.tertiary)
                .frame(width: 72, alignment: .leading)
            Text(model.jobs.task(run.scheduledTaskId)?.name ?? run.displayTitle)
                .foregroundStyle(Crystal.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(status == .finished ? "finished · \(ScheduleFormat.duration(run, now: now))" : ScheduleFormat.result(status))
                .foregroundStyle(ScheduleFormat.color(status))
        }
        .font(.system(size: 12.5).monospacedDigit())
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovered ? Crystal.rowHover : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedRunId = run.id }
        .pointingHand()
        .reportsRowFrame(id)
    }
}

/// Three days back, today, three ahead: a dot per run, coloured by how it went, rings for runs to come.
struct WeekStrip: View {
    let tasks: [ScheduledTask]
    let runs: [DesktopSession]
    let now: Date

    private enum Mark: Hashable { case finished, neededYou, stopped, running, upcoming }

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(-3...3, id: \.self) { offset in
                    let day = cal.date(byAdding: .day, value: offset, to: today) ?? today
                    dayCell(day, offset: offset, marks: marks(on: day, calendar: cal))
                }
            }
            HStack(spacing: 12) {
                legend(Crystal.amethyst, "finished")
                legend(Crystal.amber, "needed you")
                legend(Self.stoppedGrey, "stopped")
                legend(nil, "upcoming")
            }
            .font(.system(size: 11))
            .foregroundStyle(Crystal.tertiary)
        }
    }

    static let stoppedGrey = Color(hex: 0x636366)

    private func dayCell(_ day: Date, offset: Int, marks: [Mark]) -> some View {
        VStack(spacing: 3) {
            Text(offset == 0 ? "Today" : Moment.weekdayName(day))
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.3)
                .textCase(.uppercase)
                .foregroundStyle(offset == 0 ? Crystal.emerald : Crystal.tertiary)
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(offset < 0 ? Crystal.secondary : Crystal.text)
            HStack(spacing: 3) {
                ForEach(Array(marks.prefix(4).enumerated()), id: \.offset) { _, mark in dot(mark) }
            }
            .frame(height: 7)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 7)
        .padding(.bottom, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(offset == 0 ? Crystal.button : .clear))
    }

    @ViewBuilder
    private func dot(_ mark: Mark) -> some View {
        switch mark {
        case .finished: Circle().fill(Crystal.amethyst).frame(width: 7, height: 7)
        case .neededYou: Circle().fill(Crystal.amber).frame(width: 7, height: 7)
        case .stopped: Circle().fill(Self.stoppedGrey).frame(width: 7, height: 7)
        case .running:
            Circle().fill(Crystal.emerald).frame(width: 7, height: 7)
                .shadow(color: Crystal.emerald.opacity(0.7), radius: 3)
        case .upcoming: Circle().strokeBorder(Self.stoppedGrey, lineWidth: 1.5).frame(width: 7, height: 7)
        }
    }

    private func legend(_ color: Color?, _ text: String) -> some View {
        HStack(spacing: 4) {
            if let color {
                Circle().fill(color).frame(width: 7, height: 7)
            } else {
                Circle().strokeBorder(Self.stoppedGrey, lineWidth: 1.5).frame(width: 7, height: 7)
            }
            Text(text)
        }
    }

    /// Past runs that day (and skipped slots as stopped), then the runs still to come.
    private func marks(on day: Date, calendar cal: Calendar) -> [Mark] {
        guard let end = cal.date(byAdding: .day, value: 1, to: day) else { return [] }
        var past: [(Date, Mark)] = runs.compactMap { run in
            guard let at = run.createdAt, at >= day, at < end else { return nil }
            let mark: Mark = switch run.status(at: now) {
            case .running: .running
            case .needsYou: .neededYou
            case .finished: .finished
            case .stopped: .stopped
            }
            return (at, mark)
        }
        for task in tasks {
            for skip in task.skips where skip >= day && skip < end { past.append((skip, .stopped)) }
        }
        let upcoming = tasks.flatMap { $0.runs(after: max(now, day), until: end, calendar: cal) }.sorted()
        return past.sorted { $0.0 < $1.0 }.map(\.1) + upcoming.map { _ in .upcoming }
    }
}

enum ScheduleFormat {
    static func result(_ status: DesktopSession.Status) -> String {
        switch status {
        case .running: "running"
        case .needsYou: "needed you"
        case .finished: "finished"
        case .stopped: "stopped"
        }
    }

    static func color(_ status: DesktopSession.Status) -> Color {
        switch status {
        case .running: Crystal.emerald
        case .needsYou: Crystal.amberText
        case .finished: Crystal.amethystText
        case .stopped: Crystal.tertiary
        }
    }

    static func dotColor(_ status: DesktopSession.Status) -> Color {
        switch status {
        case .running: Crystal.emerald
        case .needsYou: Crystal.amber
        case .finished: Crystal.amethyst
        case .stopped: WeekStrip.stoppedGrey
        }
    }

    /// How long a run has gone (running) or took.
    static func duration(_ run: DesktopSession, now: Date) -> String {
        let start = run.createdAt ?? now
        let status = run.status(at: now)
        let end = status == .running || status == .needsYou ? now : (run.lastActivityAt ?? start)
        return Clock.format(end.timeIntervalSince(start))
    }
}
