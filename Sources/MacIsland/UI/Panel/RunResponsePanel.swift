import SwiftUI
import IslandCore

/// One run of a recurring job up close: what Claude said at the end of it, with the job's name,
/// source and when it ran. Opened from the collapsed island while the response is unread, or
/// from the run's row on the Jobs page (Unread, Recent runs).
struct RunResponsePanel: View {
    let model: IslandModel
    let run: DesktopSession
    let now: Date

    var body: some View {
        let status = run.status(at: now)
        let task = model.jobs.task(run.scheduledTaskId)
        let pinned = model.showsAutoOpenedRun
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { model.closeRun() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Crystal.secondary)
                        DesktopGlyph(status: status)
                            .frame(width: 18, height: 18)
                        Text(label(status))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ScheduleFormat.color(status))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHand()
                .accessibilityLabel("Back to jobs")
                .besideNotch(islandWidth: IslandModel.panelWidth, notchWidth: model.notchWidth,
                             edgeInset: 20, alignment: .leading)
                Spacer()
                if let url = run.openURL {
                    Button { model.engageAutoOpenedRun(); model.openURL?(url) } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Crystal.secondary)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Crystal.button))
                            .glassEdge(Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .accessibilityLabel("Open the run in Claude Desktop")
                    .padding(.trailing, 10)
                }
                if !pinned {
                    Text(ScheduleFormat.duration(run, now: now))
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Crystal.secondary)
                } else {
                    // Opened by itself, it stays until closed; closing leaves it unread. The
                    // duration moves down to the meta line, so the header clears the notch.
                    Button { model.closeIsland?() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Crystal.secondary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Crystal.button))
                            .glassEdge(Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .accessibilityLabel("Close, keep unread")
                }
            }
            .frame(height: model.notchHeight)
            .padding(.horizontal, 20)

            MeasuredScroll {
                VStack(alignment: .leading, spacing: 0) {
                    // The week as on the Jobs page, with this run's day lit.
                    WeekStrip(tasks: model.jobs.recurringTasks, runs: model.jobs.recurringRuns, now: now,
                              selected: run.createdAt ?? now)
                        .padding(.top, 4)

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(task?.name ?? run.displayTitle)
                            .font(.system(size: 20, weight: .semibold))
                            .tracking(-0.4)
                            .fixedSize(horizontal: false, vertical: true)
                        SourceBadge(text: (task?.source ?? run.source).badge)
                    }
                    .padding(.top, 14)
                    .padding(.bottom, 4)

                    Text(meta(task: task, duration: pinned))
                        .font(.system(size: 12))
                        .foregroundStyle(Crystal.tertiary)
                        .padding(.bottom, 12)

                    if let response = model.response(for: run) {
                        Text(Self.markdown(response))
                            .font(.system(size: 14))
                            .lineSpacing(3)
                            .foregroundStyle(Crystal.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            // The response can echo untrusted content (web pages, files), so only
                            // web links open; file:// and app URL schemes are dropped.
                            .environment(\.openURL, OpenURLAction { url in
                                ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
                            })
                    } else {
                        Text(status == .running ? "Claude is still working on this run." : "No response from Claude for this run.")
                            .font(.system(size: 14))
                            .foregroundStyle(Crystal.tertiary)
                    }

                    if let action = run.needsAction {
                        Text(action)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Crystal.amberText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Crystal.amber.opacity(0.1)))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Crystal.amber.opacity(0.35), lineWidth: 1))
                            .padding(.top, 16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
    }

    private func label(_ status: DesktopSession.Status) -> String {
        switch status {
        case .running: "Running"
        case .needsYou: "Needs you"
        case .finished: "Done"
        case .stopped: "Stopped"
        }
    }

    /// "Run of Mon 22:00 · Daily 22:00", with "took 3:12" when the header has no room for it.
    private func meta(task: ScheduledTask?, duration: Bool) -> String {
        let parts = ["Run of \(Moment.when(run.createdAt ?? now, now: now))", task?.scheduleSummary,
                     duration ? "took \(ScheduleFormat.duration(run, now: now))" : nil]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// Light Markdown (bold, code, links) as Claude wrote it.
    private static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
