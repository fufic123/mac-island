import AppKit
import IslandCore
import SwiftUI
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "input")
private let jobsLog = Logger(subsystem: "com.fufic123.macisland", category: "jobs")

/// Owns the panel, keeps it pinned over the notch, expands it on hover and peeks on events.
@MainActor
final class IslandController {
    private let store: SessionStore
    let model: IslandModel
    /// Made-up sessions and jobs instead of real ones (`--demo`); nil normally.
    private let demo: DemoMode?
    private var demoTimers: [Timer] = []
    private var pruneTimer: Timer?
    private var interruptTimer: Timer?
    /// The next update check (see IslandController+Update).
    var updateTimer: Timer?
    /// Set after an action closed the island under the cursor; cleared when the cursor leaves.
    private var holdClosedUntilExit = false
    /// Opening a session from a long list shrinks the island out from under the cursor. Until the
    /// cursor leaves the area the island had when it was clicked (or comes back onto it), stay open.
    private var holdOpenRect: NSRect?
    private var lastHoverRect: NSRect?
    private var lastSelectedSessionId: String?
    /// Where the cursor was at the last hover update: only a cursor that actually moved can
    /// leave the island.
    private var lastMouse: NSPoint?
    /// The trackpad swipe in progress (see IslandController+Swipe).
    var swipe = PageSwipe(threshold: IslandController.swipeThreshold)
    /// When the fingers last moved the pages.
    var swipeMovedAt: Date = .distantPast
    /// The pages are following the fingers right now. A gesture that never reported its end
    /// stops counting half a second after its last event.
    var isSwiping: Bool { model.isPageDragging && Date.now.timeIntervalSince(swipeMovedAt) < 0.5 }
    private var panel: IslandPanel?
    private var hosting: NSView?
    private var geometry: NotchGeometry?
    private var monitors: [Any] = []
    private var expandWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?
    private var peekWork: DispatchWorkItem?
    private var hookServer: HookServer?
    private var hoverTracker: HoverTracker?
    private var stickySpace: StickySpace?
    /// The cursor was last set by the island (it was over it).
    private var ownsCursor = false

    /// Extra slack around the collapsed island so it's easy to hit with the cursor.
    private let hoverSlop: CGFloat = 8
    /// Brief dwell before expanding, so passing through the menu bar doesn't open it.
    private let expandDelay: TimeInterval = 0.12
    private let collapseDelay: TimeInterval = 0.15

    init() {
        if DemoMode.isOn {
            let demo = DemoMode()
            self.demo = demo
            store = DemoData.treeStore()
            model = IslandModel(store: store, jobs: demo.jobs)
        } else {
            demo = nil
            store = SessionStore()
            model = IslandModel(store: store)
        }
    }

    func show() {
        let panel = IslandPanel(contentRect: .zero)
        IslandCursor.allowInBackground()
        let store = store
        let hosting = IslandHostingView(rootView: IslandView(
            model: model,
            onFocus: { [weak self] in
                store.markSeen(sessionId: $0.id)
                // Demo sessions have no terminal.
                if self?.demo == nil { self?.jump(to: $0) }
                self?.dismissAfterAction()
            },
            onDecide: { store.decide(sessionId: $0, requestId: $1, decision: $2) },
            onReply: { [weak self] in self?.sendReply(sessionId: $0, text: $1) },
            onOnboarding: { [weak self] in self?.handleOnboarding($0) }
        ))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        hoverTracker = HoverTracker(view: hosting) { [weak self] in self?.updateHover() }
        store.onSignal = { [weak self] in self?.showPeek(Peek($0)) }
        model.openURL = { [weak self] url in
            // Demo links lead nowhere real: don't open them.
            if self?.demo == nil, !NSWorkspace.shared.open(url) {
                self?.cantOpen(url.scheme == "claude" ? "Claude Desktop" : url.host() ?? url.absoluteString, "no app opened \(url.scheme ?? "?"):// link")
            }
            self?.dismissAfterAction()
        }
        model.cantOpen = { [weak self] in
            self?.cantOpen($0, $1)
            self?.dismissAfterAction()
        }
        model.openJob = { [weak self] in self?.openJob($0) }
        model.openTarget = { [weak self] in self?.open($0) }
        model.jobs.onReport = { [weak self] in self?.openReport($0) }

        layout()
        panel.orderFrontRegardless()
        let space = StickySpace()
        space.add(panel)
        stickySpace = space

        // Clicking elsewhere takes keyboard focus from the reply field; let the island close again.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.isComposing = false
                self?.updateHover()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        startMouseTracking()
        startClickTracking()
        watchSize()
        if let demo {
            startDemo(demo)
        } else {
            startHookServer()
            startOnboarding()
            startUpdateChecks()
        }
        startSwipeTracking()
    }

    /// Demo mode keeps time and hover current and lets the made-up runs come and go; it reads
    /// and writes nothing real.
    private func startDemo(_ demo: DemoMode) {
        let model = model
        demo.onChange = { model.clock = .now }
        demo.start()
        demoTimers = [
            Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
                MainActor.assumeIsolated { model.clock = .now }
            },
            // The island can grow or shrink under a cursor that isn't moving.
            Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
                MainActor.assumeIsolated { [weak self] in self?.updateHover() }
            },
        ]
        NSLog("MacIsland: demo mode, showing made-up sessions and jobs")
    }

    static let sessionsFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MacIsland/sessions.json")

    /// Which finished jobs have been read, so the jobs badge doesn't blink again after a restart.
    static let jobsSeenFile = sessionsFile.deletingLastPathComponent().appendingPathComponent("jobs-seen.json")

    /// Claude Code crons the hook reported for projects the app can't read itself.
    static let reportedCronsFile = sessionsFile.deletingLastPathComponent().appendingPathComponent("reported-crons.json")

    private func startHookServer() {
        let store = store
        store.restore(from: Self.sessionsFile)
        store.desktopIdleLimit = Preferences.shared.desktopIdleLimit.interval
        model.jobs.restore(from: Self.jobsSeenFile)
        model.jobs.restoreReportedCrons(from: Self.reportedCronsFile)
        let jobs = model.jobs
        let server = HookServer { envelope, reply in
            Task { @MainActor in
                store.apply(envelope, reply: reply)
                if let report = envelope.scheduledTasks { jobs.report(report) }
            }
        }
        let model = model
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in
                store.prune()
                model.clock = .now
                self?.checkHooks()
            }
        }
        interruptTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in
                // Mid-swipe the frames go to the pages following the fingers; the next tick is
                // 1.5 s away and catches up.
                guard self?.isSwiping != true else { return }
                // Everything that reads files does it off the main thread and folds the result in
                // after: a blocking read here stalled the island for a tenth of a second.
                store.checkInterruptsInBackground()
                store.releaseDeadReplyWaiters()
                store.refreshCosts()
                store.discoverSubagentsInBackground()
                if Preferences.shared.discoverSessions { store.discoverSessions() }
                let prefs = Preferences.shared
                let desktopLimit = prefs.desktopIdleLimit.interval
                if store.desktopIdleLimit != desktopLimit { store.desktopIdleLimit = desktopLimit }
                model.jobs.refresh(backgroundJobs: prefs.trackJobs, scheduled: prefs.scheduledSources, cowork: prefs.trackCowork,
                                   chats: prefs.trackChats)
                store.save(to: Self.sessionsFile)
                model.jobs.save(to: Self.jobsSeenFile)
                // Debug builds: a fault for anything listed twice on a page.
                IslandLists.checkUnique(sessions: store, jobs: model.jobs)
                Task.detached(priority: .utility) {
                    let limits = UsageLimits.load()
                    await MainActor.run { if limits != model.limits { model.limits = limits } }
                }
                self?.noticeFirstSession()
                // The island can grow or shrink under a cursor that isn't moving.
                self?.updateHover()
                // A "Done" peek is moot once its session is busy again.
                if case let .done(sessionId, _, _, _)? = model.peek?.kind,
                   let status = store.sessions[sessionId]?.status, status == .working || status.needsAttention {
                    model.peek = nil
                }
            }
        }
        do {
            try server.start()
            hookServer = server
        } catch {
            NSLog("MacIsland: failed to start hook server: \(error)")
        }
    }

    /// Sizes the window to fit the largest island and centers it on the notch.
    private func layout() {
        guard let panel, let screen = NotchGeometry.preferredScreen() else { return }
        let geometry = NotchGeometry(screen: screen)
        self.geometry = geometry
        model.notchWidth = geometry.notchWidth
        model.notchHeight = geometry.notchHeight

        let size = model.windowSize
        let frame = NSRect(
            x: geometry.screenFrame.midX - size.width / 2,
            y: geometry.screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        panel.setFrame(frame, display: true)
    }

    /// Opens where the session runs. When nothing can be opened, a session whose Claude is gone
    /// leaves the list; one whose Claude still runs somewhere without a window says so.
    private func jump(to session: AgentSession) {
        TerminalFocuser.focus(session) { [weak self] in
            guard let self else { return }
            if !self.store.dropIfUnreachable(sessionId: session.id) {
                log.error("no window for session \(session.id, privacy: .public)")
                self.showPeekAfterAction(Peek(kind: .unreachable(project: session.projectName)))
            }
        }
    }

    /// A click that found nothing to open still answers: logged, and the island says so.
    private func cantOpen(_ what: String, _ why: String) {
        log.error("can't open \(what, privacy: .private): \(why, privacy: .public)")
        guard demo == nil else { return }
        showPeekAfterAction(Peek(kind: .unreachable(project: what)))
    }

    /// A peek from inside a click handler, shown once the handler's dismissAfterAction (which
    /// clears peeks) has run.
    private func showPeekAfterAction(_ peek: Peek) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.showPeek(peek) }
        }
    }

    // MARK: Jobs

    /// A background job opens where it runs: its own session's terminal when the island knows it,
    /// otherwise `claude attach` in a new Terminal window.
    private func openJob(_ job: BackgroundJob) {
        guard demo == nil else { return dismissAfterAction() }
        let failed: @MainActor () -> Void = { [weak self] in self?.cantOpen(job.title, "job \(job.id) couldn't be attached") }
        if let session = job.sessionId.flatMap({ store.sessions[$0] }) {
            store.markSeen(sessionId: session.id)
            TerminalFocuser.focus(session) {
                if !TerminalFocuser.attach(jobId: job.id, onFail: failed) { failed() }
            }
        } else if !TerminalFocuser.attach(jobId: job.id, onFail: failed) {
            failed()
        }
        dismissAfterAction()
    }

    /// A job or run in its app. Demo mode only logs what it would open, so it can be checked.
    private func open(_ target: OpenTarget) {
        let opens = demo == nil
        switch target {
        case let .link(url, precision):
            jobsLog.info("open \(precision.rawValue, privacy: .public) link \(url.absoluteString, privacy: .public)\(opens ? "" : " (demo: not opened)", privacy: .public)")
            if opens, !NSWorkspace.shared.open(url) { cantOpen(precision.rawValue, "no app opened \(url.scheme ?? "?"):// link") }
        case let .session(id):
            guard let session = store.sessions[id] else {
                cantOpen("Session", "session \(id) is no longer open")
                return dismissAfterAction()
            }
            jobsLog.info("open cron's session \(id, privacy: .public)\(opens ? "" : " (demo: not opened)", privacy: .public)")
            if opens {
                store.markSeen(sessionId: id)
                jump(to: session)
            }
        }
        dismissAfterAction()
    }

    /// A job run just finished: open the island on the newest report, unless something more
    /// urgent is on show or the island is already open (the report then stays unread and the
    /// clock blinks).
    private func openReport(_ items: [JobsStore.Item]) {
        guard model.canAutoOpenReport, let runId = ReportOpening.runToOpen(items) else { return }
        expandWork?.cancel()
        expandWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        peekWork?.cancel()
        holdClosedUntilExit = false
        model.autoOpen(runId: runId)
        updateHover()
    }

    /// Clicks: one outside the island closes a report it opened by itself (left unread); one in
    /// the report's body reads it. Scrolling the report reads it too.
    private func startClickTracking() {
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let mouse = NSEvent.mouseLocation
                // A click on the island that another app got: the window was still letting the
                // mouse through. It isn't a click outside; let the next one land.
                if self.isInIsland(mouse) {
                    log.info("click fell through the island at \(mouse.debugDescription, privacy: .public)")
                    self.updateClickThrough(mouse)
                    return
                }
                guard self.model.showsAutoOpenedRun else { return }
                self.model.isExpanded = false
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .scrollWheel], handler: { [weak self] event in
            let isScroll = event.type == .scrollWheel
            // Scrolling deltas only exist on scroll events: asking a mouse-down for them throws,
            // and AppKit then drops the click (no click in the island ever landed).
            let vertical = isScroll && abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
            let window = event.windowNumber
            MainActor.assumeIsolated {
                guard let self else { return }
                // Every scroll event of a swipe passes here: nothing to do unless a report is out.
                if isScroll, !self.model.showsAutoOpenedRun { return }
                let mouse = NSEvent.mouseLocation
                if !isScroll {
                    let ignores = self.panel?.ignoresMouseEvents ?? true
                    log.info("mouseDown in app at \(mouse.debugDescription, privacy: .public) window=\(window) inIsland=\(self.isInIsland(mouse)) ignoresMouse=\(ignores)")
                }
                if !isScroll { self.closeRemoveButton(clickedAt: mouse) }
                guard self.model.showsAutoOpenedRun else { return }
                if isScroll ? vertical : self.isInReportBody(mouse) {
                    log.info("auto-opened report engaged by \(isScroll ? "scroll" : "click", privacy: .public)")
                    self.model.engageAutoOpenedRun()
                } else if !isScroll, !self.isInIsland(mouse) {
                    log.info("click outside closes the auto-opened report")
                    self.model.isExpanded = false
                }
            }
            return event
        }) {
            monitors.append(local)
        }
    }

    /// A row slid open on Remove closes on a click anywhere but that row (the row handles its own
    /// clicks: Remove removes, ✕ and the rest close it). Scrolling closes it too (see handleScroll).
    private func closeRemoveButton(clickedAt mouse: NSPoint) {
        guard let id = model.removingSessionId else { return }
        if let point = viewPoint(mouse), model.rowFrames[id]?.contains(point) == true { return }
        model.removingSessionId = nil
    }

    /// The island grows and shrinks without the cursor moving (a report opening by itself, a
    /// page loading): what the mouse lands on must follow at once, not at the next move.
    private func watchSize() {
        withObservationTracking { _ = model.currentSize } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.updateClickThrough(NSEvent.mouseLocation)
                    self.updateCursor(NSEvent.mouseLocation)
                    self.watchSize()
                }
            }
        }
    }

    /// The point (screen coordinates) in the open island, top-left origin; nil outside it.
    private func islandPoint(_ mouse: NSPoint) -> CGPoint? {
        guard let geometry else { return nil }
        let size = model.currentSize
        let x = mouse.x - (geometry.screenFrame.midX - size.width / 2)
        let y = geometry.screenFrame.maxY - mouse.y
        guard x >= 0, x <= size.width, y >= 0, y <= size.height else { return nil }
        return CGPoint(x: x, y: y)
    }

    private func isInIsland(_ mouse: NSPoint) -> Bool { islandPoint(mouse) != nil }

    /// Below the header (back, open and close buttons), where the response is.
    private func isInReportBody(_ mouse: NSPoint) -> Bool {
        guard let point = islandPoint(mouse) else { return false }
        return point.y > model.notchHeight
    }

    // MARK: Reply

    private func sendReply(sessionId: String, text: String) {
        store.reply(sessionId: sessionId, text: text)
        model.selectedSessionId = nil
        model.isComposing = false
        // Hand the keyboard back to whatever app was in front: a window that orders out loses key.
        if let panel, panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
            stickySpace?.add(panel)
        }
    }

    /// Folds the island and keeps it shut until the cursor leaves.
    func collapseUnderCursor() {
        dismissAfterAction()
    }

    /// After jumping to a terminal the island folds away and stays shut until the cursor leaves it.
    private func dismissAfterAction() {
        expandWork?.cancel()
        expandWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        peekWork?.cancel()
        model.peek = nil
        model.isComposing = false
        model.isExpanded = false
        model.selectedSessionId = nil
        holdClosedUntilExit = true
    }

    // MARK: Peek

    func showPeek(_ peek: Peek) {
        peekWork?.cancel()
        model.peek = peek
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model.peek?.id == peek.id else { return }
                self.model.peek = nil
            }
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + peek.duration, execute: work)
    }

    func addMonitor(_ monitor: Any) { monitors.append(monitor) }

    // MARK: Hover

    private func startMouseTracking() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        // Global monitor fires while other apps are frontmost (always, for us);
        // local one covers events delivered to our own panel.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updateHover() }
            return event
        }) {
            monitors.append(local)
        }
    }

    /// Hover hit zone in screen coordinates for the current state.
    /// It always reaches past the top screen edge: a cursor pinned against the edge
    /// reports y == maxY, which a plain rect would treat as outside.
    private func hoverRect(size: CGSize? = nil) -> NSRect? {
        guard let geometry else { return nil }
        let size = size ?? model.currentSize
        let slop = model.isExpanded ? 0 : hoverSlop
        let top = geometry.screenFrame.maxY + hoverSlop
        let bottom = geometry.screenFrame.maxY - size.height - slop
        let insets = model.compactHitInsets
        return NSRect(
            x: geometry.screenFrame.midX - size.width / 2 - slop + insets.leading,
            y: bottom,
            width: size.width + slop * 2 - insets.leading - insets.trailing,
            height: top - bottom
        )
    }

    /// The window is sized for the largest island; outside the island it's shown at, clicks
    /// must reach the app underneath. Relying on transparent pixels isn't enough (the blurred
    /// shadow and layers keep some alpha), so the window ignores the mouse there.
    private func updateClickThrough(_ mouse: NSPoint) {
        guard let panel, let geometry else { return }
        let size = model.currentSize
        let insets = model.compactHitInsets
        let island = NSRect(
            x: geometry.screenFrame.midX - size.width / 2 + insets.leading,
            y: geometry.screenFrame.maxY - size.height,
            width: size.width - insets.leading - insets.trailing,
            height: size.height + hoverSlop
        )
        let ignore = !island.contains(mouse)
        if panel.ignoresMouseEvents != ignore {
            panel.ignoresMouseEvents = ignore
            log.info("mouse \(ignore ? "passes through" : "lands on", privacy: .public) the island")
        }
    }

    private func updateHover() {
        guard let rect = hoverRect() else { return }
        let mouse = NSEvent.mouseLocation
        if model.selectedSessionId != lastSelectedSessionId {
            lastSelectedSessionId = model.selectedSessionId
            if let last = lastHoverRect, last.height > rect.height, last.contains(mouse) { holdOpenRect = last }
        }
        lastHoverRect = rect
        if let hold = holdOpenRect, rect.contains(mouse) || !hold.contains(mouse) || !model.isExpanded {
            holdOpenRect = nil
        }
        let inside = rect.contains(mouse) || holdOpenRect != nil
        // A report the island opened by itself stays until the cursor has been over it; from
        // then on leaving folds it, as any hover-opened island.
        if inside, model.showsAutoOpenedRun, !model.autoOpenedRunHovered { model.autoOpenedRunHovered = true }
        let moved = lastMouse.map { $0 != mouse } ?? true
        lastMouse = mouse
        // A held page height lets go once the cursor moves within the page's own height.
        if moved, model.isExpanded, model.heldBodyHeight > 0, !model.isInPageTurnGrace,
           let natural = hoverRect(size: model.naturalPanelSize), natural.contains(mouse) {
            model.releasePanelHeight()
        }
        updateClickThrough(mouse)
        updatePointer(mouse, inside: inside)
        if holdClosedUntilExit {
            guard !inside else { return }
            holdClosedUntilExit = false
        }

        if inside {
            collapseWork?.cancel()
            collapseWork = nil
            guard !model.isExpanded, expandWork == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.expandWork = nil
                    // Still there after the dwell, and not already opened by a click on a dot?
                    let mouse = NSEvent.mouseLocation
                    guard !self.model.isExpanded, let rect = self.hoverRect(), rect.contains(mouse) else { return }
                    self.peekWork?.cancel()
                    // Hovering a "Done" peek opens that session's last message and reply. Otherwise,
                    // while a finished run's response is unread (the clock blinks), the island
                    // opens on that response, as a click on the clock would.
                    if self.model.peek?.sessionId == nil, self.model.opensJobResponse {
                        self.model.openOldestUnreadJob()
                        return
                    }
                    self.model.selectedSessionId = self.model.peek?.sessionId
                    self.model.peek = nil
                    self.model.isExpanded = true
                }
            }
            expandWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + expandDelay, execute: work)
        } else {
            expandWork?.cancel()
            expandWork = nil
            // Stay open while typing a reply or on a first-run screen, even if the cursor wanders off.
            guard model.isExpanded, !model.isComposing, !model.isPinnedOpen, collapseWork == nil else { return }
            // Only a real exit collapses: the cursor moved and is outside. The island resizing
            // under a still cursor isn't one, and neither is anything just after a page turn.
            guard moved, !model.isInPageTurnGrace else { return }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.collapseWork = nil
                    guard !self.model.isComposing, !self.model.isPinnedOpen, !self.model.isInPageTurnGrace,
                          let rect = self.hoverRect(), !rect.contains(NSEvent.mouseLocation) else { return }
                    self.model.isExpanded = false
                    self.model.selectedSessionId = nil
                    self.reshowConnectedPeek()
                }
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + collapseDelay, execute: work)
        }
    }

    /// Finds the row under the cursor (island view coordinates, top-left origin).
    /// Writes to the model only when it changes, so mouse moves don't re-render the island.
    private func updatePointer(_ mouse: NSPoint, inside: Bool) {
        var hovered: String?
        if inside, model.isExpanded, let point = viewPoint(mouse) {
            hovered = model.rowFrames.first { $0.value.contains(point) }?.key
        }
        if model.hoveredSessionId != hovered { model.hoveredSessionId = hovered }
        updateCursor(mouse)
    }

    /// The mouse in the island view's coordinates (top-left origin).
    private func viewPoint(_ mouse: NSPoint) -> CGPoint? {
        guard let panel, let hosting else { return nil }
        let inWindow = panel.convertPoint(fromScreen: mouse)
        var point = hosting.convert(inWindow, from: nil)
        if !hosting.isFlipped { point.y = hosting.bounds.height - point.y }
        return point
    }

    /// Over the island the cursor is the arrow, a pointing hand only over what can be clicked,
    /// an I-beam over the reply field; selectable text keeps its own. Set on every move: the
    /// app under the island would otherwise leave its cursor (an editor's I-beam) showing.
    /// Leaving the island hands the arrow back once.
    private func updateCursor(_ mouse: NSPoint) {
        guard isInIsland(mouse), let point = viewPoint(mouse) else {
            if ownsCursor {
                ownsCursor = false
                NSCursor.arrow.set()
            }
            return
        }
        ownsCursor = true
        let scroll = model.scrollFrame
        let region = model.cursorRegions.last { $0.rect.contains(point) && (!$0.scrolls || scroll.contains(point)) }
        switch region?.kind {
        case .hand?: NSCursor.pointingHand.set()
        case .iBeam?: NSCursor.iBeam.set()
        case .text?: break
        case nil: NSCursor.arrow.set()
        }
    }
}
