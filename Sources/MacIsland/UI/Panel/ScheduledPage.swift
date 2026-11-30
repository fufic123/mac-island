import SwiftUI
import IslandCore

/// Jobs: recurring scheduled tasks from every source (Claude Desktop's Code tab, Cowork, Claude
/// Code crons), each with a small badge for its source. A week strip of past results and upcoming
/// runs always sits on top. Under it what needs the person: runs waiting for them, finished runs
/// not opened yet, then what runs now; then what's next (folded by default, paused jobs dimmed),
/// and the latest run already read of a few jobs, one each (both as set in Settings). One-off tasks are reminders, not jobs, and stay out.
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
        let prefs = model.prefs
        // One line per job, its latest run already read.
        let recent = JobsStore.latestPerJob(done.filter { !unreadKeys.contains("run:" + $0.id) }, limit: .max)
        let picked = model.selectedJobsDay
        VStack(alignment: .leading, spacing: 0) {
            WeekStrip(tasks: tasks, runs: runs, now: now, selected: picked, picked: picked,
                      hoveredId: model.hoveredSessionId, onPick: pick)
                .padding(.horizontal, 4)
                .padding(.top, 4)
            if let picked {
                dayView(picked)
            } else {
                lists(waiting: waiting, unread: unread, running: running, upcoming: upcoming, paused: paused, recent: recent)
            }
        }
    }

    /// A day clicked in the strip opens on its own; clicking it again, or Today, goes back to the lists.
    private func pick(_ day: Date) {
        let cal = Calendar.current
        if let current = model.selectedJobsDay,
           cal.isDate(current, inSameDayAs: day) || cal.isDateInToday(day) {
            model.showJobsDay(nil)
        } else {
            model.showJobsDay(day)
        }
    }

    @ViewBuilder
    private func lists(waiting: [DesktopSession], unread: [DesktopSession], running: [DesktopSession],
                       upcoming: [ScheduledTask], paused: [ScheduledTask], recent: [DesktopSession]) -> some View {
        let prefs = model.prefs
        Group {
            if !waiting.isEmpty {
                section("Action required", color: Crystal.amberText)
                ShowMoreList(model: model, key: "jobs.waiting", items: waiting) { runRow($0) }
            }
            if !unread.isEmpty {
                section("Unread", color: Crystal.amethystText)
                ShowMoreList(model: model, key: "jobs.unread", items: unread) { unreadRow($0) }
            }
            if !running.isEmpty {
                section("Running now", color: Crystal.emerald)
                ShowMoreList(model: model, key: "jobs.running", items: running) { runRow($0) }
            }
            if prefs.showUpcoming, !upcoming.isEmpty || !paused.isEmpty {
                DisclosureSection(header: upcomingToggle(count: upcoming.count + paused.count,
                                                         next: upcoming.first?.nextRun(after: now))) {
                    // Paused jobs last, dimmed.
                    ShowMoreList(model: model, key: "jobs.upcoming", items: upcoming + paused) {
                        taskRow($0).opacity($0.enabled ? 1 : 0.6)
                    }
                }
            }
            if prefs.showRecentRuns, !recent.isEmpty {
                section("Recent runs", color: Crystal.secondary)
                // As many as Settings say, the rest a click away.
                ShowMoreList(model: model, key: "jobs.recent", items: recent, limit: prefs.recentRunsCount) { pastRow($0) }
            }
        }
    }

    /// Row id the day view's back button reports for hover highlighting.
    static let dayBackId = "__day-back"

    /// One day: the runs that started then, slots skipped, and what's still to come, each row
    /// opening its run or its job.
    @ViewBuilder
    private func dayView(_ date: Date) -> some View {
        let day = model.jobs.day(date, now: now)
        let backHovered = model.hoveredSessionId == Self.dayBackId
        HStack(spacing: 10) {
            Image(systemName: "chevron.left")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(backHovered ? Crystal.text : Crystal.secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Crystal.button))
                .glassEdge(Circle())
            Text(Moment.longDay(date))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Crystal.text)
            if Calendar.current.isDateInToday(date) {
                Text("Today")
                    .font(.system(size: 12))
                    .foregroundStyle(Crystal.tertiary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(backHovered ? Crystal.rowHover : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.showJobsDay(nil) }
        .pointingHand()
        .reportsRowFrame(Self.dayBackId)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Back to all jobs, \(Moment.longDay(date))")
        if day.isEmpty {
            Text("No job ran or is due this day")
                .font(.system(size: 13))
                .foregroundStyle(Crystal.tertiary)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        if !day.runs.isEmpty {
            section("Runs", color: Crystal.secondary)
            ShowMoreList(model: model, key: "day.runs", items: day.runs) { dayRunRow($0) }
        }
        if !day.skipped.isEmpty {
            section("Skipped", color: Crystal.secondary)
            ShowMoreList(model: model, key: "day.skipped", items: day.skipped, id: \.self) { slotRow($0, skipped: true) }
        }
        if !day.upcoming.isEmpty {
            section(Calendar.current.isDateInToday(date) ? "Still to come" : "Scheduled", color: Crystal.secondary)
            ShowMoreList(model: model, key: "day.upcoming", items: day.upcoming, id: \.self) { slotRow($0, skipped: false) }
        }
    }

    /// A run that day: how it went and when; opens its response.
    private func dayRunRow(_ run: DesktopSession) -> some View {
        let status = run.status(at: now)
        let task = model.jobs.task(run.scheduledTaskId)
        let id = "dayrun:\(run.id)"
        let at = run.createdAt ?? now
        return ItemRow(
            id: id,
            title: task?.name ?? run.displayTitle,
            badge: (task?.source ?? run.source).badge,
            richSubtitle: Text(ScheduleFormat.result(status).capitalized).foregroundColor(ScheduleFormat.color(status))
                + Text(" · started \(Moment.clockTime(at))"),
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

    /// A job's slot that day, skipped or still to come; opens the job.
    private func slotRow(_ slot: JobsDay.Slot, skipped: Bool) -> some View {
        let task = model.jobs.task(slot.taskId)
        let id = "slot:\(slot.taskId):\(Int(slot.at.timeIntervalSince1970))"
        return ItemRow(
            id: id,
            title: task?.name ?? slot.taskId,
            badge: task?.source.badge,
            subtitle: skipped ? "Skipped · \(task?.scheduleSummary ?? "")" : task?.scheduleSummary ?? "",
            time: Moment.clockTime(slot.at),
            timeColor: skipped ? Crystal.tertiary : Crystal.text,
            height: 46,
            isHovered: model.hoveredSessionId == id,
            onTap: { model.selectedTaskId = slot.taskId }
        ) {
            if skipped {
                Glyph(symbol: "forward.end", color: Crystal.tertiary, size: 14, weight: .medium)
            } else {
                Glyph(symbol: "clock", color: Crystal.secondary, size: 16, weight: .medium)
            }
        }
    }

    /// "5 upcoming jobs · next 22:00 ⌄": folds the schedules away, as idle sessions fold on the
    /// other pages; the week strip already shows when they run. Starts as Settings say.
    private func upcomingToggle(count: Int, next: Date?) -> DisclosureRow {
        DisclosureRow(model: model, id: Self.upcomingToggleId, symbol: "clock",
                      label: count == 1 ? "1 upcoming job" : "\(count) upcoming jobs",
                      openLabel: "Hide upcoming jobs",
                      detail: next.map { "next \(Moment.when($0, now: now))" },
                      isOpen: model.showsUpcoming) {
            model.showsUpcoming.toggle()
        }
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
            // Opens in the island, like every job row; Claude Desktop is a button away there.
            onTap: { model.selectedRunId = run.id }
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
            onTap: { model.selectedTaskId = task.id }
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
        RunLine(model: model, run: run, now: now)
    }
}

/// One run on a line: dot, when, job, how it went. Tapping it opens the run's response.
struct RunLine: View {
    let model: IslandModel
    let run: DesktopSession
    let now: Date
    /// Leave out the job's name where the page is already about it.
    var showsJob = true

    var body: some View {
        let status = run.status(at: now)
        let at = run.createdAt ?? now
        let id = "past:\(run.id)"
        let hovered = model.hoveredSessionId == id
        HStack(spacing: 9) {
            Circle().fill(ScheduleFormat.dotColor(status)).frame(width: 7, height: 7)
            Text("\(Moment.weekdayName(at)) \(Moment.clockTime(at))")
                .foregroundStyle(Crystal.tertiary)
                .frame(width: 72, alignment: .leading)
            if showsJob {
                Text(model.jobs.task(run.scheduledTaskId)?.name ?? run.displayTitle)
                    .foregroundStyle(Crystal.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 8)
            }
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
