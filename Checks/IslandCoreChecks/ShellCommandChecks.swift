// "!" commands (bash mode) in Claude Code send no hook event and reach the transcript only once
// they've finished: the island must show the session running while one runs, and as it was after.
import Foundation
import IslandCore

@MainActor
func runShellCommandChecks() {
    let dir = fixtures.appendingPathComponent("bashmode")

    // MARK: Reading the shell's arguments
    do {
        let data = try! Data(contentsOf: dir.appendingPathComponent("shell-args.json"))
        let cases = try! JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let read = cases.allSatisfy { c in
            ShellCommands.command(fromArguments: c["args"] as! [String]) == c["command"] as? String
        }
        check(read, "a Claude Code shell's command is read from its arguments (quotes too); hooks and other shells are none")
        check(ShellCommands.running(under: []).isEmpty, "no processes to look under, nothing listed")
    }

    // MARK: Transcripts
    do {
        let written = try! Date("2026-12-01T10:02:00Z", strategy: .iso8601)
        let reply = TranscriptScanner.read(path: dir.appendingPathComponent("reply.jsonl").path, sessionId: "r", modified: written, now: written)
        let prompt = try! Date("2026-12-01T10:00:00Z", strategy: .iso8601)
        check(reply?.phase == .done && reply?.lastPromptAt == prompt,
              "a \"!\" command's lines are no typed prompt; Claude's reply to its output ends as done")
    }

    let turn = Date(timeIntervalSince1970: 1_000)
    /// The shell Claude's process 77 starts for a command, `after` seconds past the turn.
    let shell = { (after: TimeInterval, pid: Int32) in
        ShellCommand(pid: pid, parentPid: 77, command: "./scripts/release.sh v0.3.30", startedAt: turn.addingTimeInterval(after))
    }

    /// A hooked session "s1" (pid 77) whose turn ended with a Stop, and a world of shells and a
    /// process record the checks set.
    final class World: @unchecked Sendable {
        var shells: [ShellCommand] = []
        var record: ClaudeProcessRecord?
    }
    func hooked(seen: Bool) -> (SessionStore, World, (([String: Any], Date) -> Void), () -> Int) {
        let store = SessionStore()
        let world = World()
        store.processRecord = { $0 == 77 ? world.record : nil }
        store.launcher = { _ in nil }
        store.shellProbe = { pids in world.shells.filter { pids.contains($0.parentPid) } }
        var done = 0
        store.onSignal = { if case .done = $0 { done += 1 } }
        let event = { (payload: [String: Any], at: Date) in
            var full: [String: Any] = ["session_id": "s1", "cwd": "/tmp/demo"]
            full.merge(payload) { _, new in new }
            let data = try! JSONSerialization.data(withJSONObject: ["source": "claude", "claude_pid": 77, "payload": full])
            store.apply(try! HookEnvelope.decode(data), at: at)
        }
        event(["hook_event_name": "UserPromptSubmit", "prompt": "Ship the release"], turn)
        event(["hook_event_name": "Stop", "last_assistant_message": "Ready to release 0.3.30."], turn.addingTimeInterval(5))
        if seen { store.markSeen(sessionId: "s1", now: turn.addingTimeInterval(10)) }
        return (store, world, event, { done })
    }
    let busy = ClaudeProcessRecord(pid: 77, sessionId: "s1", kind: "interactive", status: "busy", statusUpdatedAt: turn.addingTimeInterval(60))

    // MARK: Started, then finished
    do {
        let (store, world, event, doneSignals) = hooked(seen: true)
        let signalsBefore = doneSignals()
        check(store.sessions["s1"]?.displayGroup == .idle, "before the command: a read finish, idle")
        // The shell exists but the record isn't busy (yet): no command is looked for.
        world.shells = [shell(60, 500)]
        store.checkShellCommands(now: turn.addingTimeInterval(61))
        check(store.sessions["s1"]?.isRunningShell == false, "an idle process record: no process listing, no command")
        world.record = busy
        store.checkShellCommands(now: turn.addingTimeInterval(61))
        let s = store.sessions["s1"]
        check(s?.status == .working && s?.displayGroup == .running && s?.isRunningShell == true && store.isAnyWorking,
              "a \"!\" command started: the session is running")
        check(s?.activity == "Running shell command: ./scripts/release.sh v0.3.30", "and says which command runs")

        // The Esc check must not stop it: its record can turn idle, and the idle prompt shows.
        world.record = ClaudeProcessRecord(pid: 77, sessionId: "s1", status: "idle", statusUpdatedAt: turn.addingTimeInterval(62))
        store.checkInterrupts(now: turn.addingTimeInterval(90))
        event(["hook_event_name": "Notification", "notification_type": "idle_prompt", "message": "Claude is waiting for your input"],
              turn.addingTimeInterval(120))
        check(store.sessions["s1"]?.status == .working && store.sessions["s1"]?.wasInterrupted == false,
              "the Esc check doesn't misfire while a \"!\" command runs")
        // A transcript scan meanwhile (the hooks quiet for long) leaves it running.
        let running = TranscriptScanner.read(path: dir.appendingPathComponent("running.jsonl").path, sessionId: "s1",
                                             modified: turn, now: turn)!
        var state = running
        state.lastAt = turn.addingTimeInterval(5)
        state.lastPromptAt = turn
        store.applyDiscovery([state], processes: [], now: turn.addingTimeInterval(150))
        check(store.sessions["s1"]?.isRunningShell == true, "nor does a transcript scan while it runs")

        // The shell exits.
        world.shells = []
        world.record = busy
        store.checkShellCommands(now: turn.addingTimeInterval(160), everything: false)
        let after = store.sessions["s1"]
        check(after?.status == .done && after?.displayGroup == .idle && after?.isUnseen == false && after?.isRunningShell == false,
              "finished: back to the read finish it was")
        check(after?.lastMessage == "Ready to release 0.3.30.", "with Claude's last message as it was")
        // Claude Code hands the output to Claude, whose reply ends with a Stop.
        event(["hook_event_name": "Stop", "last_assistant_message": "The release script finished."], turn.addingTimeInterval(162))
        let replied = store.sessions["s1"]
        check(replied?.isUnseen == false && replied?.displayGroup == .idle && replied?.shellRun == nil
              && replied?.lastMessage == "Ready to release 0.3.30." && doneSignals() == signalsBefore,
              "no unread and no \"done\" peek after a \"!\" command")
        // The next real turn is a turn again.
        event(["hook_event_name": "UserPromptSubmit", "prompt": "Now the changelog"], turn.addingTimeInterval(200))
        event(["hook_event_name": "Stop", "last_assistant_message": "Changelog written."], turn.addingTimeInterval(210))
        check(store.sessions["s1"]?.isUnseen == true && doneSignals() == signalsBefore + 1, "a real turn afterwards finishes unread")
    }
    do {
        // The Stop of Claude's reply can come before the island notices the shell exited.
        let (store, world, event, _) = hooked(seen: true)
        world.record = busy
        world.shells = [shell(60, 500)]
        store.checkShellCommands(now: turn.addingTimeInterval(61))
        world.shells = []
        event(["hook_event_name": "Stop", "last_assistant_message": "Done."], turn.addingTimeInterval(90))
        let s = store.sessions["s1"]
        check(s?.status == .done && s?.isUnseen == false && s?.shellRun == nil, "a reply's Stop ends the command, still read")
    }
    do {
        // Unread before: unread after, with its own message.
        let (store, world, event, _) = hooked(seen: false)
        world.record = busy
        world.shells = [shell(60, 500)]
        store.checkShellCommands(now: turn.addingTimeInterval(61))
        check(store.sessions["s1"]?.displayGroup == .running, "an unread session running a command is running")
        world.shells = []
        store.checkShellCommands(now: turn.addingTimeInterval(90), everything: false)
        event(["hook_event_name": "Stop", "last_assistant_message": "Done."], turn.addingTimeInterval(91))
        let s = store.sessions["s1"]
        check(s?.isUnseen == true && s?.displayGroup == .finished && s?.lastMessage == "Ready to release 0.3.30.",
              "and unread again after, as it was")
    }

    // MARK: Claude's own shells
    do {
        // Mid-turn: Claude's Bash tool call runs in the same kind of shell.
        let (store, world, event, _) = hooked(seen: true)
        event(["hook_event_name": "UserPromptSubmit", "prompt": "Build it"], turn.addingTimeInterval(50))
        event(["hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": ["command": "swift build"]], turn.addingTimeInterval(55))
        world.record = busy
        world.shells = [ShellCommand(pid: 600, parentPid: 77, command: "swift build", startedAt: turn.addingTimeInterval(55.1))]
        store.checkShellCommands(now: turn.addingTimeInterval(60))
        let s = store.sessions["s1"]
        check(s?.shellRun == nil && s?.status == .working && s?.activity?.contains("swift build") == true
              && s?.activity?.hasPrefix("Running shell command") == false,
              "Claude's own Bash tool call mid-turn is no \"!\" command")
        // Its turn ends, the background shell it started stays.
        event(["hook_event_name": "PostToolUse", "tool_name": "Bash"], turn.addingTimeInterval(56))
        event(["hook_event_name": "Stop", "last_assistant_message": "Built."], turn.addingTimeInterval(70))
        store.checkShellCommands(now: turn.addingTimeInterval(80))
        check(store.sessions["s1"]?.shellRun == nil && store.sessions["s1"]?.status == .done,
              "a background shell Claude started before its Stop is no \"!\" command")
        // A "!" command typed mid-turn is queued as a prompt; the session just stays working.
        event(["hook_event_name": "UserPromptSubmit", "prompt": "Go on"], turn.addingTimeInterval(90))
        world.shells.append(shell(95, 700))
        store.checkShellCommands(now: turn.addingTimeInterval(96))
        check(store.sessions["s1"]?.shellRun == nil && store.sessions["s1"]?.activity == "Thinking…",
              "a turn under way stays that turn")
        // A command run after that turn: that one counts.
        event(["hook_event_name": "Stop", "last_assistant_message": "Went on."], turn.addingTimeInterval(100))
        world.shells.append(shell(101, 800))
        store.checkShellCommands(now: turn.addingTimeInterval(102))
        check(store.sessions["s1"]?.shellRun?.command.pid == 800 && store.sessions["s1"]?.isUnseen == false,
              "a command started after the turn's Stop runs, the finish it follows kept for later")
        world.shells.removeAll { $0.pid == 800 }
        store.checkShellCommands(now: turn.addingTimeInterval(110), everything: false)
        check(store.sessions["s1"]?.isUnseen == true && store.sessions["s1"]?.lastMessage == "Went on.",
              "back to that unread finish after")
    }

    // MARK: A session found from its transcript (no hooks)
    do {
        let at = try! Date("2026-12-01T10:00:05Z", strategy: .iso8601)
        let store = SessionStore()
        store.launcher = { _ in nil }
        let world = World()
        store.processRecord = { $0 == 90 ? world.record : nil }
        store.shellProbe = { _ in world.shells }
        var done = 0
        store.onSignal = { if case .done = $0 { done += 1 } }
        let procs = [ClaudeProcess(pid: 90, cwd: "/tmp/demo", tty: "ttys001", sessionId: "d1")]
        let earlier = TranscriptScanner.read(path: dir.appendingPathComponent("running.jsonl").path, sessionId: "d1", modified: at, now: at)!
        store.applyDiscovery([earlier], processes: procs, now: at.addingTimeInterval(10))
        store.markSeen(sessionId: "d1", now: at.addingTimeInterval(20))
        world.record = ClaudeProcessRecord(pid: 90, sessionId: "d1", status: "busy", statusUpdatedAt: at.addingTimeInterval(55))
        world.shells = [ShellCommand(pid: 900, parentPid: 90, command: "./scripts/release.sh v0.3.30", startedAt: at.addingTimeInterval(55))]
        store.checkShellCommands(now: at.addingTimeInterval(56))
        check(store.sessions["d1"]?.displayGroup == .running, "a discovered session running a command is running")
        store.applyDiscovery([earlier], processes: procs, now: at.addingTimeInterval(60))
        check(store.sessions["d1"]?.displayGroup == .running, "its unchanged transcript leaves it so")
        world.shells = []
        store.checkShellCommands(now: at.addingTimeInterval(85), everything: false)
        let written = at.addingTimeInterval(90)
        let reply = TranscriptScanner.read(path: dir.appendingPathComponent("reply.jsonl").path, sessionId: "d1", modified: written, now: written)!
        store.applyDiscovery([reply], processes: procs, now: written)
        let s = store.sessions["d1"]
        check(s?.displayGroup == .idle && s?.isUnseen == false && s?.shellRun == nil && s?.lastMessage == "Ready to release 0.3.30." && done == 0,
              "Claude's reply in the transcript leaves it as it was before the command")
    }
}
