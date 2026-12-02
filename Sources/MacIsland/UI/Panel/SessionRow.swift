import SwiftUI
import IslandCore

struct SessionRow: View {
    let session: AgentSession
    let now: Date
    let height: CGFloat
    let radius: CGFloat
    let isHovered: Bool
    var showsCost = false
    let onFocus: () -> Void
    /// The ✕ and right-click Remove; nil where rows can't be removed.
    var removal: RowRemoval?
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
        .removable(removal, radius: radius)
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
                    // Subagents still at work after the turn: working, like the group it's under.
                    StatusGlyph(status: session.hasRunningSubagents && !session.status.needsAttention ? .working
                        : session.isUnseen ? .done : session.status)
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
                    Text(hoverHint)
                        .font(.system(size: 13))
                    Text("↩")
                        .font(.system(size: 12))
                        .foregroundStyle(Crystal.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Crystal.keyCap))
                    if let removal { RowRemoveButton(removal: removal) }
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

    /// What a click does. A Claude Desktop session never says "Reply": it opens in Claude.
    private var hoverHint: String {
        if session.takesReplyNow { return "Reply" }
        if session.opensDetail { return "Details" }
        return session.replyCapability.opensInClaude ? "Open in Claude" : "Open terminal"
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
