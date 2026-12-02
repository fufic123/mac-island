import Foundation

/// The order rows are listed in. Status groups stay where they're designed (needs you, running,
/// finished, idle), but within a group a row keeps its place: rows are ordered by when they
/// started, oldest first, never by their latest activity. A subagent's tool call, a timer tick or
/// a status line refreshing doesn't move anything; something new is added at the end of its group.
public enum ListOrder {
    /// Sessions grouped as listed (needs you, running, finished, idle), each group in start order.
    public static func sessions(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions.sorted { a, b in
            if a.displayGroup != b.displayGroup { return a.displayGroup.rawValue < b.displayGroup.rawValue }
            return started(a.startedAt, a.id, before: b.startedAt, b.id)
        }
    }

    /// Subagents in the order they were launched.
    public static func subagents(_ subagents: [Subagent]) -> [Subagent] {
        subagents.sorted { started($0.startedAt, $0.id, before: $1.startedAt, $1.id) }
    }

    /// Earlier start first; the id settles a tie so the order never flips between two renders.
    static func started(_ a: Date, _ aId: String, before b: Date, _ bId: String) -> Bool {
        a != b ? a < b : aId < bId
    }
}

/// Something without a Code session above it. On the Code page, the "No parent" group: background
/// jobs whose session isn't open. On the Desktop page: Cowork sessions, and Claude Desktop chats
/// and scheduled runs that are busy or waiting for you.
public enum NoParentItem: Identifiable, Sendable {
    case cowork(DesktopSession)
    case chat(DesktopChat)
    case run(DesktopSession)
    case job(BackgroundJob)

    public var id: String {
        switch self {
        case let .cowork(s): "cowork:\(s.id)"
        case let .chat(c): "chat:\(c.id)"
        case let .run(s): "run:\(s.id)"
        case let .job(j): "job:\(j.id)"
        }
    }

    /// Recently quiet Cowork sessions and finished jobs stay this long.
    public static let recent: TimeInterval = 30 * 60

    /// Needing you first, then working, then the rest; within that in start order, so a row
    /// doesn't move each time it does something.
    @MainActor
    public static func items(sessions listed: [AgentSession], jobs store: JobsStore, now: Date, on page: PanelPage) -> [NoParentItem] {
        // Background jobs' own sessions aren't listed, so their jobs come here.
        let sessions = Set(listed.map(\.id))
        // A run or Cowork session the hooks already list as a session is that session's row.
        let shown = Set(listed.flatMap(IslandLists.identities(of:)))
        func listedAsSession(_ s: DesktopSession) -> Bool { IslandLists.identities(of: s).contains(where: shown.contains) }
        var items: [(rank: Int, start: Date, item: NoParentItem)] = []
        // Cowork lists every session it keeps, as its own page did.
        for s in store.coworkSessions(at: now) where page == .desktop {
            let at = s.lastActivityAt ?? s.createdAt ?? .distantPast
            items.append((JobsStore.rank(s.status(at: now)), s.createdAt ?? at, .cowork(s)))
        }
        // Chats: replying, waiting for you, unread, or settled a moment ago.
        for chat in store.chats where page == .desktop {
            let rank = store.chatRank(chat, at: now)
            guard rank < 3 || now.timeIntervalSince(chat.lastActivityAt) < recent else { continue }
            items.append((min(rank, 2), chat.createdAt ?? .distantPast, .chat(chat)))
        }
        for run in store.scheduledRuns where page == .desktop {
            let status = run.status(at: now)
            // A run Claude Code's hooks already show is listed as that session.
            guard status == .needsYou || status == .running, !listedAsSession(run) else { continue }
            items.append((JobsStore.rank(status), run.createdAt ?? .distantPast, .run(run)))
        }
        for job in store.jobs where page == .code && job.owner(among: sessions) == nil && !shown.contains("job:" + job.id) {
            let at = job.lastActivityAt
            guard job.state == .blocked || job.state == .working || now.timeIntervalSince(at) < recent else { continue }
            items.append((job.needsYou ? 0 : job.state == .working ? 1 : 2, job.createdAt ?? at, .job(job)))
        }
        return items.sorted { a, b in
            a.rank != b.rank ? a.rank < b.rank : ListOrder.started(a.start, a.item.id, before: b.start, b.item.id)
        }
        .map(\.item)
    }
}
