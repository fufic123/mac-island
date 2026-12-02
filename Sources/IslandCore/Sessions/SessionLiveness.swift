import Darwin
import Foundation

/// Claude Code's own note about one of its running processes: ~/.claude/sessions/<pid>.json,
/// rewritten as the process changes conversation or status. It names the conversation the
/// process runs now, which hook payloads and transcripts can't tell.
public struct ClaudeProcessRecord: Sendable, Equatable {
    public let pid: Int32
    public let sessionId: String
    /// "interactive" for a terminal or Claude Desktop, "bg" for a background job.
    public var kind: String?
    /// The background job the process runs (`claude --bg`), which `claude attach` opens.
    public var jobId: String?
    /// When the process took this record, if it said.
    public var startedAt: Date?
    /// When the process last rewrote it.
    public var updatedAt: Date?
    /// "busy" while a turn runs (or work it delegated), "waiting" on a dialog, "idle" at the prompt.
    public var status: String?
    /// When `status` last changed.
    public var statusUpdatedAt: Date?

    public init(pid: Int32, sessionId: String, kind: String? = nil, jobId: String? = nil,
                startedAt: Date? = nil, updatedAt: Date? = nil, status: String? = nil, statusUpdatedAt: Date? = nil) {
        self.pid = pid
        self.sessionId = sessionId
        self.kind = kind
        self.jobId = jobId
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.status = status
        self.statusUpdatedAt = statusUpdatedAt
    }

    /// Runs under Claude Code's daemon with no terminal or window of its own.
    public var isBackgroundJob: Bool { kind == "bg" || jobId != nil }
}

public enum ClaudeSessionRegistry {
    public static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")

    /// Every record in the folder, whether or not its process still runs.
    public static func all(root: URL = root) -> [ClaudeProcessRecord] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                        options: [.skipsHiddenFiles]) else { return [] }
        return files.compactMap { file in
            guard file.pathExtension == "json", let pid = Int32(file.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: file) else { return nil }
            return decode(data, pid: pid)
        }
    }

    public static func record(pid: Int32, root: URL = root) -> ClaudeProcessRecord? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("\(pid).json")) else { return nil }
        return decode(data, pid: pid)
    }

    public static func decode(_ data: Data, pid: Int32) -> ClaudeProcessRecord? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["sessionId"] as? String, !id.isEmpty else { return nil }
        // The file is named after the pid; one that says otherwise isn't this process's.
        if let own = json["pid"] as? Int, own != Int(pid) { return nil }
        let ms = { (key: String) in (json[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } }
        return ClaudeProcessRecord(pid: pid, sessionId: id, kind: json["kind"] as? String,
                                   jobId: (json["jobId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                   startedAt: ms("startedAt"), updatedAt: ms("updatedAt"),
                                   status: json["status"] as? String, statusUpdatedAt: ms("statusUpdatedAt"))
    }
}

/// What is known about one process at a moment.
public struct ProcessFacts: Sendable, Equatable {
    public var alive: Bool
    /// When the process started.
    public var startedAt: Date?
    /// The process that started it.
    public var parentPid: Int32?

    public init(alive: Bool, startedAt: Date? = nil, parentPid: Int32? = nil) {
        self.alive = alive
        self.startedAt = startedAt
        self.parentPid = parentPid
    }

    public static let gone = ProcessFacts(alive: false)

    /// Looks the process up in the kernel.
    public static func of(_ pid: Int32) -> ProcessFacts {
        guard pid > 0 else { return .gone }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else {
            // Not visible to sysctl: only a process that doesn't exist is gone.
            return ProcessFacts(alive: !(kill(pid, 0) != 0 && errno == ESRCH))
        }
        // A zombie has exited and only waits for its parent to collect it.
        guard info.kp_proc.p_stat != SZOMB else { return .gone }
        let start = info.kp_proc.p_un.__p_starttime
        let started = Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
        let parent = info.kp_eproc.e_ppid
        return ProcessFacts(alive: true, startedAt: start.tv_sec > 0 ? started : nil, parentPid: parent > 1 ? parent : nil)
    }
}

/// How the island learns about processes; replaced in checks.
public struct ProcessProbe: Sendable {
    public var facts: @Sendable (Int32) -> ProcessFacts
    public var records: @Sendable () -> [ClaudeProcessRecord]

    public init(facts: @escaping @Sendable (Int32) -> ProcessFacts,
                records: @escaping @Sendable () -> [ClaudeProcessRecord]) {
        self.facts = facts
        self.records = records
    }

    public static let system = ProcessProbe(facts: { ProcessFacts.of($0) }, records: { ClaudeSessionRegistry.all() })

    /// Records whose process still runs and wrote them, by pid. A record left behind by a process
    /// that died, or found under a reused pid (whose process started after it was written), is dropped.
    public func liveRecords() -> [Int32: ClaudeProcessRecord] {
        var result: [Int32: ClaudeProcessRecord] = [:]
        for record in records() {
            let process = facts(record.pid)
            guard process.alive else { continue }
            if let started = process.startedAt, let written = record.startedAt,
               started > written.addingTimeInterval(SessionLiveness.clockSlack) { continue }
            result[record.pid] = record
        }
        return result
    }

    /// The conversation that launched the process as its agent: Claude Code runs a background
    /// subagent as a `claude -p` process of its own, with its own session, started by the process
    /// of the conversation that launched it. A terminal's Claude is started by a shell (or Claude
    /// Code's own launcher, which keeps no record), Claude Desktop's by the app, so only an agent
    /// has a parent process with a conversation of its own.
    public func launcher(of pid: Int32, records: [Int32: ClaudeProcessRecord]? = nil) -> String? {
        guard let parent = facts(pid).parentPid else { return nil }
        let own = (records ?? liveRecords())
        guard let launcher = own[parent]?.sessionId, launcher != own[pid]?.sessionId else { return nil }
        return launcher
    }
}

/// Whether a listed session still has a conversation to go back to.
public enum SessionLiveness {
    public enum Verdict: Equatable, Sendable {
        case live
        case gone(String)
    }

    /// Process start times and event times come from different clocks and roundings.
    static let clockSlack: TimeInterval = 3
    /// A session without a known process has nothing to jump to; once quiet it's kept this long,
    /// in case its process turns up.
    public static let pidlessQuietLimit: TimeInterval = 2 * 60

    /// - Parameters:
    ///   - process: the session's process, when it has a pid.
    ///   - record: Claude Code's record for that pid, if it has a current one.
    ///   - supersededBy: the newest other session that claims the same pid, if any.
    public static func verdict(for s: AgentSession, process: ProcessFacts?, record: ClaudeProcessRecord?,
                               supersededBy other: AgentSession? = nil, now: Date) -> Verdict {
        // Something is going on, or waits for the user: never drop that from under them.
        let busy = s.isBusy || s.status.needsAttention
        guard s.pid != nil else {
            if busy { return .live }
            // Claude Desktop opens its chat by link even without a pid.
            if s.termProgram == "claude-desktop", s.desktopSessionId != nil {
                return now.timeIntervalSince(s.lastEventAt) > SessionStore.staleAfter ? .gone("desktop chat quiet, no process") : .live
            }
            // An unread finish stays a while so it can be read in the island.
            let limit = s.isQuiet ? pidlessQuietLimit : SessionStore.staleAfter
            return now.timeIntervalSince(s.lastEventAt) > limit ? .gone("no process") : .live
        }
        guard let process, process.alive else { return .gone("process exited") }
        if let record, record.sessionId == s.id { return .live }
        // Hooks come from the process, so it was running at the last event; one that started
        // later took over a reused pid. A discovered session's last event is a transcript time,
        // which a later `--resume` can follow, so it isn't held to that.
        if !s.discovered, let started = process.startedAt, started > s.lastEventAt.addingTimeInterval(clockSlack) {
            return .gone("pid reused")
        }
        guard !busy else { return .live }
        // The process moved on to another conversation (/clear, /resume, a reused pid): Claude
        // Code's record, written after this session's last event, names another one.
        if let record, record.sessionId != s.id, let updated = record.updatedAt ?? record.startedAt,
           updated > s.lastEventAt {
            return .gone("process runs another conversation")
        }
        // Another listed session took the same process later.
        if let other, other.id != s.id, other.pid == s.pid, other.lastEventAt > s.lastEventAt {
            return .gone("process runs another conversation")
        }
        return .live
    }
}
