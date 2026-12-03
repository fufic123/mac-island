import Foundation
import Observation
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "jobs")

/// Claude work beyond the Code sessions: background agent jobs (shown in the tree), scheduled
/// tasks from Claude Desktop, Cowork and Claude Code with their runs (the recurring ones are
/// "jobs"), and Cowork sessions. Read from files on this Mac off the main thread, every few
/// seconds; nothing here needs a permission prompt.
@MainActor
@Observable
public final class JobsStore {
    public private(set) var jobs: [BackgroundJob] = []
    public private(set) var tasks: [ScheduledTask] = []
    /// Cowork sessions and scheduled runs.
    public private(set) var desktop: [DesktopSession] = []
    /// Regular chats in Claude Desktop, freshest first.
    public private(set) var chats: [DesktopChat] = []

    /// When the person last looked at each item ("job:<id>", "cowork:<id>", "run:<id>", "chat:<id>"), like
    /// AgentSession.seenAt: a job that finished after that is unread.
    public private(set) var seenAt: [String: Date] = [:]
    /// Runs not finished at the last load: one finished since has just reported.
    @ObservationIgnored private var unfinished: Set<String> = []
    /// Runs the last load found, so one that turns up finished later (a cloud run, a record
    /// Desktop wrote only once done) is noticed as new.
    @ObservationIgnored private var known: Set<String>?
    /// Read marks restored from a version before 0.3.29, which marked every run it first found
    /// finished as read at its finish time; the first load takes back those on recent runs.
    @ObservationIgnored private var legacyMarks = false
    /// Called after a load with the runs that just finished and haven't been read (a report
    /// arrived), oldest first. Runs found at launch never report; they're only unread.
    @ObservationIgnored public var onReport: (([Item]) -> Void)?
    @ObservationIgnored private var lastSaved: Data?
    /// Background jobs, chats and Cowork sessions removed from the island by hand ("job:<id>",
    /// "chat:<id>", "cowork:<id>"), with when. One comes back once it does something new.
    public private(set) var dismissed: [String: Date] = [:]
    /// Keys of everything the last load found, removed or not, so a removal is kept while its
    /// item is still around.
    @ObservationIgnored private var present: Set<String> = []
    @ObservationIgnored private var hasLoaded = false
    /// What the last load knew of each chat, to notice a prompt going in and a reply arriving.
    @ObservationIgnored private var chatMemory: [String: ChatMemory] = [:]
    private struct ChatMemory {
        var leafId: String?
        var settledAt: Date?
        var pendingSince: Date?
        var running: Bool
    }
    /// Chats whose reply settled between two loads without ever being seen replying (a short
    /// reply Desktop cached only once done), with when that was noticed. They show as replying
    /// for a moment, so the reply is seen arriving.
    public private(set) var chatArrivals: [String: Date] = [:]
    public static let chatArrivalFlash: TimeInterval = 4

    @ObservationIgnored private let reader: DesktopActivityReader
    @ObservationIgnored private let chatReader: DesktopChatReader
    @ObservationIgnored private let crons: ClaudeCodeCronReader
    @ObservationIgnored private let jobsRoot: URL
    @ObservationIgnored private let desktopBase: URL
    @ObservationIgnored private let transcriptsRoot: URL
    /// Claude's final message per run, read from the run's transcript, keyed by `responseKey`.
    public private(set) var responses: [String: String] = [:]
    @ObservationIgnored private var fetchingResponses: Set<String> = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var checkedAt: Date = .distantPast
    /// A hook reported crons: the jobs should be read again soon.
    @ObservationIgnored public var onSourcesChanged: (() -> Void)?

    /// Cowork sessions older than this (and not waiting for the person) are left out.
    public static let coworkWindow: TimeInterval = 24 * 3600

    public init(jobsRoot: URL = BackgroundJobs.root, desktopBase: URL = DesktopActivityReader.base,
                cronConfig: URL = ClaudeCodeCronReader.config, transcriptsRoot: URL = TranscriptScanner.root,
                chatsRoot: URL = DesktopChatReader.blobRoot, reportedCrons: ReportedCrons = ReportedCrons()) {
        self.jobsRoot = jobsRoot
        self.desktopBase = desktopBase
        self.transcriptsRoot = transcriptsRoot
        reader = DesktopActivityReader(base: desktopBase)
        chatReader = DesktopChatReader(root: chatsRoot)
        crons = ClaudeCodeCronReader(config: cronConfig, reported: reportedCrons)
    }

    /// Loads the crons the hook reported earlier and keeps saving new reports there.
    public func restoreReportedCrons(from url: URL) {
        crons.reported.restore(from: url)
    }

    /// A project's crons as the hook read them (see `ReportedCrons`); a change shows at the next refresh.
    public func report(_ scheduledTasks: ScheduledTasksReport) {
        if crons.reported.apply(scheduledTasks) { checkedAt = .distantPast; onSourcesChanged?() }
    }

    /// Results read in the background are folded in through this, so they wait while the island
    /// animates (see MainGate).
    @ObservationIgnored public var gate = MainGate()
    @ObservationIgnored private var again: (() -> Void)?

    /// Re-reads the sources that are switched on: background agent jobs, the scheduled tasks of
    /// each source, Cowork's own sessions and Claude Desktop's chats. Called when their files
    /// change (and on the slow safety-net pass); unchanged files aren't parsed again.
    public func refresh(backgroundJobs: Bool, scheduled: Set<DesktopSource>, cowork: Bool, chats: Bool = false, now: Date = .now) {
        guard !running else {
            again = { [weak self] in
                self?.refresh(backgroundJobs: backgroundJobs, scheduled: scheduled, cowork: cowork, chats: chats)
            }
            return
        }
        checkedAt = now
        running = true
        let reader = reader, chatReader = chatReader, crons = crons, root = jobsRoot, base = desktopBase
        Task.detached(priority: .utility) {
            let read = Self.read(reader: reader, chatReader: chatReader, crons: crons, jobsRoot: root, desktopBase: base,
                                 backgroundJobs: backgroundJobs, scheduled: scheduled, cowork: cowork, chats: chats, now: .now)
            await MainActor.run {
                self.gate.run {
                    self.running = false
                    self.note(blocked: read.blocked)
                    self.note(counts: read.counts)
                    self.load(jobs: read.jobs, snapshot: read.snapshot)
                    if let again = self.again {
                        self.again = nil
                        again()
                    }
                }
            }
        }
    }

    /// Reads every switched-on source on the calling thread, for the list dump.
    public func refreshNow(backgroundJobs: Bool, scheduled: Set<DesktopSource>, cowork: Bool, chats: Bool, now: Date = .now) {
        let read = Self.read(reader: reader, chatReader: chatReader, crons: crons, jobsRoot: jobsRoot, desktopBase: desktopBase,
                             backgroundJobs: backgroundJobs, scheduled: scheduled, cowork: cowork, chats: chats, now: now)
        note(blocked: read.blocked)
        note(counts: read.counts)
        load(jobs: read.jobs, snapshot: read.snapshot, now: now)
    }

    private nonisolated static func read(reader: DesktopActivityReader, chatReader: DesktopChatReader, crons: ClaudeCodeCronReader,
                                         jobsRoot: URL, desktopBase: URL, backgroundJobs: Bool, scheduled: Set<DesktopSource>,
                                         cowork: Bool, chats: Bool, now: Date) -> (jobs: [BackgroundJob], snapshot: DesktopSnapshot, blocked: URL?, counts: String) {
        let jobs = backgroundJobs ? BackgroundJobs.read(root: jobsRoot) : []
        var counts = ["bg=\(backgroundJobs ? String(jobs.count) : "off")"]
        let desktop = scheduled.subtracting([.cli])
        var snapshot = !desktop.isEmpty || cowork ? reader.read(tasks: desktop, cowork: cowork) : DesktopSnapshot()
        counts.append("desktop-files=\(snapshot.tasks.count)t/\(snapshot.sessions.count)s")
        // Runs known only from their job: a cloud task's (claude.ai runs it; Desktop's cache keeps
        // its last run time) and a Claude Code cron's (it fires in a session).
        var fromJobs: [ScheduledTask] = []
        // Desktop's query cache: its chats, and the scheduled tasks that run in the cloud, which
        // it keeps nowhere else. Those come after the local files', so a task in both shows once.
        if chats || !desktop.isEmpty {
            let cache = chatReader.readCache()
            if chats { snapshot.chats = cache.chats }
            let cloud = cache.tasks.filter { desktop.contains($0.source) }
            snapshot.tasks += cloud
            snapshot.sessions += cache.runs.filter { desktop.contains($0.source) }
            fromJobs += cloud.filter(\.isCloud)
            counts.append("cache=\(cloud.count)t/\(cache.runs.count)r/\(cache.chats.count)c")
        }
        if scheduled.contains(.cli) {
            let cli = crons.read()
            snapshot.tasks += cli
            fromJobs += cli
            counts.append("cli=\(cli.count)")
        }
        // `now` (the checks' clock) only decides which slots have gone by.
        let derived = JobRuns.runs(of: fromJobs, recorded: snapshot.sessions, now: now)
        snapshot.sessions += derived
        counts.append("derived-runs=\(derived.count)")
        let blocked = !desktop.isEmpty || cowork || chats ? DesktopAccess.blocked(desktopBase) : nil
        return (jobs, snapshot, blocked, counts.joined(separator: " "))
    }

    /// A folder Claude Desktop keeps its records in that macOS wouldn't let the island read, so
    /// its jobs can't show; the Jobs page says so instead of staying empty.
    public private(set) var blockedFolder: URL?

    /// Items per source at the last read, logged when they change (one line, not every pass).
    @ObservationIgnored public private(set) var sourceCounts = ""

    private func note(counts: String) {
        guard counts != sourceCounts else { return }
        sourceCounts = counts
        log.debug("sources: \(counts, privacy: .public)")
    }

    private func note(blocked: URL?) {
        guard blocked != blockedFolder else { return }
        if let blocked { log.error("can't read \(blocked.path, privacy: .public): permission denied") }
        blockedFolder = blocked
    }

    /// Replaces everything at once; also how checks and demo screenshots fill the store.
    public func load(jobs: [BackgroundJob], snapshot: DesktopSnapshot, now: Date = .now) {
        var dismissed = self.dismissed
        var present: Set<String> = []
        // Removed ones stay out until they do something after the removal.
        func shows(_ key: String, activity: Date) -> Bool {
            present.insert(key)
            guard let at = dismissed[key] else { return true }
            guard activity > at else { return false }
            dismissed[key] = nil
            return true
        }
        // Every source read once more can't list a thing twice (see IslandLists).
        var ids = Set<String>()
        let jobs = jobs.filter { ids.insert($0.id).inserted && shows("job:" + $0.id, activity: $0.lastActivityAt) }
        var snapshot = snapshot.unique()
        snapshot.chats = noteChatTurns(snapshot.chats, now: now)
        snapshot.chats = snapshot.chats.filter { shows("chat:" + $0.id, activity: $0.lastTurnAt) }
        for s in snapshot.sessions where s.source == .cowork && s.scheduledTaskId == nil {
            _ = shows("cowork:" + s.id, activity: Self.activity(s))
        }
        // A removed run stays out for good (it's history); its removal is kept while it's around.
        for s in snapshot.sessions where s.scheduledTaskId != nil { present.insert("run:" + s.id) }
        self.present = present
        hasLoaded = true
        if dismissed != self.dismissed { self.dismissed = dismissed }
        if jobs != self.jobs { self.jobs = jobs }
        let tasks = snapshot.tasks.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if tasks != self.tasks { self.tasks = tasks }
        if snapshot.sessions != desktop { desktop = snapshot.sessions }
        if snapshot.chats != chats {
            if snapshot.chats.count != chats.count {
                log.info("desktop chats: \(snapshot.chats.count, privacy: .public)")
            }
            chats = snapshot.chats
        }
        let items = items(at: now)
        let seen = Self.settleReads(items, seenAt: seenAt, legacy: legacyMarks, now: now)
        legacyMarks = false
        if seen != seenAt { seenAt = seen }
        // A report arrives when a run finishes while watched, or turns up finished and recent
        // after the first load (a cloud run, a record written only once done).
        let reported = items.filter { item in
            guard item.finished, isUnseen(item) else { return false }
            if unfinished.contains(item.key) { return true }
            guard let known, !known.contains(item.key) else { return false }
            return now.timeIntervalSince(item.finishedAt) < Self.arrivalWindow
        }
        unfinished = Set(items.filter { !$0.finished }.map(\.key))
        known = Set(items.map(\.key))
        if !reported.isEmpty { onReport?(reported.sorted { $0.finishedAt < $1.finishedAt }) }
    }

    // MARK: Unread and the collapsed clock

    /// A finished run nobody has read stays an unread report this long: found at launch, on a
    /// fresh install, or after an upgrade, the last day's runs light the clock; older ones are
    /// marked read the first time they're seen.
    public static let reportWindow: TimeInterval = 24 * 3600
    /// A run that turns up already finished opens the island by itself only if it's this fresh
    /// (not when a switched-on source brings a day's runs at once).
    public static let arrivalWindow: TimeInterval = 3600

    /// The read marks after a load: runs past `reportWindow` that were never read are marked
    /// read; recent ones stay unread until opened. With marks from before 0.3.29 (`legacy`), a
    /// mark at exactly a recent run's finish time was the old version marking it read unseen,
    /// and is taken back.
    public static func settleReads(_ items: [Item], seenAt: [String: Date], legacy: Bool, now: Date) -> [String: Date] {
        var seen = seenAt
        for item in items where item.finished {
            let recent = now.timeIntervalSince(item.finishedAt) < reportWindow
            if legacy, recent, let at = seen[item.key], abs(at.timeIntervalSince(item.finishedAt)) < 0.001 {
                seen[item.key] = nil
            }
            if seen[item.key] == nil, !recent { seen[item.key] = item.finishedAt }
        }
        return seen
    }

    /// One job's state as the collapsed clock sees it.
    public struct Item: Sendable, Equatable {
        public let key: String
        public let finished: Bool
        public let finishedAt: Date
        public let needsYou: Bool

        public init(key: String, finished: Bool, finishedAt: Date, needsYou: Bool) {
            self.key = key
            self.finished = finished
            self.finishedAt = finishedAt
            self.needsYou = needsYou
        }
    }

    /// Runs of recurring scheduled tasks: the only things the collapsed jobs clock counts.
    /// Background agent jobs, Cowork sessions and one-off tasks aren't jobs.
    public func items(at now: Date) -> [Item] {
        recurringRuns.map { s in
            let status = s.status(at: now)
            return Item(key: "run:" + s.id, finished: status == .finished || status == .stopped,
                        finishedAt: s.lastActivityAt ?? s.createdAt ?? .distantPast, needsYou: status == .needsYou)
        }
    }

    public func isUnseen(_ item: Item) -> Bool {
        item.finished && (seenAt[item.key].map { $0 < item.finishedAt } ?? true)
    }

    /// The collapsed island's jobs clock: how many recurring jobs there are, whether a run needs
    /// you, how many finished runs haven't been opened (the clock blinks), and whether a run is
    /// under way.
    public func badge(at now: Date) -> (count: Int, needsYou: Bool, unread: Int, running: Bool) {
        let items = items(at: now)
        return (recurringTasks.count, items.contains(where: \.needsYou), items.filter(isUnseen).count,
                items.contains { !$0.finished && !$0.needsYou })
    }

    /// The collapsed clock's light, most urgent first: a run waiting for you, then an unread
    /// response, then a run under way; nil without recurring jobs.
    public func light(at now: Date) -> JobsLight? {
        let badge = badge(at: now)
        return JobsLight(count: badge.count, needsYou: badge.needsYou, unread: badge.unread, running: badge.running)
    }

    /// The finished job that has waited longest to be read.
    public func oldestUnread(at now: Date) -> Item? {
        items(at: now).filter(isUnseen).min { $0.finishedAt < $1.finishedAt }
    }

    /// The finished run that has waited longest to be read.
    public func oldestUnreadRun(at now: Date) -> DesktopSession? {
        guard let key = oldestUnread(at: now)?.key else { return nil }
        return run(String(key.dropFirst("run:".count)))
    }

    public func run(_ id: String?) -> DesktopSession? {
        id.flatMap { id in desktop.first { $0.id == id } }
    }

    // MARK: Responses

    /// A run's response is cached per turn: a later turn of the same run reads it afresh.
    private func responseKey(_ run: DesktopSession) -> String {
        "\(run.id)@\((run.lastActivityAt ?? .distantPast).timeIntervalSince1970)"
    }

    /// What Claude said at the end of the run: its own final message when the record carries it
    /// or its transcript has been read, else Claude Desktop's wrap-up or summary of the turn.
    public func response(for run: DesktopSession) -> String? {
        run.response ?? responses[responseKey(run)] ?? run.wrapUp ?? run.summary
    }

    /// Reads the run's final message from its transcript (~/.claude/projects) off the main
    /// thread, once per turn; `response(for:)` has it after.
    public func fetchResponse(for run: DesktopSession) {
        guard run.response == nil, let cli = run.cliSessionId else { return }
        let key = responseKey(run)
        guard responses[key] == nil, !fetchingResponses.contains(key) else { return }
        fetchingResponses.insert(key)
        let root = transcriptsRoot
        Task.detached(priority: .userInitiated) {
            let text = TranscriptScanner.lastMessage(sessionId: cli, root: root)
            await MainActor.run {
                self.fetchingResponses.remove(key)
                if let text, !text.isEmpty { self.responses[key] = text }
            }
        }
    }

    /// Reads it on the calling thread; for checks.
    public func fetchResponseNow(for run: DesktopSession) {
        guard run.response == nil, let cli = run.cliSessionId,
              let text = TranscriptScanner.lastMessage(sessionId: cli, root: transcriptsRoot) else { return }
        responses[responseKey(run)] = text
    }

    // MARK: Removing

    /// Removes a background job, chat, Cowork session or a job's finished run ("job:<id>",
    /// "chat:<id>", "cowork:<id>", "run:<id>") from the island until it does something new. A
    /// run removed unread counts as read.
    public func dismiss(_ key: String, now: Date = .now) {
        dismissed[key] = now
        if key.hasPrefix("run:") { markSeen(key, now: now) }
        jobs.removeAll { "job:" + $0.id == key }
        chats.removeAll { "chat:" + $0.id == key }
    }

    /// Removed by hand, with nothing new since.
    public func isDismissed(_ key: String, activity: Date) -> Bool {
        dismissed[key].map { activity <= $0 } ?? false
    }

    private func isDismissed(cowork s: DesktopSession) -> Bool {
        isDismissed("cowork:" + s.id, activity: Self.activity(s))
    }

    private static func activity(_ s: DesktopSession) -> Date {
        s.lastActivityAt ?? s.createdAt ?? .distantPast
    }

    /// The person opened the job's row or jumped to it.
    public func markSeen(_ key: String, now: Date = .now) {
        seenAt[key] = now
    }

    public func save(to url: URL, now: Date = .now) {
        let week = now.addingTimeInterval(-8 * 24 * 3600)
        // A removal is kept while its item is still around (a job blocked for weeks can be
        // restored by Claude Code at any time), and a week after it's gone.
        let removed = hasLoaded ? dismissed.filter { $0.value > week || present.contains($0.key) } : dismissed
        let saved = Saved(seenAt: seenAt.filter { $0.value > week }, active: [], dismissed: removed, version: Saved.current)
        guard let data = try? JSONEncoder().encode(saved), data != lastSaved else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: url, options: .atomic)) != nil { lastSaved = data }
    }

    public func restore(from url: URL) {
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        lastSaved = data
        seenAt = saved.seenAt
        legacyMarks = (saved.version ?? 1) < Saved.current
        dismissed = saved.dismissed ?? [:]
    }

    private struct Saved: Codable {
        /// 2: read marks are only ever set by the person or for runs past `reportWindow`.
        static let current = 2
        var seenAt: [String: Date]
        /// Kept for older versions reading this file; unused since version 2.
        var active: [String]
        var dismissed: [String: Date]?
        var version: Int?
    }

    /// Cowork sessions, needing you first, then in start order.
    public func coworkSessions(at now: Date = .now) -> [DesktopSession] {
        desktop.filter { s in
            s.source == .cowork && s.scheduledTaskId == nil && !isDismissed(cowork: s)
                && (s.needsInput || now.timeIntervalSince(s.lastActivityAt ?? s.createdAt ?? .distantPast) < Self.coworkWindow)
        }
        .sorted { Self.order($0, $1, now: now) }
    }

    /// Runs of scheduled tasks, newest first by when they started; their activity never moves them.
    public var scheduledRuns: [DesktopSession] {
        desktop.filter { $0.scheduledTaskId != nil }
            .sorted { a, b in
                let x = a.createdAt ?? .distantPast, y = b.createdAt ?? .distantPast
                return x != y ? x > y : a.id < b.id
            }
    }

    /// Jobs: the scheduled tasks that repeat, from every source.
    public var recurringTasks: [ScheduledTask] { tasks.filter(\.isRecurring) }

    /// Runs of the recurring tasks, newest first.
    public var recurringRuns: [DesktopSession] {
        let ids = Set(recurringTasks.map(\.id))
        return scheduledRuns.filter { $0.scheduledTaskId.map(ids.contains) ?? false }
    }

    /// The Jobs page's lists, top to bottom: what waits for the person, today's runs (unread
    /// first), what runs now, earlier runs (unread first), then what's due. Runs keep their start
    /// order (newest first) within each part, so a run moves only when its status or the day
    /// puts it in another section. A run removed by hand is left out.
    public func page(at now: Date, calendar: Calendar = .current) -> JobsPage {
        let runs = recurringRuns.filter { !isDismissed("run:" + $0.id, activity: Self.activity($0)) }
        let unreadKeys = Set(items(at: now).filter(isUnseen).map(\.key))
        func isUnread(_ run: DesktopSession) -> Bool { unreadKeys.contains("run:" + run.id) }
        var page = JobsPage()
        page.waiting = runs.filter { $0.status(at: now) == .needsYou }
        let done = runs.filter { $0.status(at: now) == .finished || $0.status(at: now) == .stopped }
        page.unread = done.filter(isUnread)
        page.running = runs.filter { $0.status(at: now) == .running }
        let tasks = recurringTasks
        // Soonest first; ties (and jobs with nothing due) by name, as `tasks` is sorted.
        page.upcoming = tasks.filter(\.enabled).enumerated()
            .sorted { a, b in
                let x = a.element.nextRun(after: now) ?? .distantFuture, y = b.element.nextRun(after: now) ?? .distantFuture
                return x != y ? x < y : a.offset < b.offset
            }
            .map(\.element)
        page.paused = tasks.filter { !$0.enabled }
        // One line per job, its latest run already read.
        let read = done.filter { !isUnread($0) }
        page.recent = Self.latestPerJob(read, limit: .max)
        // Today: every run that started today, unread first. Earlier: unread first, then the
        // latest read run of each job that didn't run today.
        let isToday: (DesktopSession) -> Bool = { calendar.isDate($0.createdAt ?? now, inSameDayAs: now) }
        let readToday = read.filter(isToday)
        page.today = page.unread.filter(isToday) + readToday
        let ranToday = Set(readToday.compactMap(\.scheduledTaskId))
        page.earlier = page.unread.filter { !isToday($0) }
            + Self.latestPerJob(read.filter { !isToday($0) && !($0.scheduledTaskId.map(ranToday.contains) ?? false) }, limit: .max)
        return page
    }

    /// The newest run of each job, newest first, at most `limit` of them: a job that ran three
    /// times shows once. `runs` come newest first; a run without a job counts on its own.
    public static func latestPerJob(_ runs: [DesktopSession], limit: Int) -> [DesktopSession] {
        var seen = Set<String>()
        var result: [DesktopSession] = []
        for run in runs where result.count < limit {
            if seen.insert(run.scheduledTaskId ?? "run:" + run.id).inserted { result.append(run) }
        }
        return result
    }

    /// One day of the week strip, opened: the jobs' runs that started that day, slots their
    /// schedule skipped, and the runs still to come that day (none once it's over).
    public func day(_ date: Date, now: Date, calendar: Calendar = .current) -> JobsDay {
        JobsDay(tasks: recurringTasks, runs: recurringRuns, date: date, now: now, calendar: calendar)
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

    /// The jobs hanging off this session among the listed ones. A job names two sessions (the one
    /// it came from and the one it resumes); with both listed it hangs off the first only.
    public func jobs(of sessionId: String, listed: Set<String>) -> [BackgroundJob] {
        jobs.filter { $0.owner(among: listed) == sessionId }
    }

    public func needsYou(at now: Date = .now) -> Bool {
        jobs.contains(where: \.needsYou)
            || desktop.contains { $0.status(at: now) == .needsYou && !($0.source == .cowork && isDismissed(cowork: $0)) }
            || chats.contains { $0.status(at: now) == .needsYou }
    }

    // MARK: Chats

    /// Compares the chats with the last load: a new message with no reply settled since is a
    /// prompt in flight; a reply settled without the chat ever showing as replying flashes.
    private func noteChatTurns(_ chats: [DesktopChat], now: Date) -> [DesktopChat] {
        var arrivals = chatArrivals.filter { now.timeIntervalSince($0.value) < Self.chatArrivalFlash }
        var memory: [String: ChatMemory] = [:]
        let result = chats.map { chat in
            var chat = chat
            if let before = chatMemory[chat.id] {
                if (chat.settledAt ?? .distantPast) > (before.settledAt ?? .distantPast) {
                    if !before.running { arrivals[chat.id] = now }
                } else if let leaf = chat.leafId, before.leafId.map({ $0 != leaf }) ?? false {
                    chat.pendingSince = now
                } else {
                    chat.pendingSince = before.pendingSince
                }
            }
            memory[chat.id] = ChatMemory(leafId: chat.leafId, settledAt: chat.settledAt, pendingSince: chat.pendingSince,
                                         running: chat.status(at: now) == .running)
            return chat
        }
        chatMemory = memory
        if arrivals != chatArrivals { chatArrivals = arrivals }
        return result
    }

    /// The chat's status as the island shows it: a reply that arrived unseen reads as replying
    /// for a moment first.
    public func chatStatus(_ chat: DesktopChat, at now: Date = .now) -> DesktopChat.Status {
        let status = chat.status(at: now)
        guard status == .finished, let at = chatArrivals[chat.id], now.timeIntervalSince(at) < Self.chatArrivalFlash
        else { return status }
        return .running
    }

    /// A finished reply stays unread in the island this long at most.
    public static let chatUnreadWindow: TimeInterval = 12 * 3600

    /// A reply finished that the person hasn't read, in Claude or by opening it from the island.
    public func isUnread(_ chat: DesktopChat, at now: Date = .now) -> Bool {
        guard chatStatus(chat, at: now) == .finished, chat.unreadInClaude, let settled = chat.settledAt,
              now.timeIntervalSince(settled) < Self.chatUnreadWindow else { return false }
        return seenAt["chat:" + chat.id].map { $0 < settled } ?? true
    }

    /// Chats waiting for you first, then those generating, then unread replies, then the rest,
    /// in start order within each (see ListOrder).
    public func chatList(at now: Date = .now) -> [DesktopChat] {
        chats.sorted { a, b in
            let ra = chatRank(a, at: now), rb = chatRank(b, at: now)
            return ra != rb ? ra < rb : ListOrder.started(a.createdAt ?? .distantPast, a.id, before: b.createdAt ?? .distantPast, b.id)
        }
    }

    public func chatRank(_ chat: DesktopChat, at now: Date) -> Int {
        switch chatStatus(chat, at: now) {
        case .needsYou: 0
        case .running: 1
        case .finished: isUnread(chat, at: now) ? 2 : 3
        }
    }

    static func rank(_ status: DesktopSession.Status) -> Int {
        switch status {
        case .needsYou: 0
        case .running: 1
        case .finished: 2
        case .stopped: 3
        }
    }

    /// By status, then in start order (see ListOrder): new activity doesn't move a row.
    static func order(_ a: DesktopSession, _ b: DesktopSession, now: Date) -> Bool {
        let ra = rank(a.status(at: now)), rb = rank(b.status(at: now))
        if ra != rb { return ra < rb }
        return ListOrder.started(a.createdAt ?? a.lastActivityAt ?? .distantPast, a.id,
                                 before: b.createdAt ?? b.lastActivityAt ?? .distantPast, b.id)
    }
}

/// What the collapsed jobs clock says, one state at a time. Its colours match the Jobs page's
/// sections: Action required (amber), Unread (amethyst), Running now (emerald).
public enum JobsLight: Sendable, Equatable {
    case needsYou, unread, running, idle

    /// Needs you beats unread, which beats running; nil when there are no recurring jobs.
    public init?(count: Int, needsYou: Bool, unread: Int, running: Bool) {
        guard count > 0 else { return nil }
        if needsYou { self = .needsYou } else if unread > 0 { self = .unread } else if running { self = .running } else { self = .idle }
    }
}

/// The Jobs page's sections, top to bottom.
public struct JobsPage: Sendable, Equatable {
    /// Runs waiting for the person (Action required), newest first.
    public var waiting: [DesktopSession] = []
    /// Finished runs not opened yet, newest first.
    public var unread: [DesktopSession] = []
    /// Runs under way, newest first.
    public var running: [DesktopSession] = []
    /// Jobs due next, soonest first.
    public var upcoming: [ScheduledTask] = []
    /// Paused jobs, listed after the upcoming ones.
    public var paused: [ScheduledTask] = []
    /// The latest read run of each job, newest first.
    public var recent: [DesktopSession] = []
    /// Runs that started today, finished or stopped: unread first, then the rest, newest first.
    public var today: [DesktopSession] = []
    /// Runs from before today: unread first, then the latest read run of each job that didn't
    /// run today, newest first.
    public var earlier: [DesktopSession] = []

    /// The sections as the page lists them, top to bottom, with what's in each.
    public var sections: [(title: String, count: Int)] {
        [("Action required", waiting.count), ("Today", today.count), ("Running now", running.count),
         ("Earlier", earlier.count), ("Upcoming", upcoming.count + paused.count)]
    }

    public init() {}
}

/// What happened and what's due on one day, for the Jobs page's day view.
public struct JobsDay: Sendable, Equatable {
    /// A job's slot at a time: skipped, or still to come.
    public struct Slot: Sendable, Equatable, Hashable {
        public let taskId: String
        public let at: Date
        public init(taskId: String, at: Date) {
            self.taskId = taskId
            self.at = at
        }
    }

    /// Runs that started that day, earliest first.
    public var runs: [DesktopSession] = []
    public var skipped: [Slot] = []
    /// Runs still to come that day, earliest first.
    public var upcoming: [Slot] = []

    public init() {}

    /// The day `date` falls on: `runs` that started then, the `tasks`' skipped slots, and their
    /// runs still to come that day (none once it's over).
    public init(tasks: [ScheduledTask], runs: [DesktopSession], date: Date, now: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        self.runs = runs.filter { run in
            guard let at = run.createdAt else { return false }
            return at >= start && at < end
        }
        .sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
        skipped = tasks.flatMap { task in
            task.skips.filter { $0 >= start && $0 < end }.map { Slot(taskId: task.id, at: $0) }
        }
        .sorted { $0.at < $1.at }
        upcoming = tasks.flatMap { task in
            task.runs(after: max(now, start), until: end, calendar: calendar)
                .filter { $0 < end }
                .map { Slot(taskId: task.id, at: $0) }
        }
        .sorted { $0.at < $1.at }
    }

    public var isEmpty: Bool { runs.isEmpty && skipped.isEmpty && upcoming.isEmpty }
}

/// When a job's report opens the island by itself, and which one.
public enum ReportOpening {
    /// Of the runs that reported in one load (oldest first), the newest opens.
    public static func runToOpen(_ reported: [JobsStore.Item]) -> String? {
        reported.last.map { String($0.key.dropFirst("run:".count)) }
    }

    /// A report opens by itself only when the setting allows and nothing more urgent is on show:
    /// the island isn't open, no one waits for the person (a session's question or permission, a
    /// decision held for the island, an amber peek) and no first-run screen is up.
    public static func canOpen(enabled: Bool, islandOpen: Bool, sessionNeedsYou: Bool, pendingDecisions: Bool,
                               urgentPeek: Bool, onboardingShowing: Bool) -> Bool {
        enabled && !islandOpen && !sessionNeedsYou && !pendingDecisions && !urgentPeek && !onboardingShowing
    }

    /// Opening the collapsed island goes straight to an unread report only when the clock is
    /// lit for one and no one waits for the person.
    public static func opensResponse(light: JobsLight?, sessionNeedsYou: Bool, pendingDecisions: Bool, onboardingShowing: Bool) -> Bool {
        light == .unread && !sessionNeedsYou && !pendingDecisions && !onboardingShowing
    }
}

/// Whether macOS keeps the island out of Claude Desktop's folders.
public enum DesktopAccess {
    /// The first of Claude Desktop's folders the island has but can't list (a privacy setting or
    /// a managed Mac's policy); nil when every one that exists reads.
    public static func blocked(_ base: URL) -> URL? {
        let folders = [base, base.appendingPathComponent("claude-code-sessions"),
                       base.appendingPathComponent("local-agent-mode-sessions"),
                       base.appendingPathComponent("IndexedDB")]
        for folder in folders where FileManager.default.fileExists(atPath: folder.path) {
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            } catch {
                if denied(error) { return folder }
            }
        }
        return nil
    }

    static func denied(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EPERM) || ns.code == Int(EACCES) { return true }
        return (ns.userInfo[NSUnderlyingErrorKey] as? Error).map(denied) ?? false
    }
}
