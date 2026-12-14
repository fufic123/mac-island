// CPU: file reads driven by file events instead of a 1.5 s poll, incremental transcript reads,
// caches that skip unchanged files, and nothing published or run while the island animates.
import Foundation
import IslandCore
import Observation

private func tempDir(_ name: String) -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func usageLine(_ id: String, tokens: Int, at: String = ISO8601DateFormatter.string(from: .now, timeZone: .gmt, formatOptions: [.withInternetDateTime, .withFractionalSeconds])) -> String {
    #"{"type":"assistant","timestamp":"\#(at)","requestId":"r\#(id)","message":{"id":"m\#(id)","model":"claude-opus-4-5","usage":{"input_tokens":\#(tokens),"output_tokens":\#(tokens)}}}"#
}

private func append(_ text: String, to url: URL) {
    let handle = try! FileHandle(forWritingTo: url)
    try! handle.seekToEnd()
    try! handle.write(contentsOf: Data(text.utf8))
    try! handle.close()
}

/// True if reading `read` inside observation tracking sees a change while `change` runs.
@MainActor
private func notifies(_ read: () -> Void, during change: () -> Void) -> Bool {
    final class Flag: @unchecked Sendable { var fired = false }
    let flag = Flag()
    withObservationTracking { read() } onChange: { flag.fired = true }
    change()
    return flag.fired
}

@MainActor
func runPerfChecks() {
    // Incremental tail reads add up to what a full read of the same file says.
    do {
        let dir = tempDir("tail")
        let file = dir.appendingPathComponent("t.jsonl")
        try! (usageLine("1", tokens: 1000) + "\n").write(to: file, atomically: false, encoding: .utf8)
        let meter = TranscriptCost()
        _ = meter.cost(transcriptPath: file.path)
        // A line written in two parts: the half line waits for the rest.
        let second = usageLine("2", tokens: 3000) + "\n"
        append(String(second.prefix(40)), to: file)
        _ = meter.cost(transcriptPath: file.path)
        append(String(second.dropFirst(40)) + usageLine("2", tokens: 3000) + "\n", to: file)
        let incremental = meter.cost(transcriptPath: file.path)
        check(incremental > 0 && incremental == TranscriptCost().cost(transcriptPath: file.path),
              "incremental transcript reads match a full read (split lines and repeated responses included)")
        // Truncated to something shorter: read again from the start.
        try! FileHandle(forWritingTo: file).truncate(atOffset: 0)
        append(usageLine("3", tokens: 10) + "\n", to: file)
        check(meter.cost(transcriptPath: file.path) == TranscriptCost().cost(transcriptPath: file.path),
              "a truncated transcript is read again from the start")
        // Rotated: another file (new inode) in its place, longer than what was read.
        let next = (1...5).map { usageLine("r\($0)", tokens: 500) }.joined(separator: "\n") + "\n"
        try! next.write(to: file, atomically: true, encoding: .utf8)
        check(meter.cost(transcriptPath: file.path) == TranscriptCost().cost(transcriptPath: file.path),
              "a transcript replaced by another file is read from its start")
    }
    // A transcript longer than one read (4 MB) is read in parts and nothing is lost between them.
    do {
        let dir = tempDir("chunks")
        let big = dir.appendingPathComponent("big.jsonl"), small = dir.appendingPathComponent("small.jsonl")
        let filler = String(repeating: #"{"type":"progress","data":"\#(String(repeating: "y", count: 1000))"}"# + "\n", count: 5000)
        let lines = (1...3).map { usageLine("c\($0)", tokens: 100 * $0) + "\n" }
        try! (lines[0] + filler + lines[1] + filler + lines[2]).write(to: big, atomically: false, encoding: .utf8)
        try! lines.joined().write(to: small, atomically: false, encoding: .utf8)
        let cost = TranscriptCost().cost(transcriptPath: big.path)
        check(cost > 0 && abs(cost - TranscriptCost().cost(transcriptPath: small.path)) < 1e-12,
              "a transcript over 4 MB is read in parts with every response counted once")
    }
    // The usage tab counts a response once per file, skips old lines and days, and ends.
    do {
        let root = tempDir("usage-days")
        let project = root.appendingPathComponent("-tmp-p")
        try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let old = ISO8601DateFormatter.string(from: .now.addingTimeInterval(-40 * 86400), timeZone: .gmt, formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        let lines = [usageLine("u1", tokens: 10), usageLine("u1", tokens: 10), usageLine("u2", tokens: 5, at: old),
                     #"{"type":"user","message":"no usage here"}"#].joined(separator: "\n") + "\n"
        for i in 0..<3 { try! lines.write(to: project.appendingPathComponent("s\(i).jsonl"), atomically: false, encoding: .utf8) }
        let suite = "usage-check-\(UUID().uuidString)"
        let days = UsageHistory(root: root, defaults: UserDefaults(suiteName: suite)!).days()
        UserDefaults().removePersistentDomain(forName: suite)
        check(days.count == 1 && days[0].usage.tokens == 60, "usage history counts each response once per file and skips old lines")
    }
    // Usage loading resumes: unchanged files aren't opened, grown files read only their tail.
    do {
        let root = tempDir("usage-resume")
        let project = root.appendingPathComponent("-tmp-p")
        try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let a = project.appendingPathComponent("a.jsonl"), b = project.appendingPathComponent("b.jsonl")
        try! (usageLine("a1", tokens: 10) + "\n" + usageLine("a1", tokens: 10) + "\n").write(to: a, atomically: false, encoding: .utf8)
        try! (usageLine("b1", tokens: 100) + "\n").write(to: b, atomically: false, encoding: .utf8)
        let suite = "usage-resume-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let first = UsageHistory(root: root, defaults: defaults)
        check(first.days().first?.usage.tokens == 220 && first.filesRead == 2, "usage load reads every file the first time")
        let again = UsageHistory(root: root, defaults: defaults)
        check(again.days().first?.usage.tokens == 220 && again.filesRead == 0 && again.bytesRead == 0,
              "a later load opens no unchanged file")
        // The last response is split across the read boundary (same id again) and a new one follows.
        append(usageLine("a1", tokens: 10) + "\n" + usageLine("a2", tokens: 5) + "\n", to: a)
        let grown = UsageHistory(root: root, defaults: defaults)
        let total = grown.days().first?.usage.tokens
        let tail = UInt64((usageLine("a1", tokens: 10) + "\n" + usageLine("a2", tokens: 5) + "\n").utf8.count)
        check(total == 230 && grown.filesRead == 1 && grown.bytesRead == tail, "a grown file reads only its new tail, without double counting")
        // A shrunk file is read again from its start.
        try! (usageLine("a9", tokens: 1) + "\n").write(to: a, atomically: false, encoding: .utf8)
        check(UsageHistory(root: root, defaults: defaults).days().first?.usage.tokens == 202, "a rewritten file is read from its start")
        UserDefaults().removePersistentDomain(forName: suite)
    }
    // The day's total, updated from the changed files only, matches a full walk.
    do {
        let root = tempDir("daily")
        let project = root.appendingPathComponent("-tmp-p")
        try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let a = project.appendingPathComponent(UUID().uuidString + ".jsonl")
        let b = project.appendingPathComponent(UUID().uuidString + ".jsonl")
        try! (usageLine("a1", tokens: 100) + "\n").write(to: a, atomically: false, encoding: .utf8)
        let daily = DailyCost(root: root)
        _ = daily.total()
        append(usageLine("a2", tokens: 200) + "\n", to: a)
        try! (usageLine("b1", tokens: 300) + "\n").write(to: b, atomically: false, encoding: .utf8)
        let partial = daily.total(changed: [a.path, b.path, project.appendingPathComponent("x/tool-results/y.txt").path])
        let fullTotal = DailyCost(root: root).total()
        check(partial > 0 && abs(partial - fullTotal) < 1e-12,
              "the day's cost from changed files matches a full walk")
    }
    // Unchanged files aren't parsed again; changed ones are.
    do {
        let dir = tempDir("subs")
        let transcript = dir.appendingPathComponent("s1.jsonl").path
        let subs = dir.appendingPathComponent("s1/subagents")
        try! FileManager.default.createDirectory(at: subs, withIntermediateDirectories: true)
        for id in ["a", "b"] {
            try! #"{"agentType":"general-purpose","description":"Task \#(id)"}"#
                .write(to: subs.appendingPathComponent("agent-\(id).meta.json"), atomically: true, encoding: .utf8)
            try! (#"{"type":"assistant","message":{"stop_reason":"tool_use"}}"# + "\n")
                .write(to: subs.appendingPathComponent("agent-\(id).jsonl"), atomically: false, encoding: .utf8)
        }
        let scanner = SubagentScanner()
        let first = scanner.subagents(sessionTranscript: transcript)
        let second = scanner.subagents(sessionTranscript: transcript)
        check(first.count == 2 && second.count == 2 && scanner.parses == 2, "unchanged subagent files aren't parsed again")
        append(#"{"type":"assistant","message":{"stop_reason":"end_turn"}}"# + "\n", to: subs.appendingPathComponent("agent-a.jsonl"))
        let third = scanner.subagents(sessionTranscript: transcript)
        check(scanner.parses == 3 && third.first { $0.id == "a" }?.finished == true && third.first { $0.id == "b" }?.finished == false,
              "a subagent whose transcript changed is parsed again, and only it")
        // The last message further back than the first 32 KB read is still found.
        let filler = (0..<400).map { _ in #"{"type":"progress","data":"\#(String(repeating: "x", count: 120))"}"# }.joined(separator: "\n")
        append(filler + "\n", to: subs.appendingPathComponent("agent-a.jsonl"))
        check(scanner.subagents(sessionTranscript: transcript).first { $0.id == "a" }?.finished == true,
              "a subagent's end further back than the short tail is still read")
        check(Transcript.subagents(sessionTranscript: transcript).map(\.finished).sorted { !$0 && $1 } == third.map(\.finished).sorted { !$0 && $1 },
              "the cached scan says what an uncached one does")
    }
    do {
        let root = tempDir("index")
        let project = root.appendingPathComponent("-tmp-q")
        try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let now = Date.now
        let stamp = ISO8601DateFormatter.string(from: now, timeZone: .gmt, formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        let prompt = #"{"type":"user","cwd":"/tmp/q","timestamp":"\#(stamp)","message":{"content":"go"}}"#
        let a = project.appendingPathComponent(UUID().uuidString + ".jsonl")
        try! (prompt + "\n").write(to: a, atomically: false, encoding: .utf8)
        let index = TranscriptIndex(root: root)
        _ = index.recent(within: 600)
        _ = index.recent(within: 600)
        check(index.parses == 1, "an unchanged transcript's end isn't parsed again")
        append(#"{"type":"assistant","timestamp":"\#(stamp)","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Done"}]}}"# + "\n", to: a)
        let b = project.appendingPathComponent(UUID().uuidString + ".jsonl")
        try! (prompt + "\n").write(to: b, atomically: false, encoding: .utf8)
        let states = index.recent(within: 600, changed: [a.path, b.path])
        check(index.parses == 3 && states.count == 2 && states.first { $0.path == a.path }?.phase == .done,
              "changed and new transcripts named by file events are read without listing the folders")
        let full = TranscriptScanner.recent(within: 600, root: root)
        check(full.map(\.sessionId).sorted() == states.map(\.sessionId).sorted()
              && full.map(\.phase) .count == states.count, "the event-driven scan finds what a full one does")
    }
    // File events: a burst is folded into one pass once quiet, or at the latest after maxDelay.
    do {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var s = RefreshScheduler(debounce: 0.35, maxDelay: 1.2, safetyInterval: 60, now: t0)
        check(s.take(now: t0, busy: false)?.isSafety == true, "the first pass reads everything")
        check(s.take(now: t0.addingTimeInterval(1), busy: false) == nil && s.nextDue() == t0.addingTimeInterval(60),
              "idle with nothing changing: no pass until the minute's safety net")
        s.noteChange(.projects, paths: ["/p/a.jsonl"], at: t0.addingTimeInterval(2))
        check(s.take(now: t0.addingTimeInterval(2.1), busy: false) == nil, "a change waits for the burst to end")
        s.noteChange(.projects, paths: ["/p/b.jsonl"], at: t0.addingTimeInterval(2.2))
        let pass = s.take(now: t0.addingTimeInterval(2.6), busy: false)
        check(pass?.sources == [.projects] && pass?.changedPaths == ["/p/a.jsonl", "/p/b.jsonl"] && pass?.isSafety == false,
              "a burst of changes is one pass with every changed file")
        check(s.take(now: t0.addingTimeInterval(2.7), busy: false) == nil, "and nothing after it")
        // A file written every 0.2 s never goes quiet; it still shows within maxDelay. The timer
        // fires when the scheduler says the next pass is due.
        var passes: [Double] = []
        var waiting: [Double] = []
        var latest = 0.0
        var events = Array(stride(from: 10.0, to: 16.0, by: 0.2))
        while let event = events.first {
            let due = s.nextDue().timeIntervalSince(t0)
            if due < event {
                if s.take(now: t0.addingTimeInterval(due), busy: false) != nil {
                    passes.append(due)
                    latest = max(latest, waiting.map { due - $0 }.max() ?? 0)
                    waiting = []
                }
            } else {
                s.noteChange(.projects, paths: ["/p/a.jsonl"], at: t0.addingTimeInterval(event))
                waiting.append(event)
                events.removeFirst()
            }
        }
        check(passes.count >= 3 && passes.count <= 5 && latest <= 1.2 + 1e-6,
              "a steadily written transcript is read about once a second (each write within 1.2 s), not on every write")
        s.noteChange(.sessions, paths: nil, at: t0.addingTimeInterval(20))
        check(s.take(now: t0.addingTimeInterval(21), busy: false)?.changedPaths == nil,
              "a change that names no file reads everything of its source")
    }
    // Nothing runs while the island animates.
    do {
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        var s = RefreshScheduler(now: t0)
        _ = s.take(now: t0, busy: false)
        s.noteChange(.projects, paths: ["/p/a.jsonl"], at: t0.addingTimeInterval(1))
        let quiet = t0.addingTimeInterval(3)
        check(s.take(now: t0.addingTimeInterval(2), busy: true) == nil && s.nextDue(quietAt: quiet) == quiet,
              "no reads during an open or close animation: the pass waits until it ends")
        check(s.take(now: quiet, busy: false)?.sources == [.projects], "and runs once it has")
        check(s.take(now: t0.addingTimeInterval(61), busy: true) == nil, "the safety net waits for the animation too")
        check(TransitionClock.isAnimating(until: quiet, now: t0.addingTimeInterval(2.9))
              && !TransitionClock.isAnimating(until: quiet, now: quiet), "an animation lasts until its end time")
        var animating = true
        var retries: [() -> Void] = []
        let gate = MainGate(isBlocked: { animating })
        gate.retry = { retries.append($0) }
        var ran: [Int] = []
        gate.run { ran.append(1) }
        gate.run { ran.append(2) }
        check(ran.isEmpty && gate.pending == 2 && retries.count == 1, "results read during an animation aren't published during it")
        retries.removeFirst()()
        check(ran.isEmpty && retries.count == 1, "still animating: they keep waiting")
        animating = false
        retries.removeFirst()()
        check(ran == [1, 2] && gate.pending == 0, "after the animation they're published, in order")
        gate.run { ran.append(3) }
        check(ran == [1, 2, 3], "with nothing animating, results are published at once")
    }
    // Which files matter.
    do {
        let roots: [WatchedSource: [String]] = [.projects: ["/h/.claude/projects"], .sessions: ["/h/.claude/sessions"],
                                                 .limits: ["/h/.mac-island"]]
        check(RefreshScheduler.source(of: "/h/.claude/projects/p/x.jsonl", roots: roots) == .projects
              && RefreshScheduler.source(of: "/h/.claude/projects/p/x/subagents/agent-1.meta.json", roots: roots) == .projects
              && RefreshScheduler.source(of: "/h/.claude/projects/p/x/tool-results/a.txt", roots: roots) == nil
              && RefreshScheduler.source(of: "/h/.claude/sessions/123.json", roots: roots) == .sessions
              && RefreshScheduler.source(of: "/h/.claude/sessionsX/1.json", roots: roots) == nil
              && RefreshScheduler.source(of: "/h/.mac-island/limits.json", roots: roots) == .limits
              && RefreshScheduler.source(of: "/h/.mac-island/vscode-focus.json", roots: roots) == nil,
              "file events map to their source; files nothing reads are ignored")
    }
    // Equal results don't notify observers (and so don't re-render the island).
    do {
        let now = Date.now
        let store = SessionStore()
        let states = [TranscriptState(sessionId: "eq", path: "/x", modified: now, cwd: "/tmp/eq", phase: .working)]
        let processes = [ClaudeProcess(pid: 77, cwd: "/tmp/eq", tty: nil, sessionId: "eq")]
        store.applyDiscovery(states, processes: processes, now: now)
        check(store.sessions["eq"] != nil, "a discovered session is added")
        check(!notifies({ _ = store.sessions }, during: { store.applyDiscovery(states, processes: processes, now: now) }),
              "the same discovery result again publishes nothing")
        let jobs = JobsStore(jobsRoot: tempDir("nojobs"), desktopBase: tempDir("nodesk"))
        var job = BackgroundJob(id: "j1")
        job.name = "Build"
        job.updatedAt = now
        jobs.load(jobs: [job], snapshot: DesktopSnapshot(), now: now)
        check(!notifies({ _ = jobs.jobs; _ = jobs.tasks; _ = jobs.desktop; _ = jobs.chats; _ = jobs.seenAt; _ = jobs.dismissed },
                        during: { jobs.load(jobs: [job], snapshot: DesktopSnapshot(), now: now) }),
              "the same jobs again publish nothing")
    }
    // Animation frames.
    do {
        var stats = FrameStats(interval: 1.0 / 120)
        for i in 0..<30 { stats.frame(at: Double(i) / 120) }
        stats.frame(at: 29.0 / 120 + 0.05)
        check(stats.frames == 31 && stats.hitches == 1 && abs(stats.longestGap - 0.05) < 1e-9,
              "a frame that came late counts as a hitch, with its gap")
    }
    do {
        let file = tempDir("stamp").appendingPathComponent("f")
        try! "a".write(to: file, atomically: true, encoding: .utf8)
        let before = FileStamp.of(file.path)
        try! "b".write(to: file, atomically: true, encoding: .utf8)
        check(before != nil && before != FileStamp.of(file.path), "a rewritten file has a new stamp even at the same size")
    }
}
