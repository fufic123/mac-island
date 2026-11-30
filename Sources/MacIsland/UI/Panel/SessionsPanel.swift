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
                        ForEach(rows) { row($0, height: 52, radius: 14, mixed: mixed).disclosed($0.isQuiet && mode == .collapse) }
                    }
                }
            } else {
                ForEach(sessions) { row($0, height: 56, radius: 16, mixed: mixed).disclosed($0.isQuiet && mode == .collapse) }
                    .padding(.top, 8)
            }
            if !orphans.isEmpty {
                groupTitle("No parent", color: Crystal.secondary)
                ForEach(orphans) { $0.view(model: model, now: now) }
            }
            // The idle fold always closes the list, after every group.
            if mode == .collapse, !quiet.isEmpty {
                idleToggle(count: quiet.count)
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
        let all = model.store.listed
        let quiet = all.filter(\.isQuiet).count
        let mode = model.prefs.idleMode
        // Chats and background jobs aren't sessions but sit in the list, under "No parent".
        let orphans = NoParentItem.items(model: model, now: now).count
        if model.pages.count > 1 || orphans > 0 {
            // Short, as before the tree: it sits in the ear beside the notch, with little room.
            let roots = (mode == .show ? all.count : all.count - quiet) + orphans
            return roots == 1 ? "1 active" : "\(roots) active"
        }
        let total = all.count, active = total - quiet
        if mode == .show || quiet == 0 { return total == 1 ? "1 session" : "\(total) sessions" }
        return active == 1 ? "1 active" : "\(active) active"
    }

    /// Row id the idle toggle reports for hover highlighting, alongside the session rows.
    static let idleToggleId = "__idle-toggle"

    /// A row under the list that opens or folds the quiet sessions.
    private func idleToggle(count: Int) -> some View {
        DisclosureRow(model: model, id: Self.idleToggleId, symbol: "moon.zzz",
                      label: count == 1 ? "1 idle session" : "\(count) idle sessions",
                      openLabel: "Hide idle sessions", isOpen: model.showsIdle) {
            model.showsIdle.toggle()
        }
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
            isRemoving: model.removingSessionId == session.id,
            onFocus: {
                // A row slid open on Remove: a click on it just closes it again.
                if model.removingSessionId != nil {
                    model.removingSessionId = nil
                    return
                }
                // Sessions with something to read or answer open in detail; the rest jump to the terminal.
                if session.opensDetail {
                    model.selectedSessionId = session.id
                } else {
                    onFocus(session)
                }
            },
            onToggleRemove: {
                model.removingSessionId = model.removingSessionId == session.id ? nil : session.id
            },
            onRemove: {
                withAnimation(Crystal.collapse) {
                    model.store.dismiss(sessionId: session.id)
                    model.removingSessionId = nil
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
/// sessions, Claude Desktop chats and scheduled runs that are busy or waiting for you, and jobs
/// whose session isn't open.
enum NoParentItem: Identifiable {
    case cowork(DesktopSession)
    case chat(DesktopChat)
    case run(DesktopSession)
    case job(BackgroundJob)

    var id: String {
        switch self {
        case let .cowork(s): "cowork:\(s.id)"
        case let .chat(c): "chat:\(c.id)"
        case let .run(s): "run:\(s.id)"
        case let .job(j): "job:\(j.id)"
        }
    }

    /// Recently quiet Cowork sessions and finished jobs stay this long.
    static let recent: TimeInterval = 30 * 60

    @MainActor
    static func items(model: IslandModel, now: Date) -> [NoParentItem] {
        // Background jobs' own sessions aren't listed, so their jobs come here.
        let sessions = Dictionary(uniqueKeysWithValues: model.store.listed.map { ($0.id, $0) })
        var items: [(Int, Date, NoParentItem)] = []
        for s in model.jobs.coworkSessions(at: now) {
            let status = s.status(at: now)
            let at = s.lastActivityAt ?? s.createdAt ?? .distantPast
            guard status == .needsYou || status == .running || now.timeIntervalSince(at) < recent else { continue }
            items.append((JobsStoreRank.rank(status), at, .cowork(s)))
        }
        // Chats: replying, waiting for you, unread, or settled a moment ago.
        for chat in model.jobs.chats {
            let rank = model.jobs.chatRank(chat, at: now)
            guard rank < 3 || now.timeIntervalSince(chat.lastActivityAt) < recent else { continue }
            items.append((min(rank, 2), chat.lastActivityAt, .chat(chat)))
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
        case let .chat(c): ChatRow(model: model, chat: c, now: now)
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
