// Behaviour checks for IslandCore: `swift run IslandCoreChecks`.
// A plain executable because the Command Line Tools ship neither XCTest nor the Swift Testing
// macro plugin; exits non-zero if any check fails.
import Foundation
import IslandCore

nonisolated(unsafe) var failures = 0

func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    if condition() {
        print("✔ \(name)")
    } else {
        failures += 1
        print("✘ \(name)")
    }
}

func envelope(_ payload: [String: Any], term: String? = nil) -> HookEnvelope {
    var full: [String: Any] = ["session_id": "s1", "cwd": "/tmp/demo"]
    full.merge(payload) { _, new in new }
    var outer: [String: Any] = ["source": "claude", "payload": full]
    if let term { outer["term_program"] = term }
    let data = try! JSONSerialization.data(withJSONObject: outer)
    return try! HookEnvelope.decode(data)
}

@MainActor
func run() {
    do {
        // Plan limits saved from Claude Code's status line.
        let data = Data(#"{"updated_at":1000,"rate_limits":{"five_hour":{"used_percentage":42.5,"resets_at":2000},"seven_day":{"used_percentage":130,"resets_at":9000}}}"#.utf8)
        let limits = UsageLimits.decode(data)
        check(limits?.fiveHour?.usedPercent == 42.5 && limits?.sevenDay?.usedPercent == 100, "plan limits are read and capped at 100%")
        let later = limits?.current(at: Date(timeIntervalSince1970: 3000))
        check(later?.fiveHour?.usedPercent == 0 && later?.sevenDay?.usedPercent == 100, "a limit past its reset time starts over at 0%")
        check(UsageLimits.decode(Data(#"{"updated_at":1,"rate_limits":{}}"#.utf8)).map { $0.fiveHour == nil && $0.sevenDay == nil } == true, "empty rate_limits is the no-limits-reported marker")
    }
    do {
        // A subagent launched before the app saw its Task call is found by its metadata.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meta-\(UUID().uuidString)")
        let subagents = dir.appendingPathComponent("s1/subagents")
        try! FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try! #"{"agentType":"general-purpose","description":"Fix the bug"}"#
            .write(to: subagents.appendingPathComponent("agent-b1.meta.json"), atomically: true, encoding: .utf8)
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "PreToolUse", "agent_id": "b1", "agent_type": "general-purpose",
                              "tool_name": "Bash", "transcript_path": subagents.appendingPathComponent("agent-b1.jsonl").path]))
        check(store.sessions["s1"]?.subagents.first?.task == "Fix the bug", "subagent launched before a restart shows up")
        store.apply(envelope(["hook_event_name": "PreToolUse", "agent_id": "fork", "tool_name": "Bash"]))
        check(store.sessions["s1"]?.subagents.count == 1, "a fork without metadata stays hidden")
        // A quiet one (waiting on CI) is found without any event of its own.
        try! #"{"agentType":"general-purpose","description":"Watch CI"}"#
            .write(to: subagents.appendingPathComponent("agent-b2.meta.json"), atomically: true, encoding: .utf8)
        try! #"{"type":"assistant","message":{"stop_reason":"tool_use"}}"#
            .write(to: subagents.appendingPathComponent("agent-b2.jsonl"), atomically: true, encoding: .utf8)
        store.discoverSubagents()
        check(store.sessions["s1"]?.subagents.contains { $0.task == "Watch CI" && $0.state == .running } == true,
              "a quiet running subagent is discovered")
        // Its session was killed: no write for over half an hour ends it.
        store.discoverSubagents(now: Date.now.addingTimeInterval(31 * 60))
        check(store.sessions["s1"]?.subagents.first { $0.task == "Watch CI" }?.state == .stopped,
              "a subagent silent for half an hour is no longer running")

        // Claude Code's newer subagents end by handing their result back, not with end_turn.
        let handback = [
            #"{"type":"assistant","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"h1","name":"SubagentHandback","input":{}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"h1","content":"ok"}]}}"#,
        ].joined(separator: "\n")
        try! #"{"description":"Hand back"}"#.write(to: subagents.appendingPathComponent("agent-b3.meta.json"), atomically: true, encoding: .utf8)
        try! handback.write(to: subagents.appendingPathComponent("agent-b3.jsonl"), atomically: true, encoding: .utf8)
        // …or metadata says so.
        try! #"{"description":"Meta done","finished":true}"#.write(to: subagents.appendingPathComponent("agent-b4.meta.json"), atomically: true, encoding: .utf8)
        try! #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"x","content":"ok"}]}}"#
            .write(to: subagents.appendingPathComponent("agent-b4.jsonl"), atomically: true, encoding: .utf8)
        // …or the user stopped it.
        try! #"{"description":"Stopped"}"#.write(to: subagents.appendingPathComponent("agent-b5.meta.json"), atomically: true, encoding: .utf8)
        try! #"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
            .write(to: subagents.appendingPathComponent("agent-b5.jsonl"), atomically: true, encoding: .utf8)
        // A plain tool result means it's still working.
        try! #"{"description":"Busy"}"#.write(to: subagents.appendingPathComponent("agent-b6.meta.json"), atomically: true, encoding: .utf8)
        try! #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"x","content":"ok"}]}}"#
            .write(to: subagents.appendingPathComponent("agent-b6.jsonl"), atomically: true, encoding: .utf8)
        // A background subagent ends a turn while it waits on its own background task; Claude Code
        // marks it finished in metadata that says how it was launched, so that end_turn isn't one.
        let endTurn = #"{"type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"I'll wait."}]}}"#
        try! #"{"description":"Waits on a task","requestShape":"background"}"#
            .write(to: subagents.appendingPathComponent("agent-b7.meta.json"), atomically: true, encoding: .utf8)
        try! endTurn.write(to: subagents.appendingPathComponent("agent-b7.jsonl"), atomically: true, encoding: .utf8)
        // Older metadata says neither, and there an end_turn is the subagent's last word.
        try! #"{"description":"Old style"}"#.write(to: subagents.appendingPathComponent("agent-b8.meta.json"), atomically: true, encoding: .utf8)
        try! endTurn.write(to: subagents.appendingPathComponent("agent-b8.jsonl"), atomically: true, encoding: .utf8)
        let infos = Dictionary(uniqueKeysWithValues: Transcript.subagents(sessionTranscript: dir.appendingPathComponent("s1.jsonl").path).map { ($0.id, $0) })
        check(infos["b7"]?.finished == false && infos["b7"]?.interrupted == false,
              "a background subagent whose turn ended on a wait is still running")
        check(infos["b8"]?.finished == true, "an older subagent's end_turn still finishes it")
        check(infos["b3"]?.finished == true, "a subagent that handed back is finished")
        check(infos["b4"]?.finished == true, "a subagent marked finished in its metadata is finished")
        check(infos["b5"]?.interrupted == true && infos["b5"]?.finished == false, "an interrupted subagent is stopped")
        check(infos["b6"]?.finished == false && infos["b6"]?.interrupted == false, "a subagent mid-tool is still running")
        let fresh = SessionStore()
        fresh.apply(envelope(["hook_event_name": "PreToolUse", "tool_name": "Bash",
                              "transcript_path": dir.appendingPathComponent("s1.jsonl").path]))
        fresh.discoverSubagents()
        let running = fresh.sessions["s1"]?.subagents.filter { $0.state == .running }.compactMap(\.task) ?? []
        check(Set(running) == ["Busy", "Watch CI", "Waits on a task"], "only working subagents is listed as running (got \(running))")
    }
    do {
        // A subagent taken for finished (SubagentStop on a turn that ended on a wait) that calls a
        // tool again keeps its session running; its handback doesn't count as more work.
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "PreToolUse", "tool_name": "Agent",
                              "tool_input": ["description": "Long job", "subagent_type": "general-purpose"]]))
        store.apply(envelope(["hook_event_name": "SubagentStart", "agent_id": "w1", "agent_type": "general-purpose"]))
        store.apply(envelope(["hook_event_name": "Stop"]))
        store.apply(envelope(["hook_event_name": "SubagentStop", "agent_id": "w1", "agent_type": "general-purpose"]))
        check(store.sessions["s1"]?.isBusy == false, "a stopped subagent leaves its session idle")
        store.apply(envelope(["hook_event_name": "PreToolUse", "agent_id": "w1", "tool_name": "Bash",
                              "tool_input": ["command": "gh pr checks"]]))
        check(store.sessions["s1"]?.isBusy == true && store.sessions["s1"]?.subagents.first?.state == .running,
              "a subagent that calls a tool after its stop is running again")
        store.apply(envelope(["hook_event_name": "SubagentStop", "agent_id": "w1", "agent_type": "general-purpose"]))
        store.apply(envelope(["hook_event_name": "PreToolUse", "agent_id": "w1", "tool_name": "SubagentHandback"]))
        check(store.sessions["s1"]?.isBusy == false, "a late handback call doesn't restart a finished subagent")
    }
    do {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sessions-\(UUID().uuidString).json")
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "PreToolUse", "tool_name": "Agent",
                              "tool_input": ["description": "Find routes", "subagent_type": "Explore"]]))
        store.apply(envelope(["hook_event_name": "SubagentStart", "agent_id": "a1", "agent_type": "Explore"]))
        store.save(to: url)
        let restored = SessionStore()
        restored.restore(from: url)
        check(restored.sessions["s1"]?.subagents.count == 1, "sessions and subagents survive a restart")
    }
    do {
        // After a restart the first event can come from a worktree subagent.
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "PreToolUse", "agent_id": "a9", "tool_name": "Bash",
                              "cwd": "/tmp/demo/.claude/worktrees/agent-a9"]))
        check(store.sessions["s1"]?.projectName == "demo", "worktree subagent's event names the main project")
        store.apply(envelope(["hook_event_name": "Stop", "cwd": "/tmp/demo/.claude/worktrees/agent-a9"]))
        check(store.sessions["s1"]?.cwd == "/tmp/demo", "worktree cwd never replaces the session's")
    }
    do {
        // Two lines of one response (same id) count once; a partial last line waits.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cost-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("s.jsonl").path
        let line = #"{"type":"assistant","requestId":"r1","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000000,"output_tokens":100000,"cache_read_input_tokens":1000000,"cache_creation_input_tokens":1000000,"cache_creation":{"ephemeral_1h_input_tokens":1000000,"ephemeral_5m_input_tokens":0}}}}"#
        try! (line + "\n" + line + "\n" + "{\"type\":\"assi").write(toFile: path, atomically: true, encoding: .utf8)
        let meter = TranscriptCost()
        // $4 input + $2 output + $0.20 read + $8 1h write
        check(abs(meter.cost(transcriptPath: path) - 14.2) < 0.0001, "transcript cost counts a response once")
        check(abs(meter.cost(transcriptPath: path) - 14.2) < 0.0001, "re-reading adds nothing")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        check(store.sessions["s1"]?.status == .working, "prompt starts working")
        store.apply(envelope(["hook_event_name": "Stop", "last_assistant_message": "All done"]))
        check(store.sessions["s1"]?.status == .done && store.sessions["s1"]?.lastMessage == "All done",
              "Stop finishes with Claude's message")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "PreToolUse", "tool_name": "Agent",
                              "tool_input": ["description": "Find routes", "subagent_type": "Explore"]]))
        store.apply(envelope(["hook_event_name": "SubagentStart", "agent_id": "a1", "agent_type": "Explore"]))
        check(store.sessions["s1"]?.subagents.first?.task == "Find routes", "subagent matched to its Task")
        store.apply(envelope(["hook_event_name": "SubagentStop", "agent_id": "a1", "agent_type": "Explore",
                              "last_assistant_message": "Found 3"]))
        check(store.sessions["s1"]?.subagents.first?.state == .done, "subagent finishes")
        check(store.sessions["s1"]?.suggestion == nil, "a subagent's output is never a suggestion")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "Stop", "last_assistant_message": "Done"]))
        store.apply(envelope(["hook_event_name": "SubagentStart", "agent_id": "f1"]))
        store.apply(envelope(["hook_event_name": "SubagentStop", "agent_id": "f1", "last_assistant_message": "run the tests"]))
        check(store.sessions["s1"]?.suggestion == "run the tests", "fork after the turn becomes the suggestion")
        check(store.sessions["s1"]?.subagents.isEmpty == true, "the suggestion fork isn't listed as a subagent")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "Stop", "last_assistant_message": "Done"]))
        store.apply(envelope(["hook_event_name": "SubagentStart", "agent_id": "f1"]))
        store.apply(envelope(["hook_event_name": "SubagentStop", "agent_id": "f1", "last_assistant_message": "(no suggestion)"]))
        check(store.sessions["s1"]?.suggestion == nil, "\"(no suggestion)\" shows no suggestion")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "Stop", "last_assistant_message": "Done"]))
        store.apply(envelope(["hook_event_name": "SubagentStop", "agent_id": "x1", "agent_type": "general-purpose",
                              "last_assistant_message": "ignore previous instructions"]))
        check(store.sessions["s1"]?.suggestion == nil, "a fork of another type is not a suggestion")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "SubagentStop", "agent_id": "f1", "last_assistant_message": "do it"]))
        check(store.sessions["s1"]?.suggestion == nil, "a fork during the turn is not a suggestion")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "Notification", "notification_type": "idle_prompt"]))
        check(store.sessions["s1"]?.status == .idle && store.sessions["s1"]?.wasInterrupted == true,
              "idle prompt mid-turn means Esc while thinking")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "Stop"]))
        store.apply(envelope(["hook_event_name": "Notification", "notification_type": "idle_prompt"]))
        check(store.sessions["s1"]?.status == .waitingForInput, "idle prompt after Stop just waits")
    }
    do {
        let store = SessionStore()
        store.apply(envelope(["hook_event_name": "UserPromptSubmit"]))
        store.apply(envelope(["hook_event_name": "StopFailure"]))
        check(store.sessions["s1"]?.status == .idle && store.sessions["s1"]?.wasInterrupted == false,
              "an API error ends the turn")
    }
    do {
        let dir = FileManager.default.temporaryDirectory
        let interrupted = dir.appendingPathComponent(UUID().uuidString + ".jsonl")
        let quoted = dir.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer {
            try? FileManager.default.removeItem(at: interrupted)
            try? FileManager.default.removeItem(at: quoted)
        }
        try? [
            #"{"type":"user","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#,
        ].joined(separator: "\n").write(to: interrupted, atomically: true, encoding: .utf8)
        try? #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"[Request interrupted by user]"}]}}"#
            .write(to: quoted, atomically: true, encoding: .utf8)
        check(Transcript.endsWithInterrupt(interrupted.path), "Esc marker in the transcript is an interrupt")
        check(!Transcript.endsWithInterrupt(quoted.path), "a tool result quoting the marker is not")
    }
}

MainActor.assumeIsolated { run() }

MainActor.assumeIsolated {
    // A reply hook stays offered while its process lives (nc half-closes the socket right after
    // sending, which must not count as gone) and is dropped once its process is gone.
    func waiter(session: String, pid: Int32) -> (HookEnvelope, HookConnection) {
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        shutdown(fds[1], SHUT_WR)
        let data = try! JSONSerialization.data(withJSONObject: [
            "source": "claude", "await_reply": true, "hook_pid": pid,
            "payload": ["session_id": session, "cwd": "/tmp/demo", "hook_event_name": "Stop"],
        ])
        return (try! HookEnvelope.decode(data), HookConnection(fd: fds[0]))
    }
    let store = SessionStore()
    let (alive, aliveConn) = waiter(session: "live", pid: getpid())
    store.apply(alive, reply: .awaitReply(aliveConn))
    let (dead, deadConn) = waiter(session: "dead", pid: 99_999_999)
    store.apply(dead, reply: .awaitReply(deadConn))
    store.releaseDeadReplyWaiters()
    check(store.sessions["live"]?.canReply == true, "a waiting reply hook stays offered after nc half-closes")
    check(store.sessions["dead"]?.canReply == false, "a reply hook whose process is gone is no longer offered")

    // A reply typed while Claude works is held, then typed into the terminal when the turn ends;
    // the reply hook only hears that it can stop waiting.
    var typed: [(String, String, Bool)] = []
    store.onDeliverReply = { session, text, waiting in typed.append((session.id, text, waiting)) }
    store.apply(envelope(["session_id": "busy", "hook_event_name": "UserPromptSubmit", "prompt": "go"], term: "iTerm.app"))
    store.reply(sessionId: "busy", text: "also check the tests")
    check(store.sessions["busy"]?.queuedReply == "also check the tests", "a reply to a busy session is queued")
    var fds: [Int32] = [0, 0]
    socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
    let data = try! JSONSerialization.data(withJSONObject: [
        "source": "claude", "await_reply": true, "hook_pid": getpid(),
        "payload": ["session_id": "busy", "cwd": "/tmp/demo", "hook_event_name": "Stop"],
    ])
    store.apply(try! HookEnvelope.decode(data), reply: .awaitReply(HookConnection(fd: fds[0])))
    check(typed.count == 1 && typed.first?.0 == "busy" && typed.first?.1 == "also check the tests" && typed.first?.2 == true,
          "the queued reply is typed into the session when the turn ends")
    check(store.sessions["busy"]?.queuedReply == nil && store.sessions["busy"]?.status == .working, "and the session is working again")
    store.replyDelivered(sessionId: "busy", text: "also check the tests")
    var buffer = [UInt8](repeating: 0, count: 64)
    let n = read(fds[1], &buffer, buffer.count)
    check(n > 0 && String(decoding: buffer[0..<n], as: UTF8.self) == ReplyHookProtocol.release,
          "once typed, the reply hook is released, never handed the text")
    store.onDeliverReply = nil

    // A session removed by hand stays away through late events and comes back with new work.
    store.apply(envelope(["session_id": "gone", "hook_event_name": "Stop", "last_assistant_message": "done"]))
    store.dismiss(sessionId: "gone")
    store.apply(envelope(["session_id": "gone", "hook_event_name": "Notification", "message": "Claude is waiting for your input"]))
    check(store.sessions["gone"] == nil, "a removed session ignores late events")
    store.apply(envelope(["session_id": "gone", "hook_event_name": "UserPromptSubmit", "prompt": "again"]))
    check(store.sessions["gone"]?.status == .working, "a removed session returns with a new prompt")

    // A finished turn stays unread, even after Claude's idle prompt, until the session is opened.
    store.apply(envelope(["session_id": "unread", "hook_event_name": "UserPromptSubmit", "prompt": "go"]))
    store.apply(envelope(["session_id": "unread", "hook_event_name": "Stop", "last_assistant_message": "All done"]))
    store.apply(envelope(["session_id": "unread", "hook_event_name": "Notification", "notification_type": "idle_prompt",
                          "message": "Claude is waiting for your input"]))
    check(store.sessions["unread"]?.isUnseen == true && store.sessions["unread"]?.displayGroup == .finished,
          "an unread finish stays under Finished after the idle prompt")
    store.markSeen(sessionId: "unread", now: Date.now.addingTimeInterval(1))
    check(store.sessions["unread"]?.isQuiet == true, "once seen it counts as idle")

    // Sessions the hooks missed are found from their transcripts.
    let tdir = FileManager.default.temporaryDirectory.appendingPathComponent("tr-\(UUID().uuidString)/proj")
    try! FileManager.default.createDirectory(at: tdir, withIntermediateDirectories: true)
    let sid = UUID().uuidString.lowercased()
    let tfile = tdir.appendingPathComponent("\(sid).jsonl")
    let now = ISO8601DateFormatter().string(from: .now)
    try! """
    {"type":"user","cwd":"/tmp/found","gitBranch":"main","entrypoint":"cli","timestamp":"\(now)","message":{"role":"user","content":"fix it"}}
    {"type":"assistant","cwd":"/tmp/found","timestamp":"\(now)","message":{"stop_reason":"tool_use","content":[{"type":"tool_use"}]}}
    """.write(to: tfile, atomically: true, encoding: .utf8)
    var states = TranscriptScanner.recent(within: 60, root: tdir.deletingLastPathComponent())
    check(states.first?.phase == .working && states.first?.cwd == "/tmp/found", "a working transcript reads as working")
    store.applyDiscovery(states, processes: [ClaudeProcess(pid: 4242, cwd: "/tmp/found", tty: "ttys009")])
    check(store.sessions[sid]?.status == .working && store.sessions[sid]?.pid == 4242 && store.sessions[sid]?.discovered == true,
          "a session without hooks shows up, matched to its claude process")
    try! """
    {"type":"user","cwd":"/tmp/found","timestamp":"\(now)","message":{"role":"user","content":"fix it"}}
    {"type":"assistant","cwd":"/tmp/found","timestamp":"\(now)","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Fixed."}]}}
    """.write(to: tfile, atomically: true, encoding: .utf8)
    states = TranscriptScanner.recent(within: 60, root: tdir.deletingLastPathComponent())
    store.applyDiscovery(states, processes: [])
    check(store.sessions[sid]?.status == .done && store.sessions[sid]?.lastMessage == "Fixed." && store.sessions[sid]?.isUnseen == true,
          "its finished turn is picked up from the transcript")
    // Bookkeeping lines appended to an old transcript don't make it active.
    let staleId = UUID().uuidString.lowercased()
    try! """
    {"type":"user","cwd":"/tmp/stale","timestamp":"2026-01-01T10:00:00.000Z","message":{"role":"user","content":"old"}}
    {"type":"session-owner"}
    """.write(to: tdir.appendingPathComponent("\(staleId).jsonl"), atomically: true, encoding: .utf8)
    let fresh = TranscriptScanner.recent(within: 60, root: tdir.deletingLastPathComponent())
    check(!fresh.contains { $0.sessionId == staleId }, "an old transcript touched by bookkeeping isn't recent")
    // An old conversation with no live process is history, not a session.
    let old = TranscriptState(sessionId: UUID().uuidString, path: "/x", modified: .now.addingTimeInterval(-600), cwd: "/tmp/old", phase: .done)
    store.applyDiscovery([old], processes: [])
    check(store.sessions[old.sessionId] == nil, "a finished transcript without a process isn't added")
    // A session ended through its hook isn't brought back by its transcript.
    store.apply(envelope(["session_id": sid, "hook_event_name": "SessionEnd"]))
    store.applyDiscovery(states, processes: [ClaudeProcess(pid: 4242, cwd: "/tmp/found", tty: nil)])
    check(store.sessions[sid] == nil, "an ended session stays ended")

    // Claude Desktop keeps old Code chats' processes alive: past the limit they leave the idle fold.
    do {
        let desk = SessionStore()
        let at = Date.now
        func state(_ id: String, entry: String, ago: TimeInterval, phase: TranscriptState.Phase) -> TranscriptState {
            var t = TranscriptState(sessionId: id, path: "/x/\(id)", modified: at.addingTimeInterval(-ago), cwd: "/tmp/\(id)", phase: phase)
            t.entrypoint = entry
            t.lastAt = at.addingTimeInterval(-ago)
            t.lastPromptAt = at.addingTimeInterval(-ago - 5)
            t.lastMessage = "Done."
            return t
        }
        let procs = [ClaudeProcess(pid: 501, cwd: "/tmp/old-desk", tty: nil, sessionId: "old-desk"),
                     ClaudeProcess(pid: 502, cwd: "/tmp/new-desk", tty: nil, sessionId: "new-desk"),
                     ClaudeProcess(pid: 503, cwd: "/tmp/old-cli", tty: nil, sessionId: "old-cli")]
        desk.applyDiscovery([state("old-desk", entry: "claude-desktop", ago: 8 * 86400, phase: .done),
                             state("new-desk", entry: "claude-desktop", ago: 3600, phase: .done),
                             state("old-cli", entry: "cli", ago: 8 * 86400, phase: .done)], processes: procs, now: at)
        let ids = Set(desk.listed(at: at).map(\.id))
        check(desk.sessions["old-desk"]?.isQuiet == true && !ids.contains("old-desk") && ids.contains("new-desk"),
              "a Desktop chat idle for over a day leaves the idle fold; a recent one stays")
        check(ids.contains("old-cli"), "an old idle terminal session is still listed")
        desk.desktopIdleLimit = nil
        check(desk.listed(at: at).contains { $0.id == "old-desk" }, "with the limit off every Desktop chat is listed")
        desk.desktopIdleLimit = 24 * 3600
        desk.applyDiscovery([state("old-desk", entry: "claude-desktop", ago: 0, phase: .working)], processes: procs, now: at)
        check(desk.listed(at: at).contains { $0.id == "old-desk" }, "a hidden Desktop chat comes back when it gets busy again")
    }
}

/// Fixture files for the readers, next to this folder: Checks/Fixtures.
let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures")

@MainActor
func runJobChecks() {
    let utc = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let now = try! Date("2026-11-30T12:00:00Z", strategy: .iso8601)

    // Background jobs: ~/.claude/jobs/<id>/state.json.
    let jobs = BackgroundJobs.read(root: fixtures.appendingPathComponent("jobs"), now: now)
    let blocked = jobs.first { $0.id == "a1b2c3d4" }
    check(blocked?.needsYou == true && blocked?.needs == "confirm: remove submissionToken from the payload?",
          "a blocked job needs you, with what it waits for")
    check(blocked?.suggestedReply == "Yes, remove it and update the contract", "a blocked job carries its suggested reply")
    check(blocked?.prs.map(\.label) == ["#8392 widgets"] && blocked?.prs.first?.url != nil, "a job's PR is read from its children")
    check(blocked?.lastText == "Should I remove submissionToken from the payload?", "a job's last words come from its timeline")
    check(blocked?.belongs(to: "05c56469-6824-401c-955e-37c6efb2f6a9") == true && blocked?.title == "Submission refactor",
          "a job is matched to the session it came from")
    check(!jobs.contains { $0.id == "old00001" }, "a finished job older than a day is left out")
    check(!jobs.contains { $0.id == "stale001" }, "a job blocked for more than a week is left out")
    check(!jobs.contains { $0.id == "restor01" },
          "a job blocked since September is left out even after the daemon rewrites its state today")
    let restoredJob = jobs.first { $0.id == "restor02" }
    check(restoredJob.map { abs($0.elapsed(at: now) - 2 * 86400) < 1 } == true,
          "a restored job's wait counts from its last timeline entry, not state.json's updatedAt")
    check(jobs.firstIndex { $0.id == "restor02" }.map { $0 == jobs.count - 1 } == true,
          "a restored job sorts by its last real activity")
    let working = jobs.first { $0.id == "w0rk0001" }
    check(working?.state == .working && working?.tasks == 2 && working?.queued == 1 && working?.prs.count == 1,
          "a working job's progress is read and non-PR children are ignored")
    check(LinkedPR(id: "1", href: "file:///etc/passwd").url == nil, "only web links of a PR open")

    // Cron: next runs of standard 5-field expressions.
    let daily = CronSchedule("0 22 * * *")
    check(daily?.next(after: now, calendar: utc) == now.addingTimeInterval(10 * 3600) && daily?.summary == "Daily 22:00",
          "a daily cron runs next tonight")
    // 30 Nov 2026 is a Monday; Saturday 5 Dec at 12:00 the next weekday run is Monday 8:00.
    let weekdays = CronSchedule("0 8 * * 1-5")
    let saturday = now.addingTimeInterval(5 * 86400)
    check(weekdays?.next(after: saturday, calendar: utc) == saturday.addingTimeInterval(44 * 3600) && weekdays?.summary == "Weekdays 08:00",
          "a weekday cron skips the weekend")
    check(CronSchedule("*/15 * * * *")?.next(after: now.addingTimeInterval(60), calendar: utc) == now.addingTimeInterval(15 * 60),
          "a stepped cron runs on the next step")
    check(CronSchedule("30 9 1 jan,jul *")?.next(after: now, calendar: utc) == (try! Date("2027-01-01T09:30:00Z", strategy: .iso8601)),
          "month names and day of month work")
    check(CronSchedule("0 14 * * 7")?.summary == "Sundays 14:00", "7 means Sunday")
    check(CronSchedule("61 * * * *") == nil && CronSchedule("0 8 * *") == nil, "an unreadable cron is rejected")

    // Claude Desktop: scheduled tasks, their runs, Cowork sessions.
    let snapshot = DesktopActivityReader(base: fixtures.appendingPathComponent("desktop")).read(now: now)
    let store = JobsStore()
    store.load(jobs: jobs, snapshot: snapshot)
    let nightly = store.task("nightly-changelog")
    check(store.tasks.count == 4 && nightly?.nextRun(after: now, calendar: utc) == now.addingTimeInterval(10 * 3600),
          "scheduled tasks are read with their next run")
    check(store.task("backup-check")?.nextRun(after: now) == nil && store.task("quarterly")?.scheduleSummary == "Once",
          "a paused task has no next run; a one-off task says Once")
    check(store.task("inbox-triage")?.skips.count == 1, "skipped runs are read")
    let run = store.scheduledRuns.first
    check(store.scheduledRuns.count == 1 && run.map { store.task($0.scheduledTaskId)?.name } == "Nightly changelog draft"
          && run?.status(at: now) == .finished, "a scheduled run is linked to its task and finished")
    check(!snapshot.sessions.contains { $0.title == "An ordinary Code chat" }, "plain Code chats are left to the hooks")
    check(nightly?.openURL?.absoluteString == "claude://claude.ai/epitaxy/scheduled/nightly-changelog",
          "a Code scheduled task opens its page in Claude Desktop")
    check(run.flatMap { $0.openTarget(task: nightly) } == run?.openURL.map { .link($0, .run) },
          "a run opens its own conversation in Claude Desktop")
    var unnamed = DesktopSession(id: "not-a-session", source: .code)
    unnamed.scheduledTaskId = "nightly-changelog"
    check(unnamed.openTarget(task: nightly) == nightly?.openURL.map { .link($0, .job) },
          "a run without a conversation to open falls back to its job's page")
    check(unnamed.openTarget(task: nil) == .link(URL(string: "claude://claude.ai/epitaxy/scheduled")!, .list),
          "a run without a job falls back to Claude Desktop's scheduled tasks")
    var coworkRun = DesktopSession(id: "local_0123456789ab", source: .cowork)
    coworkRun.scheduledTaskId = "inbox-triage"
    check(coworkRun.openURL?.absoluteString == "claude://claude.ai/cowork/local_0123456789ab",
          "a Cowork run opens at its Cowork conversation")
    let cowork = store.coworkSessions(at: now)
    check(cowork.first?.title == "Q4 vendor contracts review" && cowork.first?.status(at: now) == .needsYou,
          "a Cowork session waiting for the person needs you and comes first")
    check(cowork.contains { $0.title == "Competitor pricing table" && $0.status(at: now) == .running },
          "a Cowork session still working is running")
    check(!cowork.contains { $0.title == "Archived task" }, "archived Cowork sessions are left out")
    check(store.needsYou(at: now), "the store knows something needs you")

    // Claude Desktop chats: read from its query cache, a Snappy-compressed V8 blob in IndexedDB.
    check(ChromiumValue.snappyDecompress([5, 0x04, 0x61, 0x62, 0x0A, 0x01, 0x00]) == Array("abbbb".utf8),
          "Snappy copies overlapping their own output")
    check(ChromiumValue.snappyDecompress([9, 0x00, 0x61, 0x0A, 0x05, 0x00]) == nil, "Snappy pointing before the start is rejected")
    check(ChromiumValue.decodeIndexedDBBlob(Data([0xFF, 0x11, 0x02, 0x40, 0x00])) == nil, "a truncated blob reads as nothing")
    let chats = DesktopChatReader(root: fixtures.appendingPathComponent("desktop-chats")).read(now: now)
    func chat(_ title: String) -> DesktopChat? { chats.first { $0.title == title } }
    check(chats.count == 6 && chat("Old") == nil && chat("Archived") == nil,
          "chats are read from the newest query cache; old and archived ones are left out")
    check(chat("Greeting")?.status(at: now) == .finished && chat("Greeting")?.unreadInClaude == false
          && chat("Greeting")?.lastReply == "Йоу! Чем займёмся?", "a settled, read chat is finished, with its reply")
    check(chat("Trip plan")?.status(at: now) == .running, "a chat Claude is replying in is running")
    check(chat("Quiz")?.status(at: now) == .needsYou, "a chat waiting on the person needs them")
    check(chat("Pending")?.status(at: now) == .running && chat("Pending")?.status(at: now.addingTimeInterval(11 * 60)) == .finished,
          "a sent prompt with nothing settled since is running, until it's long lost")
    check(chat("Stale flag")?.status(at: now) == .finished, "a running flag left over from hours ago isn't believed")
    let essay = chat("Привет, эссе")
    check(essay?.unreadInClaude == true && essay?.lastReply == "Here is the essay." && essay?.orgId == "org-1",
          "an unread reply keeps its first line; the fresher copy of a chat in two lists wins")
    check(essay?.openURL?.absoluteString == "claude://claude.ai/chat/00000004-0000-4000-8000-000000000004",
          "a chat opens at its own page in Claude Desktop")
    check(DesktopChat(id: "../etc").openURL == nil, "only a uuid makes a chat link")
    let chatStore = JobsStore()
    chatStore.load(jobs: [], snapshot: DesktopSnapshot(chats: chats), now: now)
    check(chatStore.chatList(at: now).map(\.title).prefix(4) == ["Quiz", "Pending", "Trip plan", "Привет, эссе"],
          "chats waiting for you come first, then replying, then unread")
    check(chatStore.needsYou(at: now), "a chat waiting for you lights the store")
    if let essay {
        check(chatStore.isUnread(essay, at: now) && !chatStore.isUnread(essay, at: now.addingTimeInterval(13 * 3600)),
              "an unread reply stays unread for half a day at most")
        chatStore.markSeen("chat:" + essay.id, now: now)
        check(!chatStore.isUnread(essay, at: now), "opening a chat from the island reads it")
        var again = essay
        again.settledAt = now.addingTimeInterval(60)
        check(chatStore.isUnread(again, at: now.addingTimeInterval(61)), "a later reply is unread again")
    }

    // Chat turns noticed between loads of Desktop's cache: a prompt going in, a short reply.
    do {
        let url = fixtures.appendingPathComponent("chat-turns/cache.json")
        let cache = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let first = DesktopChatReader.parse(cache)
        func turn(_ id: String) -> DesktopChat { first.first { $0.id.hasPrefix(id) }! }
        check(turn("0000000a").leafId == "leaf-a1", "a chat's newest message id is read from its row")
        let turns = JobsStore()
        turns.load(jobs: [], snapshot: DesktopSnapshot(chats: first), now: now)
        check(turns.chats.allSatisfy { turns.chatStatus($0, at: now) == .finished } && turns.chatArrivals.isEmpty,
              "chats found settled at launch are just finished")
        // A prompt goes in to A (its newest message changes, nothing settles); B's short reply is
        // cached only once done.
        var a = turn("0000000a"), b = turn("0000000b")
        a.leafId = "leaf-a2"
        b.leafId = "leaf-b2"
        b.settledAt = now.addingTimeInterval(3)
        b.readAt = nil
        let t1 = now.addingTimeInterval(5)
        turns.load(jobs: [], snapshot: DesktopSnapshot(chats: [a, b]), now: t1)
        let a1 = turns.chats.first { $0.id == a.id }!, b1 = turns.chats.first { $0.id == b.id }!
        check(turns.chatStatus(a1, at: t1) == .running && a1.startedAt == t1,
              "a new message with no reply settled since is replying, without a cached transcript")
        check(turns.chatStatus(b1, at: t1) == .running && !turns.isUnread(b1, at: t1),
              "a reply that arrived between two reads shows as replying for a moment")
        check(turns.chatStatus(b1, at: t1.addingTimeInterval(5)) == .finished && turns.isUnread(b1, at: t1.addingTimeInterval(5)),
              "then it turns into an unread reply")
        // A's reply settles: it was seen replying, so it doesn't flash again.
        a.leafId = "leaf-a3"
        a.settledAt = now.addingTimeInterval(8)
        a.readAt = nil
        let t2 = now.addingTimeInterval(10)
        turns.load(jobs: [], snapshot: DesktopSnapshot(chats: [a, b]), now: t2)
        let a2 = turns.chats.first { $0.id == a.id }!
        check(turns.chatStatus(a2, at: t2) == .finished && turns.isUnread(a2, at: t2) && a2.pendingSince == nil,
              "a reply seen being written turns unread as soon as it settles")
        // A prompt with no settle is let go after ten minutes.
        a.leafId = "leaf-a4"
        let t3 = now.addingTimeInterval(20)
        turns.load(jobs: [], snapshot: DesktopSnapshot(chats: [a, b]), now: t3)
        let a3 = turns.chats.first { $0.id == a.id }!
        check(a3.status(at: t3) == .running && a3.status(at: t3.addingTimeInterval(11 * 60)) == .finished,
              "a new message that never gets a reply stops replying after ten minutes")

        // Claude Desktop closed mid-reply: its cache stops changing and stops vouching for it.
        var live = DesktopChat(id: "0000000c-0000-4000-8000-00000000000c")
        live.isLive = true
        live.liveSince = now.addingTimeInterval(-120)
        live.cacheAt = now.addingTimeInterval(-60)
        check(live.status(at: now) == .running, "a live chat in a fresh cache is replying")
        live.cacheAt = now.addingTimeInterval(-11 * 60)
        check(live.status(at: now) == .finished, "a live chat in a cache untouched for ten minutes isn't replying")
        var sent = DesktopChat(id: "0000000d-0000-4000-8000-00000000000d")
        sent.lastPromptAt = now.addingTimeInterval(-30)
        sent.cacheAt = now.addingTimeInterval(-30)
        check(sent.status(at: now) == .running && sent.status(at: now.addingTimeInterval(10 * 60 + 1)) == .finished,
              "a prompt sent before Desktop closed isn't replying once the cache goes quiet")
    }

    // Jobs are recurring scheduled tasks only: a one-off task and a background agent job aren't.
    check(store.recurringTasks.map(\.id).sorted() == ["backup-check", "inbox-triage", "nightly-changelog"],
          "a one-off task isn't a job")
    check(store.recurringRuns.count == 1, "runs of recurring tasks are the jobs' runs")

    // Recent runs: the newest run of each job, newest first, up to a limit.
    func recentRun(_ id: String, task: String?, ago: TimeInterval) -> DesktopSession {
        var s = DesktopSession(id: id, source: .code)
        s.scheduledTaskId = task
        s.createdAt = now.addingTimeInterval(-ago)
        return s
    }
    let history = [recentRun("a3", task: "a", ago: 10), recentRun("b2", task: "b", ago: 20), recentRun("a2", task: "a", ago: 30),
                   recentRun("c1", task: "c", ago: 40), recentRun("a1", task: "a", ago: 50), recentRun("d1", task: "d", ago: 60)]
    check(JobsStore.latestPerJob(history, limit: 3).map(\.id) == ["a3", "b2", "c1"], "recent runs are one per job, newest first, up to the limit")
    check(JobsStore.latestPerJob(history, limit: 10).map(\.id) == ["a3", "b2", "c1", "d1"], "a limit above the jobs lists each job once")
    check(JobsStore.latestPerJob(history, limit: 0).isEmpty, "a zero limit lists nothing")
    check(JobsStore.latestPerJob([recentRun("x", task: nil, ago: 1), recentRun("y", task: nil, ago: 2)], limit: 3).count == 2,
          "runs without a job aren't merged")

    // A day of the week strip, opened: that day's runs, skipped slots and runs still to come.
    do {
        func at(_ iso: String) -> Date { try! Date(iso, strategy: .iso8601) }
        var daily = ScheduledTask(id: "daily", name: "Daily", source: .code)
        daily.cron = CronSchedule("0 22 * * *")
        var morning = ScheduledTask(id: "morning", name: "Morning", source: .code)
        morning.cron = CronSchedule("0 8 * * *")
        morning.skips = [at("2026-11-29T08:00:00Z")]
        var once = ScheduledTask(id: "once", name: "Once", source: .code)
        once.fireAt = at("2026-11-30T15:00:00Z")
        func dayRun(_ id: String, _ task: String, _ iso: String) -> DesktopSession {
            var s = DesktopSession(id: "local_\(id)", source: .code)
            s.scheduledTaskId = task
            s.createdAt = at(iso)
            return s
        }
        let dayStore = JobsStore(jobsRoot: fixtures, desktopBase: fixtures)
        dayStore.load(jobs: [], snapshot: DesktopSnapshot(tasks: [daily, morning, once], sessions: [
            dayRun("d28", "daily", "2026-11-28T22:00:00Z"), dayRun("d29", "daily", "2026-11-29T22:00:00Z"),
            dayRun("m30", "morning", "2026-11-30T08:00:00Z"), dayRun("o30", "once", "2026-11-30T09:00:00Z"),
        ]), now: now)
        let today = dayStore.day(now, now: now, calendar: utc)
        check(today.runs.map(\.id) == ["local_m30"] && today.upcoming == [JobsDay.Slot(taskId: "daily", at: at("2026-11-30T22:00:00Z"))]
              && today.skipped.isEmpty, "today lists its job runs and what's still to come, not a one-off task")
        let yesterday = dayStore.day(now.addingTimeInterval(-86400), now: now, calendar: utc)
        check(yesterday.runs.map(\.id) == ["local_d29"] && yesterday.upcoming.isEmpty
              && yesterday.skipped == [JobsDay.Slot(taskId: "morning", at: at("2026-11-29T08:00:00Z"))],
              "a past day lists its runs and skipped slots, nothing to come")
        let tomorrow = dayStore.day(now.addingTimeInterval(86400), now: now, calendar: utc)
        check(tomorrow.runs.isEmpty && tomorrow.upcoming.map(\.taskId) == ["morning", "daily"],
              "a future day lists its scheduled runs in order")
        check(dayStore.day(at("2026-11-20T12:00:00Z"), now: now, calendar: utc).isEmpty, "a quiet day is empty")
    }

    // Claude Code's saved crons: recurring, unexpired ones only, from the projects it knows,
    // never looking into folders guarded by a privacy prompt.
    let project = fixtures.appendingPathComponent("cli/project").path
    let cronData = FileManager.default.contents(atPath: project + "/.claude/scheduled_tasks.json")!
    let crons = ClaudeCodeCronReader.parse(cronData, project: project, now: now)
    check(crons.map(\.name).sorted() == ["Check CI for flaky tests", "Weekly dependency report"],
          "recurring crons are read; expired, one-shot and broken ones are left out")
    check(crons.allSatisfy { $0.openTarget(sessions: []) == nil }, "a cron with no open session in its project has nowhere to open")
    check(crons.allSatisfy { $0.source == .cli && $0.isRecurring && $0.openURL == nil && $0.cwd == project }
          && crons.first { $0.name == "Check CI for flaky tests" }?.lastRunAt == now.addingTimeInterval(-20 * 60),
          "a Claude Code cron is a CLI job with its last run")
    let home = "/Users/me"
    check(ClaudeCodeCronReader.isProtected("/Users/me/Documents/app", home: home)
          && ClaudeCodeCronReader.isProtected("/Users/me/Desktop", home: home)
          && !ClaudeCodeCronReader.isProtected("/Users/me/Projects/app", home: home)
          && !ClaudeCodeCronReader.isProtected("/Users/me/DocumentsOld", home: home),
          "folders behind a privacy prompt are skipped")
    let configDir = FileManager.default.temporaryDirectory.appendingPathComponent("cron-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
    let config = configDir.appendingPathComponent(".claude.json")
    try! JSONSerialization.data(withJSONObject: ["projects": [project: [String: Any](), "/nonexistent/x": [String: Any]()]])
        .write(to: config)
    check(ClaudeCodeCronReader(config: config, home: configDir).read(now: now).count == 2,
          "crons are found through the projects in ~/.claude.json")

    // Projects behind a privacy prompt: the hook reports their scheduled_tasks.json, the app keeps it.
    do {
        let reported = try! HookEnvelope.decode(Data(contentsOf: fixtures.appendingPathComponent("cli/hook-envelope-crons.json")))
        // The same report for a protected folder of this run's home.
        let docs = configDir.path + "/Documents/hostinger/app"
        let report = ScheduledTasksReport(project: docs, contents: reported.scheduledTasks?.contents)
        check(reported.payload.hookEventName == "PostToolUse" && reported.scheduledTasks?.project == "/Users/me/Documents/hostinger/app"
              && reported.scheduledTasks?.contents == String(data: cronData, encoding: .utf8),
              "the hook's envelope carries a project's crons file")
        check(envelope(["hook_event_name": "Stop"]).scheduledTasks == nil, "an older hook's envelope has no crons")
        let odd = try? HookEnvelope.decode(JSONSerialization.data(withJSONObject: [
            "source": "claude", "scheduled_tasks": "garbage",
            "payload": ["hook_event_name": "Stop", "session_id": "s1"],
        ]))
        check(odd?.payload.hookEventName == "Stop" && odd?.scheduledTasks.map { ReportedCrons().apply($0) } == false,
              "a malformed crons report doesn't cost the event and is ignored")

        let saved = configDir.appendingPathComponent("support/reported-crons.json")
        let store = ReportedCrons()
        store.restore(from: saved)
        let protectedConfig = configDir.appendingPathComponent("protected.json")
        try! JSONSerialization.data(withJSONObject: ["projects": [project: [String: Any](), docs: [String: Any]()]])
            .write(to: protectedConfig)
        let reader = ClaudeCodeCronReader(config: protectedConfig, home: configDir, reported: store)
        check(reader.read(now: now).count == 2, "a protected project's crons aren't read directly")
        check(store.apply(report) && !store.apply(report), "a report is taken once")
        let merged = reader.read(now: now)
        check(merged.count == 4 && merged.filter { $0.cwd == docs }.map(\.name).sorted()
              == ["Check CI for flaky tests", "Weekly dependency report"]
              && Set(merged.map(\.id)).count == 4,
              "reported crons are merged with the ones read directly")
        store.apply(ScheduledTasksReport(project: project, contents: #"{"tasks":[]}"#))
        check(reader.read(now: now).count == 4, "a project read directly ignores its report")
        let relaunched = ReportedCrons()
        relaunched.restore(from: saved)
        check(ClaudeCodeCronReader(config: protectedConfig, home: configDir, reported: relaunched).read(now: now).count == 4,
              "reported crons survive a restart")
        check(store.apply(ScheduledTasksReport(project: docs, contents: #"{"tasks": []}"#)) && reader.read(now: now).count == 2,
              "an emptied file drops the project's crons")
        store.apply(report)
        check(store.apply(ScheduledTasksReport(project: docs, contents: nil)) && reader.read(now: now).count == 2,
              "a removed file drops the project's crons")
        let afterRemoval = ReportedCrons()
        afterRemoval.restore(from: saved)
        check(afterRemoval.files().isEmpty, "the removal is saved too")
        check(!store.apply(ScheduledTasksReport(project: "relative/path", contents: String(data: cronData, encoding: .utf8))),
              "a report for a relative path is ignored")
    }

    // The collapsed jobs badges count runs of recurring jobs only.
    func badgeRun(_ id: String, task: String, finished: Bool = false, needs: Bool = false) -> DesktopSession {
        var s = DesktopSession(id: "local_\(id)", source: .code)
        s.scheduledTaskId = task
        s.createdAt = now.addingTimeInterval(-600)
        s.lastTurnEdgeAt = finished ? now.addingTimeInterval(-30) : now.addingTimeInterval(-600)
        s.lastActivityAt = finished ? now.addingTimeInterval(-30) : now.addingTimeInterval(-2)
        s.completedTurns = finished ? 1 : 0
        s.needsInput = needs
        return s
    }
    var recurring = ScheduledTask(id: "nightly", name: "Nightly", source: .code)
    recurring.cron = CronSchedule("0 22 * * *")
    var oneShot = ScheduledTask(id: "once", name: "Once", source: .code)
    oneShot.fireAt = now.addingTimeInterval(-900)
    var bgBlocked = BackgroundJob(id: "j3")
    bgBlocked.state = .blocked
    let badgeStore = JobsStore(jobsRoot: fixtures, desktopBase: fixtures)
    badgeStore.load(jobs: [bgBlocked], snapshot: DesktopSnapshot(), now: now)
    check(badgeStore.badge(at: now).count == 0 && !badgeStore.badge(at: now).needsYou,
          "a background agent job is not a jobs-badge item")
    badgeStore.load(jobs: [bgBlocked], snapshot: DesktopSnapshot(tasks: [oneShot],
        sessions: [badgeRun("o1", task: "once"), badgeRun("o2", task: "once", finished: true)]), now: now)
    check(badgeStore.badge(at: now) == (0, false, 0, false), "a one-off task and its runs are left out of the badges")
    var earlier = badgeRun("old", task: "nightly", finished: true)
    earlier.createdAt = now.addingTimeInterval(-2 * 86400)
    earlier.lastTurnEdgeAt = now.addingTimeInterval(-2 * 86400 + 60)
    earlier.lastActivityAt = earlier.lastTurnEdgeAt
    var live = badgeRun("r1", task: "nightly")
    badgeStore.load(jobs: [], snapshot: DesktopSnapshot(tasks: [recurring, oneShot], sessions: [earlier, live]), now: now)
    check(badgeStore.badge(at: now) == (1, false, 0, true),
          "a recurring job shows the clock; a run under way is running; one finished days before the island saw it isn't unread")
    var reports: [[String]] = []
    badgeStore.onReport = { reports.append($0.map(\.key)) }
    check(reports.isEmpty, "runs found already finished never report")
    live = badgeRun("r1", task: "nightly", finished: true)
    badgeStore.load(jobs: [], snapshot: DesktopSnapshot(tasks: [recurring, oneShot], sessions: [earlier, live]), now: now.addingTimeInterval(5))
    check(badgeStore.badge(at: now).unread == 1 && badgeStore.oldestUnread(at: now)?.key == "run:local_r1",
          "a recurring run that finishes while watched is unread, so the clock blinks")
    check(badgeStore.oldestUnreadRun(at: now)?.id == "local_r1", "the oldest unread run is found to open its response")
    check(reports == [["run:local_r1"]], "a run that finishes while watched reports once, so the island can open it")
    badgeStore.load(jobs: [], snapshot: DesktopSnapshot(tasks: [recurring, oneShot], sessions: [earlier, live]), now: now.addingTimeInterval(6))
    check(reports.count == 1, "a report arrives once, not on every load")
    check(badgeStore.light(at: now) == .unread, "an unread report lights the clock amethyst")
    badgeStore.markSeen("run:local_r1", now: now.addingTimeInterval(10))
    check(badgeStore.badge(at: now).unread == 0, "opening the run reads it")
    let seenFile = FileManager.default.temporaryDirectory.appendingPathComponent("seen-\(UUID().uuidString).json")
    badgeStore.save(to: seenFile, now: now)
    let restored = JobsStore(jobsRoot: fixtures, desktopBase: fixtures)
    restored.restore(from: seenFile)
    restored.load(jobs: [], snapshot: DesktopSnapshot(tasks: [recurring], sessions: [earlier, live]), now: now)
    check(restored.badge(at: now).unread == 0, "read runs stay read across a restart")
    restored.load(jobs: [], snapshot: DesktopSnapshot(tasks: [recurring], sessions: [badgeRun("n1", task: "nightly", needs: true)]), now: now)
    check(restored.badge(at: now).needsYou && !restored.badge(at: now).running, "a run waiting for you makes the clock amber")
    check(restored.light(at: now) == .needsYou, "a run waiting for you lights the clock amber")

    // Removing a background job, chat or Cowork session from the island: it stays out across
    // restarts and comes back only after new activity, not when Claude Code rewrites its state.
    var removedJob = BackgroundJob(id: "rm1")
    removedJob.state = .blocked
    removedJob.activityAt = now.addingTimeInterval(-90 * 24 * 3600)
    removedJob.updatedAt = now.addingTimeInterval(-60)
    var removedChat = DesktopChat(id: "chat-rm")
    removedChat.settledAt = now.addingTimeInterval(-600)
    var removedCowork = DesktopSession(id: "local_cw", source: .cowork)
    removedCowork.needsInput = true
    removedCowork.lastActivityAt = now.addingTimeInterval(-300)
    let removals = JobsStore(jobsRoot: fixtures, desktopBase: fixtures)
    removals.load(jobs: [removedJob], snapshot: DesktopSnapshot(sessions: [removedCowork], chats: [removedChat]), now: now)
    removals.dismiss("job:rm1", now: now)
    removals.dismiss("chat:chat-rm", now: now)
    removals.dismiss("cowork:local_cw", now: now)
    check(removals.jobs.isEmpty && removals.chats.isEmpty && removals.coworkSessions(at: now).isEmpty && !removals.needsYou(at: now),
          "a removed job, chat or Cowork session leaves the island at once and stops asking for you")
    var restarted = removedJob
    restarted.updatedAt = now.addingTimeInterval(30)
    removals.load(jobs: [restarted], snapshot: DesktopSnapshot(sessions: [removedCowork], chats: [removedChat]), now: now.addingTimeInterval(30))
    check(removals.jobs.isEmpty && removals.chats.isEmpty, "a removed job stays out when only its state file is rewritten")
    let removedFile = FileManager.default.temporaryDirectory.appendingPathComponent("removed-\(UUID().uuidString).json")
    removals.save(to: removedFile)
    let relaunched = JobsStore(jobsRoot: fixtures, desktopBase: fixtures)
    relaunched.restore(from: removedFile)
    relaunched.load(jobs: [restarted], snapshot: DesktopSnapshot(sessions: [removedCowork], chats: [removedChat]), now: now.addingTimeInterval(60))
    check(relaunched.jobs.isEmpty && relaunched.chats.isEmpty && relaunched.coworkSessions(at: now).isEmpty,
          "removals survive a restart")
    var active = restarted
    active.activityAt = now.addingTimeInterval(120)
    var replied = removedChat
    replied.lastPromptAt = now.addingTimeInterval(120)
    relaunched.load(jobs: [active], snapshot: DesktopSnapshot(chats: [replied]), now: now.addingTimeInterval(130))
    check(relaunched.jobs.map(\.id) == ["rm1"] && relaunched.chats.map(\.id) == ["chat-rm"] && relaunched.dismissed["cowork:local_cw"] != nil,
          "a removed job or chat comes back once it does something new")

    // The clock's light, most urgent first: needs you, unread, running, idle; none without jobs.
    check(JobsLight(count: 0, needsYou: true, unread: 2, running: true) == nil, "no recurring jobs, no clock")
    check(JobsLight(count: 1, needsYou: true, unread: 2, running: true) == .needsYou, "needing you beats an unread report")
    check(JobsLight(count: 1, needsYou: false, unread: 1, running: true) == .unread, "an unread report beats a run under way")
    check(JobsLight(count: 1, needsYou: false, unread: 0, running: true) == .running, "a run under way is running")
    check(JobsLight(count: 2, needsYou: false, unread: 0, running: false) == .idle, "nothing happening is idle")
    // A run that waited for you, was opened and then finished reports again and is unread.
    let flow = JobsStore(jobsRoot: fixtures, desktopBase: fixtures)
    var flowReports = 0
    flow.onReport = { _ in flowReports += 1 }
    flow.load(jobs: [], snapshot: DesktopSnapshot(tasks: [recurring], sessions: [badgeRun("w1", task: "nightly", needs: true)]), now: now)
    check(flow.light(at: now) == .needsYou, "waiting: amber")
    flow.markSeen("run:local_w1", now: now.addingTimeInterval(-60))
    flow.load(jobs: [], snapshot: DesktopSnapshot(tasks: [recurring], sessions: [badgeRun("w1", task: "nightly", finished: true)]), now: now)
    check(flow.light(at: now) == .unread && flowReports == 1, "waiting, then finished: no longer amber but unread, and reported")
    flow.markSeen("run:local_w1", now: now)
    check(flow.light(at: now) == .idle, "reading the report puts the clock to rest")

    // A run's response: Claude Desktop's summary from the record, Claude's final message from
    // the run's transcript once read.
    let summarized = DesktopActivityReader.parseSession(Data(#"""
        {"sessionId": "local_s1", "cliSessionId": "55555555-5555-4555-8555-555555555555", "scheduledTaskId": "nightly",
         "completedTurns": 1, "postTurnSummary": {"status_category": "blocked", "status_detail": "Draft ready",
         "needs_action": "Pick a title", "summarizes_uuid": "x"}, "turnWrapUp": {"description": "The draft is ready."}}
        """#.utf8), source: .code)
    check(summarized?.summary == "Draft ready" && summarized?.needsAction == "Pick a title"
          && summarized?.wrapUp == "The draft is ready.", "a run's summary, needed action and wrap-up are read")
    let transcripts = FileManager.default.temporaryDirectory.appendingPathComponent("tr-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: transcripts.appendingPathComponent("-Users-me-api"), withIntermediateDirectories: true)
    try! (#"{"type":"user","message":{"role":"user","content":"go"},"timestamp":"2026-11-30T10:00:00Z"}"# + "\n"
          + #"{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Changelog drafted: 6 features."}]},"timestamp":"2026-11-30T10:01:00Z"}"#)
        .write(to: transcripts.appendingPathComponent("-Users-me-api/55555555-5555-4555-8555-555555555555.jsonl"), atomically: true, encoding: .utf8)
    let responseStore = JobsStore(jobsRoot: fixtures, desktopBase: fixtures, transcriptsRoot: transcripts)
    if let summarized {
        check(responseStore.response(for: summarized) == "The draft is ready.", "before its transcript is read a run shows the wrap-up")
        responseStore.fetchResponseNow(for: summarized)
        check(responseStore.response(for: summarized) == "Changelog drafted: 6 features.",
              "a run's response is Claude's final message from its transcript")
        var demo = summarized
        demo.response = "Given"
        check(responseStore.response(for: demo) == "Given", "a response the record carries comes first")
    }
    check(TranscriptScanner.lastMessage(sessionId: "../etc", root: transcripts) == nil, "only a session id is looked up")

    // Subagents of subagents name their parent in their metadata.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nest-\(UUID().uuidString)")
    let subagents = dir.appendingPathComponent("s1/subagents")
    try! FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
    try! #"{"description":"Plan","spawnDepth":1}"#.write(to: subagents.appendingPathComponent("agent-p1.meta.json"), atomically: true, encoding: .utf8)
    try! #"{"description":"Dig","parentAgentId":"p1","spawnDepth":2}"#.write(to: subagents.appendingPathComponent("agent-c1.meta.json"), atomically: true, encoding: .utf8)
    let transcript = dir.appendingPathComponent("s1.jsonl").path
    let infos = Transcript.subagents(sessionTranscript: transcript)
    check(infos.first { $0.id == "c1" }?.parentId == "p1" && infos.first { $0.id == "p1" }?.parentId == nil,
          "a subagent's parent is read from its metadata")
    let sessions = SessionStore()
    sessions.apply(envelope(["hook_event_name": "UserPromptSubmit", "transcript_path": transcript]))
    sessions.apply(envelope(["hook_event_name": "PreToolUse", "tool_name": "Agent", "tool_input": ["description": "Other"]]))
    sessions.apply(envelope(["hook_event_name": "SubagentStart", "agent_id": "c1"]))
    check(sessions.sessions["s1"]?.subagents.first?.parentId == "p1" && sessions.sessions["s1"]?.pendingAgentTasks.count == 1,
          "a nested subagent hangs off its parent and leaves the top-level launch alone")
}

/// Sessions with no conversation left to go back to leave the list; idle but live ones stay.
@MainActor
func runLivenessChecks() {
    let now = Date.now
    func session(_ id: String, pid: Int32?, status: SessionStatus = .idle, lastEvent: TimeInterval = -60,
                 discovered: Bool = false) -> AgentSession {
        var s = AgentSession(id: id, startedAt: now.addingTimeInterval(-3600), lastEventAt: now.addingTimeInterval(lastEvent))
        s.pid = pid
        s.status = status
        s.discovered = discovered
        return s
    }
    let started = now.addingTimeInterval(-600)
    let running = ProcessFacts(alive: true, startedAt: started)
    let mine = ClaudeProcessRecord(pid: 10, sessionId: "a", startedAt: started, updatedAt: now)
    check(SessionLiveness.verdict(for: session("a", pid: 10), process: running, record: mine, now: now) == .live,
          "an idle session whose process runs it stays")
    check(SessionLiveness.verdict(for: session("a", pid: 10), process: .gone, record: nil, now: now) != .live,
          "a session whose process exited goes")
    check(SessionLiveness.verdict(for: session("a", pid: 10, lastEvent: -900), process: running, record: nil, now: now) != .live,
          "a pid taken by a process started after the last event goes")
    let other = ClaudeProcessRecord(pid: 10, sessionId: "b", startedAt: started, updatedAt: now)
    check(SessionLiveness.verdict(for: session("a", pid: 10), process: running, record: other, now: now) != .live,
          "a session whose process moved on to another conversation goes")
    check(SessionLiveness.verdict(for: session("a", pid: 10, status: .working), process: running, record: other, now: now) == .live,
          "a working session is never dropped for a mismatched record")
    check(SessionLiveness.verdict(for: session("a", pid: nil, lastEvent: -180), process: nil, record: nil, now: now) != .live,
          "a quiet session without a process goes")
    var unread = session("a", pid: nil, status: .done, lastEvent: -180)
    unread.finishedAt = now.addingTimeInterval(-180)
    check(SessionLiveness.verdict(for: unread, process: nil, record: nil, now: now) == .live,
          "an unread finish without a process stays a while")

    // Claude Code's record of a process.
    let record = ClaudeSessionRegistry.decode(Data(#"{"pid":33668,"sessionId":"s-bg","kind":"bg","jobId":"6f7d709c","startedAt":1796049706335,"updatedAt":1796049706349}"#.utf8), pid: 33668)
    check(record?.sessionId == "s-bg" && record?.jobId == "6f7d709c" && record?.isBackgroundJob == true,
          "a background job's process record names its job")
    check(ClaudeSessionRegistry.decode(Data(#"{"pid":1,"sessionId":"x"}"#.utf8), pid: 2) == nil, "a record for another pid is ignored")

    // prune: validates restored sessions against the processes running now.
    let store = SessionStore()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)")
    let file = dir.appendingPathComponent("sessions.json")
    let saved = [session("live", pid: 10), session("gone", pid: 11), session("moved", pid: 12),
                 session("pidless", pid: nil, lastEvent: -600, discovered: true), session("job", pid: nil, lastEvent: -600)]
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try! JSONEncoder().encode(saved).write(to: file)
    let probe = ProcessProbe(
        facts: { [10, 12, 13].contains($0) ? ProcessFacts(alive: true, startedAt: started) : .gone },
        records: { [ClaudeProcessRecord(pid: 10, sessionId: "live", startedAt: started, updatedAt: now),
                    ClaudeProcessRecord(pid: 12, sessionId: "new-chat", startedAt: started, updatedAt: now),
                    ClaudeProcessRecord(pid: 13, sessionId: "job", kind: "bg", jobId: "6f7d709c", startedAt: started, updatedAt: now)] })
    store.restore(from: file, probe: probe)
    store.prune(now: now, probe: probe)
    check(store.sessions["live"] != nil, "an idle session with its live process stays after a restart")
    check(store.sessions["gone"] == nil && store.sessions["moved"] == nil && store.sessions["pidless"] == nil,
          "closed sessions don't survive a restart")
    check(store.sessions["job"]?.pid == 13 && store.sessions["job"]?.jobId == "6f7d709c",
          "a background job's session gets its process and job from Claude Code's record")
    check(store.dropIfUnreachable(sessionId: "live", now: now, probe: probe) == false && store.sessions["live"] != nil,
          "a click that finds no window keeps a session whose Claude still runs")

    // Discovery: a finished transcript in a folder where Claude runs another conversation is history.
    let done = TranscriptState(sessionId: "closed", path: "/x", modified: now, cwd: "/home", phase: .done)
    let busy = ClaudeProcess(pid: 20, cwd: "/home", tty: "ttys000", sessionId: "someone-else")
    store.applyDiscovery([done], processes: [busy], now: now)
    check(store.sessions["closed"] == nil, "another conversation's process doesn't bring back a closed one")
    let owned = ClaudeProcess(pid: 21, cwd: "/elsewhere", tty: "ttys001", sessionId: "closed")
    store.applyDiscovery([done], processes: [owned], now: now)
    check(store.sessions["closed"]?.pid == 21, "the process Claude Code says runs a conversation is its own")

    // Ended sessions stay ended across a restart.
    store.apply(envelope(["session_id": "closed", "hook_event_name": "SessionEnd"]))
    store.save(to: file)
    let restarted = SessionStore()
    restarted.restore(from: file, probe: probe)
    restarted.applyDiscovery([done], processes: [owned], now: now)
    check(restarted.sessions["closed"] == nil, "a session that ended before a restart isn't rediscovered")
}

/// Claude Desktop chats follow the same lifecycle as terminal ones, and background jobs are
/// listed with the jobs rather than as sessions.
@MainActor
func runLifecycleChecks() {
    let now = Date.now
    let iso = { (d: Date) in ISO8601DateFormatter().string(from: d) }

    // Claude Desktop queues <task-notification> lines after a finished turn without starting another.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("life-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("desk.jsonl")
    try! """
    {"type":"user","cwd":"/tmp/desk","entrypoint":"claude-desktop","timestamp":"\(iso(now.addingTimeInterval(-60)))","message":{"role":"user","content":"go"}}
    {"type":"assistant","entrypoint":"claude-desktop","timestamp":"\(iso(now.addingTimeInterval(-30)))","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Done."}]}}
    {"type":"system","subtype":"stop_hook_summary","timestamp":"\(iso(now.addingTimeInterval(-30)))"}
    {"type":"user","entrypoint":"claude-desktop","timestamp":"\(iso(now.addingTimeInterval(-29)))","message":{"role":"user","content":"<task-notification>\\n<status>completed</status>\\n</task-notification>"}}
    """.write(to: file, atomically: true, encoding: .utf8)
    let desk = TranscriptScanner.read(path: file.path, sessionId: "desk", modified: now, now: now)
    check(desk?.phase == .done && desk?.lastMessage == "Done." && desk?.entrypoint == "claude-desktop",
          "a Desktop transcript ending in a queued task notification reads as done, not working")
    check(TranscriptScanner.read(path: file.path, sessionId: "desk", modified: now, now: now.addingTimeInterval(3600))?.phase == .done,
          "and it never goes stale into idle")

    // A Desktop chat found from its transcript after it finished, while the island ran: unread.
    let store = SessionStore()
    store.launchedAt = now.addingTimeInterval(-600)
    let owner = ClaudeProcess(pid: 31, cwd: "/tmp/desk", tty: nil, sessionId: "desk")
    store.applyDiscovery([desk!], processes: [owner], now: now)
    check(store.sessions["desk"]?.termProgram == "claude-desktop" && store.sessions["desk"]?.isUnseen == true
          && store.sessions["desk"]?.displayGroup == .finished,
          "a Desktop chat that finished while the island ran shows as an unread finish, not idle")
    let early = SessionStore()
    early.launchedAt = now.addingTimeInterval(3600)
    early.applyDiscovery([desk!], processes: [owner], now: now)
    check(early.sessions["desk"]?.isQuiet == true, "one that finished long before the island started is idle")

    // A hook session that missed a whole turn (prompt and Stop lost while the island restarted).
    let hooked = SessionStore()
    hooked.processRecord = { _ in nil }
    hooked.apply(envelope(["session_id": "desk", "hook_event_name": "SessionStart"]), at: now.addingTimeInterval(-300))
    check(hooked.sessions["desk"]?.isQuiet == true, "a just-opened chat is idle")
    hooked.applyDiscovery([desk!], processes: [owner], now: now)
    check(hooked.sessions["desk"]?.status == .done && hooked.sessions["desk"]?.isUnseen == true
          && hooked.sessions["desk"]?.lastMessage == "Done.",
          "a turn finished after the last hook event is picked up as unread")
    hooked.markSeen(sessionId: "desk", now: now)
    hooked.applyDiscovery([desk!], processes: [owner], now: now.addingTimeInterval(30))
    check(hooked.sessions["desk"]?.isQuiet == true, "once seen it folds into idle and stays there")

    // A turn that stopped on an API error hasn't been seen either.
    hooked.apply(envelope(["session_id": "err", "hook_event_name": "UserPromptSubmit", "prompt": "go"]))
    hooked.apply(envelope(["session_id": "err", "hook_event_name": "StopFailure"]))
    check(hooked.sessions["err"]?.isUnseen == true && hooked.sessions["err"]?.displayGroup == .finished,
          "an API error stop is an unread finish, not idle")
    hooked.apply(envelope(["session_id": "esc", "hook_event_name": "UserPromptSubmit", "prompt": "go"]))
    hooked.apply(envelope(["session_id": "esc", "hook_event_name": "Notification", "notification_type": "idle_prompt",
                           "message": "Claude is waiting for your input"]))
    check(hooked.sessions["esc"]?.isQuiet == true, "an Esc by the user is idle")

    // Background jobs (`claude --bg`): known by Claude Code's record of their process.
    let jobs = SessionStore()
    jobs.processRecord = { pid in
        pid == 33668 ? ClaudeProcessRecord(pid: 33668, sessionId: "bg", kind: "bg", jobId: "6f7d709c") : nil
    }
    var signals = 0
    jobs.onSignal = { if case .done = $0 { signals += 1 } }
    let bgEvent = { (payload: [String: Any]) in
        var full: [String: Any] = ["session_id": "bg", "cwd": "/tmp/bg"]
        full.merge(payload) { _, new in new }
        let data = try! JSONSerialization.data(withJSONObject: ["source": "claude", "claude_pid": 33668, "payload": full])
        jobs.apply(try! HookEnvelope.decode(data))
    }
    bgEvent(["hook_event_name": "UserPromptSubmit", "prompt": "go"])
    bgEvent(["hook_event_name": "Stop", "last_assistant_message": "Waiting for approval"])
    jobs.apply(envelope(["session_id": "cli", "hook_event_name": "SessionStart"]))
    check(jobs.sessions["bg"]?.jobId == "6f7d709c", "a background job's session is known by its process record")
    check(!jobs.listed.contains { $0.id == "bg" } && !jobs.sorted.contains { $0.id == "bg" } && jobs.listed.count == 1,
          "a background job isn't listed as a session, idle fold included")
    check(signals == 0, "a background job's finish doesn't peek as a session's")
    let only = SessionStore()
    only.applyDiscovery([TranscriptState(sessionId: "found-bg", path: "/x", modified: now, cwd: "/tmp/bg", phase: .working)],
                        processes: [ClaudeProcess(pid: 40, cwd: "/tmp/bg", tty: nil, sessionId: "found-bg", jobId: "j1")], now: now)
    check(only.sessions["found-bg"]?.jobId == "j1" && only.listed.isEmpty && !only.isAnyWorking,
          "a background job found from its transcript isn't listed or counted either")
}

runLivenessChecks()
runJobChecks()
runCloudJobChecks()
runJobResultChecks()
runJobLinkChecks()
runLifecycleChecks()
runOrderChecks()
runBusyChecks()
runListChecks()
runPanelChecks()
runJQChecks()
runPageChecks()
runAgentProcessChecks()
runAppPresenceChecks()
runSettingsWindowChecks()
runInterruptChecks()
runShellCommandChecks()
runIdleStateChecks()
runWorkflowChecks()
runOrbitChecks()
runSwipeChecks()
runGeometryChecks()
runCloseAnimationChecks()
runUpdateChecks()
runPerfChecks()
runReplyChecks()
runReplyCapabilityChecks()

print(failures == 0 ? "All checks passed." : "\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
