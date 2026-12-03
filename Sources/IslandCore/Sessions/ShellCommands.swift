import Darwin
import Foundation

/// A command the user runs from Claude Code's prompt with "!" (bash mode). Claude Code sends no
/// hook event for it and writes it to the transcript only once it has finished; while it runs,
/// all there is to see is the shell Claude's process started for it.
public struct ShellCommand: Sendable, Equatable, Codable {
    /// The shell's process.
    public let pid: Int32
    /// The Claude process that started it.
    public let parentPid: Int32
    /// What the user typed after "!".
    public let command: String
    public let startedAt: Date

    public init(pid: Int32, parentPid: Int32, command: String, startedAt: Date) {
        self.pid = pid
        self.parentPid = parentPid
        self.command = command
        self.startedAt = startedAt
    }
}

public enum ShellCommands {
    /// The commands running in shells started by the given processes: one process listing, and
    /// the arguments of those processes' shells only.
    public static func running(under parents: Set<Int32>) -> [ShellCommand] {
        guard !parents.isEmpty else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride + 16
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        size = count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        let shells: Set<String> = ["zsh", "bash", "sh", "dash", "fish"]
        var result: [ShellCommand] = []
        for i in 0..<(size / MemoryLayout<kinfo_proc>.stride) {
            var info = procs[i]
            let parent = info.kp_eproc.e_ppid
            guard parents.contains(parent), info.kp_proc.p_stat != SZOMB else { continue }
            let name = withUnsafeBytes(of: &info.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard shells.contains(name) else { continue }
            let pid = info.kp_proc.p_pid
            guard let command = command(fromArguments: arguments(of: pid)) else { continue }
            let start = info.kp_proc.p_un.__p_starttime
            let started = Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
            result.append(ShellCommand(pid: pid, parentPid: parent, command: command, startedAt: started))
        }
        return result
    }

    /// The command a shell Claude Code started runs, from the shell's arguments; nil for any
    /// other process. Claude Code runs a command (a "!" command, or its own Bash tool) as
    /// `<shell> -c "source <shell snapshot> … && eval '<command>' < /dev/null && pwd -P >| <file>"`.
    public static func command(fromArguments args: [String]) -> String? {
        guard args.count >= 3, args[args.count - 2] == "-c" else { return nil }
        let script = args[args.count - 1]
        guard script.contains("shell-snapshots/"), let eval = script.range(of: " eval ") else { return nil }
        // A shell word: single-quoted runs, backslash escapes, up to unquoted whitespace.
        var word = ""
        var rest = script[eval.upperBound...].makeIterator()
        var quoted = false
        while let c = rest.next() {
            if quoted {
                if c == "'" { quoted = false } else { word.append(c) }
            } else if c == "'" {
                quoted = true
            } else if c == "\\" {
                if let next = rest.next() { word.append(next) }
            } else if c == " " || c == "\t" || c == "\n" {
                break
            } else {
                word.append(c)
            }
        }
        let command = word.trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? nil : command
    }

    /// A process's arguments (KERN_PROCARGS2: argc, the executable's path, then argv).
    static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        // The executable's path, then the NULs padding it.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var args: [String] = []
        while args.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return args
    }
}
