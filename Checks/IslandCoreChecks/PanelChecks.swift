// The panel's shared parts: one footer (limits and today's total) under every page, the Jobs
// page's section order with today first, and finished runs drawn as finished sessions are.
import Foundation
import IslandCore

private let nowhere = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")

/// A source file of the app, read to check how the views are put together.
private func source(_ path: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}

private func occurrences(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

@MainActor
func runPanelChecks() {
    // A fixed local noon, so "today" and "yesterday" never straddle midnight.
    let cal = Calendar.current
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12))!

    // MARK: The footer model
    do {
        let limits = UsageLimits(fiveHour: .init(usedPercent: 64.4, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60 + 30)),
                                 sevenDay: .init(usedPercent: 92, resetsAt: now.addingTimeInterval(4 * 86400)),
                                 updatedAt: now)
        let full = PanelFooter.make(limits: limits, todayCost: 12.345, showLimits: true, showCost: true, now: now)
        check(full.limits.map(\.title) == ["5-hour limit", "Weekly limit"] && full.limits.map(\.percent) == [64, 92],
              "the footer lists the 5-hour then the weekly limit, rounded to whole percent")
        check(full.limits.first?.resets == "resets in 2h 14m" && full.limits.last?.resets?.hasPrefix("resets ") == true,
              "a reset within a day reads as hours and minutes, a later one as a day and time")
        check(full.limits.map(\.level) == [.room, .critical] && abs((full.limits.first?.fraction ?? 0) - 0.644) < 0.0001,
              "a limit's bar fills to its share, green with room and red from 90%")
        check(full.today == "$12.35" && !full.isEmpty, "today's total shows in dollars and cents")
        check(PanelFooter.cost(0.004) == "<$0.01" && PanelFooter.cost(140.4) == "$140" && PanelFooter.cost(3) == "$3.00",
              "costs read <$0.01, $3.00, $140")
        check(PanelFooter.resets(now.addingTimeInterval(-1), now: now) == nil && PanelFooter.resets(now.addingTimeInterval(20), now: now) == "resets in 1m",
              "a reset already past says nothing; one under a minute away says 1m")
        let passed = PanelFooter.make(limits: UsageLimits(fiveHour: .init(usedPercent: 80, resetsAt: now.addingTimeInterval(-60)), sevenDay: nil,
                                                          updatedAt: now.addingTimeInterval(-6 * 3600)),
                                      todayCost: nil, showLimits: true, showCost: true, now: now)
        check(passed.limits.map(\.percent) == [0] && passed.limits.first?.resets == nil && passed.today == nil,
              "a window past its reset shows 0%; only the windows reported show")

        // Empty state: both turned off, or limits off and nothing spent: no footer at all.
        check(PanelFooter.make(limits: limits, todayCost: 5, showLimits: false, showCost: false, now: now).isEmpty
              && PanelFooter.make(limits: nil, todayCost: nil, showLimits: false, showCost: true, now: now) == PanelFooter()
              && PanelFooter.make(limits: nil, todayCost: 0, showLimits: false, showCost: true, now: now).isEmpty,
              "with limits off and no cost (or both off) the footer is empty and left out")
        // Limits on but none reported yet: a short hint instead of nothing, so the setting doesn't look broken.
        let waiting = PanelFooter.make(limits: nil, todayCost: nil, showLimits: true, showCost: true, now: now)
        check(!waiting.isEmpty && waiting.limits.isEmpty && waiting.today == nil
              && waiting.limitsHint == "Plan limits appear after Claude Code's next reply",
              "with limits on and none reported yet the footer says when they will show")
        check(full.limitsHint == nil && passed.limitsHint == nil
              && PanelFooter.make(limits: nil, todayCost: nil, showLimits: false, showCost: false, now: now).limitsHint == nil,
              "no limits hint once limits are reported, or with limits off")
        let costOnly = PanelFooter.make(limits: nil, todayCost: 1.5, showLimits: true, showCost: true, now: now)
        check(costOnly.limits.isEmpty && costOnly.today == "$1.50" && costOnly.limitsHint != nil && !costOnly.isEmpty,
              "with no limits data yet the footer shows the hint and today's total")
        let view = source("Sources/MacIsland/UI/Panel/PanelFooterView.swift")
        check(view.contains("footer.limitsHint"), "the footer view draws the limits hint")
    }

    // MARK: One footer for every page
    do {
        let paged = source("Sources/MacIsland/UI/Panel/PagedPanel.swift")
        let pageFiles = ["Sources/MacIsland/UI/Panel/SessionsPanel.swift", "Sources/MacIsland/UI/Panel/ScheduledPage.swift"]
            .map(source)
        check(!paged.isEmpty && pageFiles.allSatisfy { !$0.isEmpty }, "the panel's sources are readable from the checks")
        check(occurrences("PanelFooterView(", in: paged) == 1, "PagedPanel draws the footer exactly once, for every page")
        check(pageFiles.allSatisfy { !$0.contains("PanelFooterView") && !$0.contains("LimitsFooter") && !$0.contains("Total today") },
              "no page draws a footer of its own")
        // Drawn outside the page strip: after the strip in the body, never inside page(_:) or strip(_:).
        let body = paged.components(separatedBy: "private func header(").first ?? ""
        let pageFunc = paged.components(separatedBy: "private func page(_ page: PanelPage)").last?.components(separatedBy: "private func dots(").first ?? ""
        check(body.contains("PanelFooterView(") && !pageFunc.contains("PanelFooterView") && (body.range(of: "strip(pages:")?.lowerBound ?? body.endIndex) < (body.range(of: "PanelFooterView(")?.lowerBound ?? body.startIndex),
              "the footer sits under the page strip, outside every page, so it neither slides nor scrolls with them")
        check(paged.contains("static func footer(model: IslandModel, now: Date) -> PanelFooter")
              && occurrences("PanelFooter.make(", in: paged) == 1,
              "the footer's value takes no page")
        let modifier = paged.components(separatedBy: "private struct PageStripOffset").last ?? ""
        check(!modifier.contains("Footer"), "the swipe's offset modifier never touches the footer")
    }

    // MARK: Closing: the panel fades out at its own size
    // Laid out at the collapsed island's size while it faded out, the panel squeezed its footer
    // (the limits' coloured bars) up under the notch, where it lingered after the edge shrank past.
    do {
        let island = source("Sources/MacIsland/UI/Island/IslandView.swift")
        let panelCase = island.components(separatedBy: "case .panel:").dropFirst().first(where: { $0.contains("PanelContent(") })?
            .components(separatedBy: ".transition(").first ?? ""
        check(panelCase.contains(".frame(width: model.panelSize.width, height: model.panelSize.height, alignment: .top)"),
              "the open panel keeps its own size while it fades out on close, so its footer never jumps under the notch")
    }

    // MARK: Closing: the panel's coloured edge shrinks with the black body
    // Sized to the collapsed island (wider than the notch) instead of the body, the edge stayed
    // outside the body shrinking into the notch while it faded, and outlived the island on close.
    do {
        let island = source("Sources/MacIsland/UI/Island/IslandView.swift")
        let edge = island.components(separatedBy: "if Theme.isGlass {\n                    // Always there").dropFirst().first?
            .components(separatedBy: ".opacity(model.mode == .panel ? 1 : 0)").first ?? ""
        check(edge.contains("GlassRim(gem: model.stateGem, radius: bodyRadius")
              && edge.contains("LitBorder(gem: model.stateGem, radius: bodyRadius)")
              && edge.contains(".frame(width: bodySize.width, height: bodySize.height)"),
              "the open panel's edge traces the black body, so it shrinks into the notch with it on close")
        check(island.contains(".frame(width: bodyWidth, height: bodyHeight)") && island.contains("let bodyWidth = bodySize.width"),
              "the black body and the panel's edge share one size")
    }

    // MARK: Closing: the panel's text never shows outside the shrinking body, and is gone first
    // Clipped to the collapsed island (wider than the notch) and fading over 0.18s, the text
    // showed over the menu bar beside the body shrinking into the notch for a moment on close.
    do {
        let island = source("Sources/MacIsland/UI/Island/IslandView.swift")
        let crystal = source("Sources/MacIsland/UI/DesignSystem/Crystal.swift")
        let expanded = island.components(separatedBy: "expandedContent\n").dropFirst().first?
            .components(separatedBy: "border(radius:").first ?? ""
        check(expanded.contains(".mask(alignment: .top) { bodyShape.frame(width: bodyWidth, height: bodyHeight) }")
              && !expanded.contains(".clipShape(shape)"),
              "peek and panel content is masked by the black body, so no text is drawn outside it while it shrinks")
        let expandedBody = island.components(separatedBy: "private var expandedContent").dropFirst().first?
            .components(separatedBy: "/// One rim").first ?? ""
        check(expandedBody.contains("case .panel:") && expandedBody.contains("case .peek:")
              && expandedBody.components(separatedBy: ".transition(Self.closeFade)").count == 3,
              "peek and panel content use the close fade")
        func seconds(_ text: String, after marker: String) -> Double? {
            guard let tail = text.components(separatedBy: marker).dropFirst().first,
                  let range = tail.range(of: "duration: ") else { return nil }
            return Double(tail[range.upperBound...].prefix(while: { $0.isNumber || $0 == "." }))
        }
        let fadeOut = seconds(island, after: "removal: AnyTransition.opacity.animation(")
        let collapse = seconds(crystal, after: "static let collapse =")
        check(fadeOut != nil && collapse != nil && fadeOut! <= collapse! / 2,
              "the content's close fade (\(fadeOut ?? -1)s) ends well before the body's collapse (\(collapse ?? -1)s)")
    }

    // MARK: Jobs page order: action required, today (unread first), running, earlier, upcoming
    do {
        let jobs = JobsStore(jobsRoot: nowhere, desktopBase: nowhere, cronConfig: nowhere, transcriptsRoot: nowhere, chatsRoot: nowhere)
        func task(_ id: String) -> ScheduledTask {
            var t = ScheduledTask(id: id, name: id.capitalized, source: .code)
            t.cron = CronSchedule("0 22 * * *")
            t.cronExpression = "0 22 * * *"
            return t
        }
        func run(_ id: String, _ task: String, startedHoursAgo: Double, minutes: Double = 5, running: Bool = false, needs: Bool = false) -> DesktopSession {
            var s = DesktopSession(id: id, source: .code)
            s.scheduledTaskId = task
            s.createdAt = now.addingTimeInterval(-startedHoursAgo * 3600)
            let end = s.createdAt!.addingTimeInterval(minutes * 60)
            s.lastTurnEdgeAt = running ? s.createdAt : end
            s.lastActivityAt = running ? now.addingTimeInterval(-2) : end
            s.completedTurns = running ? 0 : 1
            s.needsInput = needs
            return s
        }
        let tasks = ["alpha", "beta", "gamma", "delta", "eps"].map(task)
        let runs = [
            run("wait", "alpha", startedHoursAgo: 0.5, running: true, needs: true),
            run("go", "beta", startedHoursAgo: 0.1, running: true),
            run("today-read-new", "gamma", startedHoursAgo: 1),
            run("today-unread", "delta", startedHoursAgo: 3),
            run("today-read-old", "gamma", startedHoursAgo: 5),
            run("yday-unread", "eps", startedHoursAgo: 14),    // yesterday 22:00, never opened
            run("yday-read-gamma", "gamma", startedHoursAgo: 15),
            run("yday-read-beta", "beta", startedHoursAgo: 16),
        ]
        jobs.load(jobs: [], snapshot: DesktopSnapshot(tasks: tasks, sessions: runs), now: now)
        for id in ["today-read-new", "today-read-old", "yday-read-gamma", "yday-read-beta"] { jobs.markSeen("run:" + id, now: now) }
        let page = jobs.page(at: now, calendar: cal)
        check(page.waiting.map(\.id) == ["wait"], "a run waiting for you stays at the top, under Action required")
        check(page.today.map(\.id) == ["today-unread", "today-read-new", "today-read-old"],
              "Today: today's unread runs first, then the rest of today newest first (got \(page.today.map(\.id)))")
        check(page.running.map(\.id) == ["go"], "Running now comes after Today")
        check(page.earlier.map(\.id) == ["yday-unread", "yday-read-beta"],
              "Earlier: an unread run from yesterday leads, then one read run per job that didn't run today (got \(page.earlier.map(\.id)))")
        check(!page.today.contains { $0.id == "yday-unread" } && page.unread.map(\.id).contains("yday-unread"),
              "an unread run from yesterday is unread but not under Today")
        check(page.sections.map(\.title) == ["Action required", "Today", "Running now", "Earlier", "Upcoming"],
              "the Jobs page's sections run Action required, Today, Running now, Earlier, Upcoming")
        let rows = IslandLists.compose(sessions: SessionStore(), jobs: jobs, now: now).filter { $0.page == "Jobs" }
        var groups: [String] = []
        for row in rows where groups.last != row.group { groups.append(row.group) }
        check(groups == ["Action required", "Today", "Running now", "Earlier", "Upcoming"] && IslandLists.duplicates(rows).isEmpty,
              "the list dump has the same order, upcoming jobs last, each run once (got \(groups))")

        // ✕ → Remove on a finished run: it leaves the page and counts as read.
        jobs.dismiss("run:today-unread", now: now)
        let after = jobs.page(at: now, calendar: cal)
        check(!after.today.contains { $0.id == "today-unread" } && !after.unread.contains { $0.id == "today-unread" },
              "a run removed with ✕ leaves the Jobs page and is no longer unread")
        jobs.load(jobs: [], snapshot: DesktopSnapshot(tasks: tasks, sessions: runs), now: now.addingTimeInterval(60))
        check(!jobs.page(at: now, calendar: cal).today.contains { $0.id == "today-unread" }, "a removed run stays removed on the next load")
    }

    // MARK: Finished runs look like finished sessions
    do {
        var daily = ScheduledTask(id: "changelog", name: "Nightly changelog", source: .cowork)
        daily.cron = CronSchedule("0 22 * * *")
        daily.cronExpression = "0 22 * * *"
        var finished = DesktopSession(id: "r1", source: .cowork)
        finished.scheduledTaskId = daily.id
        finished.createdAt = cal.date(bySettingHour: 9, minute: 5, second: 0, of: now)!
        finished.lastTurnEdgeAt = finished.createdAt!.addingTimeInterval(222)
        finished.lastActivityAt = finished.lastTurnEdgeAt
        finished.completedTurns = 1
        let unread = RowLook.run(finished, task: daily, unread: true, opensInClaude: false, now: now, calendar: cal)
        check(unread.title == "Nightly changelog" && unread.badge == "Cowork" && unread.subtitle == "Run of 09:05 · \(daily.scheduleSummary)"
              && unread.time == "3:42",
              "a run's row: the job's name, its source, \"Run of 09:05 · schedule\", how long it took (got \(unread))")
        check(unread.hint == "Details" && RowLook.run(finished, task: daily, unread: true, opensInClaude: true, now: now, calendar: cal).hint == "Open in Claude",
              "hovered, it says what a click does: its report here, or Claude where the result is only there")
        var yesterday = finished
        yesterday.createdAt = finished.createdAt!.addingTimeInterval(-86400)
        check(RowLook.run(yesterday, task: daily, unread: false, opensInClaude: false, now: now, calendar: cal).subtitle.hasPrefix("Run of Wed 09:05"),
              "a run from another day names the day")

        // The finished session it must match.
        let store = SessionStore()
        store.apply(envelope(["session_id": "done", "hook_event_name": "UserPromptSubmit"]), at: now.addingTimeInterval(-300))
        store.apply(envelope(["session_id": "done", "hook_event_name": "Stop", "last_assistant_message": "Done."]), at: now.addingTimeInterval(-60))
        let session = RowLook.session(store.sessions["done"]!, now: now)
        check(session.mark == .finished && unread.mark == session.mark && unread.subtitleTone == session.subtitleTone
              && unread.subtitleTone == .unread && unread.timeTone == session.timeTone,
              "an unread finished run has the finished session's amethyst check, amethyst line and resting clock")
        let read = RowLook.run(finished, task: daily, unread: false, opensInClaude: false, now: now, calendar: cal)
        check(read.mark == .finished && read.subtitleTone == .secondary, "once read, its line goes grey like a read session's")
        var stopped = finished
        stopped.completedTurns = 0
        check(RowLook.run(stopped, task: daily, unread: false, opensInClaude: false, now: now, calendar: cal).mark == .stopped,
              "a run that never finished a turn shows stopped")
        check(JobClick.open(.session(id: "s1")).leavesIsland && !JobClick.showRun("r1").leavesIsland,
              "a click that opens Claude leaves the island; one that shows the report doesn't")

        // Same component: both are drawn by ListRow from a RowLook; the old one-line RunLine is gone from the page.
        let scheduled = source("Sources/MacIsland/UI/Panel/ScheduledPage.swift")
        let sessionRow = source("Sources/MacIsland/UI/Panel/SessionRow.swift")
        check(sessionRow.contains("ListRow(") && sessionRow.contains("RowLook.session(")
              && scheduled.contains("ListRow(") && scheduled.contains("RowLook.run(")
              && !scheduled.contains("RunLine(model: model, run: run, now: now)") && !scheduled.contains("RunLine(model:"),
              "Code's session rows and the Jobs page's finished runs are the same ListRow, fed by RowLook")
        check(scheduled.contains("RowRemoval(model: model, id: id) { model.jobs.dismiss(id) }"),
              "a finished run's row has the ✕ → Remove of a session row")
    }
}
