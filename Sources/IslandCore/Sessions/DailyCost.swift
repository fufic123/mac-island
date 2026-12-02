import Foundation

/// What all Claude Code conversations have cost today at API prices, from every transcript under
/// ~/.claude/projects (subagents included), counting only responses timestamped today.
public final class DailyCost: @unchecked Sendable {
    private struct FileState {
        var offset: UInt64 = 0
        var inode: UInt64 = 0
        var cost: Double = 0
        var seen: Set<String> = []
    }

    private let root: URL
    private var files: [String: FileState] = [:]
    private var day: Date?
    private let lock = NSLock()

    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")) {
        self.root = root
    }

    /// Today's transcripts as of the last full walk, plus those changed since.
    private var known: Set<String>?

    /// `changed`: the files written since the last call, when known (from file events); only
    /// those are read, the rest keep their sums. nil walks every project folder.
    public func total(now: Date = .now, changed: Set<String>? = nil) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let start = Calendar.current.startOfDay(for: now)
        if day != start {
            day = start
            files = [:]
            known = nil
        }
        let toRead: [String]
        if let changed, var known {
            let fresh = changed.filter { $0.hasSuffix(".jsonl") && $0.hasPrefix(root.path + "/") }
            known.formUnion(fresh)
            self.known = known
            toRead = fresh.filter { files[$0] != nil || known.contains($0) }
        } else {
            let all = transcripts(modifiedSince: start)
            known = Set(all)
            toRead = all
        }
        for path in toRead {
            var state = files[path] ?? FileState()
            while let read = TranscriptCost.readAppended(path, from: state.offset, inode: state.inode) {
                if read.rewritten { state = FileState() }
                state.offset = read.offset
                state.inode = read.inode
                for entry in TranscriptCost.entries(in: read.data)
                where date(entry.timestamp).map({ $0 >= start }) ?? false && state.seen.insert(entry.key).inserted {
                    state.cost += entry.cost
                }
                if read.data.isEmpty { break }
            }
            files[path] = state
        }
        return (known ?? []).reduce(0) { $0 + (files[$1]?.cost ?? 0) }
    }

    /// `<project>/<session>.jsonl` and `<project>/<session>/subagents/*.jsonl` touched today.
    private func transcripts(modifiedSince start: Date) -> [String] {
        // Paths built from `root` as given (not as the folder listing spells them), so they match
        // the changed paths passed to `total`.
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
            for session in recent(root.path + "/" + project) {
                result.append(session)
                result += recent(String(session.dropLast(".jsonl".count)) + "/subagents")
            }
        }
        return result
    }

    // Used only under `lock`.
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private func date(_ string: String?) -> Date? {
        string.flatMap { formatter.date(from: $0) }
    }
}
