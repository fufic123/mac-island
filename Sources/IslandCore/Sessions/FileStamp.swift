import Darwin
import Foundation

/// Who a file is and how it last looked: its inode, size and modification time. Two equal stamps
/// mean the file wasn't touched in between, so whatever was read from it still holds.
public struct FileStamp: Equatable, Hashable, Sendable {
    public let inode: UInt64
    public let size: UInt64
    /// Modification time in nanoseconds since 1970.
    public let mtime: Int64

    public init(inode: UInt64, size: UInt64, mtime: Int64) {
        self.inode = inode
        self.size = size
        self.mtime = mtime
    }

    /// One stat call; nil when there's no such file.
    public static func of(_ path: String) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileStamp(inode: UInt64(st.st_ino), size: UInt64(st.st_size),
                         mtime: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec))
    }

    public var modified: Date { Date(timeIntervalSince1970: TimeInterval(mtime) / 1_000_000_000) }
}

/// What was read from each file, kept until the file changes: a lookup of a file whose stamp is
/// the same as last time returns the earlier result without opening it.
public final class StampCache<Value>: @unchecked Sendable {
    private var entries: [String: (stamp: FileStamp, value: Value)] = [:]
    private let lock = NSLock()
    /// How many times `compute` ran, for checks.
    public private(set) var computed = 0

    public init() {}

    /// The cached value for `path` when its stamp is unchanged, otherwise `compute`'s (cached).
    /// `stamp` is passed in when the caller already has it.
    public func value(for path: String, stamp: FileStamp? = nil, compute: (FileStamp) -> Value) -> Value? {
        guard let stamp = stamp ?? FileStamp.of(path) else {
            lock.lock()
            entries[path] = nil
            lock.unlock()
            return nil
        }
        lock.lock()
        if let hit = entries[path], hit.stamp == stamp {
            lock.unlock()
            return hit.value
        }
        lock.unlock()
        let value = compute(stamp)
        lock.lock()
        entries[path] = (stamp, value)
        computed += 1
        lock.unlock()
        return value
    }

    /// Drops entries for files no longer asked about.
    public func keep(only paths: Set<String>) {
        lock.lock()
        entries = entries.filter { paths.contains($0.key) }
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}
