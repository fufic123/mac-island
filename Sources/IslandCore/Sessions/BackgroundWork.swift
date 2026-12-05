import Foundation

/// Work a session's main conversation left running past its turn: background shells and
/// monitors it started, and dynamic workflows (the Workflow tool). Claude Code ends the turn
/// ("Waiting for 1 dynamic workflow to finish") while these run, and the session is still at work.
public struct BackgroundWork: Codable, Sendable, Equatable {
    /// Workflow runs, running or finished a moment ago.
    public var workflows: [WorkflowRun] = []
    /// Background shells and monitors of the main conversation still running.
    public var tasks: Int = 0

    public init(workflows: [WorkflowRun] = [], tasks: Int = 0) {
        self.workflows = workflows
        self.tasks = tasks
    }

    public var isRunning: Bool { tasks > 0 || workflows.contains(where: \.isRunning) }
}

/// One agent a workflow script started.
public struct WorkflowAgent: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    /// The label the script gave it ("fe:chat").
    public var label: String
    public var phase: String?
    public var state: Subagent.State

    public init(id: String, label: String, phase: String? = nil, state: Subagent.State = .running) {
        self.id = id
        self.label = label
        self.phase = phase
        self.state = state
    }
}

/// A dynamic workflow run: "<session>/subagents/workflows/<run>/journal.jsonl" lists the agents
/// its script started and their results.
public struct WorkflowRun: Codable, Sendable, Equatable, Identifiable {
    /// The run ("wf_…").
    public let id: String
    /// The script's name ("pure-trace-frontend-3b").
    public var name: String
    public var agents: [WorkflowAgent] = []
    public var startedAt: Date
    public var finishedAt: Date?

    public init(id: String, name: String, agents: [WorkflowAgent] = [], startedAt: Date, finishedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.agents = agents
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }

    public var isRunning: Bool { finishedAt == nil }
    /// Agents that have reported back.
    public var done: Int { agents.filter { $0.state != .running }.count }
    public var total: Int { agents.count }
    /// 0…1, for the bar.
    public var progress: Double { total > 0 ? Double(done) / Double(total) : 0 }
    /// The phase of the agent started last.
    public var phase: String? { agents.last { $0.phase != nil }?.phase }
    public var runningLabels: [String] { agents.filter { $0.state == .running }.map(\.label) }

    /// A finished run stays in the tree this long, shown as done, then drops out.
    public static let doneShownFor: TimeInterval = 60
    public func isShown(at now: Date) -> Bool {
        finishedAt.map { now.timeIntervalSince($0) < Self.doneShownFor } ?? true
    }

    /// "Areas · 6/8".
    public var detail: String {
        [phase, total > 0 ? "\(done)/\(total)" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// Agents from a workflow journal: "started" lines name each agent (label, phase), a "result"
    /// line (or any other line about that agent) says it's over.
    public static func agents(journal data: Data) -> [WorkflowAgent] {
        var agents: [WorkflowAgent] = []
        var index: [String: Int] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String, let id = obj["agentId"] as? String else { continue }
            if type == "started" {
                let agent = WorkflowAgent(id: id, label: (obj["label"] as? String) ?? "Agent", phase: obj["phase"] as? String)
                if let i = index[id] { agents[i].label = agent.label; agents[i].phase = agent.phase ?? agents[i].phase }
                else { index[id] = agents.count; agents.append(agent) }
                continue
            }
            let state: Subagent.State = type == "result" ? .done : .stopped
            if let i = index[id] { agents[i].state = state }
            else { index[id] = agents.count; agents.append(WorkflowAgent(id: id, label: "Agent", state: state)) }
        }
        return agents
    }
}

/// What a session's main transcript says about its background tasks, read incrementally.
public struct TranscriptTasks: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let id: String
        /// Set for a workflow.
        public var runId: String?
        public var name: String?
        public let launchedAt: Date
        public var endedAt: Date?
    }

    /// In launch order.
    public var tasks: [Entry] = []
    private var index: [String: Int] = [:]

    public init() {}

    public var running: [Entry] { tasks.filter { $0.endedAt == nil } }

    mutating func launch(_ id: String, runId: String?, name: String?, at: Date) {
        guard index[id] == nil else { return }
        index[id] = tasks.count
        tasks.append(Entry(id: id, runId: runId, name: name, launchedAt: at))
    }

    mutating func end(_ id: String, at: Date) {
        guard let i = index[id], tasks[i].endedAt == nil else { return }
        tasks[i].endedAt = at
    }

    /// Statuses Claude Code gives a task that is over.
    static let ended: Set<String> = ["completed", "failed", "killed", "stopped", "cancelled", "canceled", "error"]

    private static let markers = ["\"backgroundTaskId\"", "\"async_launched\"", "task-notification", "\"task_status\"",
                                  "\"turn_duration\"", "Monitor started"].map { Data($0.utf8) }
    private static let notification = try! NSRegularExpression(
        pattern: #"<task-id>([A-Za-z0-9_-]+)</task-id>(?:(?!<task-notification>).)*?<status>([a-z_]+)</status>"#,
        options: [.dotMatchesLineSeparators])
    private static let monitor = try! NSRegularExpression(pattern: #"Monitor started \(task ([A-Za-z0-9_-]+)"#)

    /// Folds whole transcript lines in.
    public mutating func read(_ data: Data) {
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard Self.markers.contains(where: { line.range(of: $0) != nil }),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  obj["isSidechain"] as? Bool != true
            else { continue }
            let at = (obj["timestamp"] as? String).flatMap(Self.date) ?? .distantPast
            if obj["subtype"] as? String == "turn_duration" {
                // Claude Code counts the workflows still running at each turn's end; none left
                // means every one launched before is over, whatever notice was missed.
                if (obj["pendingWorkflowCount"] as? Int ?? 0) == 0 {
                    for t in tasks where t.runId != nil && t.endedAt == nil && t.launchedAt <= at { end(t.id, at: at) }
                }
                continue
            }
            if let result = obj["toolUseResult"] as? [String: Any] {
                if let id = result["backgroundTaskId"] as? String {
                    launch(id, runId: nil, name: nil, at: at)
                } else if result["status"] as? String == "async_launched", let id = result["taskId"] as? String,
                          result["agentId"] == nil, result["taskType"] as? String != "local_agent" {
                    launch(id, runId: result["runId"] as? String, name: result["workflowName"] as? String, at: at)
                }
            }
            if let attachment = obj["attachment"] as? [String: Any], attachment["type"] as? String == "task_status",
               let id = attachment["taskId"] as? String, let status = attachment["status"] as? String, Self.ended.contains(status) {
                end(id, at: at)
            }
            let text = String(decoding: line, as: UTF8.self)
            let range = NSRange(text.startIndex..., in: text)
            if obj["type"] as? String == "user", line.range(of: Data("Monitor started".utf8)) != nil {
                for m in Self.monitor.matches(in: text, range: range) {
                    if let r = Range(m.range(at: 1), in: text) { launch(String(text[r]), runId: nil, name: nil, at: at) }
                }
            }
            // A notice is queued (queue-operation) and then handed to Claude (user): either says it's over.
            if line.range(of: Data("task-notification".utf8)) != nil {
                for m in Self.notification.matches(in: text, range: range) {
                    guard let idRange = Range(m.range(at: 1), in: text), let statusRange = Range(m.range(at: 2), in: text),
                          Self.ended.contains(String(text[statusRange])) else { continue }
                    end(String(text[idRange]), at: at)
                }
            }
        }
    }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let isoPlain = ISO8601DateFormatter()
    private static let dateLock = NSLock()

    static func date(_ s: String) -> Date? {
        dateLock.lock()
        defer { dateLock.unlock() }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }
}

/// Reads sessions' background work: their main transcripts (only the lines appended since the
/// last read) and their workflows' journals (again only when changed).
public final class BackgroundWorkReader: @unchecked Sendable {
    private struct FileState {
        var offset: UInt64 = 0
        var inode: UInt64 = 0
        var stamp: FileStamp?
        var tasks = TranscriptTasks()
    }

    private var files: [String: FileState] = [:]
    private let journals = StampCache<[WorkflowAgent]>()
    private let lock = NSLock()

    public init() {}

    /// The session's background work as its files tell it, before Claude Code's process record
    /// has a say (see SessionStore).
    public func work(sessionTranscript path: String) -> BackgroundWork {
        lock.lock()
        defer { lock.unlock() }
        var state = files[path] ?? FileState()
        let stamp = FileStamp.of(path)
        if stamp == nil || stamp != state.stamp {
            while let read = TranscriptCost.readAppended(path, from: state.offset, inode: state.inode) {
                if read.rewritten { state = FileState() }
                state.offset = read.offset
                state.inode = read.inode
                state.tasks.read(read.data)
                if read.data.isEmpty { break }
            }
            if let stamp, stamp.size == state.offset, stamp.inode == state.inode || state.inode == 0 { state.stamp = stamp }
            files[path] = state
        }
        let base = String(path.dropLast(".jsonl".count))
        var work = BackgroundWork()
        for task in state.tasks.tasks {
            guard let runId = task.runId else {
                if task.endedAt == nil { work.tasks += 1 }
                continue
            }
            let journal = base + "/subagents/workflows/\(runId)/journal.jsonl"
            let agents = journals.value(for: journal) { _ in
                FileManager.default.contents(atPath: journal).map(WorkflowRun.agents(journal:)) ?? []
            } ?? []
            work.workflows.append(WorkflowRun(id: runId, name: task.name ?? "Workflow", agents: agents,
                                              startedAt: task.launchedAt, finishedAt: task.endedAt))
        }
        return work
    }

    /// Forgets sessions no longer read.
    public func keep(sessionTranscripts: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        files = files.filter { sessionTranscripts.contains($0.key) }
    }
}
