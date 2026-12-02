import AppKit
import IslandCore

/// Hidden: `MacIsland --deliver-reply <session-id> <text>` delivers a reply to a running Claude
/// Code session the way the island does, with no window, and prints how it went. For checking
/// delivery end to end; exits 0 only when the reply was typed into the session. Never touches the
/// clipboard. `--tmux-pane %N` points it at another pane, as stale hook info would, to check that
/// a pane not running this Claude is refused.
@MainActor
enum ReplyCLI {
    static func run(sessionId: String, text: String, tmuxPane: String? = nil) -> Never {
        guard let record = ClaudeSessionRegistry.all().first(where: { $0.sessionId == sessionId && kill($0.pid, 0) == 0 }) else {
            FileHandle.standardError.write(Data("no running Claude Code process has session \(sessionId)\n".utf8))
            exit(2)
        }
        var session = AgentSession(id: sessionId, startedAt: .now, lastEventAt: .now)
        session.pid = record.pid
        if let tmuxPane {
            var terminal = ProcessEnvironment.variables(pid: record.pid).flatMap(ProcessEnvironment.terminalInfo) ?? TerminalInfo()
            terminal.tmuxPane = tmuxPane
            session.terminal = terminal
        }
        let target = ReplySender.Target(session)
        print("pid \(record.pid) term=\(target.termProgram ?? "-") tty=\(target.tty ?? "-") tmux pane=\(target.terminal?.tmuxPane ?? "-")")
        print("method \(ReplySender.method(for: target, hookWaiting: false))")
        ReplySender.deliver(text, to: session, hookWaiting: false, useClipboard: false) { outcome in
            print("outcome \(outcome)")
            exit(outcome == .typed ? 0 : 1)
        }
        RunLoop.main.run()
        exit(1)
    }
}
