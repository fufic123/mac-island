// A reply typed in the island reaches Claude Code as the user's own prompt: typed into the
// session's terminal, never handed over as hook feedback.
import Foundation
import IslandCore

@MainActor
func runReplyChecks() {
    // MARK: Choosing how to deliver

    func pick(_ term: String?, tty: String? = "ttys004", _ terminal: TerminalInfo? = nil, kitty: String? = nil,
              window: Bool = true, hook: Bool = true) -> ReplyMethod {
        ReplyRouting.method(termProgram: term, tty: tty, terminal: terminal, kittyAddress: kitty, hasWindow: window, hookWaiting: hook)
    }
    let tmuxInfo = TerminalInfo(tmux: "/private/tmp/tmux-501/default,1234,0", tmuxPane: "%3")
    check(pick("tmux", tmuxInfo) == .tmux(socket: "/private/tmp/tmux-501/default", pane: "%3"), "tmux: send to the pane on its own server")
    check(pick("iTerm.app", tmuxInfo) == .tmux(socket: "/private/tmp/tmux-501/default", pane: "%3"),
          "tmux inside iTerm2 still goes through tmux")
    check(pick("tmux", TerminalInfo(tmuxPane: "%3")) == .tmux(socket: nil, pane: "%3"), "tmux without $TMUX uses the default server")
    check(pick("tmux", TerminalInfo(tmux: "/tmp/x,1,0", tmuxPane: "%3; rm -rf ~")) != .tmux(socket: "/tmp/x", pane: "%3; rm -rf ~"),
          "a malformed tmux pane is never used")
    check(pick("iTerm.app") == .iTerm(tty: "ttys004"), "iTerm2: the session with Claude's tty")
    check(pick("Apple_Terminal") == .terminalApp(tty: "ttys004"), "Terminal.app: the tab with Claude's tty")
    check(pick("Apple_Terminal", tty: "../../etc", hook: false) == .clipboard, "a malformed tty is never used")
    check(pick("xterm-kitty", TerminalInfo(kittyWindowId: "7", kittyListenOn: "unix:/tmp/kitty-42"), kitty: "unix:/tmp/kitty-42") == .kitty(listenOn: "unix:/tmp/kitty-42", windowId: "7"),
          "kitty: remote control to Claude's window")
    check(pick("xterm-kitty", TerminalInfo(kittyWindowId: "7", kittyListenOn: "tcp:10.0.0.5:1234"), kitty: nil) == .clipboard,
          "kitty without a verified address: the clipboard")
    check(pick("WezTerm", TerminalInfo(weztermPane: "12", weztermUnixSocket: "/Users/me/.local/share/wezterm/sock")) == .wezterm(socket: "/Users/me/.local/share/wezterm/sock", pane: "12"),
          "WezTerm: its CLI to Claude's pane")
    check(pick("vscode") == .vscode, "VS Code / Cursor: the bundled extension types into the integrated terminal")
    check(pick("ghostty") == .clipboard && pick("WarpTerminal") == .clipboard && pick(nil, tty: nil) == .clipboard,
          "Ghostty, Warp, unknown terminals: the clipboard, never keystrokes into an unverifiable window")
    check(pick("claude-desktop", tty: nil) == .clipboard, "Claude Desktop: the clipboard")
    check(pick(nil, tty: nil, window: false, hook: true) == .hookNote, "no window anywhere: the hook note, the last resort")
    check(pick(nil, tty: nil, window: false, hook: false) == .clipboard, "no window and no hook: the clipboard")

    // MARK: Fallback

    check(ReplyRouting.fallback(hookWaiting: true, hasWindow: true) == .clipboard,
          "a failed delivery to a window goes to the clipboard, not to the hook")
    check(ReplyRouting.fallback(hookWaiting: true, hasWindow: false) == .hookNote, "with no window, the hook note")
    check(ReplyRouting.fallback(hookWaiting: false, hasWindow: false) == .clipboard, "and with no hook either, the clipboard")

    // MARK: Verifying the target before typing

    let claude = TargetFacts(claudeTty: "ttys004", claudeProcessGroup: 500, terminalForegroundGroup: 500)
    func with(_ f: TargetFacts, tty: String? = nil, pids: [Int32]? = nil) -> TargetFacts {
        var f = f
        f.targetTty = tty
        f.targetForegroundPids = pids
        return f
    }
    check(ReplyVerification.targetIsClaude(with(claude, tty: "/dev/ttys004"), claudePid: 501),
          "verify: Claude in the foreground of the target's tty may be typed into")
    check(!ReplyVerification.targetIsClaude(with(claude, tty: "/dev/ttys007"), claudePid: 501),
          "verify: a pane or tab with another tty (a plain zsh) is refused")
    var suspended = claude
    suspended.terminalForegroundGroup = 400
    check(!ReplyVerification.targetIsClaude(with(suspended, tty: "/dev/ttys004"), claudePid: 501),
          "verify: a shell (or a command Claude runs) in the foreground of Claude's tty is refused")
    check(!ReplyVerification.targetIsClaude(claude, claudePid: 501),
          "verify: no word from the terminal about the target means no typing")
    check(!ReplyVerification.targetIsClaude(TargetFacts(targetTty: "/dev/ttys004"), claudePid: 501),
          "verify: unknown process facts mean no typing")
    check(ReplyVerification.targetIsClaude(with(claude, pids: [501]), claudePid: 501)
          && !ReplyVerification.targetIsClaude(with(claude, pids: [777]), claudePid: 501),
          "verify: kitty must list Claude among the window's foreground processes")
    let kittyLs = Data(#"[{"tabs":[{"windows":[{"id":7,"foreground_processes":[{"pid":501,"cmdline":["claude"]}]},{"id":8,"foreground_processes":[{"pid":900,"cmdline":["-zsh"]}]}]}]}]"#.utf8)
    check(ReplyVerification.kittyForegroundPids(kittyLs, windowId: "7") == [501]
          && ReplyVerification.kittyForegroundPids(kittyLs, windowId: "8") == [900]
          && ReplyVerification.kittyForegroundPids(kittyLs, windowId: "9") == nil,
          "verify: kitty's window list is read by window id")
    let wezList = Data(#"[{"pane_id":12,"tty_name":"/dev/ttys004"},{"pane_id":13,"tty_name":"/dev/ttys008"}]"#.utf8)
    check(ReplyVerification.weztermPaneTty(wezList, paneId: "12") == "/dev/ttys004" && ReplyVerification.weztermPaneTty(wezList, paneId: "14") == nil,
          "verify: WezTerm's pane list gives the pane's tty")
    if let live = ProcessTerminal.facts(pid: getpid()) {
        check(live.claudeTty != nil && live.claudeProcessGroup != nil, "verify: a process's tty and group read from the kernel")
    }

    // MARK: kitty's address

    let me = getuid()
    let fs: (String) -> (isSocket: Bool, uid: uid_t)? = { path in
        switch path {
        case "/tmp/kitty-42": (true, me)
        case "/tmp/kitty-foreign": (true, me + 1)
        case "/tmp/not-a-socket": (false, me)
        default: nil
        }
    }
    check(ReplyRouting.safeKittyAddress("unix:/tmp/kitty-42", uid: me, owner: fs) == "unix:/tmp/kitty-42",
          "kitty address: a Unix socket owned by this user is accepted")
    check(ReplyRouting.safeKittyAddress("unix:/tmp/kitty-foreign", uid: me, owner: fs) == nil, "kitty address: another user's socket is refused")
    check(ReplyRouting.safeKittyAddress("unix:/tmp/not-a-socket", uid: me, owner: fs) == nil, "kitty address: a file that isn't a socket is refused")
    check(ReplyRouting.safeKittyAddress("unix:/tmp/missing", uid: me, owner: fs) == nil, "kitty address: a missing socket is refused")
    check(ReplyRouting.safeKittyAddress("tcp:10.0.0.5:1234", uid: me, owner: fs) == nil
          && ReplyRouting.safeKittyAddress("tcp:127.0.0.1:1234", uid: me, owner: fs) == nil,
          "kitty address: TCP, remote or loopback, is refused")
    check(ReplyRouting.safeKittyAddress("unix:@kitty", uid: me, owner: fs) == nil
          && ReplyRouting.safeKittyAddress("unix:tmp/kitty-42", uid: me, owner: fs) == nil
          && ReplyRouting.safeKittyAddress("unix:/tmp/../tmp/kitty-42", uid: me, owner: fs) == nil
          && ReplyRouting.safeKittyAddress("unixx:/tmp/kitty-42", uid: me, owner: fs) == nil
          && ReplyRouting.safeKittyAddress(" unix:/tmp/kitty-42", uid: me, owner: fs) == nil,
          "kitty address: abstract, relative, dotted and lookalike addresses are refused")

    // MARK: Text

    let tricky = "re-run Sofía R. with 3 repeats\n\"quoted\" and 'single' \\ backslash\n$(rm -rf ~) `whoami` ; && |"
    check(ReplyText.normalized("  hi\r\nthere\r  ") == "hi\nthere", "line endings become \\n and the ends are trimmed")
    check(ReplyText.normalized("a\u{1b}[201~b\u{7}c\u{9b}d") == "a[201~bcd", "escapes and control characters are dropped, so a paste can't end early")
    check(ReplyText.normalized(tricky) == tricky, "quotes, backslashes, unicode, $() and backticks are kept as text")
    let pasted = ReplyText.bracketedPaste(tricky)
    check(pasted.hasPrefix("\u{1b}[200~") && pasted.hasSuffix("\u{1b}[201~") && pasted.components(separatedBy: "\u{1b}[201~").count == 2,
          "a multi-line reply is one bracketed paste")
    check(!pasted.contains("\r"), "the paste itself never submits")

    // MARK: tmux

    let t = ReplyCommands.tmux(socket: "/tmp/sock", pane: "%3", text: tricky)
    check(t.paste.first?.arguments == ["-S", "/tmp/sock", "load-buffer", "-b", "mac-island-reply", "-"] && t.paste.first?.stdin == tricky,
          "tmux: the text goes to a buffer on stdin, unquoted and unparsed")
    check(t.paste.last?.arguments == ["-S", "/tmp/sock", "paste-buffer", "-p", "-d", "-b", "mac-island-reply", "-t", "%3"],
          "tmux: pasted bracketed, then the buffer is deleted")
    check(t.submit.arguments == ["-S", "/tmp/sock", "send-keys", "-t", "%3", "Enter"] && t.submit.stdin == nil,
          "tmux: Enter is sent once, on its own")
    let allTmux = (t.paste + [t.submit]).flatMap(\.arguments)
    check(!allTmux.contains { $0.contains("Sofía") || $0.contains("$(") }, "tmux: the text is never an argument")

    // MARK: kitty and WezTerm

    let k = ReplyCommands.kitty(listenOn: "unix:/tmp/kitty-42", windowId: "7", text: tricky)
    check(k.paste.arguments == ["@", "--to", "unix:/tmp/kitty-42", "send-text", "--match", "id:7", "--stdin"]
          && k.paste.stdin == ReplyText.bracketedPaste(tricky),
          "kitty: the text goes on stdin (no escape processing), as a bracketed paste")
    check(k.submit.arguments.last == "\\r" && k.submit.stdin == nil, "kitty: one Enter after it")
    let w = ReplyCommands.wezterm(socket: nil, pane: "12", text: tricky)
    check(w.paste.arguments == ["cli", "send-text", "--pane-id", "12"] && w.paste.stdin == tricky,
          "WezTerm: the text goes on stdin and is pasted bracketed")
    check(w.submit.arguments.contains("--no-paste") && w.submit.stdin == "\r", "WezTerm: one unpasted Enter after it")
    check(ReplyCommands.weztermEnvironment(socket: "/s") == ["WEZTERM_UNIX_SOCKET": "/s"], "WezTerm: its socket picks the GUI instance")

    // MARK: AppleScript

    for method in [ReplyMethod.iTerm(tty: "ttys004"), .terminalApp(tty: "ttys004")] {
        let args = ReplyCommands.appleScriptArguments(for: method, text: tricky) ?? []
        let source = args.count > 1 ? args[1] : ""
        check(args.first == "-e" && args.count >= 4 && args[2] == "/dev/ttys004" && args[3] == ReplyText.bracketedPaste(tricky),
              "\(method): the tty and the text are passed as arguments")
        check(!source.contains("Sofía") && !source.contains("$(") && source.contains("item 2 of argv"),
              "\(method): the script's source never contains the text")
    }
    let iterm = ReplyCommands.appleScriptArguments(for: .iTerm(tty: "ttys004"), text: tricky) ?? []
    check(iterm.count == 5 && iterm[4] == "\r" && (iterm.first { $0.contains("newline NO") } != nil),
          "iTerm2: the paste without a newline, then one Enter")
    let terminal = ReplyCommands.appleScriptArguments(for: .terminalApp(tty: "ttys004"), text: tricky) ?? []
    check(terminal.count == 4 && !terminal[3].contains("\r") && !terminal[3].hasSuffix("\n"),
          "Terminal.app: the paste, whose single Enter is the newline `do script` adds")
    check(terminal[1].contains("if not busy of t then error"), "Terminal.app: a tab at its shell prompt is never typed into")

    // MARK: A session's terminal, from its process

    var procargs = withUnsafeBytes(of: Int32(2)) { Array($0) }
    for part in ["/usr/local/bin/claude", "", "", "claude", "--model", "TMUX=/tmp/tmux-501/default,9,0", "TMUX_PANE=%2", "TERM_PROGRAM=tmux", "KITTY_WINDOW_ID=", ""] {
        procargs += Array(part.utf8) + [0]
    }
    let env = ProcessEnvironment.parse(procargs) ?? [:]
    check(env["TMUX_PANE"] == "%2" && env["TERM_PROGRAM"] == "tmux" && env["claude"] == nil && env["--model"] == nil,
          "a process's environment is read past its arguments")
    check(ProcessEnvironment.terminalInfo(env) == TerminalInfo(tmux: "/tmp/tmux-501/default,9,0", tmuxPane: "%2"),
          "and gives its tmux pane, empty variables dropped")
    check(ProcessEnvironment.variables(pid: getpid())?["PATH"] == ProcessInfo.processInfo.environment["PATH"],
          "this process's own environment reads back from the kernel")

    // MARK: Store

    let store = SessionStore()
    var typed: [String] = []
    store.onDeliverReply = { _, text, _ in typed.append(text) }
    var fds: [Int32] = [0, 0]
    socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
    let data = try! JSONSerialization.data(withJSONObject: [
        "source": "claude", "await_reply": true, "hook_pid": getpid(), "term_program": "tmux", "tty": "ttys009",
        "terminal": ["tmux": "/tmp/t,1,0", "tmux_pane": "%9", "kitty_window_id": ""],
        "payload": ["session_id": "r1", "cwd": "/tmp/demo", "hook_event_name": "Stop"],
    ])
    store.apply(try! HookEnvelope.decode(data), reply: .awaitReply(HookConnection(fd: fds[0])))
    check(store.sessions["r1"]?.terminal == TerminalInfo(tmux: "/tmp/t,1,0", tmuxPane: "%9"), "the hook's terminal facts are kept, empty ones dropped")
    store.reply(sessionId: "r1", text: "  line one\r\nline two  ")
    check(typed == ["line one\nline two"], "a reply is typed in once, normalized")
    store.replyNotDelivered(sessionId: "r1")
    check(store.sessions["r1"]?.canReply == true && store.sessions["r1"]?.status == .idle,
          "a reply that couldn't be typed leaves the session ready for another")
    check(store.sendReplyAsNote(sessionId: "r1", text: "Sofía"), "the last resort goes through the waiting hook")
    var buffer = [UInt8](repeating: 0, count: 128)
    let n = read(fds[1], &buffer, buffer.count)
    check(n > 0 && String(decoding: buffer[0..<n], as: UTF8.self) == "__mac_island_note__\nSofía", "marked as a note")

    runHookScriptChecks()
}

/// Runs scripts/island-hook.sh --await-reply against a socket served by HookServer, as Claude Code
/// would run it, and looks at what it hands to Claude.
func runHookScriptChecks() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = root.appendingPathComponent("scripts/island-hook.sh").path
    // A short HOME: the socket path must fit in sockaddr_un.
    let home = "/tmp/mi-\(getpid())"
    defer { try? FileManager.default.removeItem(atPath: home) }

    func run(answer: String) -> (status: Int32, stderr: String, envelope: HookEnvelope?) {
        final class Box: @unchecked Sendable { var envelope: HookEnvelope? }
        let box = Box()
        let server = HookServer(path: home + "/.mac-island/island.sock") { envelope, reply in
            box.envelope = envelope
            if case let .awaitReply(connection) = reply { connection.send(Data(answer.utf8)) }
        }
        do { try server.start() } catch { return (-1, "server: \(error)", nil) }
        defer { server.stop() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script, "--await-reply"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env["PATH"] = "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"
        env["TMUX"] = "/private/tmp/tmux-501/default,99,0"
        env["TMUX_PANE"] = "%4"
        env["KITTY_WINDOW_ID"] = nil
        process.environment = env
        let input = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "run: \(error)", nil) }
        input.fileHandleForWriting.write(Data(#"{"hook_event_name":"Stop","session_id":"fx","cwd":"/tmp"}"#.utf8))
        try? input.fileHandleForWriting.close()
        let deadline = Date.now.addingTimeInterval(10)
        while process.isRunning && Date.now < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return (-2, "timed out", box.envelope) }
        let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, stderr, box.envelope)
    }

    let plain = run(answer: "re-run Sofía R. with 3 repeats")
    check(plain.status == 0 && plain.stderr.isEmpty,
          "hook script: a plain reply is never handed to Claude as hook feedback (no stderr, no exit 2)")
    check(plain.envelope?.terminal?.tmuxPane == "%4" && plain.envelope?.terminal?.tmuxSocket == "/private/tmp/tmux-501/default"
          && plain.envelope?.terminal?.kittyWindowId == nil,
          "hook script: reports the tmux pane and server it runs in")
    let released = run(answer: ReplyHookProtocol.release)
    check(released.status == 0 && released.stderr.isEmpty, "hook script: released quietly")
    let note = run(answer: ReplyHookProtocol.note("schedule the release checks\n\"now\" $(x)"))
    check(note.status == 2 && note.stderr.contains("couldn't type this reply into the session's terminal")
          && note.stderr.contains("schedule the release checks\n\"now\" $(x)") && !note.stderr.contains("__mac_island"),
          "hook script: the last-resort note says honestly what it is")
}
