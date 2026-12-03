import SwiftUI
import IslandCore

/// One job (a recurring scheduled task) up close: its schedule, when it runs next, and how its
/// last runs went, each opening its response. Opened from the job's row on the Jobs page;
/// Claude Desktop's own page for it is a button away.
struct JobDetailPanel: View {
    let model: IslandModel
    let task: ScheduledTask
    let now: Date

    /// How many runs to come it lists; runs past show a few, the rest under "Show more".
    private static let nextCount = 3

    var body: some View {
        let next = Self.nextRuns(task, after: now, count: Self.nextCount)
        let last = model.jobs.runs(of: task.id)
        let target = model.target(for: task)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { model.closeTask() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Crystal.secondary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Crystal.button))
                            .glassEdge(Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .accessibilityLabel("Back to jobs")
                    HStack(spacing: 6) {
                        Glyph(symbol: task.enabled ? "clock" : "pause", color: Crystal.secondary, size: 14, weight: .medium)
                            .frame(width: 18, height: 18)
                        Text(task.enabled ? "Job" : "Paused")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Crystal.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                .besideNotch(islandWidth: IslandModel.panelWidth, notchWidth: model.notchWidth,
                             edgeInset: 20, alignment: .leading)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    if target != nil {
                        Button { model.perform(model.click(.openButton, task: task)) } label: {
                            Image(systemName: "arrow.up.forward.app")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Crystal.secondary)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Crystal.button))
                                .glassEdge(Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .accessibilityLabel(openTitle)
                    }
                    Text(next.first.map { Moment.when($0, now: now) } ?? "off")
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Crystal.secondary)
                }
                .besideNotch(islandWidth: IslandModel.panelWidth, notchWidth: model.notchWidth,
                             edgeInset: 20, alignment: .trailing)
            }
            .frame(height: model.notchHeight)
            .padding(.horizontal, 20)

            MeasuredScroll {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(task.name)
                            .font(.system(size: 20, weight: .semibold))
                            .tracking(-0.4)
                            .fixedSize(horizontal: false, vertical: true)
                        SourceBadge(text: task.source.badge)
                    }
                    .padding(.top, 10)
                    .padding(.bottom, 4)

                    Text(meta)
                        .font(.system(size: 12))
                        .foregroundStyle(Crystal.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)

                    section("Next runs")
                    if next.isEmpty {
                        note(task.enabled ? "Nothing scheduled" : "Paused, so it doesn't run")
                    } else {
                        ForEach(next, id: \.self) { at in
                            HStack(spacing: 9) {
                                Circle().strokeBorder(WeekStrip.stoppedGrey, lineWidth: 1.5).frame(width: 7, height: 7)
                                Text(Moment.when(at, now: now))
                                    .foregroundStyle(Crystal.body)
                                Spacer(minLength: 8)
                                Text(Moment.day(at, now: now))
                                    .foregroundStyle(Crystal.tertiary)
                            }
                            .font(.system(size: 12.5).monospacedDigit())
                            .padding(.horizontal, 12)
                            .frame(height: 26)
                        }
                    }

                    section("Last runs")
                    if last.isEmpty {
                        note(task.lastRunAt.map { "Last ran \(Moment.when($0, now: now))" } ?? "Never run yet")
                    } else {
                        ShowMoreList(model: model, key: "job.\(task.id).runs", items: last) {
                            RunLine(model: model, run: $0, now: now, showsJob: false)
                        }
                    }

                    if target != nil {
                        DesktopActionButton(title: openTitle) { model.perform(model.click(.openButton, task: task)) }
                            .padding(.top, 16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
    }

    /// A Claude Code cron opens the session it fires in; the rest open in Claude Desktop.
    private var openTitle: String {
        task.source == .cli ? "Open its Claude Code session" : "Open in Claude Desktop"
    }

    /// "Daily 22:00 · ~/Projects/app", "Paused · Weekdays 08:00".
    private var meta: String {
        let schedule = task.enabled ? task.scheduleSummary : "Paused · \(task.scheduleSummary)"
        let place = task.cwd.map { ($0 as NSString).abbreviatingWithTildeInPath }
        return [schedule, place].compactMap { $0 }.joined(separator: " · ")
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Crystal.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(Crystal.tertiary)
            .padding(.horizontal, 12)
            .frame(height: 26)
    }

    static func nextRuns(_ task: ScheduledTask, after now: Date, count: Int) -> [Date] {
        var result: [Date] = []
        var from = now
        while result.count < count, let at = task.nextRun(after: from) {
            result.append(at)
            from = at
        }
        return result
    }
}
