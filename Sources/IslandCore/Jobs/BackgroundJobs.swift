import Foundation

/// A pull request a job opened, from its `children` with kind "pr".
public struct LinkedPR: Identifiable, Sendable, Equatable {
    public let id: String
    public let href: String

    public init(id: String, href: String) {
        self.id = id
        self.href = href
    }

    /// "#142 mac-island" from a GitHub link; the id alone otherwise.
    public var label: String {
        let parts = (URL(string: href)?.pathComponents ?? []).filter { $0 != "/" }
        if let i = parts.firstIndex(of: "pull"), i >= 2, i + 1 < parts.count {
            return "#\(parts[i + 1]) \(parts[i - 1])"
        }
        return id.allSatisfy(\.isNumber) ? "#\(id)" : id
    }

    /// How many PRs show under a job before "+N more".
    public static let collapsedLimit = 3

    /// The same PR (number and repo, i.e. its label) listed once, in first-seen order.
    public static func deduped(_ prs: [LinkedPR]) -> [LinkedPR] {
        var seen = Set<String>()
        return prs.filter { seen.insert($0.label).inserted }
    }

    /// What shows now: all when expanded, else the first `collapsedLimit`; with how many are hidden.
    public static func visible(_ prs: [LinkedPR], expanded: Bool, limit: Int = collapsedLimit) -> (shown: [LinkedPR], hidden: Int) {
        let unique = deduped(prs)
        if expanded || unique.count <= limit { return (unique, 0) }
        return (Array(unique.prefix(limit)), unique.count - limit)
    }

    /// Only web links open, since the file is written by an agent.
    public var url: URL? {
        guard let url = URL(string: href), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}

/// A Claude Code background job (`claude --bg`): ~/.claude/jobs/<id>/state.json.
public struct BackgroundJob: Identifiable, Sendable, Equatable {
    public enum State: String, Sendable { case working, blocked, done, stopped }

    public let id: String
    public var name: String?
    public var intent: String?
    public var state: State = .working
    public var tempo: String?
    public var detail: String?
    /// What it is waiting for from the user.
    public var needs: String?
    /// The answer Claude Code offers for `needs`.
    public var suggestedReply: String?
    public var tasks = 0
    public var queued = 0
    public var tokens: Int?
    public var cwd: String?
    public var createdAt: Date?
    public var updatedAt: Date?
    /// When it last did something: its timeline's last entry. Claude Code rewrites state.json's
    /// updatedAt whenever its daemon restores the job, so that alone isn't news.
    public var activityAt: Date?
    /// The job's own Claude Code session.
    public var sessionId: String?
    /// The conversation it was started from or resumes.
    public var resumeSessionId: String?
    public var prs: [LinkedPR] = []
    /// Claude's last words in the timeline.
    public var lastText: String?

    public init(id: String) {
        self.id = id
    }

    public var needsYou: Bool { state == .blocked }

    /// The last real activity, for telling whether a removed job has done anything since, how old
    /// it is and how long it has waited.
    public var lastActivityAt: Date { activityAt ?? updatedAt ?? createdAt ?? .distantPast }

    /// The row's clock: how long it has waited while blocked, run while working, or took once
    /// over. Measured from the last real activity, never from state.json's updatedAt, which the
    /// daemon rewrites when it restores a job months later.
    public func elapsed(at now: Date) -> TimeInterval {
        let last = activityAt ?? updatedAt ?? createdAt ?? now
        let created = createdAt ?? last
        return switch state {
        case .blocked: max(0, now.timeIntervalSince(last))
        case .working: max(0, now.timeIntervalSince(created))
        case .done, .stopped: max(0, last.timeIntervalSince(created))
        }
    }

    public var title: String {
        if let name, !name.isEmpty { return name }
        if let line = intent?.split(separator: "\n").first { return String(line) }
        return id
    }

    /// Whether the job hangs off this Code session.
    public func belongs(to sessionId: String) -> Bool {
        self.sessionId == sessionId || resumeSessionId == sessionId
    }

    /// The one listed session the job hangs off: the one it came from, else the one it resumes.
    public func owner(among listed: Set<String>) -> String? {
        [sessionId, resumeSessionId].compactMap { $0 }.first(where: listed.contains)
    }
}

public enum BackgroundJobs {
    public static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/jobs")
    /// Older jobs are history, unless one still waits for the user…
    public static let window: TimeInterval = 24 * 3600
    /// …and even then only for a week: a job blocked longer has been abandoned.
    public static let blockedWindow: TimeInterval = 7 * 24 * 3600

    /// Every job worth showing, newest first.
    public static func read(root: URL = root, now: Date = .now) -> [BackgroundJob] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        var jobs: [BackgroundJob] = []
        for dir in dirs {
            guard let data = fm.contents(atPath: dir.appendingPathComponent("state.json").path),
                  var job = parse(data, id: dir.lastPathComponent) else { continue }
            job.activityAt = job.updatedAt
            if let last = lastTimelineEntry(dir.appendingPathComponent("timeline.jsonl")) {
                if let at = last.at {
                    job.activityAt = at
                    if at > (job.updatedAt ?? .distantPast) { job.updatedAt = at }
                }
                job.lastText = last.text
            }
            // Aged by its last real activity: a restored job's state.json is rewritten today.
            guard now.timeIntervalSince(job.lastActivityAt) < (job.needsYou ? blockedWindow : window) else { continue }
            jobs.append(job)
        }
        return jobs.sorted { $0.lastActivityAt > $1.lastActivityAt }
    }

    public static func parse(_ data: Data, id: String) -> BackgroundJob? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var job = BackgroundJob(id: id)
        job.name = text(json["name"])
        job.intent = text(json["intent"])
        job.state = switch (json["state"] as? String)?.lowercased() {
        case "blocked", "waiting", "needs_input": .blocked
        case "done", "finished", "complete", "completed": .done
        case "stopped", "failed", "error", "killed", "exited": .stopped
        default: .working
        }
        job.tempo = text(json["tempo"])
        job.detail = text(json["detail"])
        job.needs = text(json["needs"])
        job.suggestedReply = text(json["suggestedReply"])
        if let inFlight = json["inFlight"] as? [String: Any] {
            job.tasks = (inFlight["tasks"] as? NSNumber)?.intValue ?? 0
            job.queued = (inFlight["queued"] as? NSNumber)?.intValue ?? 0
        }
        job.tokens = (json["tokens"] as? NSNumber)?.intValue
        job.cwd = text(json["cwd"])
        job.createdAt = DesktopDate.parse(json["createdAt"])
        job.updatedAt = DesktopDate.parse(json["updatedAt"])
        job.sessionId = text(json["sessionId"])
        job.resumeSessionId = text(json["resumeSessionId"])
        job.prs = LinkedPR.deduped((json["children"] as? [Any] ?? []).compactMap { entry in
            guard let child = entry as? [String: Any], (child["kind"] as? String)?.lowercased() == "pr",
                  let href = child["href"] as? String else { return nil }
            return LinkedPR(id: text(child["id"]) ?? href, href: href)
        })
        return job
    }

    private static func text(_ value: Any?) -> String? {
        if let n = value as? NSNumber { return n.stringValue }
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// The last line of the timeline (its end only; it grows long).
    private static func lastTimelineEntry(_ url: URL) -> (at: Date?, text: String?)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        try? handle.seek(toOffset: size > 32_768 ? size - 32_768 : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            let text = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (DesktopDate.parse(obj["at"]), text?.isEmpty == false ? text : nil)
        }
        return nil
    }
}

/// Dates as Claude writes them: epoch milliseconds (or seconds), or ISO 8601 text.
enum DesktopDate {
    static func parse(_ value: Any?) -> Date? {
        if let n = value as? NSNumber {
            let v = n.doubleValue
            guard v > 0 else { return nil }
            return Date(timeIntervalSince1970: v > 100_000_000_000 ? v / 1000 : v)
        }
        guard let s = value as? String, !s.isEmpty else { return nil }
        if let v = Double(s) { return parse(NSNumber(value: v)) }
        return (try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(s, strategy: .iso8601))
    }
}
