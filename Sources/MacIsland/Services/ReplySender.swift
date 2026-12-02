import AppKit
import IslandCore
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "reply")

/// Types a reply typed in the island into the session's terminal, so Claude Code receives it as
/// the user's own prompt. See ReplyDelivery.swift for why, and for the pure parts.
/// It types only after checking, right before, that the target is Claude's terminal and Claude
/// is in its foreground; anything it can't check goes to the clipboard instead.
@MainActor
enum ReplySender {
    enum Outcome: Equatable {
        /// Typed into the session and submitted.
        case typed
        /// Handed to Claude through the waiting Stop hook, labelled as hook output.
        case note
        /// Not delivered: the text is on the clipboard (unless the caller asked not to touch it).
        case clipboard
    }

    /// What the island knows about where a session runs, filled in from its process when the
    /// hook didn't say.
    struct Target {
        var termProgram: String?
        var tty: String?
        var terminal: TerminalInfo?
        var pid: Int32?
        var hasWindow: Bool

        @MainActor init(_ session: AgentSession) {
            pid = session.pid
            let env = session.pid.flatMap(ProcessEnvironment.variables)
            termProgram = session.termProgram ?? env?["TERM_PROGRAM"].flatMap { $0.isEmpty ? nil : $0 }
            // The kernel's word over the hook's: typing goes by Claude's real tty.
            tty = session.pid.flatMap(TerminalFocuser.ttyName) ?? session.tty
            terminal = session.terminal ?? env.flatMap(ProcessEnvironment.terminalInfo)
            hasWindow = session.pid.flatMap(TerminalFocuser.owningApp) != nil
        }
    }

    static func method(for target: Target, hookWaiting: Bool) -> ReplyMethod {
        ReplyRouting.method(termProgram: target.termProgram, tty: target.tty, terminal: target.terminal,
                            kittyAddress: target.terminal?.kittyListenOn.flatMap { ReplyRouting.safeKittyAddress($0) },
                            hasWindow: target.hasWindow, hookWaiting: hookWaiting)
    }

    /// Delivers `text` and reports how. Only `.typed` means Claude got it as the user's prompt.
    static func deliver(_ text: String, to session: AgentSession, hookWaiting: Bool, useClipboard: Bool = true,
                        completion: @escaping @MainActor (Outcome) -> Void) {
        let target = Target(session)
        let method = method(for: target, hookWaiting: hookWaiting)
        log.info("reply via \(String(describing: method), privacy: .public) term=\(target.termProgram ?? "-", privacy: .public)")
        run(method, text: text, target: target) { ok in
            log.info("reply \(ok ? "typed" : "not typed", privacy: .public)")
            if ok { return completion(.typed) }
            if ReplyRouting.fallback(hookWaiting: hookWaiting, hasWindow: target.hasWindow) == .hookNote {
                return completion(.note)
            }
            if useClipboard { copy(text) }
            completion(.clipboard)
        }
    }

    /// Checks the target is Claude's terminal with Claude in front: kernel facts about Claude's
    /// process plus what the terminal reports about the target.
    nonisolated static func verified(pid: Int32, targetTty: String? = nil, targetForegroundPids: [Int32]? = nil) -> Bool {
        guard var facts = ProcessTerminal.facts(pid: pid) else { return false }
        facts.targetTty = targetTty
        facts.targetForegroundPids = targetForegroundPids
        let ok = ReplyVerification.targetIsClaude(facts, claudePid: pid)
        if !ok { log.error("target isn't Claude in the foreground; not typing (tty \(facts.claudeTty ?? "-", privacy: .public), target \(targetTty ?? "-", privacy: .public))") }
        return ok
    }

    /// One delivery attempt; `done(false)` when it couldn't be made or the target wasn't verified.
    private static func run(_ method: ReplyMethod, text: String, target: Target, done: @escaping @MainActor (Bool) -> Void) {
        guard let pid = target.pid else { return done(false) }
        switch method {
        case let .tmux(socket, pane):
            if let socket, ReplyRouting.socketOwner(socket).map({ $0.isSocket && $0.uid == getuid() }) != true { return done(false) }
            guard let tmux = executable(["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux", "/run/current-system/sw/bin/tmux"]) else { return done(false) }
            let commands = ReplyCommands.tmux(socket: socket, pane: pane, text: text)
            background(done) {
                // The pane must be Claude's terminal, with Claude in front, or the text would
                // land in someone else's prompt or a shell.
                guard let paneTty = output(tmux, ReplyCommands.tmuxPaneTty(socket: socket, pane: pane)),
                      verified(pid: pid, targetTty: paneTty) else { return false }
                for command in commands.paste { guard execute(tmux, command) else { return false } }
                usleep(250_000)
                guard verified(pid: pid, targetTty: paneTty) else { return false }
                return execute(tmux, commands.submit)
            }
        case let .kitty(listenOn, windowId):
            guard let kitty = executable(["/Applications/kitty.app/Contents/MacOS/kitty", "/opt/homebrew/bin/kitty", "/usr/local/bin/kitty"]) else { return done(false) }
            let commands = ReplyCommands.kitty(listenOn: listenOn, windowId: windowId, text: text)
            background(done) {
                // That kitty must list Claude among the window's foreground processes: the
                // address is the kitty running Claude, and Claude is in front there.
                guard let list = outputData(kitty, ReplyCommands.kittyList(listenOn: listenOn)),
                      let pids = ReplyVerification.kittyForegroundPids(list, windowId: windowId),
                      verified(pid: pid, targetForegroundPids: pids) else { return false }
                guard execute(kitty, commands.paste) else { return false }
                usleep(250_000)
                return execute(kitty, commands.submit)
            }
        case let .wezterm(socket, pane):
            if let socket, ReplyRouting.socketOwner(socket).map({ $0.isSocket && $0.uid == getuid() }) != true { return done(false) }
            guard let wezterm = executable(["/Applications/WezTerm.app/Contents/MacOS/wezterm", "/opt/homebrew/bin/wezterm", "/usr/local/bin/wezterm"]) else { return done(false) }
            let commands = ReplyCommands.wezterm(socket: socket, pane: pane, text: text)
            let env = ReplyCommands.weztermEnvironment(socket: socket)
            background(done) {
                guard let list = outputData(wezterm, ReplyCommands.weztermList(), environment: env),
                      let paneTty = ReplyVerification.weztermPaneTty(list, paneId: pane),
                      verified(pid: pid, targetTty: paneTty) else { return false }
                guard execute(wezterm, commands.paste, environment: env) else { return false }
                usleep(250_000)
                return execute(wezterm, commands.submit, environment: env)
            }
        case let .iTerm(tty), let .terminalApp(tty):
            // The script types only into the tab or session with this tty (Claude's, from the
            // kernel); Terminal.app's also refuses a tab at its shell prompt.
            guard let arguments = ReplyCommands.appleScriptArguments(for: method, text: text) else { return done(false) }
            background(done) {
                guard verified(pid: pid, targetTty: tty) else { return false }
                return execute(URL(fileURLWithPath: "/usr/bin/osascript"), ReplyCommand(arguments), timeout: 60)
            }
        case .vscode:
            // The extension types into the integrated terminal whose shell is one of Claude's
            // parents, i.e. Claude's own tty.
            guard let tty = target.tty, verified(pid: pid, targetTty: tty) else { return done(false) }
            VSCodeTerminals.send(text, pids: TerminalFocuser.ancestry(of: pid), done: done)
        case .hookNote, .clipboard:
            done(false)
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Processes

    private static func executable(_ candidates: [String]) -> URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    private static func background(_ done: @escaping @MainActor (Bool) -> Void, _ work: @escaping @Sendable () -> Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = work()
            Task { @MainActor in done(ok) }
        }
    }

    nonisolated static func output(_ url: URL, _ command: ReplyCommand, environment: [String: String] = [:]) -> String? {
        outputData(url, command, environment: environment).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Runs one command with no shell; its stdout when it exits 0 within the timeout.
    nonisolated static func outputData(_ url: URL, _ command: ReplyCommand, environment: [String: String] = [:], timeout: TimeInterval = 5) -> Data? {
        let process = Process()
        process.executableURL = url
        process.arguments = command.arguments
        var env = ProcessInfo.processInfo.environment
        env.merge(environment) { _, new in new }
        process.environment = env
        let input = Pipe(), out = Pipe(), errors = Pipe()
        process.standardInput = command.stdin == nil ? FileHandle.nullDevice : input
        process.standardOutput = out
        process.standardError = errors
        do { try process.run() } catch { return nil }
        if let stdin = command.stdin {
            input.fileHandleForWriting.write(Data(stdin.utf8))
            try? input.fileHandleForWriting.close()
        }
        // Read while it runs, so a large listing can't fill the pipe and stall it.
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let reader = DispatchGroup()
        reader.enter()
        DispatchQueue.global().async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            reader.leave()
        }
        let deadline = Date.now.addingTimeInterval(timeout)
        while process.isRunning && Date.now < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return nil }
        _ = reader.wait(timeout: .now() + 2)
        if process.terminationStatus != 0 {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            log.error("\(url.lastPathComponent, privacy: .public) \(command.arguments.first ?? "", privacy: .public) failed: \(message, privacy: .private)")
            return nil
        }
        return box.data
    }

    nonisolated static func execute(_ url: URL, _ command: ReplyCommand, environment: [String: String] = [:], timeout: TimeInterval = 5) -> Bool {
        outputData(url, command, environment: environment, timeout: timeout) != nil
    }
}
