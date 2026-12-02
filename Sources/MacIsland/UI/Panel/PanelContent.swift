import SwiftUI
import IslandCore

struct PanelContent: View {
    let model: IslandModel
    let onFocus: (AgentSession) -> Void
    let onDecide: (_ sessionId: String, _ requestId: UUID, _ decision: PermissionDecision) -> Void
    let onReply: (_ sessionId: String, _ text: String) -> Void
    let onOnboarding: (OnboardingAction) -> Void

    var body: some View {
        if model.updateGate.blocksIsland {
            // A required update holds the island until it's installed.
            UpdatePanel(model: model)
        } else if model.updateGate.offersDownload || model.asksAccessibilityFor != nil {
            // An update that can't install itself: a banner, and the island keeps working.
            VStack(spacing: 0) {
                onboardingOrSessions
                if model.asksAccessibilityFor != nil { AccessibilityBanner(model: model) }
                if model.updateGate.offersDownload { UpdateBanner(model: model) }
            }
        } else {
            onboardingOrSessions
        }
    }

    @ViewBuilder
    private var onboardingOrSessions: some View {
        switch model.onboarding {
        case .installJQ:
            InstallJQPanel(model: model, onAction: onOnboarding)
        case .connect:
            ConnectPanel(model: model, onAction: onOnboarding)
        case .disconnected:
            DisconnectedPanel(model: model, onAction: onOnboarding)
        case .waiting, nil:
            sessionPanels
        }
    }

    private var sessionPanels: some View {
        let pending = model.store.pendingDecisions
        let selected = model.selectedSessionId.flatMap { model.store.sessions[$0] }
        // Refresh timers once a second.
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            if let request = pending.first, let requestId = request.permissionRequestId {
                PermissionPanel(
                    session: request,
                    queue: pending.count,
                    now: context.date,
                    headerHeight: model.notchHeight,
                    notchWidth: model.notchWidth,
                    onDecide: { onDecide(request.id, requestId, $0) }
                )
            } else if let selected {
                DetailPanel(
                    model: model,
                    session: selected,
                    now: context.date,
                    onFocus: { onFocus(selected) },
                    onReply: { onReply(selected.id, $0) }
                )
            } else if let run = model.selectedRun {
                RunResponsePanel(model: model, run: run, now: context.date)
            } else if let task = model.selectedTask {
                JobDetailPanel(model: model, task: task, now: context.date)
            } else {
                PagedPanel(model: model, now: context.date, onFocus: onFocus)
            }
        }
    }
}
