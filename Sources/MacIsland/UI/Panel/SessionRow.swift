import SwiftUI
import IslandCore

/// A Claude Code session on the Code page, with its running subagents and jobs under it. Drawn by
/// ListRow from RowLook.session, as the Jobs page's finished runs are from RowLook.run.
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
        var look = RowLook.session(session, now: now)
        look.badge = badge
        let cost = showsCost ? session.cost.flatMap { $0 > 0 ? PanelFooter.cost($0) : nil } : nil
        return ListRow(id: session.id, look: look, height: height, radius: radius, isHovered: isHovered,
                       cost: cost, onTap: onFocus, removal: removal) {
            // Only the ones still working; finished subagents drop out of the list.
            let running = session.subagents.filter { $0.state == .running }
            // Workflows collapse their agents into one line; a finished one shows done for a moment.
            let workflows = session.workflowsShown(at: now)
            if !running.isEmpty || !workflows.isEmpty || !jobs.isEmpty {
                TreeKids(subagents: running, workflows: workflows, jobs: jobs, now: now, actions: actions)
            }
        }
    }
}
