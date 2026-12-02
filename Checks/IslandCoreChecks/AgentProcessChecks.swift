// Claude Code runs a background subagent as a `claude -p` process with a session of its own,
// started by the launching session's process. It shows as that session's subagent (from the
// session's subagent files), never as a session of its own.
import Foundation
import IslandCore

@MainActor
func runAgentProcessChecks() {
    let now = Date()
    // Claude Code's records of three processes (Checks/Fixtures/cli/sessions): a terminal session,
    // the background subagent it launched, and an unrelated terminal session.
    let records = ClaudeSessionRegistry.all(root: fixtures.appendingPathComponent("cli/sessions"))
    let parent = "f661544e-0000-4000-8000-000000000001"
    let agent = "a316d283-0000-4000-8000-000000000002"
    let other = "fffd0242-0000-4000-8000-000000000003"
    // Who started whom: the terminal's Claude by Claude Code's launcher (no record), the agent by
    // the terminal's Claude.
    let parents: [Int32: Int32] = [3082: 1354, 25207: 3082, 13642: 13311]
    let probe = ProcessProbe(facts: { ProcessFacts(alive: true, parentPid: parents[$0]) }, records: { records })
    check(records.count == 3, "the process record fixtures are read")
    check(probe.launcher(of: 25207) == parent, "a subagent's process is launched by its session's")
    check(probe.launcher(of: 3082) == nil && probe.launcher(of: 13642) == nil,
          "a terminal's Claude is launched by no conversation")

    // Hook events from the subagent's own process.
    let store = SessionStore()
    store.processRecord = { pid in records.first { $0.pid == pid } }
    store.launcher = { probe.launcher(of: $0) }
    var peeks: [String] = []
    store.onSignal = { if case let .done(id, _, _, _) = $0 { peeks.append(id) } }
    let event = { (session: String, pid: Int32, payload: [String: Any]) in
        var full: [String: Any] = ["session_id": session, "cwd": "/Users/me"]
        full.merge(payload) { _, new in new }
        let data = try! JSONSerialization.data(withJSONObject: ["source": "claude", "claude_pid": pid, "payload": full])
        store.apply(try! HookEnvelope.decode(data), at: now)
    }
    event(parent, 3082, ["hook_event_name": "UserPromptSubmit", "prompt": "go"])
    event(parent, 3082, ["hook_event_name": "PreToolUse", "tool_name": "Agent",
                         "tool_input": ["description": "Script E3", "subagent_type": "general-purpose"]])
    event(agent, 25207, ["hook_event_name": "UserPromptSubmit", "prompt": "Script E3"])
    event(agent, 25207, ["hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": ["command": "ls"],
                         "cwd": "/Users/me/Desktop/prague/_build"])
    event(other, 13642, ["hook_event_name": "SessionStart"])
    check(store.sessions[agent]?.launchedBy == parent, "a subagent's own session knows the session that launched it")
    check(store.listed.map(\.id).sorted() == [other, parent].sorted(),
          "a background subagent's own session isn't listed as a session")
    event(agent, 25207, ["hook_event_name": "Stop", "last_assistant_message": "E3 written."])
    check(!peeks.contains(agent), "a background subagent's finish doesn't peek as a session's")
    let rows = IslandLists.compose(sessions: store, jobs: JobsStore(), now: now)
    check(!rows.contains { $0.id == agent } && rows.filter { $0.kind == "session" && $0.page == "Code" }.count == 2,
          "the lists show the subagent's session nowhere")

    // Found from its transcript while its process runs.
    let found = SessionStore()
    let procs = [ClaudeProcess(pid: 3082, cwd: "/Users/me", tty: "ttys001", sessionId: parent, parentPid: 1354),
                 ClaudeProcess(pid: 25207, cwd: "/Users/me", tty: nil, sessionId: agent, parentPid: 3082)]
    let working = { (id: String) in
        var t = TranscriptState(sessionId: id, path: "/x/\(id).jsonl", modified: now, cwd: "/Users/me", phase: .working)
        t.lastAt = now
        return t
    }
    found.applyDiscovery([working(parent), working(agent)], processes: procs, now: now)
    check(found.sessions[agent]?.launchedBy == parent && found.listed.map(\.id) == [parent],
          "a background subagent's session found from its transcript isn't listed either")

    // Saved before the island restarted, without knowing it was a subagent's.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-proc-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("sessions.json")
    var saved = [AgentSession(id: parent, startedAt: now, lastEventAt: now), AgentSession(id: agent, startedAt: now, lastEventAt: now)]
    saved[0].pid = 3082
    saved[1].pid = 25207
    try! JSONEncoder().encode(saved).write(to: file)
    let restored = SessionStore()
    restored.restore(from: file, probe: probe)
    check(restored.sessions[agent]?.launchedBy == parent && restored.listed.map(\.id) == [parent],
          "a restored subagent's session is recognised by its process")
}
