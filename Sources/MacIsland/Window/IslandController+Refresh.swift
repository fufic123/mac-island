import AppKit
import IslandCore
import os

private let perfLog = Logger(subsystem: "com.fufic123.macisland", category: "perf")

/// Reading Claude's files. Nothing polls at a fast rate: FSEvents reports the files that changed,
/// RefreshScheduler folds a burst of changes into one pass (within about a second of the first),
/// and each pass reads only what changed, off the main thread. A pass every minute re-reads
/// everything as a safety net. While the island animates nothing runs, and results read in the
/// background wait (MainGate), so the animation gets every frame.
extension IslandController {
    /// The folders watched, per source.
    static func watchRoots() -> [WatchedSource: [String]] {
        WatchedSource.roots()
    }

    /// An animation in flight: the open/close morph, a peek, or the pages following the fingers.
    var isAnimating: Bool { isSwiping || model.isTransitioning }

    func startRefreshing() {
        let roots = Self.watchRoots()
        watchRoots = roots
        let isBlocked: () -> Bool = { [weak self] in self?.isAnimating ?? false }
        store.gate.isBlocked = isBlocked
        model.jobs.gate.isBlocked = isBlocked
        model.jobs.onSourcesChanged = { [weak self] in self?.noteChange(.jobs, paths: []) }
        model.onTransition = { [weak self] duration in self?.transitionStarted(duration) }
        startWatching()
        clockTimer = Self.timer(every: 15, tolerance: 5) { [weak self] in self?.clockTick() }
        armRefresh()
    }

    private func startWatching() {
        watcher?.stop()
        watcher = FileWatcher(paths: watchRoots.values.flatMap { $0 }) { [weak self] paths in
            self?.filesChanged(paths)
        }
        watchedPaths = Set(watcher?.paths ?? [])
    }

    func filesChanged(_ paths: [String]) {
        var any = false
        let now = Date.now
        for path in paths {
            guard let source = RefreshScheduler.source(of: path, roots: watchRoots) else { continue }
            // A watched folder itself changed (a file added or removed in it): its source is
            // read again; the files themselves report their own events.
            let isRoot = watchRoots[source]?.contains(path) == true
            scheduler.noteChange(source, paths: isRoot ? [] : [path], at: now)
            any = true
        }
        if any { armRefresh() }
    }

    func noteChange(_ source: WatchedSource, paths: [String]?) {
        scheduler.noteChange(source, paths: paths, at: .now)
        armRefresh()
    }

    /// Sets the one timer to when the scheduler next has work.
    func armRefresh() {
        let due = scheduler.nextDue(quietAt: isAnimating ? max(model.transitionEndsAt, Date.now.addingTimeInterval(0.1)) : nil)
        if let timer = refreshTimer, timer.isValid, abs(timer.fireDate.timeIntervalSince(due)) < 0.05 { return }
        refreshTimer?.invalidate()
        let delay = max(0, due.timeIntervalSinceNow)
        // Changes are due within a second; a little slack still lets the system batch wakeups.
        let timer = Timer(fire: due, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { [weak self] in self?.runRefresh() }
        }
        timer.tolerance = scheduler.hasPendingChanges ? min(0.1, delay * 0.2 + 0.02) : 5
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func runRefresh() {
        refreshTimer = nil
        guard let pass = scheduler.take(now: .now, busy: isAnimating) else { return armRefresh() }
        run(pass)
        armRefresh()
    }

    private func run(_ pass: RefreshScheduler.Pass) {
        let started = Date.now
        let prefs = Preferences.shared
        let sources = pass.sources
        let changed = pass.changedPaths
        if pass.isSafety {
            // A watched folder that didn't exist at launch may exist now.
            if Set(watchRoots.values.flatMap { $0 }.filter { FileManager.default.fileExists(atPath: $0) }) != watchedPaths {
                startWatching()
            }
            store.prune()
            store.releaseDeadReplyWaiters()
            checkHooks()
            model.clock = .now
        }
        if sources.contains(.sessions), !pass.isSafety { store.prune() }
        if sources.contains(.projects) || sources.contains(.sessions) {
            store.checkInterruptsInBackground()
            // Esc while Claude was thinking only shows as its process record turning idle, and
            // counts once that has lasted a few seconds: look again then.
            // Only for a record that actually changed, so a recheck doesn't schedule another.
            let records = (watchRoots[.sessions] ?? []).map { $0 + "/" }
            let recordChanged = changed.map { paths in paths.contains { p in records.contains { p.hasPrefix($0) } } } ?? true
            if sources.contains(.sessions), recordChanged, store.isAnyWorking { scheduleInterruptRecheck() }
        }
        // A "!" command shows only as its process record turning busy and the shell it runs in;
        // it ends with its output written to the transcript (and the record changing again).
        if sources.contains(.sessions) || pass.isSafety {
            store.checkShellCommandsInBackground()
        } else if sources.contains(.projects), store.isAnyRunningShell {
            store.checkShellCommandsInBackground(everything: false)
        }
        if sources.contains(.projects) {
            store.refreshCosts(changed: changed)
        }
        // Also on a process record change: one turning idle ends what was left running.
        if sources.contains(.projects) || sources.contains(.desktop) || sources.contains(.sessions) {
            store.discoverSubagentsInBackground()
        }
        if prefs.discoverSessions, sources.contains(.projects) || sources.contains(.sessions) {
            store.discoverSessions(changed: changed,
                                   processesChanged: sources.contains(.sessions) || pass.isSafety)
        }
        if sources.contains(.jobs) || sources.contains(.desktop) || pass.isSafety {
            model.jobs.refresh(backgroundJobs: prefs.trackJobs, scheduled: prefs.scheduledSources, cowork: prefs.trackCowork,
                               chats: prefs.trackChats)
        }
        if sources.contains(.limits) {
            let model = model, gate = store.gate, active = !store.listed.isEmpty || model.limits == nil
            Task.detached(priority: .utility) {
                var limits = UsageLimits.load()
                // No status line report (Claude Desktop never runs it) or one 10+ minutes old:
                // ask Anthropic directly, while a session runs (or nothing was ever shown).
                if limits.map({ ($0.fiveHour == nil && $0.sevenDay == nil) || Date.now.timeIntervalSince($0.updatedAt) > 600 }) ?? true,
                   let fetched = await OAuthUsage.shared.limits(allowFetch: active) {
                    limits = fetched
                }
                await MainActor.run { gate.run { if limits != model.limits { model.limits = limits } } }
            }
        }
        // Debug builds: a fault for anything listed twice on a page.
        IslandLists.checkUnique(sessions: store, jobs: model.jobs)
        scheduleSave()
        afterStateChange()
        let took = Date.now.timeIntervalSince(started) * 1000
        perfLog.info("pass \(sources.map(\.rawValue).sorted().joined(separator: ","), privacy: .public)\(pass.isSafety ? " (safety)" : "", privacy: .public) files=\(changed?.count ?? -1) main=\(took, format: .fixed(precision: 1))ms")
    }

    private func scheduleInterruptRecheck() {
        interruptRecheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.noteChange(.sessions, paths: []) }
        }
        interruptRecheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SessionStore.interruptRecheckDelay, execute: work)
    }

    /// What follows any change to the sessions, from a hook event or a pass.
    func afterStateChange() {
        noticeFirstSession()
        // The island can grow or shrink under a cursor that isn't moving.
        updateHover()
        // A "Done" peek is moot once its session is busy again.
        if case let .done(sessionId, _, _, _)? = model.peek?.kind,
           let status = store.sessions[sessionId]?.status, status == .working || status.needsAttention {
            model.peek = nil
        }
    }

    /// Saves the sessions a moment after they change, once for a burst of changes.
    func scheduleSave() {
        guard saveWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveWork = nil
                self.store.save(to: Self.sessionsFile)
                self.model.jobs.save(to: Self.jobsSeenFile)
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// No file reads: relative times and the jobs clock move on, a dead process is noticed (a
    /// kill(pid, 0) per session), and a changed setting is picked up.
    private func clockTick() {
        guard !isAnimating else { return }
        model.clock = .now
        let prefs = Preferences.shared
        let desktopLimit = prefs.desktopIdleLimit.interval
        if store.desktopIdleLimit != desktopLimit { store.desktopIdleLimit = desktopLimit }
        let jobPrefs = "\(prefs.trackJobs)|\(prefs.scheduledSources.map(\.rawValue).sorted())|\(prefs.trackCowork)|\(prefs.trackChats)"
        if jobPrefs != lastJobPrefs {
            if lastJobPrefs != nil { noteChange(.jobs, paths: []) }
            lastJobPrefs = jobPrefs
        }
        if store.hasDeadProcess() { noteChange(.sessions, paths: []) }
        // A running "!" command's end, should no file event tell of it.
        if store.isAnyRunningShell { store.checkShellCommandsInBackground(everything: false) }
        // Read marks made in the island; written only if they changed.
        scheduleSave()
        updateHover()
    }

    /// An open, close or peek animation began: watch its frames, and run what waited after it.
    func transitionStarted(_ duration: TimeInterval) {
        frameMonitor.start(on: hosting, for: duration, label: duration == IslandModel.collapseDuration ? "close" : model.isExpanded ? "open" : "peek")
        if scheduler.hasPendingChanges { armRefresh() }
    }

    static func timer(every interval: TimeInterval, tolerance: TimeInterval, _ block: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { block() } }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

/// Counts the frames the display drew during an animation and logs the longest gap between two,
/// so a stutter shows in the log (`log stream --predicate 'category == "perf"'`). Runs only while
/// an animation does.
@MainActor
final class FrameMonitor: NSObject {
    private var link: CADisplayLink?
    private var stats = FrameStats(interval: 1.0 / 60)
    private var startedAt: CFTimeInterval = 0
    private var endsAt: CFTimeInterval = 0
    private var label = ""
    private var lastTimestamp: CFTimeInterval = 0

    func start(on view: NSView?, for duration: TimeInterval, label: String) {
        guard let view else { return }
        let now = CACurrentMediaTime()
        if link != nil {
            endsAt = max(endsAt, now + duration)
            return
        }
        let screen = view.window?.screen ?? NSScreen.main
        let fps = screen?.maximumFramesPerSecond ?? 60
        let interval = 1.0 / Double(max(fps, 1))
        stats = FrameStats(interval: interval > 0 ? interval : 1.0 / 60)
        startedAt = now
        endsAt = now + duration
        self.label = label
        let link = view.displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func frame(_ link: CADisplayLink) {
        // One count per displayed frame, however often the callback comes.
        guard link.timestamp > lastTimestamp else { return }
        lastTimestamp = link.timestamp
        stats.frame(at: link.timestamp)
        guard link.timestamp >= endsAt else { return }
        link.invalidate()
        self.link = nil
        let span = link.timestamp - startedAt
        let s = stats
        perfLog.info("\(self.label, privacy: .public) animation: \(s.frames) frames in \(Int(span * 1000))ms (\(Int(s.fps(over: span))) fps, display \(Int((1 / s.interval).rounded())) Hz), longest gap \(s.longestGap * 1000, format: .fixed(precision: 1))ms, hitches \(s.hitches)")
    }
}
