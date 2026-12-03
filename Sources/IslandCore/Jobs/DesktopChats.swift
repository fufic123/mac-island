import Foundation

/// A regular chat in Claude Desktop (claude.ai's chat mode): generating, waiting for an answer
/// to a question Claude asked, or settled.
public struct DesktopChat: Identifiable, Sendable, Equatable {
    public enum Status: Sendable, Equatable { case running, needsYou, finished }

    /// The conversation's uuid.
    public let id: String
    public var orgId: String?
    public var title: String?
    public var createdAt: Date?
    public var updatedAt: Date?
    /// claude.ai's live_status is "running" while Claude generates a reply.
    public var isLive = false
    public var liveSince: Date?
    /// Claude asked something and waits for the person (needs_input).
    public var needsInput = false
    /// When the last reply finished (last_settled_at).
    public var settledAt: Date?
    /// When the person last read the chat, anywhere (last_read_at).
    public var readAt: Date?
    public var isArchived = false
    /// The last message the person sent, from the chat's cached transcript when Desktop has one.
    public var lastPromptAt: Date?
    /// The start of Claude's last reply, from the same transcript.
    public var lastReply: String?
    /// The chat's newest message (current_leaf_message_uuid): it changes when a prompt goes in.
    public var leafId: String?
    /// When the cache this row came from was written. Desktop rewrites it as chats change; one
    /// that stopped changing (Desktop quit) can't vouch for a reply still being written.
    public var cacheAt: Date?
    /// Set by the store when the chat got a new message and no reply has settled since: the
    /// person sent something, even when Desktop hasn't cached the transcript to show it.
    public var pendingSince: Date?

    public init(id: String) {
        self.id = id
    }

    /// A "running" flag older than this is a leftover (Desktop quit mid-reply), not a reply.
    static let liveLimit: TimeInterval = 60 * 60
    /// A prompt this long without a settled reply is taken as lost, not pending.
    static let promptLimit: TimeInterval = 10 * 60
    /// A cache not rewritten for this long (Claude Desktop closed or asleep) says nothing about a
    /// reply still being written.
    public static let cacheLimit: TimeInterval = 10 * 60

    public func status(at now: Date) -> Status {
        if needsInput { return .needsYou }
        // Replying only while Desktop keeps its cache current.
        if let cacheAt, now.timeIntervalSince(cacheAt) > Self.cacheLimit { return .finished }
        if isLive, now.timeIntervalSince(liveSince ?? updatedAt ?? createdAt ?? .distantPast) < Self.liveLimit { return .running }
        // Sent, and nothing has settled since: from the cached transcript, or a new message the
        // store noticed.
        let settled = (settledAt ?? .distantPast).addingTimeInterval(1)
        for sent in [lastPromptAt, pendingSince].compactMap({ $0 }) where sent > settled {
            if now.timeIntervalSince(sent) < Self.promptLimit { return .running }
        }
        return .finished
    }

    /// When the reply being shown started, for the running clock.
    public var startedAt: Date? {
        [liveSince, lastPromptAt, pendingSince].compactMap { $0 }.max() ?? updatedAt
    }

    /// The latest thing that happened in the chat.
    public var lastActivityAt: Date {
        [updatedAt, settledAt, lastPromptAt, liveSince, createdAt].compactMap { $0 }.max() ?? .distantPast
    }

    /// The latest turn: a prompt sent, a reply started or settled. Unlike `lastActivityAt` it
    /// leaves out `updatedAt`, which moves without anything new being said.
    public var lastTurnAt: Date {
        [settledAt, lastPromptAt, liveSince, createdAt].compactMap { $0 }.max() ?? lastActivityAt
    }

    /// A reply finished that the person hasn't read in Claude (on any device).
    public var unreadInClaude: Bool {
        guard let settledAt else { return false }
        return readAt.map { $0 < settledAt.addingTimeInterval(-1) } ?? true
    }

    public var displayTitle: String {
        guard let title, !title.isEmpty else { return "New chat" }
        return title
    }

    /// The chat in Claude Desktop, by the route its own notifications for chats take.
    public var openURL: URL? {
        SessionSource.desktopChat(id: id).claudeURL
    }
}

/// Reads Claude Desktop's regular chats from the query cache its web view keeps in IndexedDB
/// (~/Library/Application Support/Claude/IndexedDB/https_claude.ai_0.indexeddb.blob): the chat
/// list (titles, live status, when a reply settled and when it was read) and the transcripts
/// Desktop holds. The same cache holds the scheduled tasks that run in the cloud
/// ("saved-scheduled-tasks"), which Desktop writes nowhere else on this Mac. Desktop rewrites that blob a moment after the cache changes; it is re-read
/// only when a newer one appears. No permission prompt: it's the app's own support folder.
public final class DesktopChatReader: @unchecked Sendable {
    public static let blobRoot = DesktopActivityReader.base
        .appendingPathComponent("IndexedDB/https_claude.ai_0.indexeddb.blob")
    private let root: URL
    private let lock = NSLock()
    /// Blobs looked at: path → (modified, size, is the query cache).
    private var looked: [String: (Date, Int, Bool)] = [:]
    private var last: (path: String, modified: Date, chats: [DesktopChat], tasks: [ScheduledTask], runs: [DesktopSession])?
    /// Chats untouched for longer are left out.
    public static let window: TimeInterval = 24 * 3600

    public init(root: URL = blobRoot) {
        self.root = root
    }

    public func read(now: Date = .now) -> [DesktopChat] {
        readCache(now: now).chats
    }

    /// The recent chats, every scheduled task and the runs of those tasks Desktop holds a session
    /// for, from the newest query cache.
    public func readCache(now: Date = .now) -> (chats: [DesktopChat], tasks: [ScheduledTask], runs: [DesktopSession]) {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        // <root>/<database>/<two hex digits>/<blob number>
        var files: [(URL, Date, Int)] = []
        for db in Self.children(root) {
            for bucket in Self.children(db) {
                for file in (try? fm.contentsOfDirectory(at: bucket, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [] {
                    guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                          let modified = v.contentModificationDate, let size = v.fileSize,
                          size < 64 << 20 else { continue }
                    files.append((file, modified, size))
                }
            }
        }
        files.sort { $0.1 > $1.1 }
        // Every rewrite is a new blob; forget the ones gone.
        let present = Set(files.map(\.0.path))
        looked = looked.filter { present.contains($0.key) }
        for (file, modified, size) in files {
            if let seen = looked[file.path], seen.0 == modified, seen.1 == size {
                guard seen.2 else { continue }
                if let last, last.path == file.path, last.modified == modified {
                    return (Self.recent(last.chats, now: now), last.tasks, last.runs)
                }
            }
            // Blobs are rewritten whole, never in place, so a read either gets one or fails.
            guard let data = fm.contents(atPath: file.path) else { continue }
            guard Self.mightBeQueryCache(data), let cache = ChromiumValue.decodeIndexedDBBlob(data) as? [String: Any],
                  cache["clientState"] != nil else {
                looked[file.path] = (modified, size, false)
                continue
            }
            looked[file.path] = (modified, size, true)
            let chats = Self.parse(cache).map { var chat = $0; chat.cacheAt = modified; return chat }
            // A cache Desktop saved before its task list loaded (just started, offline) says
            // nothing about the tasks: the ones known stay, rather than vanishing until the next
            // save. A list that loaded empty does empty the page.
            let tasks = Self.hasScheduledTasksQuery(cache) ? Self.parseScheduledTasks(cache)
                : last?.tasks ?? Self.olderTasks(files.filter { $0.1 < modified }.map(\.0))
            let runs = Self.parseTaskRuns(cache, tasks: tasks)
            last = (file.path, modified, chats, tasks, runs)
            return (Self.recent(chats, now: now), tasks, runs)
        }
        return ([], [], [])
    }

    /// The task list of the newest older blob that holds one (the island just started on a
    /// cache saved before the list loaded).
    private static func olderTasks(_ files: [URL]) -> [ScheduledTask] {
        for file in files {
            guard let data = FileManager.default.contents(atPath: file.path), mightBeQueryCache(data),
                  let cache = ChromiumValue.decodeIndexedDBBlob(data) as? [String: Any],
                  hasScheduledTasksQuery(cache) else { continue }
            return parseScheduledTasks(cache)
        }
        return []
    }

    private static func recent(_ chats: [DesktopChat], now: Date) -> [DesktopChat] {
        chats.filter { !$0.isArchived && ($0.needsInput || now.timeIntervalSince($0.lastActivityAt) < window) }
    }

    /// The query cache starts with its timestamp and "buster"; Snappy leaves that much readable.
    static func mightBeQueryCache(_ data: Data) -> Bool {
        data.prefix(256).range(of: Data("buster".utf8)) != nil
    }

    private static func children(_ url: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }

    /// The chats in a decoded query cache (react-query's dehydrated client state).
    public static func parse(_ cache: [String: Any]) -> [DesktopChat] {
        let queries = (cache["clientState"] as? [String: Any])?["queries"] as? [Any] ?? []
        var chats: [String: DesktopChat] = [:]
        var transcripts: [String: [[String: Any]]] = [:]
        for case let query as [String: Any] in queries {
            let key = query["queryKey"] as? [Any] ?? []
            let data = (query["state"] as? [String: Any])?["data"]
            switch key.first as? String {
            case "chat_conversation_list":
                let org = (key.dropFirst().first as? [String: Any])?["orgUuid"] as? String
                let dict = data as? [String: Any]
                // Infinite lists keep pages; the plain ones (starred) one page.
                let pages = (dict?["pages"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? dict.map { [$0] } ?? []
                for page in pages {
                    for case let row as [String: Any] in page["data"] as? [Any] ?? [] {
                        guard var chat = chat(row) else { continue }
                        chat.orgId = org
                        // The same chat in two lists: keep the fresher row.
                        if let other = chats[chat.id], other.lastActivityAt > chat.lastActivityAt { continue }
                        chats[chat.id] = chat
                    }
                }
            case "hub_transcript", "chat_conversation_tree", "chat_conversation":
                guard let uuid = (key.dropFirst(2).first as? [String: Any])?["uuid"] as? String
                    ?? key.compactMap({ $0 as? String }).first(where: { $0.count == 36 }),
                    let messages = (data as? [String: Any])?["messages"] as? [Any] ?? (data as? [String: Any])?["chat_messages"] as? [Any]
                else { continue }
                transcripts[uuid] = messages.compactMap { $0 as? [String: Any] }
            default:
                continue
            }
        }
        for (uuid, messages) in transcripts {
            guard var chat = chats[uuid] else { continue }
            let ordered = messages.sorted { ($0["index"] as? Double ?? 0) < ($1["index"] as? Double ?? 0) }
            chat.lastPromptAt = ordered.last { $0["sender"] as? String == "human" }.flatMap { DesktopDate.parse($0["created_at"]) }
            if let reply = ordered.last, reply["sender"] as? String == "assistant" {
                chat.lastReply = replyText(reply)
            }
            chats[uuid] = chat
        }
        return chats.values.sorted { $0.lastActivityAt > $1.lastActivityAt }
    }

    static func chat(_ row: [String: Any]) -> DesktopChat? {
        guard let uuid = row["uuid"] as? String, !uuid.isEmpty else { return nil }
        var chat = DesktopChat(id: uuid)
        chat.title = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        chat.createdAt = DesktopDate.parse(row["created_at"])
        chat.updatedAt = DesktopDate.parse(row["updated_at"])
        chat.isLive = row["live_status"] as? String == "running"
        chat.liveSince = DesktopDate.parse(row["live_status_started_at"])
        chat.needsInput = row["needs_input"] as? Bool ?? false
        chat.settledAt = DesktopDate.parse(row["last_settled_at"])
        chat.readAt = DesktopDate.parse(row["last_read_at"])
        chat.isArchived = row["is_archived"] as? Bool ?? false
        chat.leafId = row["current_leaf_message_uuid"] as? String
        return chat
    }

    /// The scheduled tasks in a decoded query cache: Desktop's "saved-scheduled-tasks" query, a
    /// list of the account's tasks as claude.ai returns them, cloud ones included. Cowork's are
    /// tagged "cowork-…"; the rest belong to the Code tab.
    public static func parseScheduledTasks(_ cache: [String: Any]) -> [ScheduledTask] {
        var tasks: [ScheduledTask] = []
        for query in scheduledTasksQueries(cache) {
            // One odd row is skipped, not the whole list.
            for item in taskRows((query["state"] as? [String: Any])?["data"]) ?? [] {
                if let task = scheduledTask(item) { tasks.append(task) }
            }
        }
        return tasks
    }

    /// The cache holds Desktop's task list, loaded, in a shape the island knows (an empty list
    /// counts: every task deleted).
    public static func hasScheduledTasksQuery(_ cache: [String: Any]) -> Bool {
        scheduledTasksQueries(cache).contains { taskRows(($0["state"] as? [String: Any])?["data"]) != nil }
    }

    /// The rows of a task list: a plain list, an infinite list's pages, or a page object;
    /// nil for anything else (not loaded, or a shape the island doesn't know).
    static func taskRows(_ data: Any?) -> [[String: Any]]? {
        if let list = data as? [Any] { return list.compactMap { $0 as? [String: Any] } }
        guard let dict = data as? [String: Any] else { return nil }
        if let pages = dict["pages"] as? [Any] {
            return pages.reduce(into: [[String: Any]]()) { rows, page in rows += taskRows(page) ?? [] }
        }
        for key in ["scheduledTasks", "scheduled_tasks", "tasks", "triggers", "data", "items"] {
            if let rows = taskRows(dict[key]) { return rows }
        }
        return nil
    }

    private static func scheduledTasksQueries(_ cache: [String: Any]) -> [[String: Any]] {
        let queries = (cache["clientState"] as? [String: Any])?["queries"] as? [Any] ?? []
        return queries.compactMap { query in
            guard let query = query as? [String: Any],
                  let name = ((query["queryKey"] as? [Any])?.first as? String)?.lowercased(),
                  name.contains("scheduled-tasks") || name.contains("scheduled_tasks") else { return nil }
            return query
        }
    }

    static func scheduledTask(_ item: [String: Any]) -> ScheduledTask? {
        guard let id = item["id"] as? String, !id.isEmpty else { return nil }
        func text(_ keys: String...) -> String? {
            keys.lazy.compactMap { (item[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        }
        let tags = (item["tags"] as? [Any] ?? []).compactMap { ($0 as? String)?.lowercased() }
        let cowork = tags.contains { $0.hasPrefix("cowork") || $0.hasPrefix("product:cowork") }
        var task = ScheduledTask(id: id, name: text("displayName", "display_name", "name") ?? id, source: cowork ? .cowork : .code)
        task.cronExpression = text("cronExpression", "cron_expression")
        task.cron = task.cronExpression.flatMap(CronSchedule.init)
        task.cronIsUtc = ((item["cronIsUtc"] ?? item["cron_is_utc"]) as? NSNumber)?.boolValue ?? false
        task.fireAt = DesktopDate.parse(item["fireAt"] ?? item["fire_at"])
        // Ended or suspended by the scheduler counts as paused: it won't run.
        let stopped = text("endedReason", "ended_reason", "suspensionReason", "suspension_reason") != nil
        task.enabled = (((item["enabled"] ?? item["is_enabled"]) as? NSNumber)?.boolValue ?? true) && !stopped
        task.isCloud = text("source")?.lowercased() == "remote" || tags.contains { $0.hasSuffix("-remote") || $0 == "remote" }
        task.createdAt = DesktopDate.parse(item["createdAt"] ?? item["created_at"])
        task.lastRunAt = DesktopDate.parse(item["lastRunAt"] ?? item["last_run_at"])
        task.nextRunAt = DesktopDate.parse(item["nextRunAt"] ?? item["next_run_at"])
        task.model = text("model")
        task.cwd = text("cwd", "filePath")
        return task
    }

    /// Sessions in a decoded query cache that are runs of `tasks`: a row of any session or run
    /// list (Cowork's cloud sessions, a task's runs) that names one of the tasks, or sits in a
    /// query keyed by one. Its response comes from the session's cached transcript, when Desktop
    /// holds one.
    public static func parseTaskRuns(_ cache: [String: Any], tasks: [ScheduledTask]) -> [DesktopSession] {
        let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard !byId.isEmpty else { return [] }
        let queries = (cache["clientState"] as? [String: Any])?["queries"] as? [Any] ?? []
        var rows: [(row: [String: Any], task: String)] = []
        var transcripts: [String: [[String: Any]]] = [:]
        for case let query as [String: Any] in queries {
            let key = query["queryKey"] as? [Any] ?? []
            guard let name = (key.first as? String)?.lowercased() else { continue }
            let data = (query["state"] as? [String: Any])?["data"]
            if ["hub_transcript", "chat_conversation_tree", "chat_conversation"].contains(name) {
                let uuid = (key.dropFirst(2).first as? [String: Any])?["uuid"] as? String
                    ?? key.compactMap { $0 as? String }.first { $0.count == 36 }
                if let uuid, let messages = (data as? [String: Any])?["messages"] as? [Any] ?? (data as? [String: Any])?["chat_messages"] as? [Any] {
                    transcripts[uuid] = messages.compactMap { $0 as? [String: Any] }
                }
                continue
            }
            guard name.contains("session") || name.contains("run"), !name.contains("scheduled-tasks"),
                  !name.contains("scheduled_tasks") else { continue }
            let keyedTask = key.compactMap { $0 as? String }.first { byId[$0] != nil }
            for row in listRows(data) {
                guard let task = keyedTask ?? taskId(in: row, known: byId) else { continue }
                rows.append((row, task))
            }
        }
        var seen = Set<String>()
        return rows.compactMap { row, taskId -> DesktopSession? in
            func text(_ keys: String...) -> String? {
                keys.lazy.compactMap { (row[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            }
            guard let id = text("sessionId", "session_id", "id", "uuid"), seen.insert(id).inserted,
                  let task = byId[taskId] else { return nil }
            var s = DesktopSession(id: id, source: task.source)
            s.scheduledTaskId = taskId
            s.title = text("title", "name") ?? task.name
            s.createdAt = DesktopDate.parse(row["createdAt"] ?? row["created_at"] ?? row["startedAt"] ?? row["started_at"])
            s.lastActivityAt = DesktopDate.parse(row["lastActivityAt"] ?? row["last_activity_at"] ?? row["updatedAt"]
                ?? row["updated_at"] ?? row["completedAt"] ?? row["completed_at"]) ?? s.createdAt
            s.isArchived = (row["isArchived"] ?? row["is_archived"]) as? Bool ?? false
            let status = text("liveStatus", "live_status", "status", "rawSessionStatus")?.lowercased()
            let running = row["isRunning"] as? Bool ?? (status.map { ["running", "active", "in_progress"].contains($0) } ?? false)
            s.completedTurns = running ? 0 : 1
            s.lastTurnEdgeAt = running ? nil : s.lastActivityAt
            s.needsInput = (row["needsInput"] ?? row["needs_input"]) as? Bool ?? false
            s.summary = text("summary", "statusDetail", "status_detail")
            let conversation = [id, text("conversationUuid", "conversation_uuid", "chatConversationUuid")].compactMap { $0 }
            if let messages = conversation.lazy.compactMap({ transcripts[$0] }).first,
               let reply = messages.max(by: { ($0["index"] as? Double ?? 0) < ($1["index"] as? Double ?? 0) }),
               reply["sender"] as? String == "assistant" {
                s.response = fullText(reply)
            }
            return s.isArchived ? nil : s
        }
    }

    /// The rows of a list query: a plain list, an infinite list's pages, or a page object.
    static func listRows(_ data: Any?) -> [[String: Any]] {
        if let list = data as? [Any] { return list.compactMap { $0 as? [String: Any] } }
        guard let dict = data as? [String: Any] else { return [] }
        if let pages = dict["pages"] as? [Any] { return pages.flatMap { listRows($0) } }
        for key in ["data", "rows", "sessions", "runs", "items"] where dict[key] != nil {
            return listRows(dict[key])
        }
        return []
    }

    /// The task a row names: by a field made for it, else any of its values (or one level down)
    /// that is a known task's id.
    static func taskId(in row: [String: Any], known: [String: ScheduledTask]) -> String? {
        for key in ["scheduledTaskId", "scheduled_task_id", "triggerId", "trigger_id", "taskId", "task_id"] {
            if let id = row[key] as? String, known[id] != nil { return id }
        }
        for value in row.values {
            if let id = value as? String, known[id] != nil { return id }
            if let nested = value as? [String: Any] {
                for case let id as String in nested.values where known[id] != nil { return id }
            }
        }
        return nil
    }

    /// Every text block of a message, in order.
    static func fullText(_ message: [String: Any]) -> String? {
        let text = (message["content"] as? [Any] ?? []).compactMap { block -> String? in
            guard let block = block as? [String: Any], block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }
        .joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The first line of the reply's last text block.
    static func replyText(_ message: [String: Any]) -> String? {
        let blocks = message["content"] as? [Any] ?? []
        for case let block as [String: Any] in blocks.reversed() where block["type"] as? String == "text" {
            let line = (block["text"] as? String ?? "").split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            if let line { return String(line.prefix(200)) }
        }
        return nil
    }
}
