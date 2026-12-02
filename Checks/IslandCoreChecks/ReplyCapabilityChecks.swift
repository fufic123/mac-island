// Whether a session gets a reply field or "Open in Claude" is decided up front from where it
// runs: Claude Desktop (Code tab, Cowork, chats) never gets one, terminals and VS Code do.
import Foundation
import IslandCore

@MainActor
func runReplyCapabilityChecks() {
    // MARK: Where a session runs

    let code = "local_0a1b2c3d-0000-4000-8000-000000000001"
    let cowork = "local_c0c0c0c0-0000-4000-8000-000000000002"
    let chat = "1F2E3D4C-0000-4000-8000-0000000000AA"

    check(SessionSource.of(termProgram: "claude-desktop", tty: nil, terminal: nil, desktopSessionId: code) == .desktopCode(sessionId: code),
          "capability: CLAUDE_CODE_ENTRYPOINT=claude-desktop is Claude Desktop's Code tab")
    check(SessionSource.of(termProgram: "claude-desktop", tty: "ttys004", terminal: TerminalInfo(tmuxPane: "%1"), desktopSessionId: nil)
          == .desktopCode(sessionId: nil),
          "capability: Desktop wins over terminal facts inherited from whatever launched the app")
    check(SessionSource.of(termProgram: "Apple_Terminal", tty: "ttys004", terminal: nil) == .terminal, "capability: Terminal.app is a terminal")
    check(SessionSource.of(termProgram: "tmux", tty: "ttys004", terminal: TerminalInfo(tmux: "/tmp/t,1,0", tmuxPane: "%3")) == .terminal,
          "capability: tmux is a terminal")
    check(SessionSource.of(termProgram: "vscode", tty: "ttys004", terminal: nil) == .vscode, "capability: VS Code is VS Code")
    check(SessionSource.of(termProgram: nil, tty: nil, terminal: nil) == .unknown
          && SessionSource.of(termProgram: "", tty: "", terminal: TerminalInfo()) == .unknown,
          "capability: nothing known (empty values count as missing) is unknown")
    check(SessionSource.of(termProgram: nil, tty: nil, terminal: nil, isBackgroundJob: true) == .backgroundJob,
          "capability: a `claude --bg` job is a background job")

    // MARK: What the island offers for each

    func capability(_ source: SessionSource) -> ReplyCapability { .of(source) }
    check(capability(.desktopCode(sessionId: code)) == .openInClaude(URL(string: "claude://code/continue?session=\(code)")!),
          "capability: Desktop Code session opens in Claude, no reply")
    check(capability(.cowork(id: cowork)) == .openInClaude(URL(string: "claude://claude.ai/cowork/\(cowork)")!),
          "capability: Cowork session opens in Claude, no reply")
    check(capability(.desktopChat(id: chat)) == .openInClaude(URL(string: "claude://claude.ai/chat/\(chat.lowercased())")!),
          "capability: Desktop chat opens in Claude, no reply")
    check(capability(.desktopCode(sessionId: nil)) == .openInClaude(nil),
          "capability: a Desktop session whose id isn't known yet still gets no reply, just the app")
    check(capability(.terminal) == .reply, "capability: Terminal.app / tmux sessions keep the reply field")
    check(capability(.vscode) == .reply, "capability: VS Code sessions keep the reply field")
    check(capability(.backgroundJob) == .reply, "capability: background jobs keep their reply through the waiting hook")
    check(capability(.unknown) == .none, "capability: an unknown host gets no reply field and no Claude link")
    for source in [SessionSource.desktopCode(sessionId: code), .cowork(id: cowork), .desktopChat(id: chat)] {
        check(source.isClaudeDesktop && !capability(source).offersReply && capability(source).opensInClaude,
              "capability: \(source) offers no reply UI, only Open in Claude")
    }

    // MARK: Deep links

    check(SessionSource.desktopCode(sessionId: "local_x; rm").claudeURL == nil
          && SessionSource.cowork(id: "../../etc").claudeURL == nil
          && SessionSource.desktopChat(id: "not-a-uuid").claudeURL == nil,
          "deep link: an id in the wrong shape builds no link")
    check(SessionSource.terminal.claudeURL == nil && SessionSource.vscode.claudeURL == nil, "deep link: none for terminals")
    check(DesktopSession(id: cowork, source: .cowork).openURL == SessionSource.cowork(id: cowork).claudeURL
          && DesktopSession(id: code, source: .code).openURL == SessionSource.desktopCode(sessionId: code).claudeURL,
          "deep link: Desktop records open by the same links")

    // MARK: The store and the session model

    func hook(_ id: String, term: String?, event: String = "Stop", message: String? = "Done.", awaitReply: Bool = false) -> HookEnvelope {
        var payload: [String: Any] = ["session_id": id, "cwd": "/tmp/\(id)", "hook_event_name": event]
        if let message { payload["last_assistant_message"] = message }
        var outer: [String: Any] = ["source": "claude", "payload": payload]
        if let term { outer["term_program"] = term }
        if awaitReply { outer["await_reply"] = true; outer["hook_pid"] = getpid() }
        return try! HookEnvelope.decode(try! JSONSerialization.data(withJSONObject: outer))
    }
    let store = SessionStore()
    var typed: [String] = []
    store.onDeliverReply = { s, _, _ in typed.append(s.id) }
    for (id, term) in [("desk", "claude-desktop"), ("term", "Apple_Terminal")] {
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        store.apply(hook(id, term: term))
        store.apply(hook(id, term: term, awaitReply: true), reply: .awaitReply(HookConnection(fd: fds[0])))
    }
    let desk = store.sessions["desk"], term = store.sessions["term"]
    check(desk?.replyCapability.opensInClaude == true && desk?.takesReplyNow == false,
          "model: a Desktop session with its Stop hook waiting still has no reply UI")
    check(desk?.opensDetail == true, "model: it still opens to show Claude's message, with Open in Claude")
    check(term?.replyCapability == .reply && term?.takesReplyNow == true, "model: a terminal session takes a reply")
    store.reply(sessionId: "desk", text: "ship it")
    check(typed.isEmpty && store.sessions["desk"]?.queuedReply == nil && store.sessions["desk"]?.status != .working,
          "store: a reply to a Desktop session is refused before anything is typed or copied")
    store.reply(sessionId: "term", text: "ship it")
    check(typed == ["term"], "store: a reply to a terminal session goes out")
    store.apply(hook("desk", term: "claude-desktop", event: "UserPromptSubmit", message: nil))
    store.reply(sessionId: "desk", text: "later")
    check(store.sessions["desk"]?.queuedReply == nil, "store: nothing is queued for a busy Desktop session either")
    store.onDeliverReply = nil

    // Allow/Deny goes back as the PermissionRequest hook's JSON, which Claude Code honours in
    // Desktop's Code sessions too: the island keeps answering those itself.
    var pfds: [Int32] = [0, 0]
    socketpair(AF_UNIX, SOCK_STREAM, 0, &pfds)
    let ask = try! HookEnvelope.decode(try! JSONSerialization.data(withJSONObject: [
        "source": "claude", "term_program": "claude-desktop",
        "payload": ["session_id": "deskperm", "cwd": "/tmp/deskperm", "hook_event_name": "PermissionRequest",
                    "tool_name": "Bash", "tool_input": ["command": "npm test"]],
    ]))
    store.apply(ask, reply: .permission(PermissionResponder(connection: HookConnection(fd: pfds[0]), suggestions: [])))
    check(store.pendingDecisions.contains { $0.id == "deskperm" && $0.awaitingDecision },
          "permission: a Desktop session's prompt is still answered in the island, through the hook")
}
