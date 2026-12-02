import AppKit
import IslandCore

/// Hidden: `MacIsland --deliver-reply <session-id> <text>` delivers a reply to a running Claude
/// Code session the way the island does, with no window, and prints how it went. For checking
/// delivery end to end; exits 0 only when the reply was typed into the session.
@MainActor
enum ReplyCLI {
    static func run(sessionId: String, text: String) -> Never {
        guard let record = ClaudeSessionRegistry.all().first(where: { $0.sessionId == sessionId && kill($0.pid, 0) == 0 }) else {
            FileHandle.standardError.write(Data("no running Claude Code process has session \(sessionId)\n".utf8))
            exit(2)
        }
        var session = AgentSession(id: sessionId, startedAt: .now, lastEventAt: .now)
        session.pid = record.pid
        let target = ReplySender.Target(session)
        print("pid \(record.pid) term=\(target.termProgram ?? "-") tty=\(target.tty ?? "-") tmux pane=\(target.terminal?.tmuxPane ?? "-")")
        print("method \(ReplySender.method(for: target, hookWaiting: false))")
        ReplySender.deliver(text, to: session, hookWaiting: false) { outcome in
            print("outcome \(outcome)")
            exit(outcome == .typed ? 0 : 1)
        }
        RunLoop.main.run()
        exit(1)
    }
}
