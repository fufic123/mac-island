import Foundation
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "lists")

/// A subagent tree where each subagent shows once: under the subagent that launched it when that
/// one is listed too, else at the top. A parent link that points at itself, at a subagent not in
/// the list or round in a circle counts as none, and a subagent listed twice shows once.
public struct SubagentTree: Sendable {
    public let roots: [Subagent]
    private let kids: [String: [Subagent]]

    public init(_ subagents: [Subagent]) {
        var unique: [Subagent] = []
        var seen = Set<String>()
        for agent in ListOrder.subagents(subagents) where seen.insert(agent.id).inserted { unique.append(agent) }
        let byId = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0) })
        // The parent a subagent hangs under, unless following parents leads back to it.
        func parent(of agent: Subagent) -> String? {
            guard let first = agent.parentId, first != agent.id, byId[first] != nil else { return nil }
            var visited: Set<String> = [agent.id]
            var current: String? = first
            while let id = current {
                guard visited.insert(id).inserted else { return nil }
                guard let next = byId[id]?.parentId, next != id, byId[next] != nil else { break }
                current = next
            }
            return first
        }
        var roots: [Subagent] = []
        var kids: [String: [Subagent]] = [:]
        for agent in unique {
            if let p = parent(of: agent) { kids[p, default: []].append(agent) } else { roots.append(agent) }
        }
        self.roots = roots
        self.kids = kids
    }

    public func children(of id: String) -> [Subagent] { kids[id] ?? [] }

    /// Every subagent with its depth, parents before their children.
    public var flattened: [(agent: Subagent, depth: Int)] {
        var result: [(Subagent, Int)] = []
        func walk(_ agent: Subagent, _ depth: Int) {
            result.append((agent, depth))
            for kid in children(of: agent.id) { walk(kid, depth + 1) }
        }
        for root in roots { walk(root, 0) }
        return result
    }
}

/// One row the island lists, as composed from the stores: where it shows and what it is.
public struct IslandRow: Sendable, Equatable {
    /// The page: Code, Desktop or Jobs.
    public let page: String
    /// The section or group on the page: "Running", "No parent", "Today", "Upcoming", …
    public let group: String
    /// session, subagent, job, cowork, chat, run or task.
    public let kind: String
    /// The row's own id.
    public let id: String
    /// Every name the underlying item goes by ("claude:<session>", "desktop:<local_…>", "job:<id>",
    /// "chat:<id>", "cron:<id>", …). Two rows on a page sharing one show the same thing twice.
    public let identities: [String]
    /// How deep in the tree (0 for a top-level row).
    public let depth: Int

    public init(page: String, group: String, kind: String, id: String, identities: [String], depth: Int = 0) {
        self.page = page
        self.group = group
        self.kind = kind
        self.id = id
        self.identities = identities
        self.depth = depth
    }

    public var line: String {
        "\(page)\t\(group)\t\(String(repeating: "  ", count: depth))\(kind)\t\(id)\t\(identities.joined(separator: ","))"
    }
}

/// What the island lists on each page, composed the way the panel shows it, and the check that
/// nothing shows twice on a page.
public enum IslandLists {
    /// Names a session goes by: its Claude Code id, its Claude Desktop record, its background job.
    public static func identities(of s: AgentSession) -> [String] {
        ["claude:" + s.id] + [s.desktopSessionId.map { "desktop:" + $0 }, s.jobId.map { "job:" + $0 }].compactMap { $0 }
    }

    /// Names a Claude Desktop run or Cowork session goes by.
    public static func identities(of s: DesktopSession) -> [String] {
        ["desktop:" + s.id] + [s.cliSessionId.map { "claude:" + $0 }].compactMap { $0 }
    }

    /// A job by its source and id; a Claude Code cron's id is its project's folder plus its own.
    public static func identities(of task: ScheduledTask) -> [String] {
        ["task:\(task.source.rawValue):\(task.id)"]
    }

    /// Every row of every page, top to bottom, with idle sessions included (whether folded or not).
    @MainActor
    public static func compose(sessions store: SessionStore, jobs: JobsStore, now: Date) -> [IslandRow] {
        var rows: [IslandRow] = []
        let listed = ListOrder.sessions(store.listed(at: now))
        let listedIds = Set(listed.map(\.id))
        for s in listed {
            rows.append(IslandRow(page: "Code", group: s.displayGroup.title, kind: "session", id: s.id, identities: identities(of: s)))
            // As the row shows them: running subagents, workflows, then the session's jobs.
            for (agent, depth) in SubagentTree(s.subagents.filter { $0.state == .running }).flattened {
                rows.append(IslandRow(page: "Code", group: s.displayGroup.title, kind: "subagent", id: agent.id,
                                      identities: ["agent:\(s.id)/\(agent.id)"], depth: depth + 1))
            }
            for run in s.workflowsShown(at: now) {
                rows.append(IslandRow(page: "Code", group: s.displayGroup.title, kind: "workflow", id: run.id,
                                      identities: ["workflow:\(s.id)/\(run.id)"], depth: 1))
            }
            for job in jobs.jobs(of: s.id, listed: listedIds) {
                rows.append(IslandRow(page: "Code", group: s.displayGroup.title, kind: "job", id: job.id, identities: ["job:" + job.id], depth: 1))
            }
        }
        for item in NoParentItem.items(sessions: listed, jobs: jobs, now: now, on: .code) {
            rows.append(row(item, page: "Code", group: "No parent"))
        }
        for item in NoParentItem.items(sessions: listed, jobs: jobs, now: now, on: .desktop) {
            rows.append(row(item, page: "Desktop", group: "Desktop"))
        }
        let page = jobs.page(at: now)
        for (group, runs) in [("Action required", page.waiting), ("Today", page.today), ("Running now", page.running), ("Earlier", page.earlier)] {
            for run in runs { rows.append(IslandRow(page: "Jobs", group: group, kind: "run", id: run.id, identities: identities(of: run))) }
        }
        for task in page.upcoming + page.paused {
            rows.append(IslandRow(page: "Jobs", group: task.enabled ? "Upcoming" : "Paused", kind: "task", id: task.id, identities: identities(of: task)))
        }
        return rows
    }

    static func row(_ item: NoParentItem, page: String, group: String) -> IslandRow {
        switch item {
        case let .cowork(s): IslandRow(page: page, group: group, kind: "cowork", id: s.id, identities: identities(of: s))
        case let .chat(c): IslandRow(page: page, group: group, kind: "chat", id: c.id, identities: ["chat:" + c.id])
        case let .run(s): IslandRow(page: page, group: group, kind: "run", id: s.id, identities: identities(of: s))
        case let .job(j): IslandRow(page: page, group: group, kind: "job", id: j.id, identities: ["job:" + j.id])
        }
    }

    /// A thing shown more than once on a page.
    public struct Duplicate: Sendable, Equatable {
        public let page: String
        public let identity: String
        public let rows: [IslandRow]
    }

    /// Identities that more than one row of the same page goes by.
    public static func duplicates(_ rows: [IslandRow]) -> [Duplicate] {
        var byKey: [String: [IslandRow]] = [:]
        var order: [String] = []
        for row in rows {
            for identity in Set(row.identities) {
                let key = row.page + "\u{0}" + identity
                if byKey[key] == nil { order.append(key) }
                byKey[key, default: []].append(row)
            }
        }
        return order.compactMap { key in
            guard let rows = byKey[key], rows.count > 1 else { return nil }
            let parts = key.split(separator: "\u{0}", maxSplits: 1).map(String.init)
            return Duplicate(page: parts[0], identity: parts[1], rows: rows)
        }
    }

    /// In debug builds, a fault in the log for anything listed twice on a page.
    @MainActor
    public static func checkUnique(sessions: SessionStore, jobs: JobsStore, now: Date = .now) {
        #if DEBUG
        for dup in duplicates(compose(sessions: sessions, jobs: jobs, now: now)) {
            log.fault("listed twice on \(dup.page, privacy: .public): \(dup.identity, privacy: .private) as \(dup.rows.map { "\($0.kind)/\($0.group)" }.joined(separator: ", "), privacy: .public)")
        }
        #endif
    }
}
