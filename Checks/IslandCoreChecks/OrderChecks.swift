// Rows keep their place: subagent activity, tool calls and timer ticks never reorder a list.
import Foundation
import IslandCore

@MainActor
func runOrderChecks() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    func ids(_ store: SessionStore) -> [String] { store.sorted.map(\.id) }

    // Two working sessions, A started before B.
    let store = SessionStore()
    store.apply(envelope(["session_id": "A", "hook_event_name": "UserPromptSubmit", "cwd": "/tmp/a"]), at: at(0))
    store.apply(envelope(["session_id": "B", "hook_event_name": "UserPromptSubmit", "cwd": "/tmp/b"]), at: at(10))
    check(ids(store) == ["A", "B"], "sessions in a group are listed in start order")

    // A's subagents start, work and finish; B's own tool call comes later. A stays first.
    store.apply(envelope(["session_id": "A", "hook_event_name": "SubagentStart", "agent_id": "a1", "agent_type": "general-purpose"]), at: at(20))
    store.apply(envelope(["session_id": "A", "hook_event_name": "PreToolUse", "agent_id": "a1", "tool_name": "Bash"]), at: at(30))
    check(ids(store) == ["A", "B"], "a subagent's events on A don't move A past B")
    store.apply(envelope(["session_id": "B", "hook_event_name": "PreToolUse", "tool_name": "Bash"]), at: at(40))
    store.apply(envelope(["session_id": "A", "hook_event_name": "SubagentStop", "agent_id": "a1", "agent_type": "general-purpose"]), at: at(50))
    check(ids(store) == ["A", "B"], "B's tool call and A's subagent finishing don't swap them")

    // Many ticks of interleaved activity: the order never changes.
    var stable = true
    for i in 0..<20 {
        let who = i % 2 == 0 ? "B" : "A"
        store.apply(envelope(["session_id": who, "hook_event_name": "PostToolUse", "tool_name": "Read"]), at: at(60 + Double(i)))
        if ids(store) != ["A", "B"] { stable = false }
    }
    check(stable, "repeated activity ticks keep the order")

    // A third session started later goes to the end of its group.
    store.apply(envelope(["session_id": "C", "hook_event_name": "UserPromptSubmit", "cwd": "/tmp/c"]), at: at(100))
    check(ids(store) == ["A", "B", "C"], "a new session is added at the end of its group without moving the others")

    // Status groups stay as designed: a session waiting for the person comes first.
    store.apply(envelope(["session_id": "C", "hook_event_name": "PermissionRequest", "tool_name": "Bash",
                          "tool_input": ["command": "ls"]]), at: at(110))
    check(ids(store) == ["C", "A", "B"], "needing you still comes first")

    // Equal start times are settled by id, the same way every time.
    let tie = [AgentSession(id: "y", startedAt: t0, lastEventAt: at(5)), AgentSession(id: "x", startedAt: t0, lastEventAt: at(1))]
    check(ListOrder.sessions(tie).map(\.id) == ["x", "y"] && ListOrder.sessions(tie.reversed()).map(\.id) == ["x", "y"],
          "sessions started at the same moment always list the same way")

    // Subagents: launch order, whatever finishes or reports activity in between.
    var s1 = Subagent(id: "s1", task: "First", startedAt: at(1))
    var s2 = Subagent(id: "s2", task: "Second", startedAt: at(2))
    let s3 = Subagent(id: "s3", task: "Third", startedAt: at(3))
    s1.activity = "Running tests"
    s2.state = .done
    s2.finishedAt = at(9)
    check(ListOrder.subagents([s3, s2, s1]).map(\.id) == ["s1", "s2", "s3"], "subagents are listed in launch order")
    s1.state = .done
    check(ListOrder.subagents([s2, s1, s3]).map(\.id) == ["s1", "s2", "s3"], "a subagent finishing doesn't reorder its siblings")
    let launches = SessionStore()
    for task in ["One", "Two"] {
        launches.apply(envelope(["session_id": "P", "hook_event_name": "PreToolUse", "tool_name": "Agent",
                                 "tool_input": ["description": task, "subagent_type": "general-purpose"]]), at: at(0))
    }
    launches.apply(envelope(["session_id": "P", "hook_event_name": "SubagentStart", "agent_id": "k1", "agent_type": "general-purpose"]), at: at(1))
    launches.apply(envelope(["session_id": "P", "hook_event_name": "SubagentStart", "agent_id": "k2", "agent_type": "general-purpose"]), at: at(2))
    launches.apply(envelope(["session_id": "P", "hook_event_name": "PreToolUse", "agent_id": "k1", "tool_name": "Bash"]), at: at(3))
    launches.apply(envelope(["session_id": "P", "hook_event_name": "SubagentStop", "agent_id": "k1", "agent_type": "general-purpose"]), at: at(4))
    check(launches.sessions["P"]?.subagents.count == 2
            && ListOrder.subagents(launches.sessions["P"]?.subagents ?? []).map(\.id) == ["k1", "k2"],
          "a parent's subagents keep their launch order through tool calls and finishes")

    // No parent: rank, then start order; activity doesn't move a row.
    let now = Date()
    func cowork(_ id: String, created: TimeInterval, active: TimeInterval) -> DesktopSession {
        var s = DesktopSession(id: id, source: .cowork)
        s.createdAt = now.addingTimeInterval(created)
        s.lastActivityAt = now.addingTimeInterval(active)
        s.lastTurnEdgeAt = now.addingTimeInterval(created)
        s.completedTurns = 0
        return s
    }
    func job(_ id: String, created: TimeInterval, active: TimeInterval) -> BackgroundJob {
        var j = BackgroundJob(id: id)
        j.state = .working
        j.createdAt = now.addingTimeInterval(created)
        j.activityAt = now.addingTimeInterval(active)
        return j
    }
    let jobs = JobsStore(jobsRoot: URL(fileURLWithPath: "/nonexistent"), desktopBase: URL(fileURLWithPath: "/nonexistent"))
    jobs.load(jobs: [job("j-old", created: -900, active: -1), job("j-new", created: -60, active: -50)],
              snapshot: DesktopSnapshot(sessions: [cowork("cw-old", created: -800, active: -1), cowork("cw-new", created: -100, active: -90)]),
              now: now)
    func both() -> [String] {
        (NoParentItem.items(sessions: [], jobs: jobs, now: now, on: .code) + NoParentItem.items(sessions: [], jobs: jobs, now: now, on: .desktop)).map(\.id)
    }
    let first = both()
    check(first == ["job:j-old", "job:j-new", "cowork:cw-old", "cowork:cw-new"],
          "Code's No parent and the Desktop page list working items in start order (got \(first))")
    // The newer ones get busy; nothing moves.
    jobs.load(jobs: [job("j-old", created: -900, active: -40), job("j-new", created: -60, active: 0)],
              snapshot: DesktopSnapshot(sessions: [cowork("cw-old", created: -800, active: -30), cowork("cw-new", created: -100, active: 0)]),
              now: now)
    check(both() == first, "new activity doesn't move a No parent or Desktop row")
    check(jobs.coworkSessions(at: now).map(\.id) == ["cw-old", "cw-new"], "Cowork sessions keep their start order as they work")
    // A blocked job still comes first.
    var blocked = job("j-new", created: -60, active: 0)
    blocked.state = .blocked
    jobs.load(jobs: [job("j-old", created: -900, active: -40), blocked], snapshot: DesktopSnapshot(), now: now)
    check(NoParentItem.items(sessions: [], jobs: jobs, now: now, on: .code).first?.id == "job:j-new", "a job waiting for you still comes first")

    // Chats in a rank keep their start order.
    func chat(_ n: Int, created: TimeInterval, updated: TimeInterval) -> DesktopChat {
        var c = DesktopChat(id: "0000000\(n)-0000-4000-8000-00000000000\(n)")
        c.createdAt = now.addingTimeInterval(created)
        c.updatedAt = now.addingTimeInterval(updated)
        c.settledAt = now.addingTimeInterval(updated)
        c.readAt = now.addingTimeInterval(updated + 1)
        return c
    }
    let chats = JobsStore(jobsRoot: URL(fileURLWithPath: "/nonexistent"), desktopBase: URL(fileURLWithPath: "/nonexistent"))
    chats.load(jobs: [], snapshot: DesktopSnapshot(chats: [chat(2, created: -500, updated: -5), chat(1, created: -900, updated: -400)]), now: now)
    let chatOrder = chats.chatList(at: now).map(\.id)
    chats.load(jobs: [], snapshot: DesktopSnapshot(chats: [chat(2, created: -500, updated: -300), chat(1, created: -900, updated: -2)]), now: now)
    check(chatOrder.first == chat(1, created: 0, updated: 0).id && chats.chatList(at: now).map(\.id) == chatOrder,
          "read chats keep their start order when one is touched")

    // Jobs page: runs stay in start order (newest first) inside a section as they work.
    var nightly = ScheduledTask(id: "nightly", name: "Nightly", source: .code)
    nightly.cron = CronSchedule("0 22 * * *")
    var hourly = ScheduledTask(id: "hourly", name: "Hourly", source: .code)
    hourly.cron = CronSchedule("0 * * * *")
    func running(_ id: String, task: String, created: TimeInterval, active: TimeInterval) -> DesktopSession {
        var s = DesktopSession(id: id, source: .code)
        s.scheduledTaskId = task
        s.createdAt = now.addingTimeInterval(created)
        s.lastActivityAt = now.addingTimeInterval(active)
        s.lastTurnEdgeAt = now.addingTimeInterval(created)
        s.completedTurns = 0
        return s
    }
    let page = JobsStore(jobsRoot: URL(fileURLWithPath: "/nonexistent"), desktopBase: URL(fileURLWithPath: "/nonexistent"))
    page.load(jobs: [], snapshot: DesktopSnapshot(tasks: [nightly, hourly], sessions: [
        running("r-old", task: "nightly", created: -300, active: -1), running("r-new", task: "hourly", created: -100, active: -60),
    ]), now: now)
    let before = page.page(at: now).running.map(\.id)
    page.load(jobs: [], snapshot: DesktopSnapshot(tasks: [nightly, hourly], sessions: [
        running("r-old", task: "nightly", created: -300, active: -50), running("r-new", task: "hourly", created: -100, active: 0),
    ]), now: now)
    check(before == ["r-new", "r-old"] && page.page(at: now).running.map(\.id) == before,
          "running jobs keep their start order as they work")
    var twin = ScheduledTask(id: "twin", name: "Twin", source: .code)
    twin.cron = CronSchedule("0 22 * * *")
    page.load(jobs: [], snapshot: DesktopSnapshot(tasks: [twin, nightly]), now: now)
    check(page.page(at: now).upcoming.map(\.id) == ["nightly", "twin"], "jobs due at the same time are listed by name")
}
