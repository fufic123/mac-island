// Workflow runs and background tasks, read from what Claude Code writes on disk. The fixtures
// are sanitized copies of real lines (Claude Code 2.1.33x): a workflow's journal, the Workflow
// tool's launch result, background shell launches, task notices and turn-end lines.
import Foundation
import IslandCore

private enum Fixture {
    /// "<session>/subagents/workflows/<run>/journal.jsonl" midway: 8 agents started, 6 back.
    static let journal = """
    {"type":"launched"}
    {"type":"started","key":"v2:5761","agentId":"a8f28cf6b77805f75","label":"fe:api-layer","phase":"Areas"}
    {"type":"started","key":"v2:cbe7","agentId":"a8acf52592445eb6d","label":"fe:shell","phase":"Areas"}
    {"type":"started","key":"v2:4cb7","agentId":"a2b3ea9a250bc458d","label":"fe:chat","phase":"Areas"}
    {"type":"started","key":"v2:492a","agentId":"a4bca587eb9977787","label":"fe:wallets","phase":"Areas"}
    {"type":"started","key":"v2:4d66","agentId":"a1835a462435bb262","label":"fe:traces","phase":"Areas"}
    {"type":"started","key":"v2:63f2","agentId":"a83b308b0e538c781","label":"fe:landing","phase":"Areas"}
    {"type":"started","key":"v2:2f9c","agentId":"a72dfaa16ec63fb71","label":"fe:billing","phase":"Areas"}
    {"type":"started","key":"v2:c31a","agentId":"a06162e0e39fd9f1d","label":"fe:telegram","phase":"Areas"}
    {"type":"result","key":"v2:cbe7","agentId":"a8acf52592445eb6d","result":"(report)","remoteControlDeviceReport":false,"toolsUsed":["Bash","SubagentHandback"],"sessionId":"s"}
    {"type":"result","key":"v2:c31a","agentId":"a06162e0e39fd9f1d","result":"(report)","remoteControlDeviceReport":false,"toolsUsed":["Bash"],"sessionId":"s"}
    {"type":"result","key":"v2:492a","agentId":"a4bca587eb9977787","result":"(report)","remoteControlDeviceReport":false,"toolsUsed":["Bash"],"sessionId":"s"}
    {"type":"result","key":"v2:4cb7","agentId":"a2b3ea9a250bc458d","result":"(report)","remoteControlDeviceReport":false,"toolsUsed":["Bash"],"sessionId":"s"}
    {"type":"result","key":"v2:4d66","agentId":"a1835a462435bb262","result":"(report)","remoteControlDeviceReport":false,"toolsUsed":["Bash"],"sessionId":"s"}
    {"type":"result","key":"v2:2f9c","agentId":"a72dfaa16ec63fb71","result":"(report)","remoteControlDeviceReport":false,"toolsUsed":["Bash"],"sessionId":"s"}

    """

    /// Main transcript lines: the Workflow launch, a background shell, a monitor, a turn end with
    /// the workflow pending, the shell's status attachment, the monitor's notice.
    static let transcript = """
    {"parentUuid":"p1","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":"Workflow launched in background. Task ID: wg9y9bqwr"}]},"timestamp":"2026-12-05T19:41:05.189Z","toolUseResult":{"status":"async_launched","taskId":"wg9y9bqwr","taskType":"local_workflow","workflowName":"demo-frontend-3b","runId":"wf_dd8d513a-d01","summary":"Parallel frontend agents"},"sessionId":"s"}
    {"parentUuid":"p2","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_2","type":"tool_result","content":"Command running in background with ID: b0hvlre8l"}]},"timestamp":"2026-12-05T19:41:10.000Z","toolUseResult":{"stdout":"","stderr":"","interrupted":false,"isImage":false,"noOutputExpected":false,"backgroundTaskId":"b0hvlre8l"},"sessionId":"s"}
    {"parentUuid":"p3","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_3","type":"tool_result","content":"Monitor started (task bdkcw3i7i, expires in 12m unless the source ends first)."}]},"timestamp":"2026-12-05T19:41:12.000Z","toolUseResult":null,"sessionId":"s"}
    {"parentUuid":"p4","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_4","type":"tool_result","content":"Agent launched"}]},"timestamp":"2026-12-05T19:41:13.000Z","toolUseResult":{"isAsync":true,"status":"async_launched","agentId":"a9e83fbef9d19a39e","description":"Migrate"},"sessionId":"s"}
    {"parentUuid":"p5","isSidechain":false,"type":"system","subtype":"turn_duration","durationMs":15121,"messageCount":338,"pendingWorkflowCount":1,"timestamp":"2026-12-05T19:42:56.192Z","sessionId":"s"}
    {"parentUuid":"p6","isSidechain":false,"attachment":{"type":"task_status","taskId":"b0hvlre8l","taskType":"local_bash","description":"Dev server","status":"completed"},"type":"attachment","timestamp":"2026-12-05T19:43:00.000Z","sessionId":"s"}
    {"type":"queue-operation","operation":"enqueue","timestamp":"2026-12-05T19:45:19.861Z","sessionId":"s","content":"<task-notification>\\n<task-id>bdkcw3i7i</task-id>\\n<output-file>/tmp/x.output</output-file>\\n<status>stopped</status>\\n<summary>Monitor ended</summary>\\n</task-notification>"}

    """

    static let workflowOver = """
    {"type":"queue-operation","operation":"enqueue","timestamp":"2026-12-05T20:01:00.000Z","sessionId":"s","content":"<task-notification>\\n<task-id>wg9y9bqwr</task-id>\\n<status>completed</status>\\n<summary>Workflow finished</summary>\\n</task-notification>"}

    """
}

@MainActor
func runWorkflowChecks() {
    // MARK: Journal parsing and progress
    let agents = WorkflowRun.agents(journal: Data(Fixture.journal.utf8))
    check(agents.count == 8 && agents.filter { $0.state == .done }.count == 6 && agents[0].label == "fe:api-layer",
          "[workflow] the journal lists 8 agents, 6 back")
    var run = WorkflowRun(id: "wf", name: "demo-frontend-3b", agents: agents, startedAt: Date(timeIntervalSince1970: 0))
    check(run.done == 6 && run.total == 8 && run.progress == 0.75 && run.detail == "Areas · 6/8"
          && run.runningLabels == ["fe:api-layer", "fe:landing"],
          "[workflow] progress 6/8 (0.75), phase Areas, the two still running named")
    check(WorkflowRun(id: "e", name: "x", startedAt: .now).progress == 0 && WorkflowRun(id: "e", name: "x", startedAt: .now).detail == "",
          "[workflow] no agents yet: no progress, no detail")
    let failed = WorkflowRun.agents(journal: Data("""
    {"type":"started","agentId":"a","label":"one"}
    {"type":"error","agentId":"a","error":"boom"}
    {"type":"result","agentId":"b"}
    """.utf8))
    check(failed.map(\.state) == [.stopped, .done], "[workflow] another line about an agent ends it as stopped; a result without a start still counts")
    run.finishedAt = Date(timeIntervalSince1970: 100)
    check(!run.isRunning && run.isShown(at: Date(timeIntervalSince1970: 159)) && !run.isShown(at: Date(timeIntervalSince1970: 161)),
          "[workflow] a finished run shows for a minute, then drops out")

    // MARK: The main transcript
    var tasks = TranscriptTasks()
    tasks.read(Data(Fixture.transcript.utf8))
    check(tasks.tasks.map(\.id) == ["wg9y9bqwr", "b0hvlre8l", "bdkcw3i7i"],
          "[workflow] launches read: the workflow, the shell, the monitor; a background agent isn't one (it's a subagent)")
    check(tasks.running.map(\.id) == ["wg9y9bqwr"] && tasks.tasks[0].runId == "wf_dd8d513a-d01" && tasks.tasks[0].name == "demo-frontend-3b",
          "[workflow] the shell's status and the monitor's notice end them; the workflow (pending at the turn end) runs on")
    tasks.read(Data(Fixture.workflowOver.utf8))
    check(tasks.running.isEmpty, "[workflow] the workflow's notice ends it")
    var counted = TranscriptTasks()
    counted.read(Data((Fixture.transcript.split(separator: "\n").first! + "\n").utf8))
    counted.read(Data(#"{"type":"system","subtype":"turn_duration","isSidechain":false,"timestamp":"2026-12-05T19:50:00.000Z"}"#.utf8 + [10]))
    check(counted.running.isEmpty, "[workflow] a turn end with no workflow pending ends a workflow whose notice was missed")

    // MARK: The reader, from files
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wf-\(UUID().uuidString)")
    let transcript = dir.appendingPathComponent("s.jsonl")
    let runDir = dir.appendingPathComponent("s/subagents/workflows/wf_dd8d513a-d01")
    try! FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try! Fixture.transcript.write(to: transcript, atomically: false, encoding: .utf8)
    try! Fixture.journal.write(to: runDir.appendingPathComponent("journal.jsonl"), atomically: true, encoding: .utf8)
    let reader = BackgroundWorkReader()
    var work = reader.work(sessionTranscript: transcript.path)
    check(work.tasks == 0 && work.workflows.count == 1 && work.workflows[0].detail == "Areas · 6/8" && work.isRunning,
          "[workflow] the reader joins the transcript and the journal: one running workflow at 6/8")
    let handle = try! FileHandle(forWritingTo: transcript)
    handle.seekToEndOfFile()
    handle.write(Data(Fixture.workflowOver.utf8))
    try? handle.close()
    work = reader.work(sessionTranscript: transcript.path)
    check(!work.isRunning && work.workflows.first?.finishedAt != nil, "[workflow] appended notice read: the workflow is done")
}
