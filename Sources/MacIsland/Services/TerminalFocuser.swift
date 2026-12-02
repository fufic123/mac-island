import AppKit
import IslandCore
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "focus")

/// Brings the terminal running a session to the front, down to the exact tab when possible.
@MainActor
enum TerminalFocuser {
    /// `onFail` runs when nothing could be opened for the session, so the click isn't lost silently.
    static func focus(_ session: AgentSession, onFail: @escaping @MainActor () -> Void = {}) {
        log.info("focus \(session.projectName, privacy: .private) term=\(session.termProgram ?? "-", privacy: .public) tty=\(session.tty ?? "-", privacy: .public) pid=\(session.pid ?? -1)")
        // Sessions found from transcripts (or whose hook didn't pass TERM_PROGRAM / the tty) still
        // have a pid: the hosting app and the process's terminal tell the same thing.
        // Claude Desktop opens the exact chat from its claude://code link.
        if session.termProgram == "claude-desktop", let id = session.desktopSessionId,
           id.range(of: "^local_[0-9A-Za-z-]{8,64}$", options: .regularExpression) != nil,
           let url = URL(string: "claude://code/continue?session=\(id)") {
            if NSWorkspace.shared.open(url) {
                log.info("opened Claude Desktop chat")
                return
            }
            // No app took the link: fall through to the app hosting Claude's process.
            log.error("Claude Desktop didn't open the chat link")
        }
        // A background job runs under Claude Code's daemon, with no terminal or window: it opens
        // with `claude attach`. Claude Code's record of the process says which job it is.
        let jobId = session.jobId ?? session.pid.flatMap { ClaudeSessionRegistry.record(pid: $0) }
            .flatMap { $0.sessionId == session.id ? $0.jobId : nil }
        if let jobId {
            if !attach(jobId: jobId, onFail: onFail) { onFail() }
            return
        }
        let termProgram = session.termProgram ?? session.pid.flatMap(owningBundleId).flatMap(termProgram(forBundle:))
        let tty = session.tty ?? session.pid.flatMap(ttyName)
        // The tty arrives over the socket, so accept only the "ttysNNN" shape and pass it
        // to AppleScript as an argument rather than splicing it into the source.
        if let tty,
           tty.range(of: "^ttys?[0-9]{1,4}$", options: .regularExpression) != nil,
           let script = tabScript(termProgram: termProgram) {
            runAppleScript(script, argument: "/dev/\(tty)") { ok in
                if !ok, !activateOwningApp(of: session) { onFail() }
            }
        } else if !activateOwningApp(of: session) {
            onFail()
        }
    }

    /// Opens a background job (`claude --bg`) in a new Terminal window with `claude attach <id>`,
    /// for a job whose session isn't open anywhere. The id comes from a folder name, so only the
    /// short hex shape `claude --bg` prints is accepted, and it reaches AppleScript as an argument.
    /// False (and `onFail` never runs) for an id that isn't a job's; `onFail` runs when Terminal
    /// couldn't be driven.
    @discardableResult
    static func attach(jobId id: String, onFail: @escaping @MainActor () -> Void = {}) -> Bool {
        guard id.range(of: "^[0-9a-f]{6,16}$", options: .regularExpression) != nil else {
            log.error("not a job id, nothing to attach: \(id, privacy: .public)")
            return false
        }
        let script = """
        on run argv
        tell application "Terminal"
            activate
            do script "claude attach " & item 1 of argv
        end tell
        end run
        """
        runAppleScript(script, argument: id) { ok in
            log.info("attach job in Terminal: \(ok ? "ok" : "failed", privacy: .public)")
            if !ok { onFail() }
        }
        return true
    }

    private static func termProgram(forBundle id: String) -> String? {
        switch id {
        case "com.apple.Terminal": "Apple_Terminal"
        case "com.googlecode.iterm2": "iTerm.app"
        default: nil
        }
    }

    /// Bundle id of the GUI app the process runs under.
    private static func owningBundleId(of pid: pid_t) -> String? {
        var pid = pid
        for _ in 0..<20 {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
                return app.bundleIdentifier
            }
            guard let parent = parentPid(of: pid) else { return nil }
            pid = parent
        }
        return nil
    }

    /// The regular (windowed) app the process runs under, if any.
    static func owningApp(of pid: pid_t) -> NSRunningApplication? {
        var pid = pid
        for _ in 0..<20 {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular { return app }
            guard let parent = parentPid(of: pid) else { return nil }
            pid = parent
        }
        return nil
    }

    /// The process and its parents, nearest first.
    static func ancestry(of pid: pid_t) -> [pid_t] {
        var chain = [pid]
        var pid = pid
        for _ in 0..<20 {
            guard let parent = parentPid(of: pid) else { break }
            chain.append(parent)
            pid = parent
        }
        return chain
    }

    /// The process's controlling terminal, e.g. "ttys004".
    static func ttyName(of pid: pid_t) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let dev = info.kp_eproc.e_tdev
        guard dev != -1, dev != 0, let name = devname(dev, S_IFCHR) else { return nil }
        let s = String(cString: name)
        return s.hasPrefix("tty") ? s : nil
    }

    /// Terminal.app and iTerm2 can select a tab by its tty via AppleScript; the tty is `item 1 of argv`.
    private static func tabScript(termProgram: String?) -> String? {
        switch termProgram {
        case "Apple_Terminal":
            return """
            on run argv
            set targetTty to item 1 of argv
            tell application "Terminal"
                repeat with w in windows
                    repeat with t in tabs of w
                        if tty of t is targetTty then
                            set selected of t to true
                            set index of w to 1
                            activate
                            return
                        end if
                    end repeat
                end repeat
            end tell
            error "tab not found"
            end run
            """
        case "iTerm.app":
            return """
            on run argv
            set targetTty to item 1 of argv
            tell application "iTerm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is targetTty then
                                select w
                                select t
                                select s
                                activate
                                return
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            error "session not found"
            end run
            """
        default:
            return nil
        }
    }

    /// Fallback for any terminal/IDE: walk up from Claude's pid to the GUI app hosting it.
    /// False when there's no such app (no pid, the process is gone, or it runs outside any app).
    @discardableResult
    private static func activateOwningApp(of session: AgentSession) -> Bool {
        guard var pid = session.pid else {
            log.error("No process known for session \(session.id, privacy: .public)")
            return false
        }
        var chain: [pid_t] = []
        for _ in 0..<20 {
            chain.append(pid)
            if let app = NSRunningApplication(processIdentifier: pid),
               app.activationPolicy == .regular,
               let url = app.bundleURL {
                // openApplication works from a background app, unlike NSRunningApplication.activate.
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                // VS Code and its forks (Cursor, Windsurf) all report TERM_PROGRAM=vscode; opening the
                // project folder with the app raises the window that has it open instead of
                // whichever window happens to be frontmost.
                // The bundled extension picks the exact integrated terminal when it can.
                if session.termProgram == "vscode" {
                    let cwd = session.cwd
                    VSCodeTerminals.focus(pids: chain, app: url, bundleId: app.bundleIdentifier) {
                        if let cwd {
                            NSWorkspace.shared.open([URL(fileURLWithPath: cwd)], withApplicationAt: url, configuration: config)
                        } else {
                            NSWorkspace.shared.openApplication(at: url, configuration: config)
                        }
                    }
                } else {
                    NSWorkspace.shared.openApplication(at: url, configuration: config)
                }
                log.info("activated \(app.bundleIdentifier ?? "?", privacy: .public)")
                return true
            }
            guard let parent = parentPid(of: pid) else { break }
            pid = parent
        }
        log.error("No GUI app found for session \(session.id, privacy: .public)")
        return false
    }

    private static func parentPid(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 1 ? parent : nil
    }

    /// Runs osascript off the main thread; Automation permission is requested on first use.
    private static func runAppleScript(_ source: String, argument: String, completion: @escaping @MainActor (Bool) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source, argument]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { p in
            let ok = p.terminationStatus == 0
            Task { @MainActor in completion(ok) }
        }
        do {
            try process.run()
        } catch {
            completion(false)
        }
    }
}
