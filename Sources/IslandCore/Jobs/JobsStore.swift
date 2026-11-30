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
    public func load(jobs: [BackgroundJob], snapshot: DesktopSnapshot) {
        if jobs != self.jobs { self.jobs = jobs }
        let tasks = snapshot.tasks.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if tasks != self.tasks { self.tasks = tasks }
        if snapshot.sessions != desktop { desktop = snapshot.sessions }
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
