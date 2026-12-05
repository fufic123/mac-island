import Foundation

/// Reads the end of a Claude Code transcript (JSONL under ~/.claude/projects).
public enum Transcript {
    /// Whether the latest conversation message is the marker Claude writes when the user presses Esc
    /// ("[Request interrupted by user]", or "… for tool use" when a tool call was cut off).
    /// Lines that say nothing about the turn are passed over, as `TranscriptScanner.read` does:
    /// meta lines, sidechains, and tags Claude Code injects as the user (a <task-notification>
    /// can land right after the marker).
    public static func endsWithInterrupt(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return false }
        let start = size > 262_144 ? size - 262_144 : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return false }
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String, type == "user" || type == "assistant",
                  obj["isSidechain"] as? Bool != true,
                  let message = obj["message"] as? [String: Any]
            else { continue }
            guard type == "user" else { return false }
            if obj["isMeta"] as? Bool == true { continue }
            let parts = message["content"] as? [[String: Any]] ?? []
            let isToolResult = parts.contains { $0["type"] as? String == "tool_result" }
            let texts: [String] = (message["content"] as? String).map { [$0] }
                ?? parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            if texts.contains(where: { $0.hasPrefix("[Request interrupted by user") }) { return true }
            if !isToolResult, TranscriptScanner.isInjected(texts) { continue }
            return false
        }
        return false
    }

    /// Claude Code's metadata for a subagent launched by the Task / Agent tool:
    /// "<session>/subagents/agent-<id>.meta.json" next to "<session>.jsonl".
    public static func subagentMeta(sessionTranscript: String?, agentId: String) -> (description: String, type: String?, parentId: String?)? {
        guard let path = sessionTranscript, path.hasSuffix(".jsonl") else { return nil }
        let meta = String(path.dropLast(".jsonl".count)) + "/subagents/agent-\(agentId).meta.json"
        guard let data = FileManager.default.contents(atPath: meta),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let description = obj["description"] as? String, !description.isEmpty
        else { return nil }
        // A subagent launched by another subagent names it; the main conversation's have none.
        let parent = (obj["parentAgentId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (description, obj["agentType"] as? String, parent)
    }

    /// Whether Claude Code's metadata says how the subagent was launched and not yet that it
    /// finished. Such a subagent ends a turn (and gets a SubagentStop) whenever it waits on a
    /// background task or monitor of its own; only "finished" or its handback ends it (see `subagent`).
    public static func subagentAwaitsFinish(sessionTranscript: String?, agentId: String) -> Bool {
        guard let path = sessionTranscript, path.hasSuffix(".jsonl") else { return false }
        let meta = String(path.dropLast(".jsonl".count)) + "/subagents/agent-\(agentId).meta.json"
        guard let data = FileManager.default.contents(atPath: meta),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return obj["requestShape"] != nil && obj["finished"] as? Bool != true
    }

    public struct SubagentInfo: Sendable {
        public let id: String
        public let description: String
        public let type: String?
        /// The subagent that launched it, for subagents of subagents.
        public var parentId: String?
        /// When the subagent was launched (its metadata file's creation).
        public let started: Date
        public let modified: Date
        /// It handed its result back, or its last message ended the turn.
        public let finished: Bool
        /// The user stopped it (Esc), so it will write nothing more.
        public var interrupted = false
    }

    /// Every Task-launched subagent of a session, from "<session>/subagents/agent-<id>.meta.json".
    public static func subagents(sessionTranscript: String) -> [SubagentInfo] {
        SubagentScanner().subagents(sessionTranscript: sessionTranscript)
    }

    /// One subagent from its metadata file and transcript.
    static func subagent(id: String, dir: String, metaStamp: FileStamp, logStamp: FileStamp?) -> SubagentInfo? {
        let metaPath = dir + "agent-\(id).meta.json"
        guard let data = FileManager.default.contents(atPath: metaPath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let description = obj["description"] as? String, !description.isEmpty
        else { return nil }
        let log = dir + "agent-\(id).jsonl"
        let modified = logStamp?.modified ?? .distantPast
        let started = (try? FileManager.default.attributesOfItem(atPath: metaPath))?[.creationDate] as? Date ?? modified
        // Claude Code marks a subagent that handed its result back with "finished" in its metadata.
        let metaFinished = obj["finished"] as? Bool == true
        // Its metadata says how it was launched (background or not) only where Claude Code also
        // marks it finished there. Such a subagent ends a turn whenever it waits on a background
        // task or a monitor of its own and carries on when that reports back, so an end_turn
        // doesn't finish it; the metadata or its handback does.
        let tellsFinish = obj["requestShape"] != nil
        var ending = logStamp == nil ? .open : ending(log)
        if ending == .endedTurn { ending = tellsFinish ? .open : .finished }
        var info = SubagentInfo(id: id, description: description, type: obj["agentType"] as? String, started: started,
                                modified: modified, finished: metaFinished || ending == .finished)
        info.interrupted = !info.finished && ending == .interrupted
        // A subagent launched by another subagent names it; the main conversation's have none.
        info.parentId = (obj["parentAgentId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return info
    }

    enum Ending: Equatable { case open, endedTurn, finished, interrupted }

    /// How a subagent's transcript ends: its last message ended the turn, it handed its result
    /// back with SubagentHandback (finished), interrupted by the user, or still open.
    static func ending(_ path: String) -> Ending {
        guard let handle = FileHandle(forReadingAtPath: path) else { return .open }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return .open }
        // The last 32 KB nearly always hold the last message; only when they don't is the last
        // 256 KB read, as before.
        for window: UInt64 in [32_768, 262_144] {
            let whole = size <= window
            try? handle.seek(toOffset: whole ? 0 : size - window)
            guard var data = try? handle.readToEnd() else { return .open }
            // A cut first line isn't JSON; drop it.
            if !whole, let newline = data.firstIndex(of: UInt8(ascii: "\n")) { data = data[(newline + 1)...] }
            if let ending = ending(in: Data(data)) { return ending }
            if whole { break }
        }
        return .open
    }

    /// How the lines in `data` end the transcript; nil when nothing in them decides it.
    private static func ending(in data: Data) -> Ending? {
        var handbackIds: Set<String> = []
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String, type == "user" || type == "assistant"
            else { continue }
            let message = obj["message"] as? [String: Any]
            let parts = message?["content"] as? [[String: Any]] ?? []
            if type == "assistant" {
                if message?["stop_reason"] as? String == "end_turn" { return .endedTurn }
                let handback = parts.contains {
                    $0["type"] as? String == "tool_use" && $0["name"] as? String == "SubagentHandback"
                        && ($0["id"] as? String).map(handbackIds.contains) ?? false
                }
                return handback ? .finished : .open
            }
            let texts = (message?["content"] as? String).map { [$0] }
                ?? parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            if texts.contains(where: { $0.hasPrefix("[Request interrupted") }) { return .interrupted }
            let results = parts.compactMap { $0["type"] as? String == "tool_result" ? $0["tool_use_id"] as? String : nil }
            guard !results.isEmpty else { return .open }
            // A tool result: finished only if it answers the handback call just before it.
            handbackIds.formUnion(results)
        }
        return nil
    }
}

/// Reads sessions' subagents, keeping what it read from each subagent until its metadata or
/// transcript changes (inode, size, modification time): a finished subagent's 256 KB tail is
/// parsed once, not on every scan.
public final class SubagentScanner: @unchecked Sendable {
    private struct Entry {
        let meta: FileStamp
        let log: FileStamp?
        let info: Transcript.SubagentInfo?
    }

    private var entries: [String: Entry] = [:]
    private let lock = NSLock()
    /// Subagent files parsed so far, for checks.
    public private(set) var parses = 0

    public init() {}

    public func subagents(sessionTranscript: String) -> [Transcript.SubagentInfo] {
        guard sessionTranscript.hasSuffix(".jsonl") else { return [] }
        let dir = String(sessionTranscript.dropLast(".jsonl".count)) + "/subagents/"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        var seen: Set<String> = []
        let result = names.compactMap { name -> Transcript.SubagentInfo? in
            guard name.hasPrefix("agent-"), name.hasSuffix(".meta.json") else { return nil }
            let id = String(name.dropFirst("agent-".count).dropLast(".meta.json".count))
            let metaPath = dir + name
            seen.insert(metaPath)
            guard let meta = FileStamp.of(metaPath) else { return nil }
            let log = FileStamp.of(dir + "agent-\(id).jsonl")
            lock.lock()
            let cached = entries[metaPath]
            lock.unlock()
            if let cached, cached.meta == meta, cached.log == log { return cached.info }
            let info = Transcript.subagent(id: id, dir: dir, metaStamp: meta, logStamp: log)
            lock.lock()
            entries[metaPath] = Entry(meta: meta, log: log, info: info)
            parses += 1
            lock.unlock()
            return info
        }
        lock.lock()
        entries = entries.filter { !$0.key.hasPrefix(dir) || seen.contains($0.key) }
        lock.unlock()
        return result
    }

    /// Forgets the subagents of sessions no longer scanned.
    public func keep(sessionTranscripts: Set<String>) {
        let dirs = sessionTranscripts.map { String($0.dropLast(".jsonl".count)) + "/subagents/" }
        lock.lock()
        entries = entries.filter { entry in dirs.contains { entry.key.hasPrefix($0) } }
        lock.unlock()
    }
}
