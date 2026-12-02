import Foundation

// A reply typed in the island has to reach Claude Code as the user's own prompt. Claude Code has
// no supported way to submit a prompt into a running interactive session from outside: hook output
// (exit 2 / `decision: block` / `additionalContext`) reaches the model as hook feedback or a
// system reminder, which Claude rightly won't treat as the user speaking; channels arrive as
// `<channel>` events and need the session started with `--channels`. So the island types the reply
// into the session's terminal, the way the user would. Everything here is the pure part: which way
// to deliver, and the exact bytes and arguments, with no shell in between.

/// Terminal facts the hook reads from Claude's environment, beyond TERM_PROGRAM and the tty.
public struct TerminalInfo: Codable, Sendable, Equatable {
    /// `$TMUX`: "<socket path>,<server pid>,<session index>".
    public var tmux: String?
    /// `$TMUX_PANE`, e.g. "%3".
    public var tmuxPane: String?
    public var kittyWindowId: String?
    /// `$KITTY_LISTEN_ON`, e.g. "unix:/tmp/kitty-123".
    public var kittyListenOn: String?
    public var weztermPane: String?
    public var weztermUnixSocket: String?
    public var itermSessionId: String?

    public init(tmux: String? = nil, tmuxPane: String? = nil, kittyWindowId: String? = nil, kittyListenOn: String? = nil,
                weztermPane: String? = nil, weztermUnixSocket: String? = nil, itermSessionId: String? = nil) {
        self.tmux = tmux
        self.tmuxPane = tmuxPane
        self.kittyWindowId = kittyWindowId
        self.kittyListenOn = kittyListenOn
        self.weztermPane = weztermPane
        self.weztermUnixSocket = weztermUnixSocket
        self.itermSessionId = itermSessionId
    }

    /// Empty strings (unset variables) count as missing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> String? {
            guard let s = try? c.decodeIfPresent(String.self, forKey: key), !s.isEmpty else { return nil }
            return s
        }
        tmux = value(.tmux)
        tmuxPane = value(.tmuxPane)
        kittyWindowId = value(.kittyWindowId)
        kittyListenOn = value(.kittyListenOn)
        weztermPane = value(.weztermPane)
        weztermUnixSocket = value(.weztermUnixSocket)
        itermSessionId = value(.itermSessionId)
    }

    /// The tmux server's socket, from `$TMUX`.
    public var tmuxSocket: String? {
        guard let tmux, let path = tmux.split(separator: ",", omittingEmptySubsequences: false).first,
              path.hasPrefix("/") else { return nil }
        return String(path)
    }
}

/// How a reply reaches a session.
public enum ReplyMethod: Equatable, Sendable {
    case tmux(socket: String?, pane: String)
    case iTerm(tty: String)
    case terminalApp(tty: String)
    case kitty(listenOn: String, windowId: String)
    case wezterm(socket: String?, pane: String)
    /// The bundled VS Code / Cursor / Windsurf extension types into the integrated terminal.
    case vscode
    /// Nothing can type into the session: hand the reply over through the waiting Stop hook,
    /// labelled as what it is. Claude sees it as hook output, not as the user's prompt.
    case hookNote
    /// Nothing at all: the text goes to the clipboard and the island says so.
    case clipboard
}

public enum ReplyRouting {
    /// Picks the way to deliver a reply to a session. Only terminals that can say which tty (or
    /// process) a pane or tab belongs to are typed into, so the target can be checked first.
    /// Others (Ghostty, Warp…) get the clipboard: pasting into whatever window is in front can't
    /// be checked to be Claude's, and Return there could run a shell command. Claude Desktop never
    /// gets here: it takes no reply at all (see ReplyCapability).
    /// - `hasWindow`: the session's process runs under a GUI app.
    /// - `hookWaiting`: the session's background Stop hook is connected.
    /// - `kittyAddress`: KITTY_LISTEN_ON, already checked with `safeKittyAddress`.
    public static func method(termProgram: String?, tty: String?, terminal: TerminalInfo?, kittyAddress: String? = nil,
                              hasWindow: Bool, hookWaiting: Bool) -> ReplyMethod {
        // tmux first: TERM_PROGRAM is "tmux" inside it, whatever terminal shows it, and send-keys
        // reaches the pane even when no window shows it at all.
        if let pane = terminal?.tmuxPane, isTmuxPane(pane) {
            return .tmux(socket: terminal?.tmuxSocket.flatMap(safePath), pane: pane)
        }
        let validTty = tty.flatMap { isTty($0) ? $0 : nil }
        switch termProgram {
        case "iTerm.app":
            if let validTty { return .iTerm(tty: validTty) }
        case "Apple_Terminal":
            if let validTty { return .terminalApp(tty: validTty) }
        case "vscode":
            return .vscode
        default:
            break
        }
        if let id = terminal?.kittyWindowId, isNumber(id), let kittyAddress {
            return .kitty(listenOn: kittyAddress, windowId: id)
        }
        if let pane = terminal?.weztermPane, isNumber(pane) {
            return .wezterm(socket: terminal?.weztermUnixSocket.flatMap(safePath), pane: pane)
        }
        return fallback(hookWaiting: hookWaiting, hasWindow: hasWindow)
    }

    /// When the chosen way fails, or there is none. A session with a window the user can paste
    /// into gets the clipboard (their paste is a real prompt); the hook note is only for a session
    /// with no window at all.
    public static func fallback(hookWaiting: Bool, hasWindow: Bool) -> ReplyMethod {
        hookWaiting && !hasWindow ? .hookNote : .clipboard
    }

    public static func isTmuxPane(_ s: String) -> Bool { s.range(of: "^%[0-9]{1,6}$", options: .regularExpression) != nil }
    public static func isTty(_ s: String) -> Bool { s.range(of: "^ttys?[0-9]{1,4}$", options: .regularExpression) != nil }
    static func isNumber(_ s: String) -> Bool { s.range(of: "^[0-9]{1,9}$", options: .regularExpression) != nil }

    /// An absolute path with nothing that could be read as an option or a control character.
    static func safePath(_ s: String) -> String? {
        guard s.hasPrefix("/"), s.count < 1024, !s.contains("/../"), !s.hasSuffix("/.."),
              !s.unicodeScalars.contains(where: { $0.value < 0x20 || $0 == "\u{7f}" })
        else { return nil }
        return s
    }

    /// KITTY_LISTEN_ON, accepted only as a Unix socket at an absolute path that is a socket owned
    /// by this user. TCP (local or not), abstract sockets and anything else are refused, so a
    /// reply can't be sent to a kitty somebody else runs. `owner` stats the path: (is a socket,
    /// owner uid), nil when it doesn't exist.
    public static func safeKittyAddress(_ s: String, uid: uid_t = getuid(),
                                        owner: (String) -> (isSocket: Bool, uid: uid_t)? = socketOwner) -> String? {
        guard s.hasPrefix("unix:") else { return nil }
        let path = String(s.dropFirst(5))
        guard let path = safePath(path), let facts = owner(path), facts.isSocket, facts.uid == uid else { return nil }
        return "unix:" + path
    }

    /// A Unix socket's owner, from lstat (a symlink is not followed, so it can't point elsewhere).
    public static func socketOwner(_ path: String) -> (isSocket: Bool, uid: uid_t)? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return ((st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid)
    }
}

/// Facts about a typing target, gathered right before typing.
public struct TargetFacts: Equatable, Sendable {
    /// Claude's controlling terminal, from the kernel ("ttys004").
    public var claudeTty: String?
    /// Claude's process group, and the group in the foreground of its terminal.
    public var claudeProcessGroup: Int32?
    public var terminalForegroundGroup: Int32?
    /// The tty the terminal says the pane / tab / window has (tmux pane_tty, Terminal and iTerm2
    /// `tty`, WezTerm tty_name), "/dev/" or not.
    public var targetTty: String?
    /// kitty: the processes in the foreground of the window.
    public var targetForegroundPids: [Int32]?

    public init(claudeTty: String? = nil, claudeProcessGroup: Int32? = nil, terminalForegroundGroup: Int32? = nil,
                targetTty: String? = nil, targetForegroundPids: [Int32]? = nil) {
        self.claudeTty = claudeTty
        self.claudeProcessGroup = claudeProcessGroup
        self.terminalForegroundGroup = terminalForegroundGroup
        self.targetTty = targetTty
        self.targetForegroundPids = targetForegroundPids
    }
}

public enum ReplyVerification {
    /// Typing is allowed only when Claude is the foreground process of its terminal (not a shell
    /// it was suspended to, not a command it's running) and the terminal confirms the target is
    /// that terminal: its tty, or for kitty Claude among the window's foreground processes.
    /// Anything unknown fails closed.
    public static func targetIsClaude(_ f: TargetFacts, claudePid: Int32) -> Bool {
        guard let tty = f.claudeTty, ReplyRouting.isTty(tty),
              let group = f.claudeProcessGroup, group > 0,
              let foreground = f.terminalForegroundGroup, foreground == group else { return false }
        var confirmed = false
        if let target = f.targetTty {
            guard strip(target) == tty else { return false }
            confirmed = true
        }
        if let pids = f.targetForegroundPids {
            guard pids.contains(claudePid) else { return false }
            confirmed = true
        }
        return confirmed
    }

    static func strip(_ tty: String) -> String {
        tty.hasPrefix("/dev/") ? String(tty.dropFirst(5)) : tty
    }

    /// `kitty @ ls`: the foreground processes of window `id`, nil when it isn't listed.
    public static func kittyForegroundPids(_ json: Data, windowId: String) -> [Int32]? {
        guard let id = Int(windowId), let osWindows = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        for os in osWindows {
            for tab in os["tabs"] as? [[String: Any]] ?? [] {
                for window in tab["windows"] as? [[String: Any]] ?? [] where (window["id"] as? Int) == id {
                    let procs = window["foreground_processes"] as? [[String: Any]] ?? []
                    return procs.compactMap { ($0["pid"] as? Int).map(Int32.init) }
                }
            }
        }
        return nil
    }

    /// `wezterm cli list --format json`: the tty of pane `id`, nil when it isn't listed.
    public static func weztermPaneTty(_ json: Data, paneId: String) -> String? {
        guard let id = Int(paneId), let panes = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        return panes.first { ($0["pane_id"] as? Int) == id }?["tty_name"] as? String
    }
}

public enum ReplyText {
    static let esc = "\u{1b}"
    public static let pasteStart = "\u{1b}[200~"
    public static let pasteEnd = "\u{1b}[201~"
    /// Enter, as the terminal sends it.
    public static let enter = "\r"

    /// The reply as it should land in the prompt: line endings as "\n", surrounding blank space
    /// gone, and no control characters (an escape could end the paste early or drive the TUI).
    public static func normalized(_ text: String) -> String {
        let lf = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let scalars = lf.unicodeScalars.filter { s in
            s == "\n" || s == "\t" || !(s.value < 0x20 || s.value == 0x7f || (0x80...0x9f).contains(s.value))
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The reply wrapped as a bracketed paste, so its newlines stay newlines in Claude's prompt
    /// instead of submitting it line by line. No Enter: that is sent once, separately.
    public static func bracketedPaste(_ text: String) -> String {
        pasteStart + normalized(text) + pasteEnd
    }
}

/// One process to run: the executable's arguments, and what goes to its stdin. Text travels as a
/// single argument or on stdin, never through a shell, so `$(…)`, backticks and quotes stay text.
public struct ReplyCommand: Equatable, Sendable {
    public var arguments: [String]
    public var stdin: String?

    public init(_ arguments: [String], stdin: String? = nil) {
        self.arguments = arguments
        self.stdin = stdin
    }
}

public enum ReplyCommands {
    /// tmux: the text goes into a buffer from stdin, is pasted (bracketed, when the app asked for
    /// it, as Claude Code does) and the buffer deleted; Enter follows as its own command.
    public static func tmux(socket: String?, pane: String, text: String, buffer: String = "mac-island-reply") -> (paste: [ReplyCommand], submit: ReplyCommand) {
        let base = socket.map { ["-S", $0] } ?? []
        return ([ReplyCommand(base + ["load-buffer", "-b", buffer, "-"], stdin: ReplyText.normalized(text)),
                 ReplyCommand(base + ["paste-buffer", "-p", "-d", "-b", buffer, "-t", pane])],
                ReplyCommand(base + ["send-keys", "-t", pane, "Enter"]))
    }

    /// kitty's remote control: `--stdin` sends the text as is (kitty would otherwise read escapes
    /// in it), wrapped as a bracketed paste; Enter follows.
    public static func kitty(listenOn: String, windowId: String, text: String) -> (paste: ReplyCommand, submit: ReplyCommand) {
        let base = ["@", "--to", listenOn]
        let target = ["--match", "id:\(windowId)"]
        return (ReplyCommand(base + ["send-text"] + target + ["--stdin"], stdin: ReplyText.bracketedPaste(text)),
                // Without --stdin kitty reads escapes in the text: "\\r" is Enter.
                ReplyCommand(base + ["send-text"] + target + ["\\r"]))
    }

    public static func kittyList(listenOn: String) -> ReplyCommand { ReplyCommand(["@", "--to", listenOn, "ls"]) }

    public static func weztermList() -> ReplyCommand { ReplyCommand(["cli", "list", "--format", "json"]) }

    /// tmux: the pane's tty, to check before typing.
    public static func tmuxPaneTty(socket: String?, pane: String) -> ReplyCommand {
        ReplyCommand((socket.map { ["-S", $0] } ?? []) + ["display-message", "-p", "-t", pane, "#{pane_tty}"])
    }

    /// WezTerm: `send-text` reads stdin and pastes it bracketed by default; Enter goes unpasted.
    public static func wezterm(socket: String?, pane: String, text: String) -> (paste: ReplyCommand, submit: ReplyCommand) {
        (ReplyCommand(["cli", "send-text", "--pane-id", pane], stdin: ReplyText.normalized(text)),
         ReplyCommand(["cli", "send-text", "--pane-id", pane, "--no-paste"], stdin: ReplyText.enter))
    }

    /// The environment WezTerm's CLI needs to reach the right GUI instance.
    public static func weztermEnvironment(socket: String?) -> [String: String] {
        socket.map { ["WEZTERM_UNIX_SOCKET": $0] } ?? [:]
    }

    /// AppleScript for iTerm2 and Terminal.app. The source is fixed; the tty and the text arrive
    /// as `item 1` and `item 2 of argv`, so nothing typed is ever parsed as AppleScript.
    /// `item 2` is the bracketed paste, `item 3` Enter, written once after it.
    public static func appleScript(for method: ReplyMethod) -> String? {
        switch method {
        case .iTerm:
            return """
            on run argv
            set targetTty to item 1 of argv
            tell application "iTerm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is targetTty then
                                tell s to write text (item 2 of argv) newline NO
                                delay 0.3
                                tell s to write text (item 3 of argv) newline NO
                                return "sent"
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            error "session not found"
            end run
            """
        case .terminalApp:
            // Terminal.app has no "write to the tab's input" short of `do script`, which types its
            // text and a newline into the tab's terminal, i.e. into the foreground Claude prompt
            // (not a new shell command). The text is the bracketed paste, and the newline it adds
            // is the single Enter.
            return """
            on run argv
            set targetTty to item 1 of argv
            tell application "Terminal"
                repeat with w in windows
                    repeat with t in tabs of w
                        if tty of t is targetTty then
                            -- A tab at its shell prompt would run the text as a command.
                            if not busy of t then error "no program in the foreground"
                            do script (item 2 of argv) in t
                            return "sent"
                        end if
                    end repeat
                end repeat
            end tell
            error "tab not found"
            end run
            """
        default:
            return nil
        }
    }

    /// The arguments for `osascript -e <source> …`.
    public static func appleScriptArguments(for method: ReplyMethod, text: String) -> [String]? {
        guard let source = appleScript(for: method) else { return nil }
        switch method {
        case let .iTerm(tty):
            return ["-e", source, "/dev/\(tty)", ReplyText.bracketedPaste(text), ReplyText.enter]
        case let .terminalApp(tty):
            return ["-e", source, "/dev/\(tty)", ReplyText.bracketedPaste(text)]
        default:
            return nil
        }
    }
}

/// What the island tells the waiting Stop hook. The hook never hands a plain reply to Claude any
/// more; only a message marked as a note is, as a last resort and labelled honestly.
public enum ReplyHookProtocol {
    public static let release = "__mac_island_release__"
    public static let notePrefix = "__mac_island_note__\n"

    public static func note(_ text: String) -> String { notePrefix + ReplyText.normalized(text) }
}
