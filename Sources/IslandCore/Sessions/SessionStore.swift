import Foundation
import Observation
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "sessions")

/// Moments worth a short "peek" of the island.
public enum IslandSignal: Sendable {
    case permission(project: String, phrase: String)
    case question(project: String)
    case done(sessionId: String, project: String, duration: TimeInterval?, summary: String?)
    case replied(project: String, text: String)
    case allowed(project: String, detail: String)
    case denied
    case ruleAdded(rule: String, project: String)
}

/// Folds hook events into the live list of agent sessions.
@MainActor
@Observable
public final class SessionStore {
    public private(set) var sessions: [String: AgentSession] = [:]
    /// Hooks blocked on a PermissionRequest, waiting for Allow/Deny from the island.
    private var responders: [String: PermissionResponder] = [:]
    /// Background Stop hooks waiting for a typed reply, one per session.
    private var replyWaiters: [String: HookConnection] = [:]
    /// The process of each waiting reply hook, when the hook sent it.
    @ObservationIgnored private var replyWaiterPids: [String: Int32] = [:]
    @ObservationIgnored public var onSignal: ((IslandSignal) -> Void)?
    /// Sessions removed from the island by hand, with when. They come back with a new turn.
    @ObservationIgnored private var dismissed: [String: Date] = [:]
    @ObservationIgnored private var lastSavedDismissed: Data?
    /// Events that start new work and so bring a removed session back.
    private static let revivingEvents: Set<String> = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest"]
    /// When the last decision was made; the next queued request slides into the same spot.
    @ObservationIgnored private var lastDecisionAt: Date = .distantPast
    /// Transcript modification date last looked at, per session.
    @ObservationIgnored private var transcriptChecked: [String: Date] = [:]
    @ObservationIgnored private let costMeter = TranscriptCost()
    @ObservationIgnored private let desktopTitles = DesktopTitles()
    @ObservationIgnored private var costRefreshRunning = false
    @ObservationIgnored private let dailyCost = DailyCost()
    @ObservationIgnored private var dailyCostCheckedAt: Date = .distantPast
    /// All conversations' cost today at API prices.
    public private(set) var todayCost: Double?

    /// Sets today's total by hand, for demo screenshots and checks.
    public func setTodayCost(_ usd: Double?) { todayCost = usd }
    /// Sessions that ended or whose process died, so transcript discovery doesn't bring them back.
    @ObservationIgnored private var ended: [String: Date] = [:]
    @ObservationIgnored private var discoveryRunning = false
    @ObservationIgnored private var discoveryAgain: Set<String>?? = .none
    @ObservationIgnored private var discoveryCheckedAt: Date = .distantPast
    @ObservationIgnored private let transcriptIndex = TranscriptIndex()
    /// Results read in the background are folded in through this, so they wait while the island
    /// animates (see MainGate).
    @ObservationIgnored public var gate = MainGate()

    /// Finished/idle sessions without a known pid are dropped after this long.
    nonisolated public static let staleAfter: TimeInterval = 30 * 60
    /// Ignore clicks this soon after a request appears or after the previous decision, so a
    /// click aimed at something else can't approve a request that just slid under the cursor.
    public static let decisionGuardInterval: TimeInterval = 0.6

    /// When the island started; a turn found finished in transcripts after this is news.
    @ObservationIgnored public var launchedAt = Date.now
    /// Claude Code's record of a process, to tell a background job's session on its first event.
    @ObservationIgnored public var processRecord: @Sendable (Int32) -> ClaudeProcessRecord? = { ClaudeSessionRegistry.record(pid: $0) }
    /// The conversation whose agent a process runs, if it's one (see ProcessProbe.launcher).
    @ObservationIgnored public var launcher: @Sendable (Int32) -> String? = { ProcessProbe.system.launcher(of: $0) }

    public init() {}

    /// Claude Desktop keeps a Code chat's process alive for as long as the chat exists, so its
    /// old chats would sit in the idle fold forever. Quiet Desktop sessions with nothing new for
    /// longer than this aren't listed (until something happens in them again); nil lists them all.
    public var desktopIdleLimit: TimeInterval? = 24 * 3600

    /// Sessions listed as sessions. Background jobs (`claude --bg`) are listed with the jobs, and
    /// a background subagent's own process session under the session that launched it.
    public var listed: [AgentSession] { listed(at: .now) }

    public func listed(at now: Date) -> [AgentSession] {
        sessions.values.filter { !$0.isBackgroundJob && $0.launchedBy == nil && !isLongIdleDesktop($0, at: now) }
    }

    /// A Desktop chat left alone past `desktopIdleLimit`: quiet, and no event since.
    public func isLongIdleDesktop(_ s: AgentSession, at now: Date) -> Bool {
        guard let limit = desktopIdleLimit, s.termProgram == "claude-desktop", s.isQuiet else { return false }
        return now.timeIntervalSince(s.lastEventAt) > limit
    }

    /// As the list shows them: by group, then in start order (see ListOrder).
    public var sorted: [AgentSession] { ListOrder.sessions(listed) }

    public var needsAttention: Bool { listed.contains { $0.status.needsAttention } }
    /// Someone works: a turn under way, or subagents still running after their session's turn.
    public var isAnyWorking: Bool { listed.contains(where: \.isBusy) }

    /// Requests answerable from the island, oldest first.
    public var pendingDecisions: [AgentSession] {
        sessions.values
            .filter { $0.awaitingDecision }
            .sorted { ($0.permissionRequestedAt ?? .distantPast) < ($1.permissionRequestedAt ?? .distantPast) }
    }

    public func apply(_ envelope: HookEnvelope, reply: HookReply? = nil, at now: Date = .now) {
        let p = envelope.payload
        if dismissed[p.sessionId] != nil {
            guard envelope.awaitReply != true, Self.revivingEvents.contains(p.hookEventName) else {
                // Still removed: let a waiting hook go instead of holding it.
                if case let .awaitReply(connection) = reply { connection.release() }
                if case let .permission(responder) = reply { responder.close() }
                return
            }
            dismissed[p.sessionId] = nil
        }
        if envelope.awaitReply == true {
            if case let .awaitReply(connection) = reply { registerReplyWaiter(connection, for: envelope) }
            return
        }
        var responder: PermissionResponder?
        if case let .permission(r) = reply { responder = r }
        // A new turn (typed in the terminal) or the end of the session makes a pending reply moot.
        if ["UserPromptSubmit", "PreToolUse", "SessionEnd"].contains(p.hookEventName) {
            releaseReplyWaiter(for: p.sessionId)
        }
        // Typing in the terminal answers Claude there; a reply held in the island is moot.
        if ["UserPromptSubmit", "SessionEnd"].contains(p.hookEventName) {
            sessions[p.sessionId]?.queuedReply = nil
        }
        // A later event from the same agent means the request was settled elsewhere (e.g. in the
        // terminal), so release the waiting hook. Notifications don't settle anything, and other
        // subagents keep working while one waits.
        if p.hookEventName == "UserPromptSubmit"
            || (p.hookEventName != "Notification" && sessions[p.sessionId]?.permissionAgentId == p.agentId) {
            releaseResponder(for: p.sessionId)
        }
        if p.hookEventName == "SessionEnd" {
            sessions[p.sessionId] = nil
            ended[p.sessionId] = now
            return
        }

        // Sessions started before the app launched show up on their first event.
        var s = sessions[p.sessionId] ?? AgentSession(id: p.sessionId, startedAt: now, lastEventAt: now)
        s.lastEventAt = now
        // Hooks reach the island again: they're the source of truth from here on.
        s.discovered = false
        // A subagent may run in its own worktree; its cwd and branch aren't the session's, and
        // "Open terminal" must open the main conversation's folder.
        // A worktree subagent's cwd is "<project>/.claude/worktrees/agent-<id>", which also tells
        // the main folder when the subagent's event is the first one seen (e.g. after a restart).
        let fromSubagent = p.agentId != nil || p.cwd.map(Self.isSubagentWorktree) == true
        if let cwd = p.cwd, !fromSubagent || s.cwd == nil { s.cwd = Self.mainFolder(of: cwd) }
        if let branch = envelope.gitBranch, !fromSubagent || s.gitBranch == nil {
            s.gitBranch = branch.isEmpty ? nil : branch
        }
        if let term = envelope.termProgram, !term.isEmpty { s.termProgram = term }
        if let tty = envelope.tty, !tty.isEmpty { s.tty = tty }
        if let terminal = envelope.terminal { s.terminal = terminal }
        if let pid = envelope.claudePid {
            // A background job's process says so in Claude Code's record; looked up once per process.
            if s.jobId == nil, s.pid != pid, let record = processRecord(pid), record.sessionId == p.sessionId {
                s.jobId = record.jobId
            }
            // A background subagent runs as a process of its own, started by its session's.
            if s.pid != pid, let launcher = launcher(pid), launcher != p.sessionId { s.launchedBy = launcher }
            s.pid = pid
        }
        if let path = p.transcriptPath, p.agentId == nil { s.transcriptPath = path }
        // A subagent's event can be the first seen (after a restart); its transcript sits in
        // "<session>/subagents/", next to the session's own "<session>.jsonl".
        if s.transcriptPath == nil, let path = p.transcriptPath {
            s.transcriptPath = path.range(of: "/subagents/").map { String(path[..<$0.lowerBound]) + ".jsonl" } ?? path
        }

        // Tool calls inside a subagent update that subagent, not the session's own line.
        if let agentId = p.agentId, ["PreToolUse", "PostToolUse"].contains(p.hookEventName),
           p.toolName != "AskUserQuestion" {
            guard let i = subagentIndex(&s, id: agentId, type: p.agentType, now: now) else {
                sessions[p.sessionId] = s
                return
            }
            if p.hookEventName == "PreToolUse" {
                s.subagents[i].activity = ToolDescriber.describe(tool: p.toolName, input: p.toolInput)
                // Taken for finished (its turn ended while it waited on a background task of its
                // own), yet it calls a tool: it's still at work. Its handback is how it finishes.
                if s.subagents[i].state != .running, p.toolName != "SubagentHandback" {
                    s.subagents[i].state = .running
                    s.subagents[i].finishedAt = nil
                    s.subagents[i].summary = nil
                }
            }
            // Its next tool call (or the result of the one asked about) means the prompt was settled
            // in the terminal, allowed or denied; a denial sends no PostToolUse, so a stale lock
            // would otherwise stay until the whole session's turn ends.
            if s.permissionAgentId == agentId {
                clearPermission(&s)
                if s.status == .needsPermission { s.status = .working }
            }
            if s.status == .needsPermission, s.pendingPermission == nil { s.status = .working }
            sessions[p.sessionId] = s
            return
        }
        if s.shellRun != nil, p.agentId == nil {
            switch p.hookEventName {
            case "Stop":
                // Claude's reply to a "!" command's output: no turn of the user's, so the session
                // stays as it was before the command, not an unread finish.
                if let run = s.shellRun { Self.restore(run.prior, into: &s) }
                s.shellRun = nil
                sessions[p.sessionId] = s
                log.info("\(s.projectName, privacy: .private) shell command answered; back to \(String(describing: s.status), privacy: .public)")
                return
            case "Notification" where s.isRunningShell && Self.isIdlePrompt(p):
                // The prompt is free while the command runs; that's no Esc.
                sessions[p.sessionId] = s
                return
            case "UserPromptSubmit", "PreToolUse", "PermissionRequest":
                // Real work starts: a turn of its own.
                s.shellRun = nil
            default:
                break
            }
        }
        if ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest"].contains(p.hookEventName) {
            s.wasInterrupted = false
        }

        switch p.hookEventName {
        case "SessionStart":
            s.status = .idle
            s.activity = nil
        case "UserPromptSubmit":
            s.suggestion = nil
            s.status = .working
            s.activity = "Thinking…"
            s.turnStartedAt = now
            s.finishedAt = nil
            clearPermission(&s)
            s.subagents.removeAll { $0.state != .running }
            s.pendingAgentTasks = []
            if s.background != nil {
                s.background?.workflows.removeAll { !$0.isRunning }
                if s.background?.isRunning != true { s.background = nil }
            }
        case "PreToolUse" where p.toolName == "AskUserQuestion":
            s.status = .question
            s.question = p.toolInput?.questions?.first?.question
            onSignal?(.question(project: s.projectName))
        case "PreToolUse":
            s.suggestion = nil
            s.status = .working
            s.activity = ToolDescriber.describe(tool: p.toolName, input: p.toolInput)
            if p.toolName == "Task" || p.toolName == "Agent" {
                s.pendingAgentTasks.append(PendingAgentTask(task: p.toolInput?.description, type: p.toolInput?.subagentType))
            }
            if s.turnStartedAt == nil { s.turnStartedAt = now }
            s.finishedAt = nil
        case "PostToolUse":
            // Also how we learn a permission prompt was approved in the terminal.
            s.status = .working
            s.activity = "Thinking…"
            s.question = nil
            clearPermission(&s)
        case "PermissionRequest" where p.toolName == "AskUserQuestion":
            // Answered via the question UI / terminal, not Allow/Deny.
            responder?.close()
        case "PermissionRequest":
            s.status = .needsPermission
            s.permissionTool = p.toolName
            s.pendingPermission = ToolDescriber.permissionAction(tool: p.toolName, input: p.toolInput)
            s.permissionPreview = p.toolInput?.command ?? p.toolInput?.filePath ?? p.toolInput?.url
            s.permissionReason = p.toolName == "Bash" ? p.toolInput?.description : nil
            s.permissionRequestedAt = now
            s.permissionAgentId = p.agentId
            if let responder {
                responders[p.sessionId] = responder
                s.awaitingDecision = true
                s.permissionRequestId = UUID()
                s.alwaysAllowLabel = responder.alwaysAllowLabel
            }
            onSignal?(.permission(project: s.projectName, phrase: ToolDescriber.permissionPhrase(tool: p.toolName)))
        case "Notification" where s.status == .working && Self.isIdlePrompt(p):
            // The terminal is waiting for input mid-turn: Esc while Claude was still thinking,
            // which writes no interrupt marker and sends no Stop.
            sessions[p.sessionId] = s
            markInterrupted(p.sessionId, now: now)
            return
        case "Notification":
            applyNotification(p, to: &s, now: now)
        case "StopFailure":
            // The turn ended on an API error (rate limit, overload, …); Stop doesn't follow.
            sessions[p.sessionId] = s
            markInterrupted(p.sessionId, now: now, byUser: false)
            return
        case "SubagentStart":
            log.info("subagent start type=\(p.agentType ?? "-", privacy: .public)")
            if let id = p.agentId { _ = subagentIndex(&s, id: id, type: p.agentType, now: now) }
        case "SubagentStop":
            log.info("subagent stop type=\(p.agentType ?? "-", privacy: .public)")
            if let id = p.agentId, !s.subagents.contains(where: { $0.id == id }), !s.hiddenAgents.contains(id),
               Transcript.subagentMeta(sessionTranscript: s.transcriptPath, agentId: id) != nil {
                _ = subagentIndex(&s, id: id, type: p.agentType, now: now)
            }
            if let id = p.agentId, s.hiddenAgents.contains(id) || !s.subagents.contains(where: { $0.id == id }) {
                // An internal fork, not shown as a subagent. Its text becomes a one-click reply sent
                // as the user, so only the prompt-suggestion fork qualifies (see isPromptSuggestion).
                s.hiddenAgents.remove(id)
                if isPromptSuggestion(p, in: s, now: now) {
                    s.suggestion = p.lastAssistantMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                break
            }
            let i = p.agentId.flatMap { id in subagentIndex(&s, id: id, type: p.agentType, now: now) }
                ?? s.subagents.firstIndex { $0.state == .running }
            if let i, let id = p.agentId, Transcript.subagentAwaitsFinish(sessionTranscript: s.transcriptPath, agentId: id) {
                // Its turn ended on a wait of its own: still at work until its metadata or its
                // handback says it finished (read by the subagent scan).
                s.subagents[i].activity = nil
            } else if let i {
                s.subagents[i].state = .done
                s.subagents[i].activity = nil
                s.subagents[i].finishedAt = now
                s.subagents[i].summary = ToolDescriber.summary(p.lastAssistantMessage)
            }
        case "Stop":
            let wasWorking = s.status == .working || s.status.needsAttention
            s.status = .done
            s.activity = nil
            s.question = nil
            clearPermission(&s)
            s.finishedAt = now
            s.lastTurnDuration = s.turnStartedAt.map { now.timeIntervalSince($0) }
            s.turnStartedAt = nil
            if let message = p.lastAssistantMessage, !message.isEmpty { s.lastMessage = message }
            // A background job's finish shows on its job, a background subagent's on its session.
            if wasWorking, !s.isBackgroundJob, s.launchedBy == nil {
                onSignal?(.done(sessionId: s.id, project: s.projectName, duration: s.lastTurnDuration,
                                summary: ToolDescriber.summary(s.lastMessage)))
            }
        default:
            break
        }
        sessions[p.sessionId] = s
        log.info("\(s.projectName, privacy: .private)@\(s.gitBranch ?? "-", privacy: .public) pid=\(s.pid ?? -1) \(String(describing: s.status), privacy: .public): \(s.pendingPermission ?? s.activity ?? "-", privacy: .private)")
    }

    /// Whether a finished internal fork is Claude Code's prompt suggestion. Its output is sent as
    /// the user's reply in one click, so this is strict: a real subagent's output (which may echo
    /// web pages or files) must never qualify. It has to come right after the turn ended, with no
    /// launched Task unaccounted for, no subagent still running, an agent type that is absent or
    /// names the suggestion fork, and short single-line text.
    private func isPromptSuggestion(_ p: ClaudeHookPayload, in s: AgentSession, now: Date) -> Bool {
        let type = p.agentType ?? ""
        guard type.isEmpty || type.lowercased().contains("prompt_suggestion") || type.lowercased() == "suggestion",
              s.status == .done || s.status == .waitingForInput,
              let finished = s.finishedAt, now.timeIntervalSince(finished) < 60,
              s.pendingAgentTasks.isEmpty,
              s.runningSubagents == 0,
              let text = p.lastAssistantMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.count <= 200, !text.contains("\n"),
              // With nothing to suggest the fork answers with a placeholder like "(no suggestion)".
              !(text.hasPrefix("(") && text.hasSuffix(")")),
              !text.lowercased().contains("no suggestion")
        else { return false }
        return true
    }

    /// The agent type Claude Code gives the agents a workflow script starts.
    nonisolated static let workflowAgentType = "workflow-subagent"

    /// Index of the subagent, creating it (matched to the oldest launched Task) if it's new.
    /// Nil for Claude Code's internal forks, which start without a Task call.
    private func subagentIndex(_ s: inout AgentSession, id: String, type: String?, now: Date) -> Int? {
        if let i = s.subagents.firstIndex(where: { $0.id == id }) {
            if s.subagents[i].type == nil { s.subagents[i].type = type }
            return i
        }
        if s.hiddenAgents.contains(id) { return nil }
        // An agent a workflow script started: shown in its workflow's row (see BackgroundWork),
        // never as a subagent, and never matched to a Task call of the main conversation.
        if type == Self.workflowAgentType {
            s.hiddenAgents.insert(id)
            return nil
        }
        // Launched by another subagent: its Task call was that subagent's, never in the pending
        // list, so a top-level launch mustn't be matched to it.
        if let meta = Transcript.subagentMeta(sessionTranscript: s.transcriptPath, agentId: id), let parent = meta.parentId {
            s.subagents.append(Subagent(id: id, type: type ?? meta.type, task: meta.description, startedAt: now, parentId: parent))
            return s.subagents.count - 1
        }
        guard let match = s.pendingAgentTasks.firstIndex(where: { $0.type == nil || $0.type == type }) else {
            // Launched before this app saw the Task call (e.g. it was restarted): Claude Code's
            // metadata for a Task-launched subagent carries its description; forks have none.
            if let meta = Transcript.subagentMeta(sessionTranscript: s.transcriptPath, agentId: id) {
                s.subagents.append(Subagent(id: id, type: type ?? meta.type, task: meta.description, startedAt: now,
                                            parentId: meta.parentId))
                return s.subagents.count - 1
            }
            s.hiddenAgents.insert(id)
            return nil
        }
        let launched = Optional(s.pendingAgentTasks.remove(at: match))
        s.subagents.append(Subagent(id: id, type: type ?? launched?.type, task: launched?.task, startedAt: now))
        return s.subagents.count - 1
    }

    /// How long Claude Code's process record may say "idle" mid-turn before the turn counts as
    /// stopped: a turn that ends normally sends its Stop well within this.
    nonisolated static let idleRecordGrace: TimeInterval = 4
    /// When to look again after a process record changed while a turn was under way.
    nonisolated public static let interruptRecheckDelay: TimeInterval = idleRecordGrace + 0.5

    /// A session's process has exited (one kill(pid, 0) each, no file reads): time to prune.
    public func hasDeadProcess() -> Bool {
        sessions.values.contains { s in s.pid.map { kill($0, 0) != 0 && errno == ESRCH } ?? false }
    }

    /// Esc in the terminal sends no hook event (no Stop either). Claude writes "[Request interrupted
    /// by user]" into the transcript when it cut off text or a tool call, which is read when the
    /// file changes; Esc while Claude was still thinking writes nothing there, but its process
    /// record (~/.claude/sessions/<pid>.json) turns "idle" with no Stop following.
    public func checkInterrupts(now: Date = .now) {
        applyInterrupts(Self.judgeInterrupts(interruptProbes(), processRecord: processRecord, now: now), now: now)
    }

    /// The same, reading the transcripts and process records off the main thread: a working
    /// session's transcript changes every few seconds, and each read parses its last 256 KB.
    public func checkInterruptsInBackground(now: Date = .now) {
        guard !interruptCheckRunning else { interruptAgain = true; return }
        let probes = interruptProbes()
        guard !probes.isEmpty else { return }
        interruptCheckRunning = true
        let record = processRecord
        Task.detached(priority: .utility) {
            let verdicts = Self.judgeInterrupts(probes, processRecord: record, now: now)
            await MainActor.run {
                self.gate.run {
                    self.interruptCheckRunning = false
                    self.applyInterrupts(verdicts, now: now)
                    if self.interruptAgain {
                        self.interruptAgain = false
                        self.checkInterruptsInBackground()
                    }
                }
            }
        }
    }

    @ObservationIgnored private var interruptCheckRunning = false
    @ObservationIgnored private var interruptAgain = false

    /// What `judgeInterrupts` needs of a session, copied so it can be read on another thread.
    struct InterruptProbe: Sendable {
        let id: String
        let path: String?
        let pid: Int32?
        let working: Bool
        let turnStartedAt: Date?
        let lastEventAt: Date
        let checked: Date?
    }

    struct InterruptVerdict: Sendable {
        let id: String
        let turnStartedAt: Date?
        /// The transcript's modification date, when it was read this time.
        let checked: Date?
        let interrupted: Bool
    }

    private func interruptProbes() -> [InterruptProbe] {
        // A "!" command isn't a turn: no Esc to look for while it runs.
        sessions.values.filter { ($0.status == .working || $0.status.needsAttention) && !$0.isRunningShell }.map {
            InterruptProbe(id: $0.id, path: $0.transcriptPath, pid: $0.pid, working: $0.status == .working,
                           turnStartedAt: $0.turnStartedAt, lastEventAt: $0.lastEventAt, checked: transcriptChecked[$0.id])
        }
    }

    private nonisolated static func judgeInterrupts(_ probes: [InterruptProbe], processRecord: (Int32) -> ClaudeProcessRecord?,
                                                    now: Date) -> [InterruptVerdict] {
        probes.map { p in
            let verdict = { (checked: Date?, interrupted: Bool) in
                InterruptVerdict(id: p.id, turnStartedAt: p.turnStartedAt, checked: checked, interrupted: interrupted)
            }
            guard let path = p.path,
                  let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            else { return verdict(nil, p.working && idleSinceTurn(p, processRecord: processRecord, now: now)) }
            var checked: Date?
            if modified != p.checked {
                checked = modified
                // An interrupt written before this turn started is the previous turn's.
                if modified > (p.turnStartedAt ?? .distantPast), Transcript.endsWithInterrupt(path) { return verdict(checked, true) }
            }
            // A turn that finished (its Stop lost) is left to discovery, which reads it as done.
            let stopped = p.working && idleSinceTurn(p, processRecord: processRecord, now: now)
                && TranscriptScanner.read(path: path, sessionId: p.id, modified: modified, now: now)?.phase != .done
            return verdict(checked, stopped)
        }
    }

    /// Folds the verdicts in, skipping a session whose turn changed while they were read.
    private func applyInterrupts(_ verdicts: [InterruptVerdict], now: Date) {
        for v in verdicts {
            guard let s = sessions[v.id], s.turnStartedAt == v.turnStartedAt, !s.isRunningShell else { continue }
            if let checked = v.checked { transcriptChecked[v.id] = checked }
            if v.interrupted, s.status == .working || s.status.needsAttention { markInterrupted(v.id, now: now) }
        }
    }

    private nonisolated static func idleSinceTurn(_ p: InterruptProbe, processRecord: (Int32) -> ClaudeProcessRecord?, now: Date) -> Bool {
        guard let pid = p.pid, let record = processRecord(pid), record.sessionId == p.id,
              record.status == "idle", let since = record.statusUpdatedAt
        else { return false }
        return since > (p.turnStartedAt ?? p.lastEventAt) && now.timeIntervalSince(since) >= idleRecordGrace
    }

    private func markInterrupted(_ id: String, now: Date, byUser: Bool = true) {
        releaseResponder(for: id)
        guard var s = sessions[id] else { return }
        s.status = .idle
        s.wasInterrupted = byUser
        if !byUser { s.lastMessage = "The turn stopped on an API error." }
        s.activity = nil
        s.question = nil
        clearPermission(&s)
        s.lastTurnDuration = s.turnStartedAt.map { now.timeIntervalSince($0) }
        s.turnStartedAt = nil
        // The user saw their own Esc; an API error is news, unread like a finished turn.
        s.finishedAt = byUser ? nil : now
        for i in s.subagents.indices where s.subagents[i].state == .running {
            s.subagents[i].state = .stopped
            s.subagents[i].activity = nil
            s.subagents[i].finishedAt = now
        }
        s.pendingAgentTasks = []
        s.lastEventAt = now
        sessions[id] = s
        log.info("\(s.projectName, privacy: .private) \(byUser ? "interrupted by the user" : "stopped on an API error", privacy: .public)")
    }

    // MARK: "!" commands

    /// How long after a "!" command ends Claude's reply to its output may take to end (with a
    /// Stop that leaves the session as it was).
    nonisolated public static let shellReplyWindow: TimeInterval = 2 * 60

    /// Lists the shells the given Claude processes run commands in; replaced in checks.
    @ObservationIgnored public var shellProbe: @Sendable (Set<Int32>) -> [ShellCommand] = { ShellCommands.running(under: $0) }

    /// A session runs a "!" command right now.
    public var isAnyRunningShell: Bool { sessions.values.contains(where: \.isRunningShell) }

    /// "!" commands send no hook event and reach the transcript only once they've finished; what
    /// shows is Claude Code's process record turning "busy" with no turn under way, and the shell
    /// it started for the command. A session not at work whose record is busy, with a Claude Code
    /// shell started after the session's last event (so not one a tool call of Claude's started),
    /// is running that command; once the shell has exited, the session is back as it was.
    /// `everything`: also look for new commands, else only whether the running ones have ended.
    public func checkShellCommands(now: Date = .now, everything: Bool = true) {
        let probes = shellProbes(everything: everything, now: now)
        applyShells(Self.judgeShells(probes, processRecord: processRecord, shells: shellProbe), now: now)
    }

    /// The same, with the record reads and the process listing off the main thread.
    public func checkShellCommandsInBackground(now: Date = .now, everything: Bool = true) {
        guard !shellCheckRunning else { shellAgain = shellAgain || everything; shellAgainPending = true; return }
        let probes = shellProbes(everything: everything, now: now)
        guard !probes.isEmpty else { return }
        shellCheckRunning = true
        let record = processRecord, shells = shellProbe
        Task.detached(priority: .utility) {
            let verdicts = Self.judgeShells(probes, processRecord: record, shells: shells)
            await MainActor.run {
                self.gate.run {
                    self.shellCheckRunning = false
                    self.applyShells(verdicts, now: .now)
                    if self.shellAgainPending {
                        let all = self.shellAgain
                        self.shellAgainPending = false
                        self.shellAgain = false
                        self.checkShellCommandsInBackground(everything: all)
                    }
                }
            }
        }
    }

    @ObservationIgnored private var shellCheckRunning = false
    @ObservationIgnored private var shellAgain = false
    @ObservationIgnored private var shellAgainPending = false

    struct ShellProbe: Sendable {
        let id: String
        let pid: Int32
        let lastEventAt: Date
        /// The command it's known to run.
        let running: ShellCommand?
    }

    enum ShellVerdict: Sendable {
        case started(String, ShellCommand)
        case ended(String, ShellCommand)
    }

    private func shellProbes(everything: Bool, now: Date) -> [ShellProbe] {
        // A finished command whose reply never came (an older Claude Code asks for none).
        for (id, s) in sessions {
            if let ended = s.shellRun?.endedAt, now.timeIntervalSince(ended) > Self.shellReplyWindow { sessions[id]?.shellRun = nil }
        }
        return sessions.values.compactMap { s in
            guard let pid = s.pid, s.launchedBy == nil, !s.isBackgroundJob else { return nil }
            if s.isRunningShell { return ShellProbe(id: s.id, pid: pid, lastEventAt: s.lastEventAt, running: s.shellRun?.command) }
            guard everything, s.status != .working, !s.status.needsAttention else { return nil }
            return ShellProbe(id: s.id, pid: pid, lastEventAt: s.lastEventAt, running: nil)
        }
    }

    nonisolated static func judgeShells(_ probes: [ShellProbe], processRecord: (Int32) -> ClaudeProcessRecord?,
                                        shells list: (Set<Int32>) -> [ShellCommand]) -> [ShellVerdict] {
        // Only a busy process can be running a command: one small file read per idle session, and
        // processes are listed only when one is.
        let looked = probes.filter { p in
            p.running != nil || processRecord(p.pid).map { $0.sessionId == p.id && $0.status == "busy" } == true
        }
        guard !looked.isEmpty else { return [] }
        let shells = list(Set(looked.map(\.pid)))
        return looked.compactMap { p in
            if let running = p.running {
                let alive = shells.contains { $0.pid == running.pid && abs($0.startedAt.timeIntervalSince(running.startedAt)) < 1 }
                return alive ? nil : .ended(p.id, running)
            }
            // Claude's own tool calls start their shells before the events that follow them.
            let newest = shells.filter { $0.parentPid == p.pid && $0.startedAt > p.lastEventAt }.max { $0.startedAt < $1.startedAt }
            return newest.map { .started(p.id, $0) }
        }
    }

    private func applyShells(_ verdicts: [ShellVerdict], now: Date) {
        for verdict in verdicts {
            switch verdict {
            case let .started(id, command):
                guard var s = sessions[id], !s.isRunningShell, s.status != .working, !s.status.needsAttention,
                      command.startedAt > s.lastEventAt else { continue }
                // A second command before the first one's reply: the session as it was before both.
                let prior = s.shellRun?.prior ?? ShellRun.Prior(
                    status: s.status, activity: s.activity, turnStartedAt: s.turnStartedAt, finishedAt: s.finishedAt,
                    seenAt: s.seenAt, lastTurnDuration: s.lastTurnDuration, lastMessage: s.lastMessage, wasInterrupted: s.wasInterrupted)
                s.shellRun = ShellRun(command: command, prior: prior)
                s.status = .working
                s.activity = "Running shell command: " + (ToolDescriber.firstLine(command.command, limit: 40) ?? command.command)
                s.turnStartedAt = command.startedAt
                s.finishedAt = nil
                s.wasInterrupted = false
                sessions[id] = s
                log.info("\(s.projectName, privacy: .private) runs a shell command")
            case let .ended(id, command):
                guard var s = sessions[id], s.isRunningShell, let run = s.shellRun, run.command == command else { continue }
                Self.restore(run.prior, into: &s)
                s.shellRun?.endedAt = now
                sessions[id] = s
                log.info("\(s.projectName, privacy: .private) shell command ended; back to \(String(describing: s.status), privacy: .public)")
            }
        }
    }

    private static func restore(_ prior: ShellRun.Prior, into s: inout AgentSession) {
        s.status = prior.status
        s.activity = prior.activity
        s.turnStartedAt = prior.turnStartedAt
        s.finishedAt = prior.finishedAt
        // Seen while the command ran, or since: stays seen.
        s.seenAt = [s.seenAt, prior.seenAt].compactMap { $0 }.max()
        s.lastTurnDuration = prior.lastTurnDuration
        s.lastMessage = prior.lastMessage
        s.wasInterrupted = prior.wasInterrupted
    }

    private static func isIdlePrompt(_ p: ClaudeHookPayload) -> Bool {
        p.notificationType == "idle_prompt" || (p.message?.lowercased().contains("waiting for your input") ?? false)
    }

    private func applyNotification(_ p: ClaudeHookPayload, to s: inout AgentSession, now: Date) {
        let message = p.message?.lowercased() ?? ""
        if p.notificationType == "permission_prompt" || message.contains("permission") {
            // Prompt shown in the terminal without our hook holding it (e.g. hook not installed).
            if s.status != .needsPermission {
                s.status = .needsPermission
                s.pendingPermission = p.message
                s.permissionRequestedAt = now
            }
        } else if Self.isIdlePrompt(p) {
            // Only meaningful once Claude has stopped; don't override an active turn.
            if s.status == .done || s.status == .idle { s.status = .waitingForInput }
        }
    }

    /// Answers a pending permission request from the island. `requestId` is the request the
    /// UI showed; if a newer request has replaced it, the decision is dropped.
    public func decide(sessionId: String, requestId: UUID, decision: PermissionDecision, now: Date = .now) {
        guard var s = sessions[sessionId],
              s.permissionRequestId == requestId,
              let requestedAt = s.permissionRequestedAt,
              now.timeIntervalSince(requestedAt) >= Self.decisionGuardInterval,
              now.timeIntervalSince(lastDecisionAt) >= Self.decisionGuardInterval,
              let responder = responders.removeValue(forKey: sessionId)
        else { return }
        let rule = responder.alwaysAllowRule
        responder.respond(decision)
        lastDecisionAt = now

        let command = s.permissionTool == "Bash" ? ToolDescriber.firstLine(s.permissionPreview, limit: 30) : nil
        switch decision {
        case .allow:
            onSignal?(.allowed(project: s.projectName, detail: command.map { "is running \($0)" } ?? "continues"))
        case .alwaysAllow:
            onSignal?(.ruleAdded(rule: rule ?? s.permissionTool ?? "tool", project: s.projectName))
        case .deny:
            onSignal?(.denied)
        }
        clearPermission(&s)
        s.status = .working
        s.activity = decision == .deny ? "Thinking…" : (command.map { "Running \($0)" } ?? "Working")
        sessions[sessionId] = s
    }

    /// Sends a reply typed in the island to Claude, as the user's own prompt: `onDeliverReply`
    /// types it into the session's terminal. The waiting Stop hook is only the sign that Claude
    /// is idle; it lets go once the prompt lands (UserPromptSubmit) and never passes the text on.
    public func reply(sessionId: String, text: String, now: Date = .now) {
        let text = ReplyText.normalized(text)
        // Claude Desktop sessions (and ones nothing says where they run) take no reply: the
        // island offers "Open in Claude" instead, decided before anything is typed.
        guard !text.isEmpty, sessions[sessionId]?.replyCapability.offersReply == true else { return }
        guard replyWaiters[sessionId] != nil else {
            // Claude is busy (or its turn ended before the island was listening): hold the reply
            // and hand it over as soon as the turn ends.
            sessions[sessionId]?.queuedReply = text
            return
        }
        deliver(text, to: sessionId, now: now)
    }

    /// Drops a reply held for the end of the turn.
    public func cancelQueuedReply(sessionId: String) {
        sessions[sessionId]?.queuedReply = nil
    }

    /// Types a reply into a session's terminal. The bool says whether the hook is waiting, which
    /// the deliverer needs for its last resort.
    @ObservationIgnored public var onDeliverReply: ((AgentSession, String, Bool) -> Void)?

    private func deliver(_ text: String, to sessionId: String, now: Date) {
        guard var s = sessions[sessionId] else { return }
        let waiting = replyWaiters[sessionId] != nil
        s.canReply = false
        s.queuedReply = nil
        s.suggestion = nil
        s.seenAt = now
        s.status = .working
        s.activity = "Thinking…"
        s.turnStartedAt = now
        s.finishedAt = nil
        sessions[sessionId] = s
        if let onDeliverReply {
            onDeliverReply(s, text, waiting)
        } else {
            replyNotDelivered(sessionId: sessionId)
        }
    }

    /// The reply was typed into the terminal: the hook can stop waiting.
    public func replyDelivered(sessionId: String, text: String) {
        replyWaiterPids.removeValue(forKey: sessionId)
        replyWaiters.removeValue(forKey: sessionId)?.release()
        onSignal?(.replied(project: sessions[sessionId]?.projectName ?? "Claude", text: text))
    }

    /// The reply couldn't be typed in: Claude is still idle and can take a reply again.
    public func replyNotDelivered(sessionId: String) {
        guard var s = sessions[sessionId] else { return }
        s.status = .idle
        s.activity = nil
        s.turnStartedAt = nil
        s.canReply = replyWaiters[sessionId] != nil
        sessions[sessionId] = s
    }

    /// Last resort, for a session nothing can type into: the hook hands the reply to Claude as
    /// hook output, labelled as such. False when no hook is waiting.
    @discardableResult
    public func sendReplyAsNote(sessionId: String, text: String) -> Bool {
        guard let waiter = replyWaiters.removeValue(forKey: sessionId) else {
            replyNotDelivered(sessionId: sessionId)
            return false
        }
        replyWaiterPids.removeValue(forKey: sessionId)
        waiter.send(Data(ReplyHookProtocol.note(text).utf8))
        return true
    }

    private func registerReplyWaiter(_ connection: HookConnection, for envelope: HookEnvelope) {
        let id = envelope.payload.sessionId
        replyWaiters.removeValue(forKey: id)?.release()
        replyWaiters[id] = connection
        replyWaiterPids[id] = envelope.hookPid
        // The background hook can arrive before the regular Stop event.
        var s = sessions[id] ?? AgentSession(id: id, startedAt: .now, lastEventAt: .now)
        if let cwd = envelope.payload.cwd, (envelope.payload.agentId == nil && !Self.isSubagentWorktree(cwd)) || s.cwd == nil {
            s.cwd = Self.mainFolder(of: cwd)
        }
        if let message = envelope.payload.lastAssistantMessage, !message.isEmpty { s.lastMessage = message }
        if let pid = envelope.claudePid { s.pid = pid }
        if let term = envelope.termProgram, !term.isEmpty { s.termProgram = term }
        if let tty = envelope.tty, !tty.isEmpty { s.tty = tty }
        if let terminal = envelope.terminal { s.terminal = terminal }
        s.canReply = true
        s.discovered = false
        sessions[id] = s
        if let queued = s.queuedReply {
            deliver(queued, to: id, now: .now)
        }
    }

    /// Drops reply hooks whose process is gone, so the island stops offering a reply they can't deliver.
    public func releaseDeadReplyWaiters() {
        for (id, pid) in replyWaiterPids where kill(pid, 0) != 0 && errno == ESRCH {
            releaseReplyWaiter(for: id)
        }
    }

    private func releaseReplyWaiter(for sessionId: String) {
        replyWaiterPids.removeValue(forKey: sessionId)
        replyWaiters.removeValue(forKey: sessionId)?.release()
        sessions[sessionId]?.canReply = false
    }

    private func clearPermission(_ s: inout AgentSession) {
        s.permissionTool = nil
        s.permissionAgentId = nil
        s.pendingPermission = nil
        s.permissionPreview = nil
        s.permissionReason = nil
        s.alwaysAllowLabel = nil
        s.awaitingDecision = false
        s.permissionRequestId = nil
        s.permissionRequestedAt = nil
    }

    private func releaseResponder(for sessionId: String) {
        responders.removeValue(forKey: sessionId)?.close()
        sessions[sessionId]?.awaitingDecision = false
        sessions[sessionId]?.permissionRequestId = nil
    }

    /// Drops sessions with no conversation left to go back to: the process exited (terminal
    /// closed without SessionEnd), its pid now belongs to another process, the process moved on
    /// to another conversation, or there never was a process and the session has gone quiet.
    /// Also pins the process of sessions that didn't know it and notes background jobs, from
    /// Claude Code's own records. See SessionLiveness.
    public func prune(now: Date = .now, probe: ProcessProbe = .system) {
        let records = probe.liveRecords()
        let bySession = Dictionary(records.values.map { ($0.sessionId, $0) }) {
            ($0.updatedAt ?? .distantPast) >= ($1.updatedAt ?? .distantPast) ? $0 : $1
        }
        for (id, s) in sessions {
            if s.pid == nil, let record = bySession[id] { sessions[id]?.pid = record.pid }
            if let pid = sessions[id]?.pid, let record = records[pid], record.sessionId == id, record.jobId != s.jobId {
                sessions[id]?.jobId = record.jobId
            }
            // A background subagent's own process, run by its session's process.
            if s.launchedBy == nil, let pid = sessions[id]?.pid, let launcher = probe.launcher(of: pid, records: records),
               launcher != id {
                sessions[id]?.launchedBy = launcher
            }
        }
        var newestByPid: [Int32: AgentSession] = [:]
        for s in sessions.values {
            guard let pid = s.pid else { continue }
            if newestByPid[pid].map({ $0.lastEventAt < s.lastEventAt }) ?? true { newestByPid[pid] = s }
        }
        for (id, s) in sessions {
            let verdict = SessionLiveness.verdict(for: s, process: s.pid.map(probe.facts), record: s.pid.flatMap { records[$0] },
                                                  supersededBy: s.pid.flatMap { newestByPid[$0] }, now: now)
            if case let .gone(reason) = verdict {
                drop(id, now: now)
                log.info("dropped \(s.projectName, privacy: .private) pid=\(s.pid ?? -1): \(reason, privacy: .public)")
            }
        }
    }

    /// A click on the session found nothing to open. A session whose process is gone, or that
    /// never had one, is dropped and true returned; one whose process still runs stays (false).
    @discardableResult
    public func dropIfUnreachable(sessionId: String, now: Date = .now, probe: ProcessProbe = .system) -> Bool {
        guard let s = sessions[sessionId] else { return true }
        if let pid = s.pid {
            let records = probe.liveRecords()
            let verdict = SessionLiveness.verdict(for: s, process: probe.facts(pid), record: records[pid], now: now)
            if verdict == .live { return false }
        }
        drop(sessionId, now: now)
        log.info("dropped \(s.projectName, privacy: .private): nothing to open")
        return true
    }

    private func drop(_ id: String, now: Date) {
        if let path = sessions[id]?.transcriptPath { costMeter.forget(transcriptPath: path) }
        releaseResponder(for: id)
        releaseReplyWaiter(for: id)
        sessions[id] = nil
        transcriptChecked[id] = nil
        ended[id] = now
    }

    /// The user looked at the session: its finished turn no longer counts as unread.
    public func markSeen(sessionId: String, now: Date = .now) {
        guard sessions[sessionId]?.isUnseen == true else { return }
        sessions[sessionId]?.seenAt = now
    }

    /// Recomputes each session's cost from its transcripts off the main thread. Only appended
    /// lines are read. `changed`: the transcript files written since the last call, when known;
    /// the day's total then reads only those instead of walking every project folder.
    public func refreshCosts(changed: Set<String>? = nil) {
        guard !costRefreshRunning else {
            costAgain = costAgain.map { a in changed.flatMap { c in a.map { $0.union(c) } } } ?? changed
            return
        }
        // With the changed files known, only sessions with a changed transcript (or subagent
        // transcript) are looked at; the others' costs stand.
        let targets = sessions.compactMap { id, s in s.transcriptPath.map { (id, $0) } }.filter { _, path in
            guard let changed else { return true }
            let stem = String(path.dropLast(".jsonl".count)) + "/"
            return changed.contains(path) || changed.contains { $0.hasPrefix(stem) }
        }
        // A full walk of every project folder at most every 10 seconds.
        let full = changed == nil
        let daily: DailyCost? = !full || Date.now.timeIntervalSince(dailyCostCheckedAt) > 10 ? dailyCost : nil
        if full, daily != nil { dailyCostCheckedAt = .now }
        guard !targets.isEmpty || daily != nil else { return }
        costRefreshRunning = true
        let meter = costMeter
        Task.detached(priority: .utility) {
            let costs = targets.map { ($0.0, meter.cost(transcriptPath: $0.1)) }
            let today = daily?.total(changed: changed)
            await MainActor.run {
                self.gate.run {
                    self.costRefreshRunning = false
                    if let today, today != self.todayCost { self.todayCost = today }
                    for (id, cost) in costs where self.sessions[id] != nil && self.sessions[id]?.cost != cost {
                        self.sessions[id]?.cost = cost
                    }
                    if let again = self.costAgain {
                        self.costAgain = nil
                        self.refreshCosts(changed: again)
                    }
                }
            }
        }
    }

    /// Asked for while a refresh ran: .some(nil) means everything.
    @ObservationIgnored private var costAgain: Set<String>?? = .none

    private static let worktreeMarker = "/.claude/worktrees/agent-"

    static func isSubagentWorktree(_ cwd: String) -> Bool { cwd.contains(worktreeMarker) }

    /// The project folder a subagent's worktree belongs to; other paths unchanged.
    static func mainFolder(of cwd: String) -> String {
        guard let r = cwd.range(of: worktreeMarker) else { return cwd }
        return String(cwd[..<r.lowerBound])
    }

    // MARK: Persistence
    // Sessions live only in memory and hooks don't replay, so a restart (an update, a crash)
    // would forget every open conversation until it next does something. Saved after changes,
    // restored on launch; dead ones go on the next prune.

    @ObservationIgnored private var lastSaved: Data?

    /// Removes a session from the island until it starts new work.
    public func dismiss(sessionId: String, now: Date = .now) {
        guard let s = sessions[sessionId] else { return }
        if let path = s.transcriptPath { costMeter.forget(transcriptPath: path) }
        releaseResponder(for: sessionId)
        releaseReplyWaiter(for: sessionId)
        sessions[sessionId] = nil
        transcriptChecked[sessionId] = nil
        dismissed[sessionId] = now
    }

    private static func dismissedFile(next url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("dismissed.json")
    }

    /// Sessions that ended, kept across restarts so transcript discovery doesn't bring them back.
    private static func endedFile(next url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("ended.json")
    }

    @ObservationIgnored private var lastSavedEnded: Data?

    public func save(to url: URL) {
        // A week is plenty: by then a removed session's process is long gone.
        dismissed = dismissed.filter { Date.now.timeIntervalSince($0.value) < 7 * 24 * 3600 }
        if let data = try? JSONEncoder().encode(dismissed), data != lastSavedDismissed {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? data.write(to: Self.dismissedFile(next: url), options: .atomic)) != nil { lastSavedDismissed = data }
        }
        ended = ended.filter { Date.now.timeIntervalSince($0.value) < Self.discoveryWindow * 2 }
        if let data = try? JSONEncoder().encode(ended), data != lastSavedEnded {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? data.write(to: Self.endedFile(next: url), options: .atomic)) != nil { lastSavedEnded = data }
        }
        guard let data = try? JSONEncoder().encode(Array(sessions.values)), data != lastSaved else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: url, options: .atomic)) != nil { lastSaved = data }
    }

    public func restore(from url: URL, probe: ProcessProbe = .system) {
        if let data = try? Data(contentsOf: Self.dismissedFile(next: url)),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            dismissed = saved
            lastSavedDismissed = data
        }
        if let data = try? Data(contentsOf: Self.endedFile(next: url)),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            ended = saved
            lastSavedEnded = data
        }
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([AgentSession].self, from: data)
        else { return }
        lastSaved = data
        for var s in saved where sessions[s.id] == nil && dismissed[s.id] == nil && ended[s.id] == nil {
            // Waiting hooks belonged to the old process; the terminal still has the prompt.
            s.awaitingDecision = false
            s.canReply = false
            // Re-checked against the subagents' metadata on their next event.
            s.hiddenAgents = []
            sessions[s.id] = s
        }
        log.info("restored \(saved.count) sessions")
        // Checked against the processes running now before anything is shown.
        prune(probe: probe)
        log.info("\(self.sessions.count) sessions after checking their processes")
    }

    // MARK: Subagent discovery

    @ObservationIgnored private var subagentsCheckedAt: Date = .distantPast

    /// A running subagent writes its transcript on every step; this long without a write it was
    /// killed with its session (Claude Code sends no SubagentStop then).
    static let subagentQuietLimit: TimeInterval = 30 * 60

    /// Syncs subagents with Claude Code's subagent metadata and transcripts: adds running ones that
    /// sent no hook event yet (launched before the app started, or quietly waiting on CI), and
    /// ends ones that finished or died without a SubagentStop.
    /// Reads on the calling thread; for checks and the list dump. The app uses
    /// `discoverSubagentsInBackground`, since the reads take long enough to drop frames.
    public func discoverSubagents(now: Date = .now) {
        guard now.timeIntervalSince(subagentsCheckedAt) > 5 else { return }
        subagentsCheckedAt = now
        let input = subagentScanInput()
        applySubagents(titles: desktopTitles.lookup(input.desktop), found: subagentScanner(input.transcripts), now: now)
        applyBackground(backgroundScanner(input.transcripts), idle: Self.idleByRecord(input.pids, processRecord: processRecord), now: now)
    }

    /// The same, with every file read (subagent metadata and transcripts, Claude Desktop's
    /// titles) off the main thread; the results are folded in on it after.
    /// Called on file changes, so not throttled; files that didn't change aren't re-read (see
    /// SubagentScanner).
    public func discoverSubagentsInBackground(now: Date = .now) {
        guard !subagentScanRunning else { subagentAgain = true; return }
        subagentsCheckedAt = now
        subagentScanRunning = true
        let input = subagentScanInput()
        let titles = desktopTitles, scanner = subagentScanner, background = backgroundScanner, record = processRecord
        Task.detached(priority: .utility) {
            let names = titles.lookup(input.desktop)
            let found = scanner(input.transcripts)
            let work = background(input.transcripts)
            let idle = Self.idleByRecord(input.pids, processRecord: record)
            await MainActor.run {
                self.gate.run {
                    self.subagentScanRunning = false
                    self.applySubagents(titles: names, found: found, now: .now)
                    self.applyBackground(work, idle: idle, now: .now)
                    if self.subagentAgain {
                        self.subagentAgain = false
                        self.discoverSubagentsInBackground()
                    }
                }
            }
        }
    }

    /// Reads each session's subagents from its transcript path (session id → path). Swappable
    /// so a check can see which thread it runs on.
    @ObservationIgnored public var subagentScanner: @Sendable ([String: String]) -> [String: [Transcript.SubagentInfo]]
        = SessionStore.cachedSubagentScanner(SubagentScanner())

    /// A scanner that re-reads only the subagent files that changed since its last scan.
    public nonisolated static func cachedSubagentScanner(_ reader: SubagentScanner)
        -> @Sendable ([String: String]) -> [String: [Transcript.SubagentInfo]] {
        { paths in
            reader.keep(sessionTranscripts: Set(paths.values))
            return paths.mapValues { reader.subagents(sessionTranscript: $0) }
        }
    }
    @ObservationIgnored private var subagentScanRunning = false
    @ObservationIgnored private var subagentAgain = false

    private func subagentScanInput() -> (desktop: [String], transcripts: [String: String], pids: [String: Int32]) {
        (sessions.values.filter { $0.termProgram == "claude-desktop" }.map(\.id),
         sessions.compactMapValues(\.transcriptPath),
         sessions.compactMapValues(\.pid))
    }

    /// Reads each session's background work (shells, monitors, workflows) from its main
    /// transcript and its workflows' journals. Swappable for checks.
    @ObservationIgnored public var backgroundScanner: @Sendable ([String: String]) -> [String: BackgroundWork]
        = SessionStore.cachedBackgroundScanner(BackgroundWorkReader())

    public nonisolated static func cachedBackgroundScanner(_ reader: BackgroundWorkReader)
        -> @Sendable ([String: String]) -> [String: BackgroundWork] {
        { paths in
            reader.keep(sessionTranscripts: Set(paths.values))
            return paths.mapValues { reader.work(sessionTranscript: $0) }
        }
    }

    /// Sessions whose process Claude Code records as idle: no turn, no background agent or
    /// workflow ("busy" covers those) and no background shell ("shell"). Whatever the transcript
    /// still counts as running there is over (e.g. killed when the process was restarted).
    nonisolated static func idleByRecord(_ pids: [String: Int32], processRecord: (Int32) -> ClaudeProcessRecord?) -> Set<String> {
        Set(pids.compactMap { id, pid in
            processRecord(pid).flatMap { $0.sessionId == id && $0.status == "idle" ? id : nil }
        })
    }

    private func applyBackground(_ found: [String: BackgroundWork], idle: Set<String>, now: Date) {
        for (id, scanned) in found {
            guard var s = sessions[id] else { continue }
            let old = s.background
            var work = scanned
            if idle.contains(id) {
                work.tasks = 0
                for i in work.workflows.indices where work.workflows[i].finishedAt == nil {
                    // Seen running before: over now. Never seen running: over before it was seen.
                    work.workflows[i].finishedAt = old?.workflows.first { $0.id == work.workflows[i].id }?.finishedAt
                        ?? (old?.workflows.contains { $0.id == work.workflows[i].id } == true ? now : work.workflows[i].startedAt)
                }
            }
            // Runs finished a while ago are history.
            work.workflows = work.workflows.filter { $0.isShown(at: now) }
            let new: BackgroundWork? = work.workflows.isEmpty && work.tasks == 0 ? nil : work
            guard new != old else { continue }
            if let new, new.isRunning != (old?.isRunning ?? false) {
                log.info("\(s.projectName, privacy: .private) background work \(new.isRunning ? "running" : "over", privacy: .public): tasks=\(new.tasks) workflows=\(new.workflows.filter(\.isRunning).count)")
            }
            s.background = new
            sessions[id] = s
        }
    }

    private func applySubagents(titles: [String: DesktopTitles.Entry], found scanned: [String: [Transcript.SubagentInfo]], now: Date) {
        // Claude Desktop names a chat after its first turn and may rename it later.
        for (id, entry) in titles {
            guard let s = sessions[id] else { continue }
            if let title = entry.title, title != s.desktopTitle { sessions[id]?.desktopTitle = title }
            if let desktopId = entry.desktopId, desktopId != s.desktopSessionId { sessions[id]?.desktopSessionId = desktopId }
        }
        for (id, s) in sessions {
            var updated = s
            // A session that got its transcript after the scan waits for the next one.
            guard let found = scanned[id] ?? (s.transcriptPath == nil ? [] : nil) else { continue }
            // A subagent with no transcript to follow, and nothing from its session for as long as
            // a running one would take to write, ended without a word (killed with its session):
            // it mustn't keep the session working forever.
            let followed = Set(found.map(\.id))
            if now.timeIntervalSince(s.lastEventAt) > Self.subagentQuietLimit {
                for i in updated.subagents.indices where updated.subagents[i].state == .running && !followed.contains(updated.subagents[i].id) {
                    updated.subagents[i].state = .stopped
                    updated.subagents[i].activity = nil
                    updated.subagents[i].finishedAt = s.lastEventAt
                }
            }
            for info in found {
                let alive = !info.finished && !info.interrupted
                    && now.timeIntervalSince(info.modified) < Self.subagentQuietLimit
                // Esc stops the turn's subagents; one that writes again afterwards runs in the
                // background and is still at work.
                let writtenSince = { (at: Date?) in at.map { info.modified > $0.addingTimeInterval(SessionLiveness.clockSlack) } ?? false }
                if let i = updated.subagents.firstIndex(where: { $0.id == info.id }) {
                    if updated.subagents[i].parentId == nil, let parent = info.parentId { updated.subagents[i].parentId = parent }
                    // Also one taken for finished when its turn ended on a wait, writing again since.
                    if updated.subagents[i].state != .running, alive, writtenSince(updated.subagents[i].finishedAt) {
                        updated.subagents[i].state = .running
                        updated.subagents[i].finishedAt = nil
                        continue
                    }
                    guard updated.subagents[i].state == .running, !alive else { continue }
                    updated.subagents[i].state = info.finished ? .done : .stopped
                    updated.subagents[i].activity = nil
                    updated.subagents[i].finishedAt = info.modified
                } else if alive, !s.wasInterrupted || writtenSince(s.lastEventAt) {
                    // After Esc, only one that wrote since then is still at work.
                    updated.hiddenAgents.remove(info.id)
                    updated.subagents.append(Subagent(id: info.id, type: info.type, task: info.description, startedAt: info.started,
                                                      parentId: info.parentId))
                }
            }
            if updated.subagents.map(\.state) != s.subagents.map(\.state) || updated.subagents.count != s.subagents.count
                || updated.subagents.map(\.parentId) != s.subagents.map(\.parentId) {
                sessions[id] = updated
            }
        }
    }

    // MARK: Session discovery

    /// How far back transcripts are looked at.
    nonisolated static let discoveryWindow: TimeInterval = 15 * 60
    /// A transcript with no live Claude process in its folder counts only if written this recently.
    static let orphanWindow: TimeInterval = 2 * 60
    /// A hook event this recent means hooks are working for the session; leave it to them.
    static let hookGrace: TimeInterval = 20

    /// Finds sessions the hooks missed from Claude Code's transcripts and running `claude`
    /// processes, and corrects sessions whose hook events were lost. Runs off the main thread.
    /// `changed`: the files written since the last scan, when known; only those are re-read
    /// (and the project folders aren't listed). Called on file changes, so not throttled.
    /// `processesChanged`: Claude's processes may have started or exited (their records
    /// changed); otherwise the last process list is reused, sparing a walk of every process.
    public func discoverSessions(now: Date = .now, changed: Set<String>? = nil, processesChanged: Bool = true) {
        guard !discoveryRunning else {
            discoveryAgain = discoveryAgain.map { a in changed.flatMap { c in a.map { $0.union(c) } } } ?? changed
            processesAgain = processesAgain || processesChanged
            return
        }
        discoveryCheckedAt = now
        discoveryRunning = true
        let index = transcriptIndex
        let known = processesChanged ? nil : lastProcesses
        Task.detached(priority: .utility) {
            let states = index.recent(within: Self.discoveryWindow, changed: changed)
            let processes = known ?? ClaudeProcesses.list()
            await MainActor.run {
                self.gate.run {
                    self.discoveryRunning = false
                    self.lastProcesses = processes
                    self.applyDiscovery(states, processes: processes)
                    if let again = self.discoveryAgain {
                        self.discoveryAgain = nil
                        let processes = self.processesAgain
                        self.processesAgain = false
                        self.discoverSessions(changed: again, processesChanged: processes)
                    }
                }
            }
        }
    }

    @ObservationIgnored private var lastProcesses: [ClaudeProcess]?
    @ObservationIgnored private var processesAgain = false

    /// The same scan on the calling thread, for the list dump.
    public func discoverSessionsNow(now: Date = .now) {
        applyDiscovery(TranscriptScanner.recent(within: Self.discoveryWindow), processes: ClaudeProcesses.list(), now: now)
    }

    /// Folds transcript states into the sessions. Separate from the scan so it can be checked.
    public func applyDiscovery(_ states: [TranscriptState], processes: [ClaudeProcess], now: Date = .now) {
        ended = ended.filter { now.timeIntervalSince($0.value) < Self.discoveryWindow * 2 }
        let claimedPids = Set(sessions.values.compactMap(\.pid))
        // A discovered session whose transcript has had no message for the whole window is over:
        // gone without a live process, idle with one.
        let scanned = Set(states.map(\.sessionId))
        let livePids = Set(processes.map(\.pid))
        for (id, s) in sessions where s.discovered && !scanned.contains(id) && !s.isRunningShell {
            if s.pid.map({ !livePids.contains($0) }) ?? true {
                sessions[id] = nil
                ended[id] = now
            } else if s.status == .working, !isBusyByRecord(s) {
                sessions[id]?.status = .idle
                sessions[id]?.activity = nil
                sessions[id]?.turnStartedAt = nil
            }
        }
        for state in states {
            guard dismissed[state.sessionId] == nil, ended[state.sessionId] == nil else { continue }
            if var s = sessions[state.sessionId] {
                if let run = s.shellRun {
                    // A "!" command, and Claude's reply to its output, aren't a turn: only a prompt
                    // typed since starts one. Once the reply is written, the command is over
                    // (for a session with hooks, its Stop says so).
                    guard let prompt = state.lastPromptAt, prompt > run.command.startedAt else {
                        if s.discovered, run.endedAt != nil, state.phase != .working, let at = state.lastAt, at > run.command.startedAt {
                            sessions[state.sessionId]?.shellRun = nil
                        }
                        continue
                    }
                    s.shellRun = nil
                    if s.isRunningShell { Self.restore(run.prior, into: &s) }
                }
                guard s.discovered || now.timeIntervalSince(s.lastEventAt) > Self.hookGrace else { continue }
                if s.discovered {
                    // Esc while Claude was thinking leaves the prompt as the transcript's last
                    // message; only a newer one starts the session again.
                    if s.wasInterrupted, state.phase == .working, (state.lastAt ?? .distantPast) <= s.lastEventAt { continue }
                    // A long tool call writes nothing: while Claude Code's record says the turn
                    // runs, a quiet transcript isn't a dead turn.
                    if s.status == .working, state.wentQuiet, isBusyByRecord(s) { continue }
                    let wasWorking = s.status == .working
                    Self.fold(state, into: &s, now: now)
                    if wasWorking, s.status == .done, s.launchedBy == nil {
                        onSignal?(.done(sessionId: s.id, project: s.projectName, duration: s.lastTurnDuration,
                                        summary: ToolDescriber.summary(s.lastMessage)))
                    }
                } else {
                    // Hook session: correct only clear misses. A prompt typed after the last event
                    // means UserPromptSubmit never arrived; a finished turn after it, a lost Stop.
                    if s.status != .working, !s.status.needsAttention,
                       let prompt = state.lastPromptAt, prompt > s.lastEventAt,
                       now.timeIntervalSince(prompt) < Self.discoveryWindow, state.phase == .working {
                        s.status = .working
                        s.activity = "Thinking…"
                        s.turnStartedAt = prompt
                        s.finishedAt = nil
                    } else if s.status == .working, state.phase == .done,
                              let at = state.lastAt, at > s.lastEventAt {
                        Self.fold(state, into: &s, now: now)
                    } else if !s.status.needsAttention, state.phase == .done,
                              let at = state.lastAt, at > s.lastEventAt.addingTimeInterval(SessionLiveness.clockSlack) {
                        // A whole turn finished after the last event (the island was restarting):
                        // it's unread, not idle.
                        Self.fold(state, into: &s, now: now)
                    } else {
                        continue
                    }
                }
                if sessions[state.sessionId]?.status != s.status || sessions[state.sessionId]?.lastMessage != s.lastMessage {
                    sessions[state.sessionId] = s
                }
                continue
            }
            guard let cwd = state.cwd else { continue }
            // Claude Code names the conversation each process runs; one running another
            // conversation in the same folder says nothing about this one.
            let owner = processes.first { $0.sessionId == state.sessionId }
            let inFolder = owner.map { [$0] } ?? processes.filter { $0.cwd == cwd && $0.sessionId == nil }
            let live = !inFolder.isEmpty
            let lastAt = state.lastAt ?? .distantPast
            guard live || now.timeIntervalSince(lastAt) < Self.orphanWindow else { continue }
            // A finished or idle conversation without a live process is just history.
            guard live || state.phase == .working else { continue }
            var s = AgentSession(id: state.sessionId, startedAt: state.lastPromptAt ?? lastAt, lastEventAt: lastAt)
            s.discovered = true
            s.cwd = Self.mainFolder(of: cwd)
            s.gitBranch = state.gitBranch.flatMap { $0.isEmpty || $0 == "HEAD" ? nil : $0 }
            s.transcriptPath = state.path
            if state.entrypoint == "claude-desktop" {
                s.termProgram = "claude-desktop"
                s.desktopTitle = desktopTitles.title(forSession: state.sessionId)
                s.desktopSessionId = desktopTitles.desktopId(forSession: state.sessionId)
            }
            // The process is the session's only when it's the one Claude in that folder no other
            // session has claimed.
            let free = owner.map { [$0] } ?? inFolder.filter { !claimedPids.contains($0.pid) }
            if free.count == 1 {
                s.pid = free[0].pid
                s.tty = free[0].tty
            }
            s.jobId = owner?.jobId
            // Run by another conversation's process: that conversation's background subagent.
            if let parent = (owner ?? (free.count == 1 ? free[0] : nil))?.parentPid,
               let launcher = processes.first(where: { $0.pid == parent })?.sessionId, launcher != state.sessionId {
                s.launchedBy = launcher
            }
            Self.fold(state, into: &s, now: now)
            // Finished long before the island started: nothing new to read. A turn that ended
            // while it was running (or restarting) is unread, like one the hooks reported.
            if s.status != .working, let finished = s.finishedAt,
               finished < launchedAt.addingTimeInterval(-Self.orphanWindow) {
                s.seenAt = finished
            }
            sessions[state.sessionId] = s
            log.info("discovered session from its transcript: \(String(describing: s.status), privacy: .public)")
        }
    }

    /// Claude Code's record of the session's process says its turn is under way.
    private func isBusyByRecord(_ s: AgentSession) -> Bool {
        guard let pid = s.pid, let record = processRecord(pid) else { return false }
        return record.sessionId == s.id && record.status == "busy"
    }

    private static func fold(_ state: TranscriptState, into s: inout AgentSession, now: Date) {
        if let at = state.lastAt { s.lastEventAt = max(s.lastEventAt, at) }
        switch state.phase {
        case .working:
            if s.status != .working {
                s.status = .working
                s.turnStartedAt = state.lastPromptAt ?? state.lastAt ?? now
                s.finishedAt = nil
            }
            s.activity = s.activity ?? "Working"
            s.wasInterrupted = false
        case .done:
            if s.status == .working || s.finishedAt == nil {
                let at = state.lastAt ?? state.modified
                s.lastTurnDuration = s.turnStartedAt.map { at.timeIntervalSince($0) }
                    ?? state.lastPromptAt.map { at.timeIntervalSince($0) }
                s.finishedAt = at
                s.turnStartedAt = nil
            }
            s.status = s.status == .waitingForInput ? .waitingForInput : .done
            s.activity = nil
            if let message = state.lastMessage { s.lastMessage = message }
        case .interrupted, .idle:
            if s.status == .working {
                s.lastTurnDuration = s.turnStartedAt.map { (state.lastAt ?? now).timeIntervalSince($0) }
                s.turnStartedAt = nil
            }
            s.status = .idle
            s.activity = nil
            s.wasInterrupted = state.phase == .interrupted
        }
    }
}
