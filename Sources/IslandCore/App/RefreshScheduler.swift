import Foundation

/// Where the island's file-derived state comes from; each is watched for changes.
public enum WatchedSource: String, CaseIterable, Hashable, Sendable {
    /// ~/.claude/projects: transcripts, subagents, costs.
    case projects
    /// ~/.claude/sessions: Claude Code's process records.
    case sessions
    /// ~/.claude/jobs: background agent jobs.
    case jobs
    /// Claude Desktop's sessions, scheduled tasks and query cache.
    case desktop
    /// ~/.mac-island: the plan limits the status line saves.
    case limits

    /// The folders watched, per source. Claude Desktop's query cache (chats, cloud tasks and
    /// their runs) is the IndexedDB blob folder, rewritten as a new blob each time, plus its
    /// LevelDB, whose log is written as the cache is committed.
    public static func roots(home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                             desktop: String = DesktopActivityReader.base.path) -> [WatchedSource: [String]] {
        [
            .projects: [home + "/.claude/projects"],
            .sessions: [home + "/.claude/sessions"],
            .jobs: [home + "/.claude/jobs"],
            .desktop: [desktop + "/claude-code-sessions", desktop + "/local-agent-mode-sessions",
                       desktop + "/IndexedDB/https_claude.ai_0.indexeddb.blob",
                       desktop + "/IndexedDB/https_claude.ai_0.indexeddb.leveldb"],
            .limits: [home + "/.mac-island"],
        ]
    }
}

/// Decides when the island reads files. Nothing is polled at a fast rate: file events mark
/// sources dirty, and a burst of them (a transcript streaming) is folded into one pass once it
/// has been quiet for `debounce`, or at the latest `maxDelay` after its first event, so a
/// steadily written file still shows within a second or two. A slow safety-net pass re-reads
/// everything every `safetyInterval`, for anything events can't see (time passing, a file
/// outside the watched folders). While the island animates (opening, closing, a swipe) nothing
/// runs: the pass waits until the animation is over.
public struct RefreshScheduler: Sendable {
    public var debounce: TimeInterval
    public var maxDelay: TimeInterval
    public var safetyInterval: TimeInterval

    public private(set) var dirty: Set<WatchedSource> = []
    /// Changed files, for the readers that can use them; nil once something changed without
    /// saying which files (then the readers look at everything).
    public private(set) var changedPaths: Set<String>? = []
    private var firstChangeAt: Date?
    private var lastChangeAt: Date?
    public private(set) var lastSafetyAt: Date

    public init(debounce: TimeInterval = 0.35, maxDelay: TimeInterval = 1.2, safetyInterval: TimeInterval = 60,
                now: Date = .now) {
        self.debounce = debounce
        self.maxDelay = maxDelay
        self.safetyInterval = safetyInterval
        // The first pass runs at once.
        lastSafetyAt = now.addingTimeInterval(-safetyInterval)
    }

    /// A file event (or a recheck asked for) at `now`.
    public mutating func noteChange(_ source: WatchedSource, paths: [String]? = nil, at now: Date) {
        dirty.insert(source)
        if let paths { changedPaths?.formUnion(paths) } else { changedPaths = nil }
        if firstChangeAt == nil { firstChangeAt = now }
        lastChangeAt = now
    }

    /// One pass's work.
    public struct Pass: Equatable, Sendable {
        public let sources: Set<WatchedSource>
        /// nil: read everything (the safety net, or a change that named no files).
        public let changedPaths: Set<String>?
        public let isSafety: Bool
    }

    /// The work due at `now`, if any, and clears it. `busy` (an animation in flight) defers it.
    public mutating func take(now: Date, busy: Bool) -> Pass? {
        guard !busy else { return nil }
        if now.timeIntervalSince(lastSafetyAt) >= safetyInterval {
            lastSafetyAt = now
            clear()
            return Pass(sources: Set(WatchedSource.allCases), changedPaths: nil, isSafety: true)
        }
        guard let first = firstChangeAt, let last = lastChangeAt,
              now.timeIntervalSince(last) >= debounce || now.timeIntervalSince(first) >= maxDelay
        else { return nil }
        let pass = Pass(sources: dirty, changedPaths: changedPaths, isSafety: false)
        clear()
        return pass
    }

    /// When `take` will next have something; never before `quietAt` (when the animation in
    /// flight ends).
    public func nextDue(quietAt: Date? = nil) -> Date {
        var due = lastSafetyAt.addingTimeInterval(safetyInterval)
        if let first = firstChangeAt, let last = lastChangeAt {
            due = min(due, last.addingTimeInterval(debounce), first.addingTimeInterval(maxDelay))
        }
        if let quietAt { due = max(due, quietAt) }
        return due
    }

    public var hasPendingChanges: Bool { firstChangeAt != nil }

    private mutating func clear() {
        dirty = []
        changedPaths = []
        firstChangeAt = nil
        lastChangeAt = nil
    }

    /// The source a changed file belongs to, given the watched roots; nil for files nothing reads
    /// (tool results and other files Claude Code keeps next to its transcripts).
    public static func source(of path: String, roots: [WatchedSource: [String]]) -> WatchedSource? {
        for (source, dirs) in roots {
            for dir in dirs where path == dir || path.hasPrefix(dir + "/") {
                if path == dir { return source }
                switch source {
                // Transcripts and subagent metadata only.
                case .projects: return path.hasSuffix(".jsonl") || path.hasSuffix(".meta.json") ? source : nil
                // Process records, not their keys.
                case .sessions: return path.hasSuffix(".json") ? source : nil
                // The socket and scripts live there too.
                case .limits: return path.hasSuffix("/limits.json") ? source : nil
                case .jobs: return source
                // Records, task lists and the cache; not LevelDB's own lock and log files.
                case .desktop:
                    let name = (path as NSString).lastPathComponent
                    return name == "LOCK" || name.hasPrefix("LOG") || name.hasPrefix("MANIFEST") ? nil : source
                }
            }
        }
        return nil
    }
}

/// Holds back main-thread work (results read in the background) while the island animates, so
/// the animation's frames aren't spent re-rendering for new data; it runs, in order, once the
/// animation is over.
@MainActor
public final class MainGate {
    /// Whether to hold work back right now.
    public var isBlocked: () -> Bool
    /// Asked to come back later while blocked; replaced in checks.
    public var retry: (@escaping @MainActor () -> Void) -> Void = { work in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { MainActor.assumeIsolated { work() } }
    }
    private var queue: [@MainActor () -> Void] = []
    private var retrying = false

    public init(isBlocked: @escaping () -> Bool = { false }) {
        self.isBlocked = isBlocked
    }

    public var pending: Int { queue.count }

    /// Runs `work` now, or after the animation when one is in flight.
    public func run(_ work: @escaping @MainActor () -> Void) {
        guard isBlocked() || !queue.isEmpty else { return work() }
        queue.append(work)
        scheduleRetry()
    }

    /// Runs what was held back if nothing animates any more.
    public func flush() {
        guard !isBlocked() else { return scheduleRetry() }
        let work = queue
        queue = []
        for item in work { item() }
    }

    private func scheduleRetry() {
        guard !retrying, !queue.isEmpty else { return }
        retrying = true
        retry { [weak self] in
            guard let self else { return }
            self.retrying = false
            self.flush()
        }
    }
}

/// Whether an open, close or peek animation is still in flight.
public enum TransitionClock {
    public static func isAnimating(until end: Date, now: Date) -> Bool { now < end }
}

/// Frame timing of one animation, from the display's frame callbacks: how many frames it got and
/// the longest gap between two, which is what a stutter is.
public struct FrameStats: Sendable, Equatable {
    public private(set) var frames = 0
    public private(set) var longestGap: TimeInterval = 0
    /// Frames that came more than 1.5 refresh intervals after the one before.
    public private(set) var hitches = 0
    private var last: TimeInterval?
    public let interval: TimeInterval

    /// `interval`: the display's refresh interval (1/120 s on ProMotion).
    public init(interval: TimeInterval) {
        self.interval = interval
    }

    public mutating func frame(at time: TimeInterval) {
        if let last {
            let gap = time - last
            longestGap = max(longestGap, gap)
            if gap > interval * 1.5 { hitches += 1 }
        }
        last = time
        frames += 1
    }

    /// Frames per second over the span recorded.
    public func fps(over span: TimeInterval) -> Double { span > 0 ? Double(frames) / span : 0 }
}
