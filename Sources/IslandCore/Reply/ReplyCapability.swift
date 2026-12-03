import Foundation

// Whether the island offers a reply at all is decided up front, from where the conversation
// runs, not found out after typing. A reply is only ever typed into a terminal the island can
// name and check (see ReplyDelivery.swift). Claude Desktop (its Code tab, Cowork, its chats) has
// no such target: it gets no reply field, only "Open in Claude", which opens that chat in the app.
// Permission prompts are different: Allow/Deny goes back as the PermissionRequest hook's JSON
// output, which Claude Code honours in Claude Desktop's Code sessions too (the hook runs alongside
// the app's own prompt and the first answer wins), so the island keeps answering those natively.

/// Where a conversation runs, as far as answering it from the island goes.
public enum SessionSource: Equatable, Sendable {
    /// Claude Desktop's Code tab; its "local_…" id when known.
    case desktopCode(sessionId: String?)
    /// A Cowork session in Claude Desktop.
    case cowork(id: String)
    /// A regular chat in Claude Desktop.
    case desktopChat(id: String)
    /// VS Code, Cursor, Windsurf: the bundled extension types into the integrated terminal.
    case vscode
    /// A terminal or multiplexer the hook named (TERM_PROGRAM, a tty, a tmux / kitty / WezTerm pane).
    case terminal
    /// A background job (`claude --bg`): no window, reached through its waiting Stop hook.
    case backgroundJob
    /// Nothing says where it runs.
    case unknown

    /// A Claude Code session, from what its hooks reported.
    public static func of(termProgram: String?, tty: String?, terminal: TerminalInfo?,
                          desktopSessionId: String? = nil, isBackgroundJob: Bool = false) -> SessionSource {
        let term = termProgram.flatMap { $0.isEmpty ? nil : $0 }
        if term == "claude-desktop" { return .desktopCode(sessionId: desktopSessionId) }
        if isBackgroundJob { return .backgroundJob }
        if term == "vscode" { return .vscode }
        if term != nil || tty.map({ !$0.isEmpty }) == true || terminal.map({ $0 != TerminalInfo() }) == true {
            return .terminal
        }
        return .unknown
    }

    public var isClaudeDesktop: Bool {
        switch self {
        case .desktopCode, .cowork, .desktopChat: true
        case .vscode, .terminal, .backgroundJob, .unknown: false
        }
    }

    /// The conversation in Claude Desktop, by the routes the app's own menus and notifications
    /// take; nil for anything else, or an id that isn't the right shape.
    public var claudeURL: URL? {
        switch self {
        case let .desktopCode(id?): ClaudeDesktopLink.code(sessionId: id)
        case let .cowork(id): ClaudeDesktopLink.cowork(id: id)
        case let .desktopChat(id): ClaudeDesktopLink.chat(id: id)
        default: nil
        }
    }
}

/// What the island offers for answering a session.
public enum ReplyCapability: Equatable, Sendable {
    /// A reply field (and the suggested reply): the text is typed into the session's terminal.
    case reply
    /// No reply UI: one "Open in Claude" action that opens the conversation in Claude Desktop
    /// (nil link: the app itself).
    case openInClaude(URL?)
    /// No reply UI and nothing to open in Claude: the session opens where it runs.
    case none

    public static func of(_ source: SessionSource) -> ReplyCapability {
        switch source {
        case .terminal, .vscode, .backgroundJob: .reply
        case .desktopCode, .cowork, .desktopChat: .openInClaude(source.claudeURL)
        case .unknown: .none
        }
    }

    public var offersReply: Bool { self == .reply }
    public var opensInClaude: Bool { if case .openInClaude = self { true } else { false } }
}

/// claude:// links into Claude Desktop. Ids come from files and hook payloads, so each is
/// accepted only in the shape the app uses.
public enum ClaudeDesktopLink {
    /// A Code tab session, the way the app's own menus open it.
    public static func code(sessionId id: String) -> URL? {
        guard isLocalId(id) else { return nil }
        return URL(string: "claude://code/continue?session=\(id)")
    }

    /// A Cowork session, the route the app's own notifications for it take: one on this Mac
    /// ("local_…") or in the cloud ("cse_…", "session_…"; a cloud scheduled task's runs), which
    /// Desktop opens at the same route.
    public static func cowork(id: String) -> URL? {
        guard isLocalId(id) || isCloudId(id) else { return nil }
        return URL(string: "claude://claude.ai/cowork/\(id)")
    }

    /// A regular chat, by its uuid.
    public static func chat(id: String) -> URL? {
        guard id.range(of: "^[0-9a-fA-F-]{36}$", options: .regularExpression) != nil else { return nil }
        return URL(string: "claude://claude.ai/chat/\(id.lowercased())")
    }

    static func isLocalId(_ id: String) -> Bool {
        id.range(of: "^local_[0-9A-Za-z-]{8,64}$", options: .regularExpression) != nil
    }

    /// A cloud session's id, in the shape Desktop's link handler takes.
    public static func isCloudId(_ id: String) -> Bool {
        id.range(of: "^(cse|session)_[0-9A-Za-z_-]{8,64}$", options: .regularExpression) != nil
    }
}

public extension AgentSession {
    var source: SessionSource {
        .of(termProgram: termProgram, tty: tty, terminal: terminal, desktopSessionId: desktopSessionId, isBackgroundJob: isBackgroundJob)
    }

    var replyCapability: ReplyCapability { .of(source) }

    /// Claude is idle (its Stop hook waits) and the session takes typed replies.
    var takesReplyNow: Bool { canReply && replyCapability.offersReply }
}
