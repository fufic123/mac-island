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

/// An app the reply is pasted into (Accessibility needed), after raising the session's window.
public enum PasteHost: Equatable, Sendable {
    /// Claude Desktop's Code session, opened by its claude:// link first.
    case claudeDesktop(sessionId: String?)
    /// Any other terminal app, identified by TERM_PROGRAM.
    case app(termProgram: String?)
}

/// How a reply reaches a session.
public enum ReplyMethod: Equatable, Sendable {
    case tmux(socket: String?, pane: String)
    case iTerm(tty: String)
    case terminalApp(tty: String)
    case kitty(listenOn: String?, windowId: String)
    case wezterm(socket: String?, pane: String)
    /// The bundled VS Code / Cursor / Windsurf extension types into the integrated terminal.
    case vscode
    case paste(PasteHost)
    /// Nothing can type into the session: hand the reply over through the waiting Stop hook,
    /// labelled as what it is. Claude sees it as hook output, not as the user's prompt.
    case hookNote
    /// Nothing at all: the text goes to the clipboard and the island says so.
    case clipboard
}

public enum ReplyRouting {
    /// Picks the way to deliver a reply to a session.
    /// - `hasWindow`: the session's process runs under a GUI app the island can raise.
    /// - `canPaste`: the island may post keystrokes (Accessibility granted).
    /// - `hookWaiting`: the session's background Stop hook is connected.
    public static func method(termProgram: String?, tty: String?, terminal: TerminalInfo?, desktopSessionId: String? = nil,
                              hasWindow: Bool, canPaste: Bool, hookWaiting: Bool) -> ReplyMethod {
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
        case "claude-desktop":
            return canPaste ? .paste(.claudeDesktop(sessionId: desktopSessionId)) : fallback(hookWaiting: hookWaiting, hasWindow: true)
        case "vscode":
            return .vscode
        default:
            break
        }
        if let id = terminal?.kittyWindowId, isNumber(id) {
            return .kitty(listenOn: terminal?.kittyListenOn.flatMap(safeListenAddress), windowId: id)
        }
        if let pane = terminal?.weztermPane, isNumber(pane) {
            return .wezterm(socket: terminal?.weztermUnixSocket.flatMap(safePath), pane: pane)
        }
        if hasWindow && canPaste { return .paste(.app(termProgram: termProgram)) }
        return fallback(hookWaiting: hookWaiting, hasWindow: hasWindow)
    }

    /// When the chosen way fails, or there is none. A session with a window the user can paste
    /// into gets the clipboard (their paste is a real prompt); the hook note is only for a session
    /// with no window at all, where pasting isn't possible either.
    public static func fallback(hookWaiting: Bool, hasWindow: Bool) -> ReplyMethod {
        hookWaiting && !hasWindow ? .hookNote : .clipboard
    }

    /// Accessibility is what's missing: the island asks for it (once).
    public static func needsAccessibility(termProgram: String?, tty: String?, terminal: TerminalInfo?, hasWindow: Bool, canPaste: Bool) -> Bool {
        guard !canPaste, hasWindow else { return false }
        let native = method(termProgram: termProgram, tty: tty, terminal: terminal, hasWindow: true, canPaste: true, hookWaiting: false)
        if case .paste = native { return true }
        return false
    }

    public static func isTmuxPane(_ s: String) -> Bool { s.range(of: "^%[0-9]{1,6}$", options: .regularExpression) != nil }
    public static func isTty(_ s: String) -> Bool { s.range(of: "^ttys?[0-9]{1,4}$", options: .regularExpression) != nil }
    static func isNumber(_ s: String) -> Bool { s.range(of: "^[0-9]{1,9}$", options: .regularExpression) != nil }

    /// An absolute path with nothing that could be read as an option or a control character.
    static func safePath(_ s: String) -> String? {
        guard s.hasPrefix("/"), s.count < 1024, !s.unicodeScalars.contains(where: { $0.value < 0x20 || $0 == "\u{7f}" })
        else { return nil }
        return s
    }

    static func safeListenAddress(_ s: String) -> String? {
        guard s.range(of: "^(unix:|tcp:)[^\\s]{1,1000}$", options: .regularExpression) != nil else { return nil }
        return s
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
    public static func kitty(listenOn: String?, windowId: String, text: String) -> (paste: ReplyCommand, submit: ReplyCommand) {
        let base = ["@"] + (listenOn.map { ["--to", $0] } ?? [])
        let target = ["--match", "id:\(windowId)"]
        return (ReplyCommand(base + ["send-text"] + target + ["--stdin"], stdin: ReplyText.bracketedPaste(text)),
                // Without --stdin kitty reads escapes in the text: "\\r" is Enter.
                ReplyCommand(base + ["send-text"] + target + ["\\r"]))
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
