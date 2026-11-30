import SwiftUI
import IslandCore

struct SessionRow: View {
    let session: AgentSession
    let now: Date
    let height: CGFloat
    let radius: CGFloat
    let isHovered: Bool
    var showsCost = false
    /// Slid left on its Remove button: the ✕ was clicked.
    var isRemoving = false
    let onFocus: () -> Void
    /// The ✕: slides the row open on Remove, or shut again.
    var onToggleRemove: () -> Void = {}
    var onRemove: () -> Void = {}
    /// CLI or Desktop, when other sources share the list.
    var badge: String?
    /// Background jobs started from this session, shown in its tree.
    var jobs: [BackgroundJob] = []
    var actions = TreeActions()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mainLine
            // Only the ones still working; finished subagents drop out of the list.
            let running = session.subagents.filter { $0.state == .running }
            if !running.isEmpty || !jobs.isEmpty {
                TreeKids(subagents: running, jobs: jobs, now: now, actions: actions)
            }
        }
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(isHovered ? Crystal.rowHover : .clear))
        .glassEdge(RoundedRectangle(cornerRadius: radius, style: .continuous), strength: 0.6, visible: isHovered)
        .contentShape(Rectangle())
        .onTapGesture(perform: onFocus)
        .pointingHand()
        .contextMenu {
            Button("Remove", action: onRemove)
        }
        .offset(x: isRemoving ? -IslandModel.removeRevealWidth : 0)
        // Uncovered behind the row as it slides left.
        .background(alignment: .trailing) { confirmRemoveButton }
        // The panel's content is laid out unanimated (see IslandView); the slide moves anyway.
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: isRemoving)
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: RowFramesKey.self,
                    value: [session.id: geo.frame(in: .named(IslandModel.coordinateSpace))]
                )
            }
        )
    }

    private var mainLine: some View {
        HStack(spacing: 14) {
            Group {
                if session.wasInterrupted {
                    Glyph(symbol: "stop.circle", color: Crystal.tertiary, size: 17, weight: .medium)
                } else {
                    // An unread finish keeps the amethyst glyph after Claude's idle prompt.
                    StatusGlyph(status: session.isUnseen ? .done : session.status)
                }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(session.projectName)
                        .font(.system(size: 15, weight: .semibold))
                        .tracking(-0.15)
                    if let badge { SourceBadge(text: badge) }
                }
                Text(action)
                    .font(.system(size: 13))
                    .foregroundStyle(actionColor)
                    .truncationMode(.tail)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if isHovered {
                HStack(spacing: 6) {
                    Text(session.canReply ? "Reply" : session.opensDetail ? "Details" : "Open terminal")
                        .font(.system(size: 13))
                    Text("↩")
                        .font(.system(size: 12))
                        .foregroundStyle(Crystal.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Crystal.keyCap))
                    removeButton
                }
            } else {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(time)
                        .font(.system(size: 15).monospacedDigit())
                        .foregroundStyle(timeColor)
                    if showsCost, let cost = session.cost, cost > 0 {
                        Text(DetailPanel.formatCost(cost))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Crystal.tertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
    }

    /// Small ✕ at the trailing edge of a hovered row: slides the row open on its Remove button,
    /// which removes the session from the island until it starts new work. Only a click slides
    /// it, never a swipe, so a two-finger page swipe can't uncover anything.
    private var removeButton: some View {
        Button(action: onToggleRemove) {
            Image(systemName: "xmark")
        }
        .buttonStyle(RemoveButtonStyle())
        .pointingHand()
        .help("Remove from Island")
        .accessibilityLabel("Remove from Island")
        .padding(.leading, 2)
    }

    /// The big red Remove the ✕ uncovers; only this removes the session.
    private var confirmRemoveButton: some View {
        Button(action: onRemove) {
            VStack(spacing: 4) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                Text("Remove")
                    .font(.system(size: 12, weight: .semibold))
            }
        }
        .buttonStyle(ConfirmRemoveButtonStyle(radius: radius))
        .frame(width: IslandModel.removeRevealWidth - 8)
        .padding(.vertical, 4)
        .opacity(isRemoving ? 1 : 0)
        .allowsHitTesting(isRemoving)
        .pointingHand(isRemoving)
        .accessibilityHidden(!isRemoving)
        .accessibilityLabel("Remove from Island")
    }

    private var action: String {
        if session.wasInterrupted { return "Stopped by you" }
        return switch session.status {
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

    private var actionColor: Color {
        if session.status.needsAttention { return Crystal.amberText }
        if session.isUnseen && session.lastMessage != nil { return Crystal.amethystText }
        return Crystal.secondary
    }

    /// Waiting time for blocked sessions, turn time while running, last turn once done.
    private var time: String {
        switch session.status {
        case .needsPermission, .question:
            Clock.format(now.timeIntervalSince(session.permissionRequestedAt ?? session.lastEventAt))
        case .working:
            Clock.format(now.timeIntervalSince(session.turnStartedAt ?? session.startedAt))
        case .done, .waitingForInput, .idle:
            // Nothing is running, so the clock stands still on the last turn's length.
            Clock.format(session.stoppedTime)
        }
    }

    private var timeColor: Color {
        switch session.status {
        case .needsPermission, .question: Crystal.amberText
        case .working: Crystal.text
        default: Crystal.secondary
        }
    }
}

/// The row's ✕: a quiet disc like the key cap beside it, ruby while pressed.
private struct RemoveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(configuration.isPressed ? Crystal.rubyText : Crystal.secondary)
            .frame(width: 20, height: 20)
            .background {
                Circle().fill(configuration.isPressed ? Crystal.ruby.opacity(0.22) : Crystal.keyCap)
            }
            .glassEdge(Circle(), strength: 0.5)
            .contentShape(Circle())
    }
}

/// The Remove a row slides away from: ruby, full strength while pressed.
private struct ConfirmRemoveButtonStyle: ButtonStyle {
    let radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(configuration.isPressed ? Crystal.ruby : Crystal.ruby.opacity(0.75))
            )
            .contentShape(Rectangle())
    }
}
