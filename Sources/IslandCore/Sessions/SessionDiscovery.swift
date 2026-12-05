import Darwin
import Foundation

/// What a session's transcript says about it, for sessions the hooks missed: started before the
/// island or its hooks, run by a client that doesn't call hooks, or events lost while the island
/// was restarting.
public struct TranscriptState: Sendable {
    public enum Phase: Sendable, Equatable { case working, done, interrupted, idle }

    public let sessionId: String
    public let path: String
    public let modified: Date
    public var cwd: String?
    public var gitBranch: String?
    /// "cli", "claude-desktop", "sdk-ts", …
    public var entrypoint: String?
    public var phase: Phase = .idle
    /// Time of the last conversation message.
    public var lastAt: Date?
    /// Claude's final text, when the last turn ended.
    public var lastMessage: String?
    /// Time of the last prompt the user typed.
    public var lastPromptAt: Date?
    /// Read as idle only because a working turn went quiet past `workingQuietLimit`.
    public var wentQuiet = false

    public init(sessionId: String, path: String, modified: Date, cwd: String? = nil, phase: Phase = .idle) {
        self.sessionId = sessionId
        self.path = path
        self.modified = modified
        self.cwd = cwd
        self.phase = phase
    }
}

public enum TranscriptScanner {
    public static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")

    /// A working transcript that hasn't been written for this long belongs to a turn that died
    /// (or one blocked on a terminal prompt the island can't see); treat it as idle.
    public static let workingQuietLimit: TimeInterval = 10 * 60

    /// Transcripts of main conversations written within `window`. Subagent transcripts (in
    /// "<session>/subagents/") are skipped.
    public static func recent(within window: TimeInterval, now: Date = .now, root: URL = root) -> [TranscriptState] {
        TranscriptIndex(root: root).recent(within: window, now: now)
    }

    /// Main transcripts (`<root>/<project>/<uuid>.jsonl`) modified within `window`, by path.
    static func listRecent(within window: TimeInterval, now: Date, root: URL) -> [String: FileStamp] {
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(atPath: root.path) else { return [:] }
        var result: [String: FileStamp] = [:]
        for project in projects where !project.hasPrefix(".") {
            // A folder's date changes when a file is added, not when one is appended to, so every
            // project folder is listed; it's only names and dates.
            let folder = root.path + "/" + project
            guard let files = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            for file in files where isMainTranscript(name: file) {
                let path = folder + "/" + file
                guard let stamp = FileStamp.of(path), now.timeIntervalSince(stamp.modified) < window else { continue }
                result[path] = stamp
            }
        }
        return result
    }

    static func isMainTranscript(name: String) -> Bool {
        name.hasSuffix(".jsonl") && !name.hasPrefix(".") && UUID(uuidString: String(name.dropLast(".jsonl".count))) != nil
    }

    /// Claude's final message in one session's transcript, looked up by session id across the
    /// project folders; nil while the last turn hasn't ended or when there's no such transcript.
    public static func lastMessage(sessionId: String, root: URL = root) -> String? {
        guard UUID(uuidString: sessionId) != nil else { return nil }
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles]) else { return nil }
        for project in projects {
            let file = project.appendingPathComponent(sessionId + ".jsonl")
            guard fm.fileExists(atPath: file.path) else { continue }
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
            guard let state = read(path: file.path, sessionId: sessionId, modified: modified), state.phase == .done else { continue }
            return state.lastMessage
        }
        return nil
    }

    private static func date(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        return (try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(s, strategy: .iso8601))
    }

    /// Reads the end of one transcript.
    public static func read(path: String, sessionId: String, modified: Date, now: Date = .now) -> TranscriptState? {
        readRaw(path: path, sessionId: sessionId, modified: modified).map { aged($0, now: now) }
    }

    /// A working turn that has gone quiet for too long counts as idle.
    static func aged(_ state: TranscriptState, now: Date) -> TranscriptState {
        var state = state
        if state.phase == .working, now.timeIntervalSince(state.lastAt ?? .distantPast) > workingQuietLimit {
            state.phase = .idle
            state.wentQuiet = true
        }
        return state
    }

    /// What the end of a transcript says, before ageing it against the clock (so it can be kept
    /// until the file changes).
    static func readRaw(path: String, sessionId: String, modified: Date) -> TranscriptState? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        try? handle.seek(toOffset: size > 262_144 ? size - 262_144 : 0)
        guard let data = try? handle.readToEnd() else { return nil }

        var state = TranscriptState(sessionId: sessionId, path: path, modified: modified)
        var phaseKnown = false
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if state.cwd == nil, let cwd = obj["cwd"] as? String, !cwd.isEmpty { state.cwd = cwd }
            if state.gitBranch == nil, let branch = obj["gitBranch"] as? String { state.gitBranch = branch }
            if state.entrypoint == nil, let entry = obj["entrypoint"] as? String { state.entrypoint = entry }
            guard let type = obj["type"] as? String, type == "user" || type == "assistant",
                  obj["isSidechain"] as? Bool != true,
                  let message = obj["message"] as? [String: Any]
            else { continue }
            let texts = textParts(message["content"])
            let isToolResult = (message["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "tool_result" } ?? false
            // Typed prompts only: tags (<system-reminder>, <task-notification>, <command-…>) are
            // written by Claude Code itself.
            let isPrompt = type == "user" && !isToolResult && obj["isMeta"] as? Bool != true
                && !texts.isEmpty
                && !texts.contains { $0.hasPrefix("<") || $0.hasPrefix("[Request interrupted") }
            if isPrompt, state.lastPromptAt == nil { state.lastPromptAt = date(obj["timestamp"]) }
            if !phaseKnown {
                // Local slash-command output and other meta lines say nothing about the turn.
                if type == "user", obj["isMeta"] as? Bool == true { continue }
                // Nor do lines Claude Code injects as the user (<task-notification>, …): Claude
                // Desktop queues them after a finished turn without starting a new one.
                if type == "user", !isToolResult, isInjected(texts) { continue }
                phaseKnown = true
                state.lastAt = date(obj["timestamp"])
                if type == "assistant" {
                    if message["stop_reason"] as? String == "end_turn" {
                        state.phase = .done
                        let text = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        state.lastMessage = text.isEmpty ? nil : text
                    } else {
                        state.phase = .working
                    }
                } else if texts.contains(where: { $0.hasPrefix("[Request interrupted") }) {
                    state.phase = .interrupted
                } else if texts.contains(where: { $0.hasPrefix("<command-") || $0.hasPrefix("<local-command") }) {
                    state.phase = .idle
                } else {
                    state.phase = .working
                }
            }
            if phaseKnown, state.lastPromptAt != nil, state.cwd != nil { break }
        }
        return state
    }

    /// Only tags Claude Code writes itself, other than a slash command's.
    static func isInjected(_ texts: [String]) -> Bool {
        !texts.isEmpty && texts.allSatisfy { $0.hasPrefix("<") }
            && !texts.contains { $0.hasPrefix("<command-") || $0.hasPrefix("<local-command") }
    }

    private static func textParts(_ content: Any?) -> [String] {
        if let text = content as? String { return [text] }
        guard let parts = content as? [[String: Any]] else { return [] }
        return parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
    }
}

/// Keeps the recent transcripts and what their ends said, so a scan re-reads only the files that
/// changed since the last one. With the paths file events reported, it doesn't even list the
/// project folders: a full listing is needed only at first and on the slow safety-net pass.
public final class TranscriptIndex: @unchecked Sendable {
    private let root: URL
    private let lock = NSLock()
    private var recentFiles: [String: FileStamp]?
    private let states = StampCache<TranscriptState?>()

    public init(root: URL = TranscriptScanner.root) {
        self.root = root
    }

    /// Transcript tails parsed so far, for checks.
    public var parses: Int { states.computed }

    /// `changed`: files written since the last call, when known; nil lists every project folder.
    public func recent(within window: TimeInterval, now: Date = .now, changed: Set<String>? = nil) -> [TranscriptState] {
        lock.lock()
        defer { lock.unlock() }
        var files: [String: FileStamp]
        if let changed, let known = recentFiles {
            files = known
            let prefix = root.path + "/"
            for path in changed where path.hasPrefix(prefix) {
                // Only <root>/<project>/<uuid>.jsonl: one slash past the root.
                let rest = path.dropFirst(prefix.count)
                guard rest.split(separator: "/").count == 2,
                      TranscriptScanner.isMainTranscript(name: (path as NSString).lastPathComponent) else { continue }
                files[path] = FileStamp.of(path)
            }
            files = files.filter { now.timeIntervalSince($0.value.modified) < window }
        } else {
            files = TranscriptScanner.listRecent(within: window, now: now, root: root)
        }
        recentFiles = files
        states.keep(only: Set(files.keys))
        var result: [TranscriptState] = []
        for (path, stamp) in files.sorted(by: { $0.key < $1.key }) {
            let id = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            // Claude Code appends bookkeeping lines (session owner, title, mode) to old
            // transcripts, so the file's date isn't activity: the last message's is.
            guard let raw = states.value(for: path, stamp: stamp, compute: {
                TranscriptScanner.readRaw(path: path, sessionId: id, modified: $0.modified)
            }) ?? nil else { continue }
            let state = TranscriptScanner.aged(raw, now: now)
            if let at = state.lastAt, now.timeIntervalSince(at) < window { result.append(state) }
        }
        return result
    }
}

/// A running Claude Code process.
public struct ClaudeProcess: Sendable, Equatable {
    public let pid: Int32
    public let cwd: String
    /// "ttys004", or nil for one without a terminal (Claude Desktop runs it that way).
    public let tty: String?
    /// The conversation it runs, from Claude Code's record of the process; nil when there's none.
    public var sessionId: String?
    /// The background job (`claude --bg`) it runs, from the same record.
    public var jobId: String?
    /// The process that started it; another Claude's when it runs that Claude's agent.
    public var parentPid: Int32?

    public init(pid: Int32, cwd: String, tty: String?, sessionId: String? = nil, jobId: String? = nil, parentPid: Int32? = nil) {
        self.pid = pid
        self.cwd = cwd
        self.tty = tty
        self.sessionId = sessionId
        self.jobId = jobId
        self.parentPid = parentPid
    }
}

public enum ClaudeProcesses {
    /// Every process named "claude" owned by this user, with its working folder.
    public static func list() -> [ClaudeProcess] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride + 16
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        size = count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        let n = size / MemoryLayout<kinfo_proc>.stride
        let records = Dictionary(ClaudeSessionRegistry.all().map { ($0.pid, $0) }) { a, _ in a }
        var result: [ClaudeProcess] = []
        var seenKeys: Set<ProcessKey> = []
        defer { binaryCache.keep(only: seenKeys) }
        for i in 0..<n {
            var info = procs[i]
            let name = withUnsafeBytes(of: &info.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            let pid = info.kp_proc.p_pid
            // The native install runs a binary named after its version
            // (~/.local/share/claude/versions/2.1.3), so p_comm alone misses it.
            // A process's path never changes, so it's looked up once per process (pid and start time).
            let startKey = info.kp_proc.p_un.__p_starttime
            let key = ProcessKey(pid: pid, sec: startKey.tv_sec, usec: Int(startKey.tv_usec))
            seenKeys.insert(key)
            guard name == "claude" || binaryCache.isClaude(key, { isClaudeBinary(pid) }) else { continue }
            guard let cwd = workingDirectory(of: pid) else { continue }
            let dev = info.kp_eproc.e_tdev
            var tty: String?
            if dev != -1, dev != 0, let cName = devname(dev, S_IFCHR) {
                let s = String(cString: cName)
                tty = s.hasPrefix("tty") ? s : nil
            }
            // A record written before this process started was left by an earlier one with the same pid.
            let start = info.kp_proc.p_un.__p_starttime
            let started = Date(timeIntervalSince1970: TimeInterval(start.tv_sec))
            let record = records[pid].flatMap { r in
                r.startedAt.map { started > $0.addingTimeInterval(SessionLiveness.clockSlack) } == true ? nil : r
            }
            let parent = info.kp_eproc.e_ppid
            result.append(ClaudeProcess(pid: pid, cwd: cwd, tty: tty, sessionId: record?.sessionId, jobId: record?.jobId,
                                        parentPid: parent > 1 ? parent : nil))
        }
        return result
    }

    struct ProcessKey: Hashable {
        let pid: Int32
        let sec: Int
        let usec: Int
    }

    /// Whether each process seen runs Claude's binary; one proc_pidpath per process, not per scan.
    final class BinaryCache: @unchecked Sendable {
        private var known: [ProcessKey: Bool] = [:]
        private let lock = NSLock()

        func isClaude(_ key: ProcessKey, _ lookup: () -> Bool) -> Bool {
            lock.lock()
            if let hit = known[key] { lock.unlock(); return hit }
            lock.unlock()
            let value = lookup()
            lock.lock()
            known[key] = value
            lock.unlock()
            return value
        }

        func keep(only keys: Set<ProcessKey>) {
            lock.lock()
            // Processes that exited.
            if known.count > keys.count + 64 { known = known.filter { keys.contains($0.key) } }
            lock.unlock()
        }
    }

    static let binaryCache = BinaryCache()

    private static func isClaudeBinary(_ pid: Int32) -> Bool {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        let path = String(cString: buffer)
        return path.contains("/claude/versions/") || (path as NSString).lastPathComponent == "claude"
    }

    private static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}
