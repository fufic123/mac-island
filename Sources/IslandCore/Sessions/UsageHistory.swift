import Foundation

/// Tokens and API-price cost per day over the last `keepDays` days, from every transcript under
/// ~/.claude/projects (subagents included). Past days are kept in UserDefaults once counted, so
/// each later call reads only transcripts written since the last day it finished; today is
/// always read again. Files are streamed in chunks, never loaded whole.
public final class UsageHistory: @unchecked Sendable {
    public struct Day: Codable, Equatable, Sendable {
        public var tokens: Int = 0
        public var cost: Double = 0
    }

    private struct Stored: Codable {
        /// "yyyy-MM-dd" → usage, at most `keepDays` entries.
        var days: [String: Day] = [:]
        /// The last day counted to its end.
        var completeThrough: String?
    }

    public static let keepDays = 30
    private static let defaultsKey = "usageHistory"

    private let root: URL
    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects"),
                defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
    }

    /// Days newest first, today included; days without usage are left out. Slow the first time
    /// (reads up to `keepDays` of transcripts): call it off the main thread.
    public func days(now: Date = .now) -> [(day: String, usage: Day)] {
        lock.lock()
        defer { lock.unlock() }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let oldest = cal.date(byAdding: .day, value: -(Self.keepDays - 1), to: today)!
        var stored = (defaults.data(forKey: Self.defaultsKey))
            .flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()

        // Count again from the day after the last one finished (or from the oldest kept).
        var from = oldest
        if let done = stored.completeThrough.flatMap(dayFormatter.date(from:)),
           let next = cal.date(byAdding: .day, value: 1, to: done) {
            from = max(oldest, next)
        }
        let fromKey = dayFormatter.string(from: from)
        var fresh: [String: Day] = [:]
        for path in transcripts(modifiedSince: from) {
            var seen = Set<String>()
            var offset: UInt64 = 0
            while let read = TranscriptCost.readAppended(path, from: offset), !read.data.isEmpty {
                offset = read.offset
                for entry in TranscriptCost.entries(in: read.data) {
                    guard let date = entry.timestamp.flatMap(isoFormatter.date(from:)), date >= from,
                          seen.insert(entry.key).inserted else { continue }
                    let key = dayFormatter.string(from: date)
                    fresh[key, default: Day()].tokens += entry.tokens
                    fresh[key, default: Day()].cost += entry.cost
                }
            }
        }
        stored.days = stored.days.filter { $0.key < fromKey }.merging(fresh) { $1 }
        let oldestKey = dayFormatter.string(from: oldest)
        stored.days = stored.days.filter { $0.key >= oldestKey }
        stored.completeThrough = cal.date(byAdding: .day, value: -1, to: today).map(dayFormatter.string(from:))
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.defaultsKey) }
        return stored.days.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    /// `<project>/<session>.jsonl` and `<project>/<session>/subagents/*.jsonl` modified since `start`.
    private func transcripts(modifiedSince start: Date) -> [String] {
        let fm = FileManager.default
        func recent(_ dir: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).compactMap { name in
                guard name.hasSuffix(".jsonl") else { return nil }
                let path = dir + "/" + name
                return (FileStamp.of(path)?.modified ?? .distantPast) >= start ? path : nil
            }
        }
        var result: [String] = []
        for project in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            let dir = root.path + "/" + project
            for session in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []) where session.hasSuffix(".jsonl") {
                let path = dir + "/" + session
                if (FileStamp.of(path)?.modified ?? .distantPast) >= start { result.append(path) }
                // Subagents can be written after the main transcript stopped, so checked on their own.
                result += recent(String(path.dropLast(".jsonl".count)) + "/subagents")
            }
        }
        return result
    }

    // Used only under `lock`.
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "950", "12.3K", "1.2M", "3.40B".
    public static func tokens(_ n: Int) -> String {
        let d = Double(n)
        switch d {
        case 1e9...: return String(format: "%.2fB", d / 1e9)
        case 1e6...: return String(format: "%.1fM", d / 1e6)
        case 1e3...: return String(format: "%.1fK", d / 1e3)
        default: return "\(n)"
        }
    }
}
