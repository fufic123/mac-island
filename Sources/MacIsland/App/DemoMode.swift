import Foundation
import IslandCore

/// A live island filled with made-up work, to try the UI by hand: `MacIsland --demo` (or
/// MAC_ISLAND_DEMO=1). Off by default. Nothing real is read or written: no hooks, no saved
/// sessions, no jobs folders, no Claude Desktop or Claude Code files, no update checks.
///
/// Every `cycle` seconds a run of a recurring job starts, now and then waits for you, and then
/// finishes with a made-up response, unread, so the collapsed island's clock goes through its
/// states (blinking while a response is unread) and opening the island shows that response.
@MainActor
final class DemoMode {
    static let isOn: Bool = CommandLine.arguments.contains("--demo")
        || ProcessInfo.processInfo.environment["MAC_ISLAND_DEMO"] == "1"

    static let cycle: TimeInterval = 25
    /// A run works this long, or waits for you and then works this long again.
    static let runLength: TimeInterval = 8
    /// At most this many made-up runs are kept, newest first.
    static let keptRuns = 6

    let jobs = DemoData.emptyJobsStore()
    /// Called after the jobs change, so the island's clock can catch up.
    var onChange: (() -> Void)?

    private let backgroundJobs: [BackgroundJob]
    private let base: DesktopSnapshot
    /// The recurring tasks new runs take turns on, one per source.
    private let rotation: [ScheduledTask]
    private var runs: [DesktopSession] = []
    private var started = 0
    private var timer: Timer?

    init() {
        let (jobs, snapshot) = DemoData.jobsSnapshot()
        backgroundJobs = jobs
        base = snapshot
        let recurring = snapshot.tasks.filter { $0.isRecurring && $0.enabled }
        var seen = Set<DesktopSource>()
        rotation = recurring.filter { seen.insert($0.source).inserted } + recurring.filter { !seen.contains($0.source) }
        // The past runs, read long ago.
        load()
        // Two runs finished while you were away: seen running, then finished, so both are unread.
        let now = Date.now
        for _ in 0..<2 { runs.insert(newRun(at: now.addingTimeInterval(-120)), at: 0) }
        load(now: now)
        for i in runs.indices { Self.finish(&runs[i], at: now.addingTimeInterval(-30 - Double(i) * 20)) }
        load(now: now)
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Self.cycle, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.startRun() }
        }
    }

    /// A new run starts; every third one stops to wait for you before it finishes.
    private func startRun() {
        let run = newRun(at: .now)
        runs.insert(run, at: 0)
        if runs.count > Self.keptRuns { runs.removeLast(runs.count - Self.keptRuns) }
        load()
        var finishAfter = Self.runLength
        if started % 3 == 0 {
            after(Self.runLength) { $0.needsInput = true }
            finishAfter = Self.runLength * 2
        }
        after(finishAfter) { Self.finish(&$0, at: .now) }
    }

    private func newRun(at date: Date) -> DesktopSession {
        let task = rotation[started % rotation.count]
        started += 1
        let suffix = String(format: "%08d", started)
        var run = DesktopSession(id: "local_demo\(suffix)-0000-4000-8000-000000000000", source: task.source)
        run.title = task.name
        run.scheduledTaskId = task.id
        run.createdAt = date
        run.lastActivityAt = date
        run.lastTurnEdgeAt = date
        run.completedTurns = 0
        return run
    }

    private static func finish(_ run: inout DesktopSession, at date: Date) {
        run.response = DemoData.runResponse(task: run.scheduledTaskId ?? "", index: run.id.hashValue & 0xFF)
        run.needsInput = false
        run.completedTurns = 1
        run.lastTurnEdgeAt = date
        run.lastActivityAt = date
    }

    /// Changes the run that's newest now, `delay` seconds from now.
    private func after(_ delay: TimeInterval, _ change: @escaping @MainActor (inout DesktopSession) -> Void) {
        guard let id = runs.first?.id else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let i = self.runs.firstIndex(where: { $0.id == id }) else { return }
                change(&self.runs[i])
                self.load()
            }
        }
    }

    private func load(now: Date = .now) {
        jobs.load(jobs: backgroundJobs, snapshot: DesktopSnapshot(tasks: base.tasks, sessions: runs + base.sessions), now: now)
        onChange?()
    }
}
