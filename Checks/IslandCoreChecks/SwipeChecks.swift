// The trackpad page swipe: which scroll events turn the pages, and the file reads that used to
// block the main thread (and so the swipe's frames) every few seconds.
import Darwin
import Foundation
import IslandCore

/// Set from the background reader, read on the main thread once it's done.
private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

/// Runs the main run loop (where MainActor.run lands) until `done` or two seconds pass.
@MainActor
private func spin(until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(2)
    while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

@MainActor
func runSwipeChecks() {
    /// A swipe on the list (two or more pages) with the given deltas after the first event.
    func swipe(_ deltas: [(Double, Double)], first: (Double, Double) = (0, 0), turnsPages: Bool = true,
               closesRun: Bool = false) -> (outcomes: [PageSwipe.Outcome], end: PageSwipe.Outcome, momentum: PageSwipe.Outcome) {
        var s = PageSwipe(threshold: 60)
        var outcomes = [s.begin(turnsPages: turnsPages, closesRun: closesRun, dx: first.0, dy: first.1)]
        for (dx, dy) in deltas { outcomes.append(s.handle(phase: .changed, momentum: false, dx: dx, dy: dy)) }
        let end = s.handle(phase: .ended, momentum: false, dx: 0, dy: 0)
        let momentum = s.handle(phase: .other, momentum: true, dx: -5, dy: 0)
        return (outcomes, end, momentum)
    }
    let left = Array(repeating: (-10.0, 0.5), count: 8)

    let turned = swipe(left)
    check(turned.end == .settle(turn: 1), "a swipe left past the threshold turns to the next page")
    check(turned.outcomes.last == .drag(-80), "the pages follow the fingers the whole way")
    let drags = turned.outcomes.compactMap { if case let .drag(dx) = $0 { dx } else { nil } }
    check(drags == drags.sorted(by: >) && drags.count == 8, "each event moves the pages once, never back or twice")
    check(turned.momentum == .swallow, "momentum after a page swipe doesn't scroll the list")
    check(swipe(Array(repeating: (10.0, 0), count: 7)).end == .settle(turn: -1), "a swipe right turns back a page")
    check(swipe(Array(repeating: (-10.0, 0), count: 4)).end == .settle(turn: 0), "a short swipe springs back with one settle")
    check(swipe([(-10, 0)], first: (-8, 0)).outcomes == [.drag(-8), .drag(-18)],
          "the touch-down event's movement counts, so the pages don't lag the fingers")

    let vertical = swipe(Array(repeating: (0.5, -10.0), count: 6))
    check(vertical.outcomes.allSatisfy { $0 == .pass } && vertical.end == .pass && vertical.momentum == .pass,
          "a vertical swipe scrolls the list and never moves the pages")
    let offList = swipe(left, turnsPages: false)
    check(offList.outcomes.allSatisfy { $0 == .pass } && offList.end == .pass, "off the list a swipe moves nothing")

    let back = swipe(Array(repeating: (10.0, 0), count: 7), turnsPages: false, closesRun: true)
    check(back.end == .closeRun && !back.outcomes.contains { if case .drag = $0 { true } else { false } },
          "over a run's response a swipe right goes back, without moving the pages under it")
    check(swipe(left, turnsPages: false, closesRun: true).end == .swallow, "a swipe left over a response does nothing")

    check(PageSwipe.offset(dx: 40, index: 0, count: 3) == 10 && PageSwipe.offset(dx: -40, index: 2, count: 3) == -10
          && PageSwipe.offset(dx: -40, index: 0, count: 3) == -40, "the pages give only a quarter past the first and last")

    // MARK: Reads off the main thread
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swipe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let subagents = dir.appendingPathComponent("s1/subagents")
        try! FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try! #"{"agentType":"general-purpose","description":"Watch CI"}"#
            .write(to: subagents.appendingPathComponent("agent-c1.meta.json"), atomically: true, encoding: .utf8)
        try! #"{"type":"assistant","message":{"stop_reason":"tool_use"}}"#
            .write(to: subagents.appendingPathComponent("agent-c1.jsonl"), atomically: true, encoding: .utf8)
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "PreToolUse", "tool_name": "Bash",
                              "transcript_path": dir.appendingPathComponent("s1.jsonl").path]))
        let onMain = Box<Bool?>(nil)
        store.subagentScanner = { paths in
            onMain.value = pthread_main_np() != 0
            return paths.mapValues { Transcript.subagents(sessionTranscript: $0) }
        }
        store.discoverSubagentsInBackground()
        let found = { store.sessions["s1"]?.subagents.contains { $0.task == "Watch CI" } == true }
        let synchronously = found()
        spin(until: found)
        check(!synchronously && onMain.value == false, "subagent transcripts are read off the main thread")
        check(found(), "and what they found is folded in after")
    }
    do {
        let store = SessionStore()
        store.processRecord = { _ in nil }
        store.launcher = { _ in nil }
        let transcript = fixtures.appendingPathComponent("interrupts/mid-text.jsonl").path
        let event = { (payload: [String: Any], at: Date) in
            var full: [String: Any] = ["session_id": "s1", "cwd": "/tmp/demo", "transcript_path": transcript]
            full.merge(payload) { _, new in new }
            let data = try! JSONSerialization.data(withJSONObject: ["source": "claude", "claude_pid": 77, "payload": full])
            store.apply(try! HookEnvelope.decode(data), at: at)
        }
        let turn = Date(timeIntervalSince1970: 1_000)
        event(["hook_event_name": "UserPromptSubmit", "prompt": "Refactor"], turn)
        event(["hook_event_name": "PreToolUse", "tool_name": "Bash"], turn.addingTimeInterval(1))
        store.checkInterruptsInBackground()
        let idle = { store.sessions["s1"]?.status == .idle }
        let synchronously = idle()
        spin(until: idle)
        check(!synchronously && idle() && store.sessions["s1"]?.wasInterrupted == true,
              "an Esc is read from the transcript off the main thread, then marks the session interrupted")
    }
}
