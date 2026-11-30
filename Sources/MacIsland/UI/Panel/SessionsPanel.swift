import SwiftUI
import IslandCore

/// Who is doing what. Rows have no frames or plates; glyph and color carry the state.
struct SessionsPanel: View {
    let model: IslandModel
    let now: Date
    /// All (the tree, with jobs and the "No parent" group) or Code (Code sessions only).
    var scope: PanelPage = .all
    let onFocus: (AgentSession) -> Void

    /// Past this many sessions the list splits into groups.
    private static let groupThreshold = 4

    var body: some View {
        let all = Self.ordered(model.store)
        let mode = model.prefs.idleMode
        let quiet = all.filter(\.isQuiet)
        let showsQuiet = mode == .show || (mode == .collapse && model.showsIdle)
        let sessions = showsQuiet ? all : all.filter { !$0.isQuiet }
        // Other sources share the list: rows say where they come from, and jobs hang off their session.
        let mixed = scope == .all && model.pages.count > 1
        let orphans = scope == .all ? NoParentItem.items(model: model, now: now) : []
        VStack(spacing: 0) {
            if let update = model.update {
                UpdateBanner(model: model, update: update)
                    .padding(.top, 8)
            }
            if all.isEmpty && orphans.isEmpty {
                emptyState
            } else if sessions.isEmpty && !all.isEmpty {
                quietState(count: quiet.count, mode: mode)
            } else if sessions.count > Self.groupThreshold {
                ForEach(SessionGroup.allCases, id: \.self) { group in
                    let rows = sessions.filter { $0.displayGroup == group }
                    if !rows.isEmpty {
                        groupTitle(group.title, color: color(for: group))
                        ForEach(rows) { row($0, height: 52, radius: 14, mixed: mixed) }
                    }
                }
            } else {
                ForEach(sessions) { row($0, height: 56, radius: 16, mixed: mixed) }
                    .padding(.top, 8)
            }
            if mode == .collapse, !quiet.isEmpty {
                idleToggle(count: quiet.count)
            }
            if !orphans.isEmpty {
                groupTitle("No parent", color: Crystal.secondary)
                ForEach(orphans) { $0.view(model: model, now: now) }
            }
            if model.prefs.showLimits, let limits = model.limits {
                LimitsFooter(limits: limits.current(at: now), now: now)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .overlay(alignment: .top) {
                        Rectangle().fill(Crystal.rowHover).frame(height: 1).padding(.horizontal, 12)
                    }
                    .padding(.top, 6)
            }
            if model.prefs.showCost, let today = model.store.todayCost, today > 0 {
                HStack {
                    Text("Total today")
                    Spacer()
                    Text(DetailPanel.formatCost(today)).monospacedDigit()
                }
                .font(.system(size: 12))
                .foregroundStyle(Crystal.tertiary)
                .help("All Claude Code conversations today at API prices")
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .overlay(alignment: .top) {
                    Rectangle().fill(Crystal.rowHover).frame(height: 1).padding(.horizontal, 12)
                }
                .padding(.top, 6)
            }
        }
    }

    static func ordered(_ store: SessionStore) -> [AgentSession] {
        store.sorted.sorted {
            $0.displayGroup != $1.displayGroup ? $0.displayGroup.rawValue < $1.displayGroup.rawValue : $0.lastEventAt > $1.lastEventAt
        }
    }

    private func groupTitle(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    /// The header's count: sessions as before; with other sources, roots and what hangs inside.
    static func headerCount(model: IslandModel, now: Date) -> String {
        let all = model.store.sessions.values
        let quiet = all.filter(\.isQuiet).count
        let mode = model.prefs.idleMode
        if model.pages.count > 1 {
            let orphans = NoParentItem.items(model: model, now: now).count
            let inside = all.reduce(0) { $0 + $1.runningSubagents + model.jobs.jobs(of: $1.id).count }
            let roots = (mode == .show ? all.count : all.count - quiet) + orphans
            return inside > 0 ? "\(roots) roots · \(inside) inside" : (roots == 1 ? "1 active" : "\(roots) active")
        }
        let total = all.count, active = total - quiet
        if mode == .show || quiet == 0 { return total == 1 ? "1 session" : "\(total) sessions" }
        return active == 1 ? "1 active" : "\(active) active"
    }

    /// Row id the idle toggle reports for hover highlighting, alongside the session rows.
    static let idleToggleId = "__idle-toggle"

    /// A full-width row under the list that opens or folds the quiet sessions; laid out like a
    /// session row so it reads as part of the list and is as easy to hit.
    private func idleToggle(count: Int) -> some View {
        let hovered = model.hoveredSessionId == Self.idleToggleId
        return HStack(spacing: 14) {
            Glyph(symbol: "moon.zzz", color: Crystal.tertiary, size: 15, weight: .medium)
                .frame(width: 18)
            Text(model.showsIdle ? "Hide idle sessions" : (count == 1 ? "1 idle session" : "\(count) idle sessions"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(hovered ? Crystal.text : Crystal.secondary)
            Spacer(minLength: 8)
            Image(systemName: model.showsIdle ? "chevron.up" : "chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovered ? Crystal.secondary : Crystal.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(hovered ? Crystal.rowHover : .clear))
        .glassEdge(RoundedRectangle(cornerRadius: 14, style: .continuous), strength: 0.6, visible: hovered)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(Crystal.expand) { model.showsIdle.toggle() }
        }
        .pointingHand()
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: RowFramesKey.self,
                    value: [Self.idleToggleId: geo.frame(in: .named(IslandModel.coordinateSpace))]
                )
            }
        )
        .overlay(alignment: .top) {
            Rectangle().fill(Crystal.rowHover).frame(height: 1).padding(.horizontal, 12)
        }
        .padding(.top, 6)
    }

    /// Everything open is idle and idle sessions aren't listed.
    private func quietState(count: Int, mode: IdleMode) -> some View {
        VStack(spacing: 2) {
            Text("Nothing running")
                .font(.system(size: 15))
                .foregroundStyle(Crystal.secondary)
            if mode == .hide {
                Text(count == 1 ? "1 idle session hidden" : "\(count) idle sessions hidden")
                    .font(.system(size: 12))
                    .foregroundStyle(Crystal.tertiary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .padding(.top, 4)
    }

    private func row(_ session: AgentSession, height: CGFloat, radius: CGFloat, mixed: Bool) -> some View {
        SessionRow(
            session: session,
            now: now,
            height: height,
            radius: radius,
            isHovered: model.hoveredSessionId == session.id,
            showsCost: model.prefs.showCost,
            swipeOffset: model.swipeSessionId == session.id ? model.swipeOffset : 0,
            onFocus: {
                // A row left open on Remove: a click on it just closes it again.
                if model.swipeSessionId != nil {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { model.closeSwipe() }
                    return
                }
                // Sessions with something to read or answer open in detail; the rest jump to the terminal.
                if session.opensDetail {
                    model.selectedSessionId = session.id
                } else {
                    onFocus(session)
                }
            },
            onRemove: {
                withAnimation(Crystal.collapse) {
                    model.store.dismiss(sessionId: session.id)
                    model.closeSwipe()
                }
            },
            badge: mixed ? (session.termProgram == "claude-desktop" ? "Desktop" : "CLI") : nil,
            jobs: scope == .all ? model.jobs.jobs(of: session.id) : [],
            actions: TreeActions(model: model)
        )
    }

    private var emptyState: some View {
        (Text("Run ") + Text("claude").font(Crystal.mono(13.5)).foregroundStyle(Crystal.text) + Text(" in any terminal to begin"))
            .font(.system(size: 15))
            .foregroundStyle(Crystal.secondary)
            .frame(maxWidth: .infinity, minHeight: 56)
    }

    private func color(for group: SessionGroup) -> Color {
        switch group {
        case .needsYou: Crystal.amberText
        case .running: Crystal.emerald
        case .finished: Crystal.amethystText
        case .idle: Crystal.secondary
        }
    }
}

/// Something without a Code session above it, for the All page's "No parent" group: Cowork
/// sessions and scheduled runs that are busy or waiting for you, and jobs whose session isn't open.
enum NoParentItem: Identifiable {
    case cowork(DesktopSession)
    case run(DesktopSession)
    case job(BackgroundJob)

    var id: String {
        switch self {
        case let .cowork(s): "cowork:\(s.id)"
        case let .run(s): "run:\(s.id)"
        case let .job(j): "job:\(j.id)"
        }
    }

    /// Recently quiet Cowork sessions and finished jobs stay this long.
    static let recent: TimeInterval = 30 * 60

    @MainActor
    static func items(model: IslandModel, now: Date) -> [NoParentItem] {
        let sessions = model.store.sessions
        var items: [(Int, Date, NoParentItem)] = []
        for s in model.jobs.coworkSessions(at: now) {
            let status = s.status(at: now)
            let at = s.lastActivityAt ?? s.createdAt ?? .distantPast
            guard status == .needsYou || status == .running || now.timeIntervalSince(at) < recent else { continue }
            items.append((JobsStoreRank.rank(status), at, .cowork(s)))
        }
        for run in model.jobs.scheduledRuns {
            let status = run.status(at: now)
            // A run Claude Code's hooks already show is listed as that session.
            guard status == .needsYou || status == .running, run.cliSessionId.flatMap({ sessions[$0] }) == nil else { continue }
            items.append((JobsStoreRank.rank(status), run.createdAt ?? .distantPast, .run(run)))
        }
        for job in model.jobs.jobs where !sessions.keys.contains(where: job.belongs(to:)) {
            let at = job.updatedAt ?? job.createdAt ?? .distantPast
            guard job.state == .blocked || job.state == .working || now.timeIntervalSince(at) < recent else { continue }
            items.append((job.needsYou ? 0 : job.state == .working ? 1 : 2, at, .job(job)))
        }
        return items.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 > $1.1 }.map(\.2)
    }

    @MainActor @ViewBuilder
    func view(model: IslandModel, now: Date) -> some View {
        switch self {
        case let .cowork(s): CoworkRow(model: model, session: s, now: now, badge: "Cowork")
        case let .run(s): ScheduledRunRow(model: model, run: s, now: now)
        case let .job(j): JobRow(model: model, job: j, now: now, badge: "Job")
        }
    }
}

enum JobsStoreRank {
    static func rank(_ status: DesktopSession.Status) -> Int {
        switch status {
        case .needsYou: 0
        case .running: 1
        case .finished: 2
        case .stopped: 3
        }
    }
}
