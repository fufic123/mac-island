import Foundation

/// Recurring crons Claude Code saved with CronCreate's `durable: true`: each project keeps them
/// in <project>/.claude/scheduled_tasks.json as {"tasks": [{id, cron, prompt, createdAt (ms),
/// recurring, permanent, maxAgeMs, lastFiredAt (ms), …}]}. Session-only crons live in the
/// session's memory and can't be seen from outside. The projects come from ~/.claude.json; those
/// in folders behind a privacy prompt are reported by the hook instead (`ReportedCrons`).
public final class ClaudeCodeCronReader: @unchecked Sendable {
    public static let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")

    private let configURL: URL
    private let home: URL
    public let reported: ReportedCrons
    private let lock = NSLock()
    private var projectsCache: (Date, [String])?

    /// A recurring cron stops after this long unless it carries its own limit or is permanent
    /// (Claude Code's defaults: 7 days, at most 30).
    static let defaultMaxAge: TimeInterval = 7 * 24 * 3600
    static let maxAgeCap: TimeInterval = 30 * 24 * 3600

    public init(config: URL = config, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                reported: ReportedCrons = ReportedCrons()) {
        configURL = config
        self.home = home
        self.reported = reported
    }

    public func read(now: Date = .now) -> [ScheduledTask] {
        lock.lock()
        defer { lock.unlock() }
        var result: [ScheduledTask] = []
        let readable = projects()
        for project in readable {
            let file = URL(fileURLWithPath: project).appendingPathComponent(".claude/scheduled_tasks.json")
            guard let data = FileManager.default.contents(atPath: file.path) else { continue }
            result += Self.parse(data, project: project, now: now)
        }
        // What the hook reported, for the projects not read above; a file read directly is fresher.
        let direct = Set(readable)
        for (project, data) in reported.files() where !direct.contains(Self.canonical(project, home: home.path)) {
            result += Self.parse(data, project: project, now: now)
        }
        return Self.unique(result)
    }

    /// One task per cron of a project: the same file read twice keeps its first sighting, the
    /// directly read one. (The same cron in two projects' files is two crons: each fires there.)
    static func unique(_ tasks: [ScheduledTask]) -> [ScheduledTask] {
        var seen = Set<String>()
        return tasks.filter { seen.insert($0.id).inserted }
    }

    /// A project folder as one path: no trailing slash, "." or "..", and outside the folders
    /// behind a privacy prompt symlinks resolved (looking inside those would ask for access).
    public static func canonical(_ path: String, home: String) -> String {
        let plain = URL(fileURLWithPath: path).standardizedFileURL.path
        guard !isProtected(plain, home: home) else { return plain }
        let resolved = URL(fileURLWithPath: plain).resolvingSymlinksInPath().path
        return isProtected(resolved, home: home) ? plain : resolved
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
        let list = paths.filter { $0.hasPrefix("/") && !Self.isProtected($0, home: home.path) }
            .map { Self.canonical($0, home: home.path) }
            .filter { !Self.isProtected($0, home: home.path) && seen.insert($0).inserted }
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
              let list = json["tasks"] as? [Any] else { return [] }
        // One odd entry is skipped, not the whole file.
        return list.compactMap { entry in
            guard let item = entry as? [String: Any], let id = item["id"] as? String, !id.isEmpty,
                  let expression = item["cron"] as? String,
                  let cron = CronSchedule(expression), (item["recurring"] as? NSNumber)?.boolValue == true,
                  let created = DesktopDate.parse(item["createdAt"]) else { return nil }
            if (item["permanent"] as? NSNumber)?.boolValue != true {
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

/// Each project's scheduled_tasks.json as the hook last reported it. The app can't look into
/// folders like ~/Documents without a privacy prompt, but the hook runs inside Claude Code, which
/// can, and sends the file whenever it changed. Kept per project and saved, so the crons are there
/// after a restart, before Claude Code next does anything in that project.
public final class ReportedCrons: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [String: Report] = [:]
    private var url: URL?

    private struct Report: Codable {
        var contents: String
        var reportedAt: Date
    }

    public init() {}

    /// Loads what was saved and keeps saving there.
    public func restore(from url: URL) {
        lock.lock()
        defer { lock.unlock() }
        self.url = url
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([String: Report].self, from: data) else { return }
        reports = saved
    }

    /// Takes in a report; a file that's gone, empty or holds no tasks drops the project. Returns
    /// whether anything changed.
    @discardableResult
    public func apply(_ report: ScheduledTasksReport, now: Date = .now) -> Bool {
        guard report.project.hasPrefix("/") else { return false }
        // One key per folder however the hook spelled it ("/p/", "/p/./x/..").
        let project = URL(fileURLWithPath: report.project).standardizedFileURL.path
        let contents = report.contents.flatMap { Self.hasTasks($0) ? $0 : nil }
        lock.lock()
        defer { lock.unlock() }
        guard reports[project]?.contents != contents else { return false }
        if let contents {
            reports[project] = Report(contents: contents, reportedAt: now)
        } else {
            reports[project] = nil
        }
        save()
        return true
    }

    /// The reported files' contents by project.
    public func files() -> [(project: String, data: Data)] {
        lock.lock()
        defer { lock.unlock() }
        return reports.keys.sorted().map { ($0, Data(reports[$0]!.contents.utf8)) }
    }

    private static func hasTasks(_ contents: String) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: Data(contents.utf8)) as? [String: Any],
              let tasks = json["tasks"] as? [Any] else { return false }
        return !tasks.isEmpty
    }

    private func save() {
        guard let url, let data = try? JSONEncoder().encode(reports) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
