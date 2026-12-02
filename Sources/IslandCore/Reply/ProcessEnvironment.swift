import Foundation

/// The environment a process started with, read from the kernel (same user only). Sessions the
/// island found without a hook (or from an older hook) still tell their tmux pane this way.
public enum ProcessEnvironment {
    public static func variables(pid: Int32) -> [String: String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parse(Array(buffer[0..<size]))
    }

    /// KERN_PROCARGS2: argc (Int32), the executable path, NUL padding, argc arguments, then the
    /// environment as NUL-terminated "KEY=value" strings up to an empty one.
    public static func parse(_ bytes: [UInt8]) -> [String: String]? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        // The executable path, then its padding.
        while i < bytes.count, bytes[i] != 0 { i += 1 }
        while i < bytes.count, bytes[i] == 0 { i += 1 }
        func next() -> String? {
            guard i < bytes.count else { return nil }
            let start = i
            while i < bytes.count, bytes[i] != 0 { i += 1 }
            let s = String(decoding: bytes[start..<i], as: UTF8.self)
            i += 1
            return s
        }
        for _ in 0..<max(argc, 0) { guard next() != nil else { return nil } }
        var env: [String: String] = [:]
        while let entry = next(), !entry.isEmpty {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            env[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
        }
        return env
    }

    /// The terminal facts the hook would have sent, from an environment.
    public static func terminalInfo(_ env: [String: String]) -> TerminalInfo? {
        func v(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : $0 } }
        let info = TerminalInfo(tmux: v("TMUX"), tmuxPane: v("TMUX_PANE"), kittyWindowId: v("KITTY_WINDOW_ID"),
                                kittyListenOn: v("KITTY_LISTEN_ON"), weztermPane: v("WEZTERM_PANE"),
                                weztermUnixSocket: v("WEZTERM_UNIX_SOCKET"), itermSessionId: v("ITERM_SESSION_ID"))
        return info == TerminalInfo() ? nil : info
    }
}

/// A process's place in its terminal, from the kernel.
public enum ProcessTerminal {
    /// Its controlling tty ("ttys004"), its process group and the terminal's foreground group.
    public static func facts(pid: Int32) -> TargetFacts? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let dev = info.kp_eproc.e_tdev
        guard dev != -1, dev != 0, let name = devname(dev, S_IFCHR) else { return nil }
        return TargetFacts(claudeTty: String(cString: name), claudeProcessGroup: info.kp_eproc.e_pgid,
                           terminalForegroundGroup: info.kp_eproc.e_tpgid)
    }
}
