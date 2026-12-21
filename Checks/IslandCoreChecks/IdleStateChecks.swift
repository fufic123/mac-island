// IDLE-STATE REGRESSION SUITE.
//
// Guards the one thing the island must get right: whether a session is shown working (Running),
// waiting on the user (Needs you), finished and unread (Finished), or idle. Sessions have been
// shown idle too early again and again (a "!" command running, a subagent ending a turn while it
// waits on its own background task, an orchestrating session whose turn ended while its agents
// work, a long tool call, …), and each fix was broken by the next change.
//
// Every scenario here drives the real SessionStore the way the app does: hook events in order,
// the session's transcript and its subagents' metadata and transcripts written to a temp folder,
// Claude Code's process record (~/.claude/sessions/<pid>.json) and its shell children stubbed,
// and the clock moved by hand. After each step, `tick()` runs what the app's refresh loop runs
// (subagent scan, Esc check, "!" command check, transcript discovery, prune) and the check reads
// the group the list shows the session under.
//
// If one of these fails, the island would show a session wrongly again: fix the code, not the
// check. A deliberate change of behaviour needs the user's agreement first.
import Foundation
import IslandCore

/// What a scenario's session sees of the machine: its Claude process, Claude Code's record of
/// that process, and the shells it started. Changed by the scenario between steps.
private final class World: @unchecked Sendable {
    var alive = true
    var record: ClaudeProcessRecord?
    var shells: [ShellCommand] = []
    /// Other processes: pid → (parent pid, record).
    var others: [Int32: (parent: Int32?, record: ClaudeProcessRecord?)] = [:]
}

@MainActor
private final class Scenario {
    nonisolated static let pid: Int32 = 77
    let store = SessionStore()
    fileprivate let world = World()
    let id: String
    let cwd = "/tmp/idle-suite"
    let root: URL
    let transcript: URL
    var agents: URL { root.appendingPathComponent(id + "/subagents") }
    var now: Date
    var doneSignals = 0
    /// Lines written to the session's transcript so far.
    private var lines: [String] = []
    private var agentLines: [String: [String]] = [:]

    init(_ name: String, at start: Date) {
        id = name
        now = start
        root = FileManager.default.temporaryDirectory.appendingPathComponent("idle-\(name)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        transcript = root.appendingPathComponent(name + ".jsonl")
        let world = world
        store.launchedAt = start.addingTimeInterval(-3600)
        store.processRecord = { pid in
            pid == Scenario.pid ? (world.alive ? world.record : nil) : world.others[pid]?.record
        }
        store.shellProbe = { pids in world.shells.filter { pids.contains($0.parentPid) } }
        let probe = self.probe
        store.launcher = { probe.launcher(of: $0) }
        store.onSignal = { [weak self] in if case .done = $0 { self?.doneSignals += 1 } }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var probe: ProcessProbe {
        let world = world
        return ProcessProbe(
            facts: { pid in
                if pid == Scenario.pid { return world.alive ? ProcessFacts(alive: true) : .gone }
                return world.others[pid].map { ProcessFacts(alive: true, parentPid: $0.parent) } ?? .gone
            },
            records: { (world.alive ? [world.record].compactMap { $0 } : []) + world.others.values.compactMap(\.record) })
    }

    var s: AgentSession? { store.sessions[id] }
    /// The group the island lists the session under; nil when it isn't listed.
    var shown: SessionGroup? { store.listed(at: now).first { $0.id == id }?.displayGroup }

    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }

    // MARK: Hook events

    /// The terminal the hooks say Claude runs in ("claude-desktop" for Claude Desktop).
    var term = "iTerm.app"

    func hook(_ event: String, _ extra: [String: Any] = [:], session: String? = nil, pid: Int32 = Scenario.pid) {
        var payload: [String: Any] = ["session_id": session ?? id, "cwd": cwd, "hook_event_name": event,
                                      "transcript_path": transcript.path]
        payload.merge(extra) { _, new in new }
        var outer: [String: Any] = ["source": "claude", "claude_pid": pid, "payload": payload]
        outer["term_program"] = term
        let data = try! JSONSerialization.data(withJSONObject: outer)
        store.apply(try! HookEnvelope.decode(data), at: now)
    }

    func prompt(_ text: String = "Do the thing") {
        hook("UserPromptSubmit", ["prompt": text])
        write(Line.prompt(text, at: now))
    }

    func tool(_ name: String = "Bash", agent: String? = nil, _ input: [String: Any] = ["command": "swift build"]) {
        var extra: [String: Any] = ["tool_name": name, "tool_input": input]
        if let agent { extra["agent_id"] = agent; extra["agent_type"] = "general-purpose" }
        hook("PreToolUse", extra)
        if agent == nil { write(Line.toolUse(name, at: now)) }
    }

    func toolDone(agent: String? = nil) {
        var extra: [String: Any] = ["tool_name": "Bash"]
        if let agent { extra["agent_id"] = agent; extra["agent_type"] = "general-purpose" }
        hook("PostToolUse", extra)
        if agent == nil { write(Line.toolResult(at: now)) }
    }

    func stop(_ message: String = "All done.") {
        write(Line.endTurn(message, at: now))
        hook("Stop", ["last_assistant_message": message])
    }

    func idlePrompt() {
        hook("Notification", ["notification_type": "idle_prompt", "message": "Claude is waiting for your input"])
    }

    /// The turn launches a Task-tool subagent, which starts.
    func launch(_ agent: String, _ description: String, meta extra: [String: Any] = ["requestShape": "background"],
                parent: String? = nil) {
        if parent == nil {
            tool("Agent", ["description": description, "subagent_type": "general-purpose"])
        }
        var meta: [String: Any] = ["agentType": "general-purpose", "description": description]
        if let parent { meta["parentAgentId"] = parent }
        meta.merge(extra) { _, new in new }
        writeMeta(agent, meta)
        hook("SubagentStart", ["agent_id": agent, "agent_type": "general-purpose"])
        agentWrite(agent, Line.toolUse("Bash", at: now))
    }

    func writeMeta(_ agent: String, _ meta: [String: Any]) {
        try! FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try! JSONSerialization.data(withJSONObject: meta).write(to: agents.appendingPathComponent("agent-\(agent).meta.json"))
    }

    func agentWrite(_ agent: String, _ line: String) {
        agentLines[agent, default: []].append(line)
        let url = agents.appendingPathComponent("agent-\(agent).jsonl")
        try! FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try! (agentLines[agent]!.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    }

    func agentState(_ agent: String) -> Subagent.State? { s?.subagents.first { $0.id == agent }?.state }

    // MARK: Background work of the main conversation

    /// The main conversation launches a dynamic workflow (the Workflow tool's result).
    func launchWorkflow(_ run: String, task: String, name: String) {
        tool("Workflow", ["script": "export const meta = { name: '\(name)' }"])
        write(Line.make("user", at: now, ["content": [["type": "tool_result", "tool_use_id": "w", "content": "Workflow launched in background. Task ID: \(task)"]]],
                        ["toolUseResult": ["status": "async_launched", "taskId": task, "taskType": "local_workflow",
                                           "workflowName": name, "runId": run]]))
        toolDone()
    }

    /// The main conversation starts a background shell (Bash with run_in_background).
    func launchShell(_ task: String) {
        tool("Bash", ["command": "npm run dev", "run_in_background": true])
        write(Line.make("user", at: now, ["content": [["type": "tool_result", "tool_use_id": "b", "content": "Command running in background with ID: \(task)"]]],
                        ["toolUseResult": ["stdout": "", "stderr": "", "backgroundTaskId": task]]))
        toolDone()
    }

    /// Lines the workflow's journal has so far.
    private var journal: [String: [String]] = [:]

    func journal(_ run: String, _ entry: [String: Any]) {
        journal[run, default: []].append(String(decoding: try! JSONSerialization.data(withJSONObject: entry), as: UTF8.self))
        let dir = agents.appendingPathComponent("workflows/\(run)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("journal.jsonl")
        try! (journal[run]!.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Claude Code's notice that a background task is over, queued and handed to Claude.
    func taskOver(_ task: String, status: String = "completed") {
        let text = "<task-notification>\n<task-id>\(task)</task-id>\n<status>\(status)</status>\n<summary>Task finished</summary>\n</task-notification>"
        write(Line.make("queue-operation", at: now, [:], ["operation": "enqueue", "content": text]))
        write(Line.make("user", at: now, ["role": "user", "content": text]))
    }

    /// The line Claude Code writes after each turn, counting the work it left running.
    func turnEnd(workflows: Int = 0, agents: Int = 0) {
        var extra: [String: Any] = ["subtype": "turn_duration", "durationMs": 1000, "isSidechain": false]
        if workflows > 0 { extra["pendingWorkflowCount"] = workflows }
        if agents > 0 { extra["pendingBackgroundAgentCount"] = agents }
        write(Line.make("system", at: now, [:], extra))
    }

    var workflow: WorkflowRun? { s?.background?.workflows.first }

    // MARK: Transcript and process

    func write(_ line: String) {
        lines.append(line)
        try! (lines.joined(separator: "\n") + "\n").write(to: transcript, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: transcript.path)
    }

    /// Claude Code's record of the process: "busy", "idle", "waiting", or nil for none.
    func record(_ status: String?, since: Date? = nil) {
        world.record = status.map {
            ClaudeProcessRecord(pid: Scenario.pid, sessionId: id, kind: "interactive", updatedAt: since ?? now,
                                status: $0, statusUpdatedAt: since ?? now)
        }
    }

    // MARK: The app's refresh loop

    /// What the island runs on its timers and file events. Move the clock at least 6 s between
    /// ticks: the subagent scan runs at most every 5 s.
    func tick() {
        store.discoverSubagents(now: now)
        store.checkInterrupts(now: now)
        store.checkShellCommands(now: now)
        store.applyDiscovery(discovered(), processes: processes(), now: now)
        store.prune(now: now, probe: probe)
    }

    /// Ticks every `step` seconds for `duration`; true when `ok` held after each one.
    func holds(for duration: TimeInterval, every step: TimeInterval = 60, _ ok: () -> Bool) -> Bool {
        var all = true
        var elapsed: TimeInterval = 0
        while elapsed < duration {
            advance(step)
            elapsed += step
            tick()
            all = all && ok()
        }
        return all
    }

    /// The transcripts discovery would read now (as TranscriptIndex.recent does).
    private func discovered() -> [TranscriptState] {
        guard let stamp = (try? FileManager.default.attributesOfItem(atPath: transcript.path))?[.modificationDate] as? Date,
              now.timeIntervalSince(stamp) < 15 * 60,
              let state = TranscriptScanner.read(path: transcript.path, sessionId: id, modified: stamp, now: now),
              let at = state.lastAt, now.timeIntervalSince(at) < 15 * 60
        else { return [] }
        return [state]
    }

    private func processes() -> [ClaudeProcess] {
        guard world.alive else { return [] }
        return [ClaudeProcess(pid: Scenario.pid, cwd: cwd, tty: "ttys001", sessionId: world.record?.sessionId)]
    }
}

/// Transcript lines as Claude Code writes them.
private enum Line {
    static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    static func make(_ type: String, at: Date, _ message: [String: Any], _ extra: [String: Any] = [:]) -> String {
        var obj: [String: Any] = ["type": type, "timestamp": iso(at), "cwd": "/tmp/idle-suite", "message": message]
        obj.merge(extra) { _, new in new }
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    static func prompt(_ text: String, at: Date) -> String { make("user", at: at, ["role": "user", "content": text]) }

    static func toolUse(_ name: String, id: String = UUID().uuidString, at: Date) -> String {
        make("assistant", at: at, ["stop_reason": "tool_use",
                                    "content": [["type": "tool_use", "id": id, "name": name, "input": [String: Any]()]]])
    }

    static func toolResult(id: String = "x", at: Date) -> String {
        make("user", at: at, ["content": [["type": "tool_result", "tool_use_id": id, "content": "ok"]]])
    }

    static func endTurn(_ text: String, at: Date) -> String {
        make("assistant", at: at, ["stop_reason": "end_turn", "content": [["type": "text", "text": text]]])
    }

    static func interrupted(at: Date) -> String {
        make("user", at: at, ["content": [["type": "text", "text": "[Request interrupted by user for tool use]"]]])
    }

    static func taskNotification(at: Date) -> String {
        make("user", at: at, ["content": "<task-notification>CI finished</task-notification>"])
    }
}

@MainActor
func runIdleStateChecks() {
    let t0 = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))

    // MARK: Timeouts the rest of this suite depends on
    check(SessionStore.staleAfter == 30 * 60 && SessionLiveness.pidlessQuietLimit == 2 * 60
          && TranscriptScanner.workingQuietLimit == 10 * 60 && SessionStore.shellReplyWindow == 2 * 60
          && SessionStore.interruptRecheckDelay == 4.5,
          "[idle] the liveness, quiet and grace timeouts are unchanged")

    // MARK: A plain turn
    do {
        let sc = Scenario("plain", at: t0)
        sc.hook("SessionStart")
        check(sc.shown == .idle, "[idle] a new session is idle")
        sc.record("busy")
        sc.prompt("Refactor the parser")
        check(sc.shown == .running, "[idle] a prompt makes it running at once")
        check(sc.holds(for: 12 * 60) { sc.shown == .running },
              "[idle] long thinking (12 min, no events, transcript untouched) stays running")
        sc.tool("Bash", ["command": "swift test"])
        check(sc.holds(for: 60 * 60) { sc.shown == .running },
              "[idle] a tool call running an hour with no events stays running")
        sc.toolDone()
        sc.advance(5)
        sc.stop("The parser is refactored.")
        check(sc.shown == .finished && sc.s?.isBusy == false && sc.doneSignals == 1,
              "[idle] a real Stop is an unread finish at once, with one done peek")
        sc.record("idle")
        sc.advance(6)
        sc.tick()
        check(sc.shown == .finished && sc.s?.wasInterrupted == false, "[idle] and the refresh loop leaves it finished")
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        check(sc.shown == .idle, "[idle] once seen it's idle")
        sc.advance(60)
        sc.idlePrompt()
        check(sc.shown == .idle && sc.s?.status == .waitingForInput, "[idle] Claude's idle prompt keeps it idle")
        check(sc.holds(for: 3 * 3600, every: 600) { sc.shown == .idle }, "[idle] an idle session with a live process stays listed")
        sc.world.alive = false
        sc.advance(10)
        sc.tick()
        check(sc.s == nil && sc.shown == nil, "[idle] its process exiting removes it")
    }
    do {
        // The process exits mid-turn (terminal closed): gone, not stuck running.
        let sc = Scenario("killed", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.tool()
        sc.world.alive = false
        sc.advance(10)
        sc.tick()
        check(sc.s == nil && !sc.store.isAnyWorking, "[idle] a session whose process died mid-turn is gone, not running")
        // SessionEnd removes it and transcript discovery doesn't bring it back.
        let end = Scenario("ended", at: t0)
        end.record("busy")
        end.prompt()
        end.stop()
        end.hook("SessionEnd")
        end.advance(6)
        end.tick()
        check(end.s == nil, "[idle] SessionEnd removes the session for good")
    }
    do {
        // A brief "idle" in the process record mid-turn is a turn ending normally; only one that
        // lasts with no Stop is an Esc.
        let sc = Scenario("grace", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.advance(30)
        sc.record("idle")
        sc.advance(2)
        sc.tick()
        check(sc.shown == .running, "[idle] a process record idle for 2 s mid-turn is still running (grace)")
        sc.advance(3)
        sc.stop()
        check(sc.shown == .finished && sc.s?.wasInterrupted == false, "[idle] and its Stop makes it an unread finish, not an Esc")
    }

    // MARK: Waiting on the user
    do {
        let sc = Scenario("permission", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.tool("Bash", ["command": "rm -rf build"])
        sc.hook("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "rm -rf build"]])
        sc.record("waiting")
        check(sc.shown == .needsYou, "[idle] a permission prompt needs the user")
        check(sc.holds(for: 45 * 60) { sc.shown == .needsYou },
              "[idle] a permission prompt left 45 min stays under Needs you, never idle or dropped")
        sc.record("busy")
        sc.toolDone()
        check(sc.shown == .running, "[idle] approved in the terminal: running again")

        sc.hook("Notification", ["notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"])
        check(sc.shown == .needsYou, "[idle] a permission notification alone needs the user too")
        sc.toolDone()
        sc.tool("AskUserQuestion", ["questions": [["question": "Which branch?"]]])
        check(sc.shown == .needsYou && sc.s?.status == .question, "[idle] a question needs the user")
        sc.record("waiting")
        check(sc.holds(for: 20 * 60) { sc.shown == .needsYou }, "[idle] an unanswered question stays under Needs you")
        sc.record("busy")
        sc.toolDone()
        check(sc.shown == .running, "[idle] answered: running again")
    }
    do {
        // A subagent asks; the others' tool calls don't settle its request.
        let sc = Scenario("agent-permission", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("a", "Fix the build")
        sc.launch("b", "Write the docs")
        sc.hook("PermissionRequest", ["tool_name": "Bash", "agent_id": "a", "tool_input": ["command": "make"]])
        sc.tool("Edit", agent: "b", ["file_path": "/tmp/README.md"])
        check(sc.shown == .needsYou, "[idle] a subagent's permission prompt isn't cleared by another subagent's tool call")
        sc.toolDone(agent: "a")
        check(sc.shown == .running, "[idle] the asking subagent's tool result: running again")
    }

    do {
        // A subagent's prompt denied in the terminal sends no tool result; its next tool call settles it.
        let sc = Scenario("agent-permission-denied", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("a", "Fix the build")
        sc.launch("b", "Write the docs")
        sc.hook("PermissionRequest", ["tool_name": "Bash", "agent_id": "a", "tool_input": ["command": "make"]])
        check(sc.shown == .needsYou, "[idle] a subagent's permission prompt needs the user")
        sc.tool("Read", agent: "a", ["file_path": "/tmp/x"])
        check(sc.shown == .running && sc.s?.pendingPermission == nil,
              "[idle] the asking subagent moves on after a denial: no stale lock")
    }

    // MARK: Esc and errors
    do {
        let sc = Scenario("esc-tool", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.tool()
        sc.advance(10)
        sc.tick()
        check(sc.shown == .running, "[idle] mid tool call: running")
        sc.advance(10)
        sc.write(Line.interrupted(at: sc.now))
        sc.record("idle")
        sc.tick()
        check(sc.shown == .idle && sc.s?.wasInterrupted == true && sc.s?.isUnseen == false && sc.doneSignals == 0,
              "[idle] Esc during a tool call: idle, not an unread finish")
        sc.advance(20)
        sc.record("busy")
        sc.prompt("Try again")
        sc.advance(10)
        sc.tick()
        check(sc.shown == .running, "[idle] a new prompt after Esc runs, and the old marker doesn't stop it")
    }
    do {
        let sc = Scenario("esc-thinking", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.advance(20)
        sc.idlePrompt()
        check(sc.shown == .idle && sc.s?.wasInterrupted == true, "[idle] Esc while thinking (idle prompt mid-turn): idle at once")
        let rec = Scenario("esc-record", at: t0)
        rec.record("busy")
        rec.prompt()
        rec.advance(20)
        rec.record("idle")
        rec.advance(6)
        rec.tick()
        check(rec.shown == .idle && rec.s?.wasInterrupted == true && rec.s?.isUnseen == false,
              "[idle] Esc while thinking (process record idle, no Stop): idle within the grace")
    }
    do {
        // A rate limit or overload ends the turn with StopFailure and no Stop.
        let sc = Scenario("api-error", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("a", "Fix the build")
        sc.advance(30)
        sc.hook("StopFailure", ["error": "rate_limit"])
        check(sc.s?.isBusy == false && sc.shown == .finished && sc.s?.lastMessage?.contains("API error") == true
              && sc.agentState("a") == .stopped,
              "[idle] an API error ends the turn: not running, shown as an unread error, its subagents stopped")
    }

    // MARK: Subagents (1958d61, 10bdf0b, 7628c7a, 7c79929)
    do {
        // A background subagent ends its turn while it waits on a monitor of its own; Claude Code
        // sends SubagentStop for that turn. Only its metadata's "finished" or its handback ends it.
        let sc = Scenario("bg-wait", at: t0)
        sc.record("busy")
        sc.prompt("Ship it and watch CI")
        sc.launch("w", "Watch CI")
        sc.advance(5)
        sc.stop("Started an agent to watch CI.")
        check(sc.shown == .running, "[idle] the session's turn ended while its subagent works: running")
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        sc.record("idle")
        sc.advance(60)
        sc.idlePrompt()
        check(sc.shown == .running && sc.store.isAnyWorking, "[idle] seen, and at Claude's idle prompt, it's still running")
        sc.agentWrite("w", Line.endTurn("Waiting for the CI monitor.", at: sc.now))
        sc.hook("SubagentStop", ["agent_id": "w", "agent_type": "general-purpose",
                                 "last_assistant_message": "Waiting for the CI monitor."])
        check(sc.agentState("w") == .running && sc.shown == .running,
              "[idle] SubagentStop on a turn that ended on a wait doesn't end a subagent whose metadata tells its finish")
        sc.advance(6)
        sc.tick()
        check(sc.agentState("w") == .running && sc.shown == .running,
              "[idle] its end_turn in the transcript doesn't end it either")
        check(sc.holds(for: 20 * 60) { sc.shown == .running }, "[idle] it waits 20 min on its monitor: still running")
        sc.agentWrite("w", Line.taskNotification(at: sc.now))
        sc.agentWrite("w", Line.toolUse("Bash", at: sc.now))
        sc.tool("Bash", agent: "w", ["command": "gh pr checks"])
        sc.advance(6)
        sc.tick()
        check(sc.shown == .running, "[idle] it carries on when the monitor reports")
        sc.writeMeta("w", ["agentType": "general-purpose", "description": "Watch CI", "requestShape": "background", "finished": true])
        sc.advance(6)
        sc.tick()
        check(sc.agentState("w") == .done && sc.shown == .idle && !sc.store.isAnyWorking,
              "[idle] \"finished\" in its metadata ends it, and the seen session is idle")
    }
    do {
        // The same with Claude Code's handback, and without SubagentStop.
        let sc = Scenario("handback", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("h", "Review the diff")
        sc.advance(5)
        sc.stop()
        sc.advance(60)
        sc.agentWrite("h", Line.endTurn("Waiting on the build.", at: sc.now))
        sc.tick()
        check(sc.shown == .running, "[idle] a background subagent waiting after end_turn keeps the session running")
        sc.hook("PreToolUse", ["agent_id": "h", "agent_type": "general-purpose", "tool_name": "SubagentHandback"])
        sc.agentWrite("h", Line.toolUse("SubagentHandback", id: "hb", at: sc.now))
        sc.agentWrite("h", Line.toolResult(id: "hb", at: sc.now))
        sc.advance(6)
        sc.tick()
        check(sc.agentState("h") == .done && sc.shown == .finished, "[idle] its handback ends it: the session's turn is an unread finish")
        sc.advance(60)
        sc.hook("PreToolUse", ["agent_id": "h", "agent_type": "general-purpose", "tool_name": "SubagentHandback"])
        check(sc.agentState("h") == .done, "[idle] a late handback call doesn't revive it")
    }
    do {
        // Older metadata, without requestShape: an end_turn or a SubagentStop is its last word.
        let sc = Scenario("legacy", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("o", "Old style", meta: [:])
        sc.launch("q", "Old stop", meta: [:])
        sc.advance(5)
        sc.stop()
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        sc.advance(30)
        sc.agentWrite("o", Line.endTurn("Done.", at: sc.now))
        sc.hook("SubagentStop", ["agent_id": "q", "agent_type": "general-purpose", "last_assistant_message": "Done."])
        sc.advance(6)
        sc.tick()
        check(sc.agentState("o") == .done && sc.agentState("q") == .done && sc.shown == .idle,
              "[idle] legacy subagents end on end_turn and on SubagentStop")
        // Revived: it calls a tool again (not its handback).
        sc.advance(30)
        sc.tool("Bash", agent: "q", ["command": "gh run watch"])
        check(sc.agentState("q") == .running && sc.shown == .running, "[idle] a done subagent calling a tool is running again")
        // Revived: it writes its transcript again, well after it was taken for done.
        sc.advance(30)
        sc.agentWrite("o", Line.toolUse("Bash", at: sc.now))
        sc.advance(6)
        sc.tick()
        check(sc.agentState("o") == .running && sc.shown == .running, "[idle] a done subagent writing its transcript again is running")
    }
    do {
        // Three subagents finishing in every order, each its own way: the session runs until the
        // last one ends, then it's an unread finish.
        let ids = ["x", "y", "z"]
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        for order in orders {
            let sc = Scenario("order-\(order.map(String.init).joined())", at: t0)
            sc.record("busy")
            sc.prompt()
            for id in ids { sc.launch(id, "Task \(id)") }
            sc.advance(5)
            sc.stop()
            var ok = sc.shown == .running
            for (n, i) in order.enumerated() {
                let id = ids[i]
                sc.advance(60)
                switch id {
                case "x":
                    // Metadata says finished.
                    sc.agentWrite(id, Line.endTurn("x done", at: sc.now))
                    sc.writeMeta(id, ["agentType": "general-purpose", "description": "Task x", "requestShape": "background", "finished": true])
                case "y":
                    // Handback.
                    sc.agentWrite(id, Line.toolUse("SubagentHandback", id: "hb-y", at: sc.now))
                    sc.agentWrite(id, Line.toolResult(id: "hb-y", at: sc.now))
                default:
                    // SubagentStop, then metadata.
                    sc.agentWrite(id, Line.endTurn("z done", at: sc.now))
                    sc.hook("SubagentStop", ["agent_id": id, "agent_type": "general-purpose", "last_assistant_message": "z done"])
                    sc.writeMeta(id, ["agentType": "general-purpose", "description": "Task z", "requestShape": "background", "finished": true])
                }
                sc.tick()
                let last = n == order.count - 1
                ok = ok && sc.agentState(id) == .done && sc.shown == (last ? .finished : .running)
            }
            check(ok, "[idle] three subagents ending in order \(order.map { ids[$0] }.joined()): running until the last, then finished")
        }
    }
    do {
        // A subagent of a subagent still at work keeps the session running after its parent ends.
        let sc = Scenario("nested", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("outer", "Plan")
        sc.launch("inner", "Implement", parent: "outer")
        sc.advance(5)
        sc.stop()
        sc.advance(60)
        sc.writeMeta("outer", ["agentType": "general-purpose", "description": "Plan", "requestShape": "background", "finished": true])
        sc.agentWrite("outer", Line.endTurn("Planned.", at: sc.now))
        sc.agentWrite("inner", Line.toolUse("Edit", at: sc.now))
        sc.tick()
        check(sc.agentState("outer") == .done && sc.agentState("inner") == .running && sc.shown == .running,
              "[idle] a nested subagent still at work keeps the session running")
    }
    do {
        // A subagent quietly running one long tool: still running at 29 min, stopped past 30
        // (nothing is written then: it died with its session).
        let sc = Scenario("quiet-agent", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("l", "Long build")
        sc.advance(5)
        sc.stop()
        check(sc.holds(for: 29 * 60) { sc.shown == .running }, "[idle] a subagent silent for 29 min keeps its session running")
        sc.advance(2 * 60)
        sc.tick()
        check(sc.agentState("l") == .stopped && sc.shown == .finished, "[idle] past 30 min of silence it no longer does")
    }
    do {
        // A new prompt keeps the subagents still at work.
        let sc = Scenario("new-turn", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("k", "Keep going")
        sc.advance(5)
        sc.stop()
        sc.advance(30)
        sc.prompt("Meanwhile, look at this")
        sc.advance(5)
        sc.stop()
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        check(sc.agentState("k") == .running && sc.shown == .running, "[idle] a later turn doesn't drop a running subagent")
    }
    do {
        // Subagents never show as sessions of their own.
        let sc = Scenario("not-sessions", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("a", "Fix the build")
        sc.tool("Bash", agent: "a")
        sc.hook("PreToolUse", ["agent_id": "fork", "tool_name": "Read"])
        check(sc.store.sessions.count == 1 && sc.s?.subagents.map(\.id) == ["a"],
              "[idle] a subagent's events update its session, never a session of their own; forks stay hidden")
        // A background subagent run as its own `claude -p` process (pid 88, started by 77).
        sc.world.others[88] = (Scenario.pid, ClaudeProcessRecord(pid: 88, sessionId: "child", kind: "interactive", status: "busy"))
        sc.hook("UserPromptSubmit", ["prompt": "Fix the build", "transcript_path": "/tmp/idle-suite-child.jsonl"], session: "child", pid: 88)
        sc.hook("PreToolUse", ["tool_name": "Bash"], session: "child", pid: 88)
        check(sc.store.sessions["child"]?.launchedBy == sc.id && sc.store.listed(at: sc.now).map(\.id) == [sc.id],
              "[idle] a background subagent's own process session isn't listed")
        sc.hook("Stop", ["last_assistant_message": "Fixed."], session: "child", pid: 88)
        check(sc.doneSignals == 0, "[idle] nor does its finish peek")
    }

    // MARK: "!" commands (e11481e)
    do {
        let sc = Scenario("bang", at: t0)
        sc.record("busy")
        sc.prompt("Prepare the release")
        sc.advance(5)
        sc.stop("Ready.")
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        sc.record("idle")
        sc.advance(60)
        // The user runs `!./scripts/release.sh`: no hook event, the record turns busy, zsh starts.
        let shell = ShellCommand(pid: 500, parentPid: Scenario.pid, command: "./scripts/release.sh", startedAt: sc.now)
        sc.world.shells = [shell]
        sc.record("busy")
        sc.advance(1)
        sc.tick()
        check(sc.shown == .running && sc.s?.isRunningShell == true, "[idle] a \"!\" command makes the session running")
        sc.idlePrompt()
        sc.record("idle")
        check(sc.holds(for: 20 * 60) { sc.shown == .running },
              "[idle] it stays running for the whole command (20 min), whatever the prompt and record say")
        sc.world.shells = []
        sc.advance(6)
        sc.tick()
        check(sc.shown == .idle && sc.s?.isRunningShell == false, "[idle] when the shell exits it's back as it was (idle)")
        sc.advance(5)
        sc.stop("The release script succeeded.")
        check(sc.shown == .idle && sc.doneSignals == 1, "[idle] Claude's reply to the output is no new unread finish")
    }
    do {
        // Unread before the command: unread after it.
        let sc = Scenario("bang-unread", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.advance(5)
        sc.stop()
        sc.advance(30)
        sc.world.shells = [ShellCommand(pid: 501, parentPid: Scenario.pid, command: "make", startedAt: sc.now)]
        sc.advance(1)
        sc.tick()
        check(sc.shown == .running, "[idle] a \"!\" command after an unread finish runs")
        sc.world.shells = []
        sc.advance(6)
        sc.tick()
        check(sc.shown == .finished, "[idle] and leaves the finish unread")
        // A shell Claude's own tool call started before the last event isn't a "!" command.
        sc.world.shells = [ShellCommand(pid: 502, parentPid: Scenario.pid, command: "ls", startedAt: sc.now.addingTimeInterval(-60))]
        sc.advance(6)
        sc.tick()
        check(sc.s?.isRunningShell == false && sc.shown == .finished, "[idle] a shell older than the last event isn't one")
    }

    // MARK: Transcript discovery next to hooks
    do {
        // A lost Stop: the transcript ended the turn after the last event.
        let sc = Scenario("lost-stop", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.tool()
        sc.advance(30)
        sc.write(Line.endTurn("Done without a Stop.", at: sc.now))
        sc.advance(25)
        sc.tick()
        check(sc.shown == .finished && sc.s?.lastMessage == "Done without a Stop.", "[idle] a lost Stop is read from the transcript as a finish")
        // A lost UserPromptSubmit: a prompt typed after the last event.
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        sc.advance(30)
        sc.write(Line.prompt("Next", at: sc.now))
        sc.advance(25)
        sc.tick()
        check(sc.shown == .running, "[idle] a lost prompt event is read from the transcript as running")
    }
    do {
        // A session the hooks never reported (started before the island), found from its
        // transcript and process.
        let sc = Scenario("found", at: t0)
        sc.record("busy")
        sc.write(Line.prompt("Long migration", at: sc.now))
        sc.write(Line.toolUse("Bash", at: sc.now))
        sc.advance(6)
        sc.tick()
        check(sc.shown == .running && sc.s?.discovered == true, "[idle] a session found mid-turn is running")
        check(sc.holds(for: 9 * 60) { sc.shown == .running }, "[idle] its quiet tool call stays running for 9 min")
        check(sc.holds(for: 30 * 60) { sc.shown == .running },
              "[idle] and past the transcript's quiet limit while its process record says busy")
        sc.write(Line.endTurn("Migrated.", at: sc.now))
        sc.record("idle")
        sc.advance(6)
        sc.tick()
        check(sc.shown == .finished, "[idle] its transcript ending the turn makes it an unread finish")
        // With no process record to vouch for it, a turn quiet past 10 min is taken as dead.
        let bare = Scenario("found-bare", at: t0)
        bare.write(Line.prompt("Long migration", at: bare.now))
        bare.write(Line.toolUse("Bash", at: bare.now))
        bare.advance(6)
        bare.tick()
        let early = bare.holds(for: 9 * 60) { bare.shown == .running }
        bare.advance(2 * 60)
        bare.tick()
        check(early && bare.shown == .idle, "[idle] without a process record a found turn quiet for over 10 min is idle, not before")
    }

    // MARK: Liveness without a process
    do {
        var working = AgentSession(id: "p", startedAt: t0, lastEventAt: t0)
        working.status = .working
        check(SessionLiveness.verdict(for: working, process: nil, record: nil, now: t0.addingTimeInterval(3 * 3600)) == .live,
              "[idle] a working session without a pid is never dropped")
        var unread = working
        unread.status = .done
        unread.finishedAt = t0
        check(SessionLiveness.verdict(for: unread, process: nil, record: nil, now: t0.addingTimeInterval(29 * 60)) == .live
              && SessionLiveness.verdict(for: unread, process: nil, record: nil, now: t0.addingTimeInterval(31 * 60)) != .live,
              "[idle] an unread finish without a pid stays 30 min")
        var quiet = working
        quiet.status = .idle
        check(SessionLiveness.verdict(for: quiet, process: nil, record: nil, now: t0.addingTimeInterval(60)) == .live
              && SessionLiveness.verdict(for: quiet, process: nil, record: nil, now: t0.addingTimeInterval(3 * 60)) != .live,
              "[idle] a quiet one without a pid goes after 2 min")
        var moved = working
        moved.pid = 77
        let other = ClaudeProcessRecord(pid: 77, sessionId: "other", updatedAt: t0.addingTimeInterval(60))
        check(SessionLiveness.verdict(for: moved, process: ProcessFacts(alive: true), record: other, now: t0.addingTimeInterval(120)) == .live,
              "[idle] a working session isn't dropped because its process record names another conversation")
    }

    // MARK: Restart
    do {
        let sc = Scenario("restart", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launch("r", "Background work")
        sc.advance(5)
        sc.stop()
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        let file = sc.root.appendingPathComponent("state/sessions.json")
        sc.store.save(to: file)
        let restored = SessionStore()
        restored.processRecord = sc.store.processRecord
        restored.launcher = { _ in nil }
        restored.restore(from: file, probe: sc.probe)
        check(restored.sessions[sc.id]?.displayGroup == .running && restored.sessions[sc.id]?.runningSubagents == 1,
              "[idle] after a restart a session whose subagent works is still running")
    }

    // MARK: Claude Desktop
    // MARK: Work left running past the turn: workflows, background shells (8cd1c2d7)
    do {
        // The main conversation starts a dynamic workflow and ends its turn ("Waiting for 1
        // dynamic workflow to finish"). The workflow's agents send tool events but no
        // SubagentStart; they're shown in the workflow's row, never as subagents.
        let sc = Scenario("workflow", at: t0)
        sc.record("busy")
        sc.prompt("Run the frontend workflow")
        sc.launchWorkflow("wf_1", task: "wtask1", name: "frontend-3b")
        sc.journal("wf_1", ["type": "launched"])
        sc.journal("wf_1", ["type": "started", "agentId": "w1", "label": "fe:chat", "phase": "Areas"])
        sc.journal("wf_1", ["type": "started", "agentId": "w2", "label": "fe:shell", "phase": "Areas"])
        sc.advance(5)
        sc.stop("Waiting for 1 dynamic workflow to finish.")
        sc.turnEnd(workflows: 1)
        sc.advance(6)
        sc.tick()
        check(sc.shown == .running && sc.store.isAnyWorking, "[idle] a workflow running after the main end_turn keeps the session running")
        check(sc.workflow?.name == "frontend-3b" && sc.workflow?.detail == "Areas · 0/2" && sc.workflow?.isRunning == true,
              "[idle] the workflow shows its name, phase and progress")
        sc.hook("PreToolUse", ["agent_id": "w1", "agent_type": "workflow-subagent", "tool_name": "Bash", "tool_input": ["command": "npm test"]])
        sc.hook("SubagentStop", ["agent_id": "w2", "agent_type": "workflow-subagent", "last_assistant_message": "Done."])
        check(sc.s?.subagents.isEmpty == true && sc.shown == .running && sc.s?.suggestion == nil,
              "[idle] the workflow's agents aren't listed as subagents, and their stops don't end the session")
        let rows = IslandLists.compose(sessions: sc.store, jobs: JobsStore(), now: sc.now)
        check(rows.filter { $0.kind == "workflow" }.map(\.id) == ["wf_1"] && !rows.contains { $0.kind == "subagent" }
              && IslandLists.duplicates(rows).isEmpty && sc.s?.runningAgents == 2,
              "[idle] the list shows the workflow as one line under its session, its 2 agents counted in the badge")
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        sc.idlePrompt()
        check(sc.holds(for: 20 * 60) { sc.shown == .running }, "[idle] seen, at the idle prompt, 20 min into the workflow: still running")
        sc.journal("wf_1", ["type": "result", "agentId": "w2", "result": "ok"])
        sc.advance(6)
        sc.tick()
        check(sc.workflow?.detail == "Areas · 1/2" && sc.workflow?.progress == 0.5 && sc.shown == .running, "[idle] an agent's result moves the progress")
        sc.journal("wf_1", ["type": "result", "agentId": "w1", "result": "ok"])
        sc.advance(6)
        sc.tick()
        check(sc.shown == .running && sc.workflow?.isRunning == true, "[idle] all agents back, the script still runs until Claude Code says it's over")
        // The workflow ends: Claude Code notifies the main conversation, which takes a turn.
        sc.advance(10)
        sc.taskOver("wtask1")
        sc.tool("Read")
        sc.toolDone()
        sc.advance(5)
        sc.stop("The workflow finished: 2 areas done.")
        sc.turnEnd()
        sc.record("idle")
        sc.advance(6)
        sc.tick()
        check(sc.shown == .finished && !sc.store.isAnyWorking && sc.workflow?.isRunning == false,
              "[idle] all finished: the session is an unread finish and the workflow shows done")
        sc.advance(WorkflowRun.doneShownFor + 1)
        sc.tick()
        check(sc.s?.workflowsShown(at: sc.now).isEmpty == true && sc.shown == .finished, "[idle] a minute later the done workflow drops out")
        sc.prompt("Next")
        check(sc.s?.background == nil, "[idle] a new prompt clears finished workflows")
    }
    do {
        // Only the turn-end count says the workflow is over (its notice missed): done all the same.
        let sc = Scenario("workflow-count", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launchWorkflow("wf_2", task: "wtask2", name: "audit")
        sc.stop("Waiting for 1 dynamic workflow to finish.")
        sc.turnEnd(workflows: 1)
        sc.advance(6)
        sc.tick()
        check(sc.shown == .running, "[idle] a workflow with no agents started yet keeps the session running")
        sc.advance(60)
        sc.prompt("Status?")
        sc.stop("All done.")
        sc.turnEnd()
        sc.advance(6)
        sc.tick()
        check(sc.shown == .finished && sc.workflow?.isRunning != true, "[idle] a turn end with no workflow pending ends it")
    }
    do {
        // The main conversation's own background shell ("2 background tasks" in the footer).
        let sc = Scenario("main-shell", at: t0)
        sc.record("busy")
        sc.prompt("Start the dev server and wait for the build")
        sc.launchShell("bsh1")
        sc.advance(5)
        sc.stop("The build runs in the background; I'll report when it's done.")
        sc.turnEnd()
        sc.record("shell")
        sc.advance(6)
        sc.tick()
        check(sc.shown == .running && sc.s?.background?.tasks == 1, "[idle] a main-thread background shell keeps the session running")
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        check(sc.holds(for: 30 * 60) { sc.shown == .running }, "[idle] 30 min into the shell: still running")
        sc.taskOver("bsh1")
        sc.record("busy")
        sc.advance(3)
        sc.stop("The build passed.")
        sc.turnEnd()
        sc.record("idle")
        sc.advance(6)
        sc.tick()
        check(sc.shown == .finished && !sc.store.isAnyWorking && sc.s?.background == nil, "[idle] its notice ends it: Finished")

        // Monitors notify the same way.
        let mon = Scenario("main-monitor", at: t0)
        mon.record("busy")
        mon.prompt()
        mon.tool("Monitor")
        mon.write(Line.make("user", at: mon.now, ["content": [["type": "tool_result", "tool_use_id": "m", "content": "Monitor started (task bmon1, expires in 12m)."]]]))
        mon.stop("Watching.")
        mon.turnEnd()
        mon.advance(6)
        mon.tick()
        check(mon.shown == .running, "[idle] a monitor of the main conversation keeps the session running")
        mon.taskOver("bmon1", status: "stopped")
        mon.stop("Monitor ended.")
        mon.record("idle")
        mon.advance(6)
        mon.tick()
        check(mon.shown == .finished, "[idle] and its end makes it Finished")
    }
    do {
        // A shell launched before the process was restarted never reports back; Claude Code's
        // record says the process is idle, so it's over.
        let sc = Scenario("stale-shell", at: t0)
        sc.record("busy")
        sc.prompt()
        sc.launchShell("bold")
        sc.stop()
        sc.turnEnd()
        sc.record("idle")
        sc.advance(6)
        sc.tick()
        check(sc.shown == .finished && !sc.store.isAnyWorking, "[idle] a shell the idle process record doesn't vouch for doesn't keep it running")
    }
    do {
        // A background subagent ends its turn waiting on its own background shell ("waiting on
        // 1 shell"): still at work until it hands back.
        let sc = Scenario("agent-shell", at: t0)
        sc.record("busy")
        sc.prompt("Migrate the agent module")
        sc.launch("m", "DDD migrate: agent module")
        sc.tool("Bash", agent: "m", ["command": "go test ./...", "run_in_background": true])
        sc.agentWrite("m", Line.make("user", at: sc.now, ["content": [["type": "tool_result", "tool_use_id": "x", "content": "Command running in background with ID: bsub"]]]))
        sc.advance(5)
        sc.stop("Started the migration agent.")
        sc.turnEnd(agents: 1)
        sc.agentWrite("m", Line.endTurn("Waiting on the test run.", at: sc.now))
        sc.hook("SubagentStop", ["agent_id": "m", "agent_type": "general-purpose", "last_assistant_message": "Waiting on the test run."])
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        sc.advance(6)
        sc.tick()
        check(sc.agentState("m") == .running && sc.shown == .running, "[idle] a subagent waiting on its own shell keeps the session running")
        check(sc.holds(for: 15 * 60) { sc.shown == .running }, "[idle] 15 min on its shell: still running")
        sc.agentWrite("m", Line.taskNotification(at: sc.now))
        sc.agentWrite("m", Line.toolUse("SubagentHandback", id: "hb", at: sc.now))
        sc.agentWrite("m", Line.toolResult(id: "hb", at: sc.now))
        sc.advance(6)
        sc.tick()
        check(sc.agentState("m") == .done && !sc.store.isAnyWorking, "[idle] its handback ends it")
    }
    do {
        // A Desktop Code session goes through the same hooks.
        let sc = Scenario("desktop", at: t0)
        sc.term = "claude-desktop"
        sc.record("busy")
        sc.prompt("Hi")
        check(sc.shown == .running, "[idle] a Desktop Code turn runs")
        sc.launch("d", "Research")
        sc.advance(5)
        sc.stop("Started research.")
        sc.store.markSeen(sessionId: sc.id, now: sc.now)
        sc.advance(25 * 3600)
        sc.agentWrite("d", Line.toolUse("WebFetch", at: sc.now))
        sc.store.discoverSubagents(now: sc.now)
        check(sc.shown == .running, "[idle] a Desktop session quiet for a day is still listed while its subagent works")
        sc.writeMeta("d", ["agentType": "general-purpose", "description": "Research", "requestShape": "background", "finished": true])
        sc.advance(6)
        sc.store.discoverSubagents(now: sc.now)
        check(sc.s?.isQuiet == true && sc.shown == nil, "[idle] once quiet, a Desktop chat idle for a day is hidden")
    }
    do {
        // Cowork tasks and scheduled runs: running from their record's activity.
        var run = DesktopSession(id: "local_c", source: .cowork)
        run.createdAt = t0
        run.lastTurnEdgeAt = t0.addingTimeInterval(10)
        run.lastActivityAt = t0.addingTimeInterval(200)
        run.completedTurns = 0
        check(run.status(at: t0.addingTimeInterval(300)) == .running, "[idle] a Cowork task active since its turn started is running")
        check(run.status(at: t0.addingTimeInterval(200 + 9 * 60)) == .running, "[idle] and still running 9 min after its last activity")
        check(run.status(at: t0.addingTimeInterval(200 + 11 * 60)) == .stopped, "[idle] quiet 10 min with no turn done: stopped")
        var done = run
        done.lastTurnEdgeAt = run.lastActivityAt
        done.completedTurns = 1
        check(done.status(at: t0.addingTimeInterval(300)) == .finished, "[idle] a Cowork task whose turn ended is finished")
        var fresh = DesktopSession(id: "local_n", source: .cowork)
        fresh.createdAt = t0
        fresh.lastActivityAt = t0
        check(fresh.status(at: t0.addingTimeInterval(5)) == .running, "[idle] a Cowork task just started is running")
        var asks = done
        asks.needsInput = true
        check(asks.status(at: t0.addingTimeInterval(3 * 3600)) == .needsYou, "[idle] one waiting on the user needs you, however old")

        // Claude Desktop chats.
        var chat = DesktopChat(id: "c1")
        chat.isLive = true
        chat.liveSince = t0
        chat.cacheAt = t0.addingTimeInterval(60)
        check(chat.status(at: t0.addingTimeInterval(120)) == .running, "[idle] a chat generating a reply is running")
        chat.cacheAt = t0.addingTimeInterval(50 * 60)
        check(chat.status(at: t0.addingTimeInterval(55 * 60)) == .running, "[idle] a long reply (55 min) is still running")
        chat.cacheAt = t0.addingTimeInterval(70 * 60)
        check(chat.status(at: t0.addingTimeInterval(75 * 60)) == .finished, "[idle] a live flag older than an hour is a leftover")
        var stale = DesktopChat(id: "c2")
        stale.isLive = true
        stale.liveSince = t0
        stale.cacheAt = t0
        check(stale.status(at: t0.addingTimeInterval(11 * 60)) == .finished, "[idle] a cache Desktop stopped writing can't vouch for a reply")
        var sent = DesktopChat(id: "c3")
        sent.lastPromptAt = t0
        sent.settledAt = t0.addingTimeInterval(-600)
        sent.cacheAt = t0
        check(sent.status(at: t0.addingTimeInterval(5 * 60)) == .running, "[idle] a prompt sent with no reply settled yet is running")
        sent.cacheAt = t0.addingTimeInterval(10 * 60)
        check(sent.status(at: t0.addingTimeInterval(11 * 60)) == .finished, "[idle] after 10 min without a reply it's taken as lost")
        var question = sent
        question.needsInput = true
        check(question.status(at: t0.addingTimeInterval(11 * 60)) == .needsYou, "[idle] a chat asking the user needs you")
    }
}
