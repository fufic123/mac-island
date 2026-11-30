// A session is busy while its own turn runs or subagents it launched still work.
import Foundation
import IslandCore

@MainActor
func runBusyChecks() {
    let now = Date()
    // MARK: An orchestrating session waiting on its background subagents
    do {
        // The turn launches a background agent and ends; the agent keeps working.
        let store = SessionStore()
        store.apply(envelope(["session_id": "boss", "hook_event_name": "UserPromptSubmit"]), at: now.addingTimeInterval(-60))
        store.apply(envelope(["session_id": "boss", "hook_event_name": "PreToolUse", "tool_name": "Agent",
                              "tool_input": ["description": "Fix the build", "subagent_type": "general-purpose"]]), at: now.addingTimeInterval(-59))
        store.apply(envelope(["session_id": "boss", "hook_event_name": "SubagentStart", "agent_id": "bg", "agent_type": "general-purpose"]),
                    at: now.addingTimeInterval(-58))
        store.apply(envelope(["session_id": "boss", "hook_event_name": "Stop", "last_assistant_message": "Started an agent."]),
                    at: now.addingTimeInterval(-57))
        store.markSeen(sessionId: "boss", now: now.addingTimeInterval(-50))
        store.apply(envelope(["session_id": "boss", "hook_event_name": "Notification", "notification_type": "idle_prompt",
                              "message": "Claude is waiting for your input"]), at: now.addingTimeInterval(-40))
        store.apply(envelope(["session_id": "boss", "hook_event_name": "PreToolUse", "agent_id": "bg", "tool_name": "Bash"]), at: now)
        let boss = store.sessions["boss"]
        check(boss?.displayGroup == .running && boss?.isQuiet == false && store.isAnyWorking,
              "a session whose turn ended while its background subagent works is running, not in the idle fold")
        let verdict = SessionLiveness.verdict(for: boss!, process: nil, record: nil, now: now.addingTimeInterval(3 * 3600))
        check(verdict == .live, "a session with a subagent at work is never dropped as quiet")
        store.apply(envelope(["session_id": "boss", "hook_event_name": "SubagentStop", "agent_id": "bg", "agent_type": "general-purpose",
                              "last_assistant_message": "Fixed."]), at: now.addingTimeInterval(1))
        check(store.sessions["boss"]?.displayGroup == .idle && !store.isAnyWorking, "once its subagents are done it's quiet again")
        check(store.sorted.map(\.id) == ["boss"] && store.sessions["boss"]?.lastMessage == "Started an agent.",
              "and its own closing line is kept")

        // Its last subagent ending makes an unread finish of a turn not yet read.
        let unread = SessionStore()
        unread.apply(envelope(["session_id": "u", "hook_event_name": "UserPromptSubmit"]), at: now.addingTimeInterval(-60))
        unread.apply(envelope(["session_id": "u", "hook_event_name": "PreToolUse", "tool_name": "Agent",
                               "tool_input": ["description": "Work", "subagent_type": "general-purpose"]]), at: now.addingTimeInterval(-59))
        unread.apply(envelope(["session_id": "u", "hook_event_name": "SubagentStart", "agent_id": "w", "agent_type": "general-purpose"]),
                     at: now.addingTimeInterval(-58))
        unread.apply(envelope(["session_id": "u", "hook_event_name": "Stop", "last_assistant_message": "Waiting on it."]), at: now.addingTimeInterval(-57))
        check(unread.sessions["u"]?.displayGroup == .running, "an unread finish with a subagent still at work is running")
        unread.apply(envelope(["session_id": "u", "hook_event_name": "SubagentStop", "agent_id": "w", "agent_type": "general-purpose"]), at: now)
        check(unread.sessions["u"]?.displayGroup == .finished, "when the last subagent stops, an unread finish is Finished")

        // A subagent that never reported its end, in a session silent for over half an hour and
        // with no transcript to follow, stops counting.
        let stale = SessionStore()
        stale.apply(envelope(["session_id": "z", "hook_event_name": "PreToolUse", "tool_name": "Agent",
                              "tool_input": ["description": "Lost", "subagent_type": "general-purpose"]]), at: now.addingTimeInterval(-3600))
        stale.apply(envelope(["session_id": "z", "hook_event_name": "SubagentStart", "agent_id": "lost", "agent_type": "general-purpose"]),
                    at: now.addingTimeInterval(-3600))
        stale.apply(envelope(["session_id": "z", "hook_event_name": "Stop"]), at: now.addingTimeInterval(-3600))
        stale.discoverSubagents(now: now.addingTimeInterval(-3590))
        check(stale.sessions["z"]?.hasRunningSubagents == true, "a subagent is still at work shortly after its session's turn")
        stale.discoverSubagents(now: now)
        check(stale.sessions["z"]?.hasRunningSubagents == false && stale.sessions["z"]?.isBusy == false,
              "a subagent silent for over half an hour with nothing to follow no longer keeps its session working")
    }
}
