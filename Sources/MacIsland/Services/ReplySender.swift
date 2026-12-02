import AppKit
import ApplicationServices
import IslandCore
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "reply")

/// Types a reply typed in the island into the session's terminal, so Claude Code receives it as
/// the user's own prompt. See ReplyDelivery.swift for why, and for the pure parts.
@MainActor
enum ReplySender {
    enum Outcome: Equatable {
        /// Typed into the session and submitted.
        case typed
        /// Handed to Claude through the waiting Stop hook, labelled as hook output.
        case note
        /// Not delivered: the text is on the clipboard. `needsAccessibility` when that's what
        /// stood in the way.
        case clipboard(needsAccessibility: Bool)
    }

    /// What the island knows about where a session runs, filled in from its process when the
    /// hook didn't say.
    struct Target {
        var termProgram: String?
        var tty: String?
        var terminal: TerminalInfo?
        var desktopSessionId: String?
        var pid: Int32?
        var owningApp: NSRunningApplication?

        @MainActor init(_ session: AgentSession) {
            pid = session.pid
            let env = session.pid.flatMap(ProcessEnvironment.variables)
            termProgram = session.termProgram ?? env?["TERM_PROGRAM"].flatMap { $0.isEmpty ? nil : $0 }
            tty = session.tty ?? session.pid.flatMap(TerminalFocuser.ttyName)
            terminal = session.terminal ?? env.flatMap(ProcessEnvironment.terminalInfo)
            desktopSessionId = session.desktopSessionId
            owningApp = session.pid.flatMap(TerminalFocuser.owningApp)
        }
    }

    static var canPaste: Bool { AXIsProcessTrusted() }

    /// The app a session's replies are pasted into, for the Accessibility banner.
    static func appName(for session: AgentSession) -> String {
        if session.termProgram == "claude-desktop" { return "Claude Desktop" }
        return session.pid.flatMap(TerminalFocuser.owningApp)?.localizedName ?? "this terminal"
    }

    static func method(for target: Target, hookWaiting: Bool) -> ReplyMethod {
        ReplyRouting.method(termProgram: target.termProgram, tty: target.tty, terminal: target.terminal,
                            desktopSessionId: target.desktopSessionId, hasWindow: target.owningApp != nil,
                            canPaste: canPaste, hookWaiting: hookWaiting)
    }

    /// Delivers `text` and reports how. Only `.typed` means Claude got it as the user's prompt.
    static func deliver(_ text: String, to session: AgentSession, hookWaiting: Bool,
                        completion: @escaping @MainActor (Outcome) -> Void) {
        let target = Target(session)
        let method = method(for: target, hookWaiting: hookWaiting)
        log.info("reply via \(String(describing: method), privacy: .public) term=\(target.termProgram ?? "-", privacy: .public)")
        let fallBack: @MainActor () -> Void = {
            let hasWindow = target.owningApp != nil
            if ReplyRouting.fallback(hookWaiting: hookWaiting, hasWindow: hasWindow) == .hookNote {
                completion(.note)
                return
            }
            copy(text)
            completion(.clipboard(needsAccessibility: ReplyRouting.needsAccessibility(
                termProgram: target.termProgram, tty: target.tty, terminal: target.terminal,
                hasWindow: hasWindow, canPaste: canPaste)))
        }
        run(method, text: text, target: target) { ok in
            log.info("reply \(ok ? "typed" : "not typed", privacy: .public)")
            if ok { completion(.typed) } else { fallBack() }
        }
    }

    /// One delivery attempt; `done(false)` when it couldn't be made.
    private static func run(_ method: ReplyMethod, text: String, target: Target, done: @escaping @MainActor (Bool) -> Void) {
        switch method {
        case let .tmux(socket, pane):
            guard let tmux = executable(["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux", "/run/current-system/sw/bin/tmux"]) else { return done(false) }
            let commands = ReplyCommands.tmux(socket: socket, pane: pane, text: text)
            background(done) {
                // The pane must exist on that server, or the text would land somewhere else.
                guard execute(tmux, ReplyCommand((socket.map { ["-S", $0] } ?? []) + ["display-message", "-p", "-t", pane, "#{pane_id}"])) else { return false }
                for command in commands.paste { guard execute(tmux, command) else { return false } }
                usleep(250_000)
                return execute(tmux, commands.submit)
            }
        case let .kitty(listenOn, windowId):
            guard let kitty = executable(["/Applications/kitty.app/Contents/MacOS/kitty", "/opt/homebrew/bin/kitty", "/usr/local/bin/kitty"]) else { return done(false) }
            let commands = ReplyCommands.kitty(listenOn: listenOn, windowId: windowId, text: text)
            background(done) {
                guard execute(kitty, commands.paste) else { return false }
                usleep(250_000)
                return execute(kitty, commands.submit)
            }
        case let .wezterm(socket, pane):
            guard let wezterm = executable(["/Applications/WezTerm.app/Contents/MacOS/wezterm", "/opt/homebrew/bin/wezterm", "/usr/local/bin/wezterm"]) else { return done(false) }
            let commands = ReplyCommands.wezterm(socket: socket, pane: pane, text: text)
            let env = ReplyCommands.weztermEnvironment(socket: socket)
            background(done) {
                guard execute(wezterm, commands.paste, environment: env) else { return false }
                usleep(250_000)
                return execute(wezterm, commands.submit, environment: env)
            }
        case .iTerm, .terminalApp:
            guard let arguments = ReplyCommands.appleScriptArguments(for: method, text: text) else { return done(false) }
            background(done) { execute(URL(fileURLWithPath: "/usr/bin/osascript"), ReplyCommand(arguments), timeout: 60) }
        case .vscode:
            guard let pid = target.pid else { return done(false) }
            VSCodeTerminals.send(text, pids: TerminalFocuser.ancestry(of: pid)) { ok in
                if ok || !canPaste || target.owningApp == nil { return done(ok) }
                // No extension in that window: paste into it instead.
                paste(text, into: target, desktop: false, done: done)
            }
        case let .paste(host):
            if case .claudeDesktop = host { return paste(text, into: target, desktop: true, done: done) }
            paste(text, into: target, desktop: false, done: done)
        case .hookNote, .clipboard:
            done(false)
        }
    }

    // MARK: Pasting (Accessibility)

    /// Raises the session's window, pastes the reply there with ⌘V (the terminal brackets it, so
    /// newlines don't submit) and presses Return once. Only when the app the session runs in is
    /// in front afterwards, so keystrokes never land in some other window.
    private static func paste(_ text: String, into target: Target, desktop: Bool, done: @escaping @MainActor (Bool) -> Void) {
        guard canPaste else { return done(false) }
        let expected: String?
        if desktop {
            expected = "com.anthropic.claudefordesktop"
            if let id = target.desktopSessionId, id.range(of: "^local_[0-9A-Za-z-]{8,64}$", options: .regularExpression) != nil,
               let url = URL(string: "claude://code/continue?session=\(id)") {
                NSWorkspace.shared.open(url)
            } else {
                return done(false)
            }
        } else {
            guard let app = target.owningApp else { return done(false) }
            expected = app.bundleIdentifier
            var session = AgentSession(id: "reply", startedAt: .now, lastEventAt: .now)
            session.pid = target.pid
            session.tty = target.tty
            session.termProgram = target.termProgram
            TerminalFocuser.focus(session)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (desktop ? 1.2 : 0.6)) {
            MainActor.assumeIsolated {
                guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == expected else {
                    log.error("the session's window didn't come to the front; not typing")
                    return done(false)
                }
                let saved = savePasteboard()
                copy(ReplyText.normalized(text))
                key(9, flags: .maskCommand) // V
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    MainActor.assumeIsolated {
                        key(36) // Return
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            MainActor.assumeIsolated {
                                restorePasteboard(saved)
                                done(true)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func savePasteboard() -> [NSPasteboardItem] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    private static func restorePasteboard(_ items: [NSPasteboardItem]) {
        guard !items.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items)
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

    /// Runs one command with no shell; true when it exits 0 within the timeout.
    nonisolated static func execute(_ url: URL, _ command: ReplyCommand, environment: [String: String] = [:], timeout: TimeInterval = 5) -> Bool {
        let process = Process()
        process.executableURL = url
        process.arguments = command.arguments
        var env = ProcessInfo.processInfo.environment
        env.merge(environment) { _, new in new }
        process.environment = env
        let input = Pipe()
        process.standardInput = command.stdin == nil ? FileHandle.nullDevice : input
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do { try process.run() } catch { return false }
        if let stdin = command.stdin {
            input.fileHandleForWriting.write(Data(stdin.utf8))
            try? input.fileHandleForWriting.close()
        }
        let deadline = Date.now.addingTimeInterval(timeout)
        while process.isRunning && Date.now < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return false }
        if process.terminationStatus != 0 {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            log.error("\(url.lastPathComponent, privacy: .public) \(command.arguments.first ?? "", privacy: .public) failed: \(message, privacy: .private)")
        }
        return process.terminationStatus == 0
    }
}
