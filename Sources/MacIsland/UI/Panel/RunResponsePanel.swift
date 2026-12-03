import SwiftUI
import IslandCore

/// A full-width button that hands something over to Claude Desktop.
struct DesktopActionButton: View {
    let title: String
    var tint: Color = Crystal.secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(tint == Crystal.secondary ? Crystal.text : tint)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.35), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
    }
}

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
        VStack(alignment: .leading, spacing: 0) {
            // Two buttons, back and open, and between them only what the run is: the status
            // glyph and word aren't buttons. Both sides stay clear of the notch.
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { model.closeRun() } label: {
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
                        statusGlyph(status)
                            .frame(width: 18, height: 18)
                        Text(label(status))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ScheduleFormat.color(status))
                    }
                    .accessibilityElement(children: .combine)
                }
                .besideNotch(islandWidth: IslandModel.panelWidth, notchWidth: model.notchWidth,
                             edgeInset: 20, alignment: .leading)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    if model.target(for: run) != nil {
                        Button { model.perform(model.click(.openButton, run: run), run: run) } label: {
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
                        .accessibilityLabel("Open the run in Claude Desktop")
                    }
                    Text(ScheduleFormat.duration(run, now: now))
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
                    // The week as on the Jobs page, with this run's day lit.
                    // Clicking a day opens it on the Jobs page.
                    WeekStrip(tasks: model.jobs.recurringTasks, runs: model.jobs.recurringRuns, now: now,
                              selected: run.createdAt ?? now, hoveredId: model.hoveredSessionId,
                              onPick: { model.perform(JobClicks.weekDay($0, picked: nil)) })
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

                    Text(meta(task: task))
                        .font(.system(size: 12))
                        .foregroundStyle(Crystal.tertiary)
                        .padding(.bottom, 12)

                    if run.resultIsElsewhere, let note = model.response(for: run) {
                        // Known only from its job (a cloud run, a cron's): what it said is in
                        // Claude, so the note, "Show more" and the button all open it there.
                        Text(note)
                            .font(.system(size: 14))
                            .lineSpacing(3)
                            .foregroundStyle(Crystal.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentShape(Rectangle())
                            .onTapGesture { model.perform(model.click(.text, run: run), run: run) }
                            .pointingHand()
                            .accessibilityAddTraits(.isButton)
                        if model.target(for: run) != nil {
                            ShowMoreRow(model: model, id: "more:response:\(run.id)",
                                        title: run.source == .cli ? "Show more in Claude Code" : "Show more in Claude",
                                        isOpen: false) {
                                model.perform(model.click(.showMore, run: run), run: run)
                            }
                            .padding(.horizontal, -Disclosure.horizontalPadding)
                            .padding(.top, 4)
                            DesktopActionButton(title: run.source == .cli ? "Open its Claude Code session" : "Read it in Claude Desktop") {
                                model.perform(model.click(.openButton, run: run), run: run)
                            }
                            .padding(.top, 12)
                        }
                    } else if let response = model.response(for: run) {
                        // A long response opens on its first lines, the rest under "Show more".
                        let key = "response:\(run.id)"
                        let long = Disclosure.isLong(response)
                        let open = model.expandedLists.contains(key)
                        let text = Self.markdown(response)
                        let lines = long && !open ? Disclosure.previewLines : nil
                        Text(text)
                            .font(.system(size: 14))
                            .lineSpacing(3)
                            .foregroundStyle(Crystal.body)
                            .lineLimit(lines)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            // The hand over links, the arrow over the rest.
                            .linkCursors(text, fontSize: 14, lineSpacing: 3, lineLimit: lines)
                            // The response can echo untrusted content (web pages, files), so only
                            // web links open; file:// and app URL schemes are dropped.
                            .environment(\.openURL, OpenURLAction { url in
                                ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
                            })
                        if long {
                            ShowMoreRow(model: model, id: "more:" + key, isOpen: open) {
                                model.perform(model.click(.showMore, run: run), run: run)
                            }
                            .padding(.horizontal, -Disclosure.horizontalPadding)
                            .padding(.top, 4)
                        }
                    } else {
                        Text(status == .running ? "Claude is still working on this run."
                             : status == .needsYou ? "Claude is waiting for you on this run."
                             : "No response from Claude for this run.")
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

                    // Waiting for the person: what it needs is above, answering is done in
                    // Claude Desktop.
                    if status == .needsYou, model.target(for: run) != nil {
                        DesktopActionButton(title: "Answer in Claude Desktop", tint: Crystal.amber) {
                            model.perform(model.click(.answer, run: run), run: run)
                        }
                        .padding(.top, 12)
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
        case .needsYou: "Waiting"
        case .finished: "Done"
        case .stopped: "Stopped"
        }
    }

    /// "Run of Mon 22:00 · Daily 22:00"; how long it took is in the header.
    private func meta(task: ScheduledTask?) -> String {
        ["Run of \(Moment.when(run.createdAt ?? now, now: now))", task?.scheduleSummary].compactMap { $0 }.joined(separator: " · ")
    }

    /// A finished run is ticked, as on the Jobs page's Unread rows; the moon reads as an idle
    /// session and looked like a button of its own.
    @ViewBuilder
    private func statusGlyph(_ status: DesktopSession.Status) -> some View {
        if status == .finished {
            Glyph(symbol: "checkmark", color: Crystal.amethyst, size: 15, weight: .bold)
        } else {
            DesktopGlyph(status: status)
        }
    }

    /// Light Markdown (bold, code, links) as Claude wrote it.
    private static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
