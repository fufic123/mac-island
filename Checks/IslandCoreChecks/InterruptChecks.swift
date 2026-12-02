// Esc in Claude Code stops the turn without a Stop event: the island must leave "working" anyway.
import Foundation
import IslandCore

@MainActor
func runInterruptChecks() {
    let dir = fixtures.appendingPathComponent("interrupts")
    let path = { (name: String) in dir.appendingPathComponent(name + ".jsonl").path }
    // The fixtures' files are older than any turn started here.
    let turn = Date(timeIntervalSince1970: 1_000)
    let now = Date()

    /// A store whose session "s1" (pid 77) started a turn and reports to the given transcript.
    func hooked(_ transcript: String, record: ClaudeProcessRecord? = nil) -> SessionStore {
        let store = SessionStore()
        store.processRecord = { $0 == 77 ? record : nil }
        store.launcher = { _ in nil }
        let event = { (payload: [String: Any], at: Date) in
            var full: [String: Any] = ["session_id": "s1", "cwd": "/tmp/demo", "transcript_path": transcript]
            full.merge(payload) { _, new in new }
            let data = try! JSONSerialization.data(withJSONObject: ["source": "claude", "claude_pid": 77, "payload": full])
            store.apply(try! HookEnvelope.decode(data), at: at)
        }
        event(["hook_event_name": "UserPromptSubmit", "prompt": "Refactor the parser"], turn)
        event(["hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": ["command": "swift build"]], turn.addingTimeInterval(1))
        return store
    }

    // MARK: Transcripts
    check(Transcript.endsWithInterrupt(path("mid-text")), "Esc mid-text: the transcript ends with the interrupt")
    check(Transcript.endsWithInterrupt(path("tool-use")),
          "Esc during a tool call is an interrupt, even with a <task-notification> after the marker")
    check(!Transcript.endsWithInterrupt(path("new-prompt")), "a prompt typed after Esc is no interrupt")
    check(!Transcript.endsWithInterrupt(path("stop")), "a turn that ended normally is no interrupt")
    let written = try! Date("2026-12-01T10:01:00Z", strategy: .iso8601)
    let read = { (name: String) in TranscriptScanner.read(path: path(name), sessionId: name, modified: written, now: written)?.phase }
    check(read("mid-text") == .interrupted && read("tool-use") == .interrupted, "the scanner reads both Esc kinds as interrupted")
    check(read("new-prompt") == .working && read("stop") == .done, "and a new prompt as working, a normal end as done")

    // MARK: Hook sessions
    do {
        let store = hooked(path("mid-text"))
        store.checkInterrupts(now: now)
        let s = store.sessions["s1"]
        check(s?.status == .idle && s?.wasInterrupted == true && s?.isBusy == false && store.isAnyWorking == false,
              "Esc mid-text: the session is idle, not working")
        check(s?.isUnseen == false && s?.displayGroup != .finished, "Esc mid-text: not an unread finish")
    }
    do {
        // A subagent cut off with its session's tool call, and one running in the background.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("esc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let subagents = root.appendingPathComponent("s1/subagents")
        try! FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        let transcript = root.appendingPathComponent("s1.jsonl")
        try! FileManager.default.copyItem(atPath: path("tool-use"), toPath: transcript.path)
        try! FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-1)], ofItemAtPath: transcript.path)
        let agent = { (id: String, description: String, last: String, written: Date) in
            try! #"{"agentType":"general-purpose","description":"\#(description)"}"#
                .write(to: subagents.appendingPathComponent("agent-\(id).meta.json"), atomically: true, encoding: .utf8)
            let log = subagents.appendingPathComponent("agent-\(id).jsonl")
            try! last.write(to: log, atomically: true, encoding: .utf8)
            try! FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: log.path)
        }
        let open = #"{"type":"assistant","message":{"stop_reason":"tool_use","content":[]}}"#
        agent("fg", "Fix the build", open, now.addingTimeInterval(-15))
        agent("bg", "Watch CI", open, now.addingTimeInterval(-20))

        let store = hooked(transcript.path)
        store.discoverSubagents(now: now.addingTimeInterval(-10))
        check(store.sessions["s1"]?.runningSubagents == 2, "both subagents run during the turn")
        store.checkInterrupts(now: now)
        let s = store.sessions["s1"]
        check(s?.status == .idle && s?.wasInterrupted == true && s?.isBusy == false,
              "Esc during a tool call: idle, and its subagents no longer keep it working")
        check(s?.isUnseen == false, "Esc during a tool call: not an unread finish")
        // Claude Code marks the cut-off subagent's transcript too.
        agent("fg", "Fix the build", #"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#,
              now.addingTimeInterval(1))
        // The background one writes again: it's genuinely still at work.
        try! FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(10)],
                                               ofItemAtPath: subagents.appendingPathComponent("agent-bg.jsonl").path)
        store.discoverSubagents(now: now.addingTimeInterval(11))
        let after = store.sessions["s1"]
        check(after?.subagents.first { $0.id == "bg" }?.state == .running && after?.subagents.first { $0.id == "fg" }?.state == .stopped,
              "a background subagent still writing after Esc runs on; the cut-off one stays stopped")
        check(after?.status == .idle && after?.displayGroup == .running, "so the session's own turn stays stopped while its agent works")
    }
    do {
        // Esc, then a new prompt: working again.
        let store = hooked(path("mid-text"))
        store.checkInterrupts(now: now)
        let data = try! JSONSerialization.data(withJSONObject: ["source": "claude", "claude_pid": 77, "payload": [
            "session_id": "s1", "cwd": "/tmp/demo", "hook_event_name": "UserPromptSubmit", "prompt": "Only the tokenizer"]])
        store.apply(try! HookEnvelope.decode(data), at: now.addingTimeInterval(2))
        let s = store.sessions["s1"]
        check(s?.status == .working && s?.wasInterrupted == false, "a new prompt after Esc is working again")
        store.checkInterrupts(now: now.addingTimeInterval(3))
        check(store.sessions["s1"]?.status == .working, "the previous turn's interrupt doesn't stop the new one")
    }
    do {
        // A normal Stop: done and unread, as before.
        let store = hooked(path("stop"))
        let data = try! JSONSerialization.data(withJSONObject: ["source": "claude", "claude_pid": 77, "payload": [
            "session_id": "s1", "cwd": "/tmp/demo", "hook_event_name": "Stop", "last_assistant_message": "The parser is refactored."]])
        store.apply(try! HookEnvelope.decode(data), at: turn.addingTimeInterval(30))
        store.checkInterrupts(now: now)
        let s = store.sessions["s1"]
        check(s?.status == .done && s?.wasInterrupted == false && s?.isUnseen == true && s?.lastMessage == "The parser is refactored.",
              "a normal Stop is still an unread finish")
    }

    // MARK: Esc while Claude is still thinking (no marker): the process record turns idle
    do {
        let idle = { (since: Date) in
            ClaudeProcessRecord(pid: 77, sessionId: "s1", kind: "interactive", status: "idle", statusUpdatedAt: since)
        }
        let early = hooked(path("thinking"), record: idle(now.addingTimeInterval(-1)))
        early.checkInterrupts(now: now)
        check(early.sessions["s1"]?.status == .working, "a process idle for a moment is waiting for its Stop")
        let store = hooked(path("thinking"), record: idle(now.addingTimeInterval(-5)))
        store.checkInterrupts(now: now)
        check(store.sessions["s1"]?.status == .idle && store.sessions["s1"]?.wasInterrupted == true
              && store.sessions["s1"]?.isUnseen == false, "Esc while thinking: idle with no Stop means interrupted")
        let old = hooked(path("thinking"), record: idle(turn.addingTimeInterval(-60)))
        old.checkInterrupts(now: now)
        check(old.sessions["s1"]?.status == .working, "an idle status from before the turn says nothing")
        let busy = hooked(path("thinking"), record: ClaudeProcessRecord(pid: 77, sessionId: "s1", status: "busy", statusUpdatedAt: now.addingTimeInterval(-60)))
        busy.checkInterrupts(now: now)
        check(busy.sessions["s1"]?.status == .working, "a busy process is working")
        let lostStop = hooked(path("stop"), record: idle(now.addingTimeInterval(-5)))
        lostStop.checkInterrupts(now: now)
        check(lostStop.sessions["s1"]?.wasInterrupted == false, "an idle process whose turn finished wasn't interrupted")
    }

    // MARK: Sessions found from their transcripts
    do {
        let store = SessionStore()
        store.processRecord = { _ in nil }
        store.launcher = { _ in nil }
        let at = now
        var state = TranscriptState(sessionId: "d1", path: path("thinking"), modified: at, cwd: "/tmp/d1", phase: .working)
        state.lastAt = at.addingTimeInterval(-30)
        state.lastPromptAt = at.addingTimeInterval(-30)
        let procs = [ClaudeProcess(pid: 90, cwd: "/tmp/d1", tty: "ttys001", sessionId: "d1")]
        store.applyDiscovery([state], processes: procs, now: at)
        check(store.sessions["d1"]?.status == .working, "a discovered session mid-turn is working")
        store.processRecord = { $0 == 90 ? ClaudeProcessRecord(pid: 90, sessionId: "d1", status: "idle", statusUpdatedAt: at.addingTimeInterval(1)) : nil }
        store.checkInterrupts(now: at.addingTimeInterval(6))
        store.applyDiscovery([state], processes: procs, now: at.addingTimeInterval(12))
        check(store.sessions["d1"]?.status == .idle && store.sessions["d1"]?.wasInterrupted == true,
              "after Esc, the unanswered prompt left in its transcript doesn't make it working again")
        var next = state
        next.lastAt = at.addingTimeInterval(20)
        next.lastPromptAt = at.addingTimeInterval(20)
        store.applyDiscovery([next], processes: procs, now: at.addingTimeInterval(30))
        check(store.sessions["d1"]?.status == .working, "a newer prompt does")
    }
}
