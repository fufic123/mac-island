import Foundation

/// Tokens and API-price cost per day over the last `keepDays` days, from every transcript under
/// ~/.claude/projects (subagents included). What each transcript contributed is kept in
/// UserDefaults with how far it was read, so each later call reads only the bytes appended since.
/// Files are streamed in chunks, never loaded whole.
public final class UsageHistory: @unchecked Sendable {
    public struct Day: Codable, Equatable, Sendable {
        public var tokens: Int = 0
        public var cost: Double = 0
    }

    /// What one transcript has contributed so far. The file is read up to `offset` (a whole-line
    /// boundary); when it grows only the bytes after it are read.
    private struct FileEntry: Codable {
        var size: UInt64
        var mtime: Int64
        var offset: UInt64
        /// "yyyy-MM-dd" → usage from this file.
        var days: [String: Day]
        /// The last response keys read, so a response split across a read boundary counts once.
        var tailKeys: [String]
    }

    private struct Stored: Codable {
        var files: [String: FileEntry] = [:]
    }

    public static let keepDays = 30
    private static let defaultsKey = "usageHistoryFiles"
    private static let chunk = 1 << 20
    private static let maxWorkers = 2

    private let root: URL
    private let defaults: UserDefaults
    private let lock = NSLock()
    /// Bytes read from transcripts and files opened by the last `days` call, for checks.
    public private(set) var bytesRead: UInt64 = 0
    public private(set) var filesRead = 0

    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects"),
                defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
    }

    /// Days newest first, today included; days without usage are left out. Slow the first time
    /// (reads up to `keepDays` of transcripts): call it off the main thread. Runs at background
    /// priority on at most two threads, and saves each file's result as it finishes, so an
    /// interrupted run resumes; later runs read only files that changed, and only their new bytes.
    public func days(now: Date = .now) -> [(day: String, usage: Day)] {
        lock.lock()
        defer { lock.unlock() }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let oldest = cal.date(byAdding: .day, value: -(Self.keepDays - 1), to: today)!
        let oldestKey = dayFormatter.string(from: oldest)
        let stored = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
        // A day earlier in UTC than the local `oldest` day can still be inside it: one day of margin.
        let utcDay = ISO8601DateFormatter()
        utcDay.formatOptions = [.withFullDate]
        let notBefore = utcDay.string(from: cal.date(byAdding: .day, value: -1, to: oldest) ?? oldest)

        final class Shared: @unchecked Sendable {
            let lock = NSLock()
            var files: [String: FileEntry]
            var index = 0
            var bytes: UInt64 = 0
            var opened = 0
            var lastSave = Date()
            init(_ files: [String: FileEntry]) { self.files = files }
        }
        let paths = transcripts(modifiedSince: oldest)
        let pathSet = Set(paths)
        let shared = Shared(stored.files.filter { pathSet.contains($0.key) })
        let defaults = self.defaults
        func save(_ files: [String: FileEntry]) {
            if let data = try? JSONEncoder().encode(Stored(files: files)) { defaults.set(data, forKey: Self.defaultsKey) }
        }

        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .background)
        for _ in 0..<min(Self.maxWorkers, max(1, paths.count)) {
            queue.async(group: group) {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let dayFmt = Self.makeDayFormatter()
                while true {
                    shared.lock.lock()
                    let i = shared.index
                    shared.index += 1
                    let known = i < paths.count ? shared.files[paths[i]] : nil
                    shared.lock.unlock()
                    guard i < paths.count else { return }
                    let path = paths[i]
                    guard let stamp = FileStamp.of(path) else { continue }
                    if let known, known.size == stamp.size, known.mtime == stamp.mtime { continue }
                    var entry = known ?? FileEntry(size: 0, mtime: 0, offset: 0, days: [:], tailKeys: [])
                    if stamp.size < entry.offset { entry = FileEntry(size: 0, mtime: 0, offset: 0, days: [:], tailKeys: []) }
                    var seen = Set(entry.tailKeys)
                    var recent = entry.tailKeys
                    var read: UInt64 = 0
                    while true {
                        let more: Bool = autoreleasepool {
                            guard let part = TranscriptCost.readAppended(path, from: entry.offset, limit: Self.chunk),
                                  !part.data.isEmpty, !part.rewritten else { return false }
                            read += UInt64(part.data.count)
                            entry.offset = part.offset
                            for e in TranscriptCost.entries(in: part.data, notBefore: notBefore) {
                                guard let date = e.timestamp.flatMap(iso.date(from:)), date >= oldest,
                                      seen.insert(e.key).inserted else { continue }
                                let key = dayFmt.string(from: date)
                                entry.days[key, default: Day()].tokens += e.tokens
                                entry.days[key, default: Day()].cost += e.cost
                                recent.append(e.key)
                            }
                            return true
                        }
                        if !more { break }
                    }
                    entry.tailKeys = Array(recent.suffix(64))
                    entry.size = stamp.size
                    entry.mtime = stamp.mtime
                    shared.lock.lock()
                    shared.files[path] = entry
                    shared.bytes += read
                    shared.opened += 1
                    if Date().timeIntervalSince(shared.lastSave) > 2 {
                        shared.lastSave = Date()
                        save(shared.files)
                    }
                    shared.lock.unlock()
                }
            }
        }
        group.wait()
        bytesRead = shared.bytes
        filesRead = shared.opened
        save(shared.files)

        var total: [String: Day] = [:]
        for entry in shared.files.values {
            for (key, day) in entry.days where key >= oldestKey {
                total[key, default: Day()].tokens += day.tokens
                total[key, default: Day()].cost += day.cost
            }
        }
        return total.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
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
    private let dayFormatter = UsageHistory.makeDayFormatter()

    private static func makeDayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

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
