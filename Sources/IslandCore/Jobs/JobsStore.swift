import Foundation
import Observation

/// Claude work beyond the Code sessions: background jobs, Claude Desktop's scheduled tasks and
/// their runs, and Cowork sessions. Read from files on this Mac off the main thread, every few
/// seconds; nothing here needs a permission prompt.
@MainActor
@Observable
public final class JobsStore {
    public private(set) var jobs: [BackgroundJob] = []
    public private(set) var tasks: [ScheduledTask] = []
    /// Cowork sessions and scheduled runs.
    public private(set) var desktop: [DesktopSession] = []

    /// When the person last looked at each job ("job:<id>", "cowork:<id>", "run:<id>"), like
    /// AgentSession.seenAt: a job that finished after that is unread.
    public private(set) var seenAt: [String: Date] = [:]
    /// Jobs seen running or blocked; one that finishes without ever being seen busy finished
    /// before the island noticed, so there's nothing new to read.
    @ObservationIgnored private var seenActive: Set<String> = []
    @ObservationIgnored private var lastSaved: Data?

    @ObservationIgnored private let reader: DesktopActivityReader
    @ObservationIgnored private let jobsRoot: URL
    @ObservationIgnored private var running = false
    @ObservationIgnored private var checkedAt: Date = .distantPast

    /// Cowork sessions older than this (and not waiting for the person) are left out.
    public static let coworkWindow: TimeInterval = 24 * 3600

    public init(jobsRoot: URL = BackgroundJobs.root, desktopBase: URL = DesktopActivityReader.base) {
        self.jobsRoot = jobsRoot
        reader = DesktopActivityReader(base: desktopBase)
    }

    /// Re-reads the sources that are switched on, at most every 5 seconds.
    public func refresh(jobs wantJobs: Bool, scheduled: Bool, cowork: Bool, now: Date = .now) {
        guard !running, now.timeIntervalSince(checkedAt) > 5 else { return }
        checkedAt = now
        running = true
        let reader = reader, root = jobsRoot
        Task.detached(priority: .utility) {
            let jobs = wantJobs ? BackgroundJobs.read(root: root) : []
            let snapshot = scheduled || cowork ? reader.read(tasks: scheduled, cowork: cowork) : DesktopSnapshot()
            await MainActor.run {
                self.running = false
                self.load(jobs: jobs, snapshot: snapshot)
            }
        }
    }

    /// Replaces everything at once; also how checks and demo screenshots fill the store.
    public func load(jobs: [BackgroundJob], snapshot: DesktopSnapshot, now: Date = .now) {
        if jobs != self.jobs { self.jobs = jobs }
        let tasks = snapshot.tasks.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if tasks != self.tasks { self.tasks = tasks }
        if snapshot.sessions != desktop { desktop = snapshot.sessions }
        var seen = seenAt
        let items = items(at: now)
        seenActive.formIntersection(items.map(\.key))
        for item in items {
            if !item.finished {
                seenActive.insert(item.key)
            } else if seen[item.key] == nil, !seenActive.contains(item.key) {
                seen[item.key] = item.finishedAt
            }
        }
        if seen != seenAt { seenAt = seen }
    }

    // MARK: Unread and the collapsed badge

    /// One job's state as the collapsed badge sees it.
    public struct Item: Sendable, Equatable {
        public let key: String
        public let finished: Bool
        public let finishedAt: Date
        public let needsYou: Bool
    }

    /// Background jobs, Cowork sessions and scheduled runs.
    public func items(at now: Date) -> [Item] {
        var result = jobs.map { job in
            Item(key: "job:\(job.id)", finished: job.state == .done || job.state == .stopped,
                 finishedAt: job.updatedAt ?? job.createdAt ?? .distantPast, needsYou: job.needsYou)
        }
        for s in coworkSessions(at: now) + scheduledRuns {
            let status = s.status(at: now)
            result.append(Item(key: (s.scheduledTaskId == nil ? "cowork:" : "run:") + s.id,
                               finished: status == .finished || status == .stopped,
                               finishedAt: s.lastActivityAt ?? s.createdAt ?? .distantPast, needsYou: status == .needsYou))
        }
        return result
    }

    public func isUnseen(_ item: Item) -> Bool {
        item.finished && (seenAt[item.key].map { $0 < item.finishedAt } ?? true)
    }

    /// The collapsed island's jobs badge: how many are running or blocked plus finished ones
    /// not yet read, whether any needs you, and how many are unread.
    public func badge(at now: Date) -> (count: Int, needsYou: Bool, unread: Int) {
        let items = items(at: now)
        let unread = items.filter(isUnseen).count
        let active = items.filter { !$0.finished }.count
        return (active + unread, items.contains(where: \.needsYou), unread)
    }

    /// The finished job that has waited longest to be read.
    public func oldestUnread(at now: Date) -> Item? {
        items(at: now).filter(isUnseen).min { $0.finishedAt < $1.finishedAt }
    }

    /// The person opened the job's row or jumped to it.
    public func markSeen(_ key: String, now: Date = .now) {
        seenAt[key] = now
    }

    public func save(to url: URL) {
        let week = Date.now.addingTimeInterval(-8 * 24 * 3600)
        let saved = Saved(seenAt: seenAt.filter { $0.value > week }, active: Array(seenActive).sorted())
        guard let data = try? JSONEncoder().encode(saved), data != lastSaved else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: url, options: .atomic)) != nil { lastSaved = data }
    }

    public func restore(from url: URL) {
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        lastSaved = data
        seenAt = saved.seenAt
        seenActive = Set(saved.active)
    }

    private struct Saved: Codable {
        var seenAt: [String: Date]
        var active: [String]
    }

    /// Cowork sessions, needing you first, then most recently active.
    public func coworkSessions(at now: Date = .now) -> [DesktopSession] {
        desktop.filter { s in
            s.source == .cowork && s.scheduledTaskId == nil
                && (s.needsInput || now.timeIntervalSince(s.lastActivityAt ?? s.createdAt ?? .distantPast) < Self.coworkWindow)
        }
        .sorted { Self.order($0, $1, now: now) }
    }

    /// Runs of scheduled tasks, newest first.
    public var scheduledRuns: [DesktopSession] {
        desktop.filter { $0.scheduledTaskId != nil }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    public func runs(of taskId: String) -> [DesktopSession] {
        scheduledRuns.filter { $0.scheduledTaskId == taskId }
    }

    public func task(_ id: String?) -> ScheduledTask? {
        id.flatMap { id in tasks.first { $0.id == id } }
    }

    public func jobs(of sessionId: String) -> [BackgroundJob] {
        jobs.filter { $0.belongs(to: sessionId) }
    }

    public func needsYou(at now: Date = .now) -> Bool {
        jobs.contains(where: \.needsYou) || desktop.contains { $0.status(at: now) == .needsYou }
    }

    static func rank(_ status: DesktopSession.Status) -> Int {
        switch status {
        case .needsYou: 0
        case .running: 1
        case .finished: 2
        case .stopped: 3
        }
    }

    static func order(_ a: DesktopSession, _ b: DesktopSession, now: Date) -> Bool {
        let ra = rank(a.status(at: now)), rb = rank(b.status(at: now))
        if ra != rb { return ra < rb }
        return (a.lastActivityAt ?? .distantPast) > (b.lastActivityAt ?? .distantPast)
    }
}
