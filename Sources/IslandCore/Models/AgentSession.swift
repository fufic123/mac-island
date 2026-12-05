import Foundation

public enum SessionStatus: Int, Comparable, Sendable, Codable {
    // Raw value is the sort priority: things that need the user come first.
    case needsPermission = 0
    case question
    case working
    case done
    /// Claude's idle prompt ("waiting for your input"); shown like idle.
    case waitingForInput
    case idle

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The agent is blocked on the user (amber).
    public var needsAttention: Bool { self == .needsPermission || self == .question }

    public var group: SessionGroup {
        switch self {
        case .needsPermission, .question: .needsYou
        case .working: .running
        case .done: .finished
        case .waitingForInput, .idle: .idle
        }
    }
}

public enum SessionGroup: Int, CaseIterable, Sendable {
    case needsYou, running, finished, idle

    public var title: String {
        switch self {
        case .needsYou: "Needs you"
        case .running: "Running"
        case .finished: "Finished"
        case .idle: "Idle"
        }
    }
}

/// A subagent launched by a session's Task / Agent tool.
public struct Subagent: Identifiable, Sendable, Codable {
    public enum State: String, Sendable, Codable { case running, done, stopped }

    public let id: String
    public var type: String?
    /// What it was asked to do (the Task tool's description).
    public var task: String?
    /// Its current tool call while running.
    public var activity: String?
    public var state: State = .running
    public let startedAt: Date
    public var finishedAt: Date?
    /// First line of its final message.
    public var summary: String?
    /// The subagent that launched it; nil for the main conversation's own subagents.
    public var parentId: String?

    public var title: String { task ?? type.map { $0 == "general-purpose" ? "Agent" : $0 } ?? "Agent" }

    public init(id: String, type: String? = nil, task: String? = nil, startedAt: Date, parentId: String? = nil) {
        self.id = id
        self.type = type
        self.task = task
        self.startedAt = startedAt
        self.parentId = parentId
    }
}

/// A launched Task call not yet matched to its SubagentStart.
public struct PendingAgentTask: Sendable, Codable {
    public var task: String?
    public var type: String?
}

/// A "!" command (bash mode) run in a session, and what the session showed before it. It isn't a
/// turn of Claude's: while it runs the session shows as working on it, and once it ends the
/// session goes back to how it was. Claude Code then hands the output to Claude, whose short
/// reply ends with a Stop; that Stop leaves the session as it was too (no unread finish).
public struct ShellRun: Sendable, Codable {
    public let command: ShellCommand
    /// When the command was seen to have finished; nil while it runs.
    public var endedAt: Date?
    public let prior: Prior

    /// The session as it was before the command.
    public struct Prior: Sendable, Codable {
        public var status: SessionStatus
        public var activity: String?
        public var turnStartedAt: Date?
        public var finishedAt: Date?
        public var seenAt: Date?
        public var lastTurnDuration: TimeInterval?
        public var lastMessage: String?
        public var wasInterrupted: Bool
    }

    public init(command: ShellCommand, prior: Prior) {
        self.command = command
        self.prior = prior
    }
}

public struct AgentSession: Identifiable, Sendable, Codable {
    public let id: String
    public var cwd: String?
    public var gitBranch: String?
    public var termProgram: String?
    /// Chat title, for sessions run by Claude Desktop.
    public var desktopTitle: String?
    /// Claude Desktop's id for its Code sessions ("local_…"), to open the chat by link.
    public var desktopSessionId: String?
    public var tty: String?
    /// The multiplexer pane or terminal window Claude runs in, from the hook's environment.
    public var terminal: TerminalInfo?
    public var pid: Int32?
    /// The background job (`claude --bg`) this session runs as; it has no terminal of its own,
    /// so it opens with `claude attach`.
    public var jobId: String?
    /// A background job is listed with the jobs, not as a session.
    public var isBackgroundJob: Bool { jobId != nil }
    /// The conversation this one is an agent of. Claude Code runs a background subagent as a
    /// `claude -p` process with a session of its own; it's listed as the launching session's
    /// subagent (from that session's subagent files), never as a session itself.
    public var launchedBy: String?
    public var status: SessionStatus = .idle
    /// Human-readable current action, e.g. "Editing App.swift".
    public var activity: String?
    /// Question text while `status == .question`.
    public var question: String?
    /// Claude's final text of the last turn.
    public var lastMessage: String?
    /// The background Stop hook is waiting: Claude is idle and a reply typed in the island can be
    /// typed into its terminal.
    public var canReply = false
    /// Typed in the island while Claude was busy; sent the moment its turn ends.
    public var queuedReply: String?
    /// Where Claude writes the conversation (under ~/.claude, readable without TCC prompts).
    public var transcriptPath: String?
    /// What the session has cost so far at API prices, subagents included.
    public var cost: Double?
    /// The user stopped the turn with Esc; Claude sends no Stop event for that.
    public var wasInterrupted = false

    /// Subagents of the current turn, in launch order.
    public var subagents: [Subagent] = []
    /// Descriptions of launched Task calls not yet matched to a SubagentStart.
    public var pendingAgentTasks: [PendingAgentTask] = []
    public var runningSubagents: Int { subagents.filter { $0.state == .running }.count }
    /// Agents at work: subagents and the agents of running workflows.
    public var runningAgents: Int {
        runningSubagents + (background?.workflows ?? []).filter(\.isRunning).reduce(0) { $0 + $1.runningLabels.count }
    }
    /// Claude Code's internal forks (prompt suggestion and the like): started without a Task call,
    /// so not shown as subagents.
    public var hiddenAgents: Set<String> = []
    /// Background shells, monitors and workflows the main conversation left running past its turn.
    /// Optional so sessions saved by an older version still load.
    public var background: BackgroundWork?
    /// Workflow runs to show under the row: running, or finished a moment ago.
    public func workflowsShown(at now: Date) -> [WorkflowRun] {
        (background?.workflows ?? []).filter { $0.isShown(at: now) }
    }
    /// Claude Code's suggested next prompt (its prompt_suggestion fork), offered as a one-click reply.
    public var suggestion: String?

    /// Pending permission, while `status == .needsPermission`.
    public var permissionTool: String?
    /// The subagent asking, if it isn't the main agent.
    public var permissionAgentId: String?
    /// e.g. "Wants to run rm -rf node_modules".
    public var pendingPermission: String?
    /// Full command / path the permission is for.
    public var permissionPreview: String?
    /// Claude's own explanation of the tool call (`tool_input.description`).
    public var permissionReason: String?
    public var alwaysAllowLabel: String?
    /// A hook is blocked waiting for Allow/Deny from the island.
    public var awaitingDecision = false
    /// Identifies the pending request, so a click can't land on a newer one than was shown.
    public var permissionRequestId: UUID?
    public var permissionRequestedAt: Date?

    public let startedAt: Date
    public var lastEventAt: Date
    /// Start of the current turn (last prompt).
    public var turnStartedAt: Date?
    public var finishedAt: Date?
    public var lastTurnDuration: TimeInterval?
    /// When the user last looked at the session (opened it, jumped to it, replied).
    public var seenAt: Date?
    /// Found from its transcript rather than hook events; its status is read from the transcript
    /// until a hook event arrives.
    public var discovered = false
    /// A "!" command the user runs in the session's prompt (see ShellRun).
    public var shellRun: ShellRun?
    /// A "!" command is running: the session shows as working on it.
    public var isRunningShell: Bool { shellRun.map { $0.endedAt == nil } ?? false }

    public init(id: String, startedAt: Date, lastEventAt: Date) {
        self.id = id
        self.startedAt = startedAt
        self.lastEventAt = lastEventAt
    }

    /// Claude finished a turn the user hasn't looked at yet.
    public var isUnseen: Bool {
        guard let finishedAt, status != .working, !status.needsAttention else { return false }
        return seenAt.map { $0 < finishedAt } ?? true
    }

    /// A subagent of the session is still at work. Background subagents keep going after the
    /// session's own turn has ended (an orchestrating session waits on them between turns).
    public var hasRunningSubagents: Bool { subagents.contains { $0.state == .running } }

    /// Work outlives the session's turn: subagents, workflows, background shells or monitors.
    public var hasBackgroundWork: Bool { hasRunningSubagents || background?.isRunning == true }

    /// Claude is working in the session: its own turn, or work it left running.
    public var isBusy: Bool { status == .working || hasBackgroundWork }

    /// The group the session is listed under: a finished turn stays under "Finished" until it's
    /// seen, even once Claude's idle prompt has turned it idle; a session whose subagents still
    /// work is running, whatever its own turn did.
    public var displayGroup: SessionGroup {
        if status.needsAttention { return .needsYou }
        if isBusy { return .running }
        if isUnseen { return .finished }
        // A finished turn that has been read is as quiet as an idle one.
        if status == .done { return .idle }
        return status.group
    }

    /// Nothing running, nothing waiting for the user, nothing unread.
    public var isQuiet: Bool { displayGroup == .idle }

    /// Clicking the row opens it in the island rather than jumping to the terminal. While Claude
    /// is busy the terminal is where things happen, so the click goes there.
    public var opensDetail: Bool {
        status != .working && !status.needsAttention && (takesReplyNow || lastMessage != nil)
    }

    /// Clock shown while nothing runs: the last turn's length, frozen.
    public var stoppedTime: TimeInterval {
        lastTurnDuration ?? lastEventAt.timeIntervalSince(startedAt)
    }

    public var projectName: String {
        if let desktopTitle { return desktopTitle }
        return cwd.map { ($0 as NSString).lastPathComponent } ?? "Unknown"
    }

    /// cwd with the home folder shortened to "~".
    public var displayPath: String? {
        guard let cwd else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return cwd.hasPrefix(home) ? "~" + cwd.dropFirst(home.count) : cwd
    }
}
