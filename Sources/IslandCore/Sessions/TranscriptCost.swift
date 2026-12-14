import Foundation

/// What a Claude Code session has cost so far at API prices, from the token usage Claude Code
/// writes into its transcripts (the main one plus `<session>/subagents/*.jsonl`).
/// Files are read incrementally: only lines appended since the last call are parsed.
public final class TranscriptCost: @unchecked Sendable {
    private struct FileState {
        var offset: UInt64 = 0
        var inode: UInt64 = 0
        /// How the file looked when last read: unchanged, it isn't opened again.
        var stamp: FileStamp?
        var cost: Double = 0
        var seen: Set<String> = []
    }

    private var files: [String: FileState] = [:]
    private let lock = NSLock()

    public init() {}

    /// Total USD for the session whose main transcript is at `transcriptPath`.
    public func cost(transcriptPath: String) -> Double {
        lock.lock()
        defer { lock.unlock() }
        var paths = [transcriptPath]
        let subagents = (transcriptPath as NSString).deletingPathExtension + "/subagents"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: subagents) {
            paths += names.filter { $0.hasSuffix(".jsonl") }.map { subagents + "/" + $0 }
        }
        return paths.reduce(0) { $0 + update($1) }
    }

    public func forget(transcriptPath: String) {
        lock.lock()
        defer { lock.unlock() }
        let prefix = (transcriptPath as NSString).deletingPathExtension
        files = files.filter { $0.key != transcriptPath && !$0.key.hasPrefix(prefix + "/") }
    }

    private func update(_ path: String) -> Double {
        var state = files[path] ?? FileState()
        let stamp = FileStamp.of(path)
        if let stamp, stamp == state.stamp { return state.cost }
        while let read = Self.readAppended(path, from: state.offset, inode: state.inode) {
            if read.rewritten { state = FileState() }
            state.offset = read.offset
            state.inode = read.inode
            for entry in Self.entries(in: read.data) where state.seen.insert(entry.key).inserted {
                state.cost += entry.cost
            }
            if read.data.isEmpty { break }
        }
        // A partly written last line is read again next time, so the stamp is kept only once the
        // file ends on a whole line.
        if let stamp, stamp.size == state.offset, stamp.inode == state.inode || state.inode == 0 { state.stamp = stamp }
        files[path] = state
        return state.cost
    }

    /// Whole lines appended to `path` since `offset` (a partially written last line waits for
    /// the next call), and the offset after them. `rewritten` when the file shrank or was
    /// replaced by another one (a different inode, as a rotation or an atomic rewrite leaves):
    /// start over from its first byte. `inode` 0 means not known yet.
    static func readAppended(_ path: String, from offset: UInt64, inode: UInt64 = 0, limit: Int = 4 << 20)
        -> (data: Data, offset: UInt64, inode: UInt64, rewritten: Bool)? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        let size = UInt64(st.st_size), current = UInt64(st.st_ino)
        let rewritten = size < offset || (inode != 0 && current != inode && offset > 0)
        let start = rewritten ? 0 : offset
        guard size > start else { return rewritten ? (Data(), 0, current, true) : nil }
        try? handle.seek(toOffset: start)
        // At most `limit` bytes at a time, so a long transcript read for the first time doesn't
        // sit in memory whole; callers read again until nothing is left. A single line longer
        // than that is read whole.
        var data = (try? handle.read(upToCount: limit)) ?? Data()
        if data.lastIndex(of: UInt8(ascii: "\n")) == nil, start + UInt64(data.count) < size {
            data += (try? handle.readToEnd()) ?? Data()
        }
        guard let lastNewline = data.lastIndex(of: UInt8(ascii: "\n"))
        else { return rewritten ? (Data(), 0, current, true) : nil }
        let complete = data[data.startIndex...lastNewline]
        return (Data(complete), start + UInt64(complete.count), current, rewritten)
    }

    struct Entry {
        let key: String
        let timestamp: String?
        let cost: Double
        /// Input + output + cache read + cache write tokens.
        var tokens: Int = 0
    }

    /// Priced API responses in whole JSONL lines. One response is split into several lines (one
    /// per content block) that repeat the same usage, so callers dedupe by `key`.
    /// `notBefore` ("yyyy-MM-dd", UTC) skips older lines by their timestamp text, without parsing.
    static func entries(in data: Data, notBefore: String? = nil) -> [Entry] {
        let marker = Data(#""type":"assistant""#.utf8)
        let usageMarker = Data(#""usage""#.utf8)
        let stampMarker = Data(#""timestamp":""#.utf8)
        var result: [Entry] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            // Cheap filters before JSON parsing: only assistant lines carry usage.
            guard line.range(of: marker) != nil, line.range(of: usageMarker) != nil else { continue }
            if let notBefore, let at = line.range(of: stampMarker) {
                let day = line[at.upperBound...].prefix(10)
                if day.count == 10, String(decoding: day, as: UTF8.self) < notBefore { continue }
            }
            guard
                  let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  obj["type"] as? String == "assistant",
                  let message = obj["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any],
                  let model = message["model"] as? String
            else { continue }
            let key = (message["id"] as? String ?? "") + "|" + (obj["requestId"] as? String ?? "")
            guard key != "|" else { continue }
            let tokens = ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                .reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
            result.append(Entry(key: key, timestamp: obj["timestamp"] as? String,
                                cost: price(model: model, usage: usage), tokens: tokens))
        }
        return result
    }

    /// USD per million tokens: input, output, cache read. Cache writes are 1.25x input (5 min)
    /// and 2x input (1 hour). Anthropic API list prices.
    private static let prices: [(prefix: String, input: Double, output: Double, cacheRead: Double)] = [
        ("claude-fable-5-1", 10, 50, 0.25),
        ("claude-mythos-5-1", 10, 50, 0.25),
        ("claude-fable-5", 10, 50, 1),
        ("claude-mythos-5", 10, 50, 1),
        ("claude-opus-5-5", 4, 20, 0.20),
        ("claude-opus-5", 5, 25, 0.50),
        ("claude-opus-4-8", 5, 25, 0.50),
        ("claude-opus-4-7", 5, 25, 0.50),
        ("claude-opus-4-6", 5, 25, 0.50),
        ("claude-opus-4-5", 5, 25, 0.50),
        ("claude-opus-4", 15, 75, 1.50),
        ("claude-sonnet-5-5", 2, 10, 0.20),
        ("claude-sonnet-5", 2, 10, 0.20),
        ("claude-sonnet-4", 3, 15, 0.30),
        ("claude-haiku-5-5", 0.10, 0.50, 0.01),
        ("claude-haiku-4-5", 1, 5, 0.10),
        ("claude-3-5-haiku", 0.80, 4, 0.08),
    ]

    static func price(model: String, usage: [String: Any]) -> Double {
        let id = model.hasPrefix("anthropic.") ? String(model.dropFirst("anthropic.".count)) : model
        guard var p = prices.first(where: { id.hasPrefix($0.prefix) }) else { return 0 }
        func n(_ key: String, _ dict: [String: Any]? = nil) -> Double {
            ((dict ?? usage)[key] as? NSNumber)?.doubleValue ?? 0
        }
        let input = n("input_tokens"), output = n("output_tokens")
        let read = n("cache_read_input_tokens"), written = n("cache_creation_input_tokens")
        let split = usage["cache_creation"] as? [String: Any]
        let write1h = split.map { n("ephemeral_1h_input_tokens", $0) } ?? 0
        let write5m = split == nil ? written : n("ephemeral_5m_input_tokens", split)
        // Haiku 5.5 bills prompts over 100K tokens at a higher rate.
        if p.prefix == "claude-haiku-5-5", input + read + written > 100_000 {
            p = (p.prefix, 0.50, 2.50, 0.05)
        }
        // Fast mode costs twice the standard rate.
        let speed: Double = usage["speed"] as? String == "fast" ? 2 : 1
        let total = input * p.input + output * p.output + read * p.cacheRead
            + write5m * p.input * 1.25 + write1h * p.input * 2
        return total * speed / 1_000_000
    }
}
