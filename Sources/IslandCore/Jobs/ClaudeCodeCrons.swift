import Foundation

/// Recurring crons Claude Code saved with CronCreate's `durable: true`: each project keeps them
/// in <project>/.claude/scheduled_tasks.json as {"tasks": [{id, cron, prompt, createdAt (ms),
/// recurring, permanent, maxAgeMs, lastFiredAt (ms), …}]}. Session-only crons live in the
/// session's memory and can't be seen from outside. The projects come from ~/.claude.json.
public final class ClaudeCodeCronReader: @unchecked Sendable {
    public static let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")

    private let configURL: URL
    private let home: URL
    private let lock = NSLock()
    private var projectsCache: (Date, [String])?

    /// A recurring cron stops after this long unless it carries its own limit or is permanent
    /// (Claude Code's defaults: 7 days, at most 30).
    static let defaultMaxAge: TimeInterval = 7 * 24 * 3600
    static let maxAgeCap: TimeInterval = 30 * 24 * 3600

    public init(config: URL = config, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        configURL = config
        self.home = home
    }

    public func read(now: Date = .now) -> [ScheduledTask] {
        lock.lock()
        defer { lock.unlock() }
        var result: [ScheduledTask] = []
        for project in projects() {
            let file = URL(fileURLWithPath: project).appendingPathComponent(".claude/scheduled_tasks.json")
            guard let data = FileManager.default.contents(atPath: file.path) else { continue }
            result += Self.parse(data, project: project, now: now)
        }
        return result
    }

    /// The home folder plus every project ~/.claude.json knows, minus the folders macOS guards
    /// with a privacy prompt (looking inside those would ask the person for access).
    private func projects() -> [String] {
        let modified = (try? configURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let modified, let cached = projectsCache, cached.0 == modified { return cached.1 }
        var paths = [home.path]
        if let data = FileManager.default.contents(atPath: configURL.path),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let projects = json["projects"] as? [String: Any] {
            paths += projects.keys.sorted()
        }
        var seen = Set<String>()
        let list = paths.filter { $0.hasPrefix("/") && !Self.isProtected($0, home: home.path) && seen.insert($0).inserted }
        if let modified { projectsCache = (modified, list) }
        return list
    }

    public static func isProtected(_ path: String, home: String) -> Bool {
        let guarded = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music",
                       "Library/Mobile Documents", "Library/CloudStorage"].map { home + "/" + $0 }
        if path.hasPrefix("/Volumes/") { return true }
        return guarded.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Recurring, unexpired crons only: a one-shot cron is a reminder, not a job.
    public static func parse(_ data: Data, project: String, now: Date) -> [ScheduledTask] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["tasks"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty, let expression = item["cron"] as? String,
                  let cron = CronSchedule(expression), item["recurring"] as? Bool == true,
                  let created = DesktopDate.parse(item["createdAt"]) else { return nil }
            if item["permanent"] as? Bool != true {
                let own = (item["maxAgeMs"] as? NSNumber).map { $0.doubleValue / 1000 } ?? defaultMaxAge
                let limit = min(own > 0 ? own : .infinity, maxAgeCap)
                if now.timeIntervalSince(created) > limit { return nil }
            }
            let prompt = (item["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let firstLine = prompt.split(separator: "\n").first.map(String.init) ?? ""
            let name = firstLine.isEmpty ? id : (firstLine.count > 60 ? String(firstLine.prefix(59)) + "…" : firstLine)
            var task = ScheduledTask(id: project + "#" + id, name: name, source: .cli)
            task.cronExpression = expression
            task.cron = cron
            task.lastRunAt = DesktopDate.parse(item["lastFiredAt"])
            task.cwd = project
            return task
        }
    }
}
