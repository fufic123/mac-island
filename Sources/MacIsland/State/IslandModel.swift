import Observation
import IslandCore
import CoreGraphics
import Foundation

/// A short-lived expansion announcing an event, without hovering.
struct Peek: Equatable {
    enum Kind: Equatable {
        case permission(project: String, phrase: String)
        case question(project: String)
        case done(sessionId: String, project: String, duration: TimeInterval?, summary: String?)
        case replied(project: String, text: String)
        case allowed(project: String, detail: String)
        case denied
        case ruleAdded(rule: String, project: String)
        /// Onboarding: hooks connected, waiting for the first session.
        case connected
        /// Onboarding: the first session appeared; the one time hovering is suggested.
        case firstSession(project: String)
        /// A click found no window for a session whose Claude still runs (e.g. inside tmux).
        case unreachable(project: String)
        /// A reply couldn't be typed into its session; it's on the clipboard instead.
        case replyNotSent(project: String)
        /// A reply went to a session nothing can type into, as hook output (the last resort).
        case replySentAsNote(project: String)
    }

    let id = UUID()
    let kind: Kind

    init(kind: Kind) {
        self.kind = kind
    }

    init(_ signal: IslandSignal) {
        switch signal {
        case let .permission(project, phrase): kind = .permission(project: project, phrase: phrase)
        case let .question(project): kind = .question(project: project)
        case let .done(sessionId, project, duration, summary):
            kind = .done(sessionId: sessionId, project: project, duration: duration, summary: summary)
        case let .replied(project, text): kind = .replied(project: project, text: text)
        case let .allowed(project, detail): kind = .allowed(project: project, detail: detail)
        case .denied: kind = .denied
        case let .ruleAdded(rule, project): kind = .ruleAdded(rule: rule, project: project)
        }
    }

    /// How long it stays out before folding back.
    var duration: TimeInterval {
        switch kind {
        case .permission, .question: 6
        // Claude's closing line stays out for a minute, until it's hovered (which opens it) or
        // the session starts working again.
        case .done: 60
        case .allowed, .denied: 1.2
        case .ruleAdded, .replied: 5
        case .replyNotSent, .replySentAsNote: 8
        // Stays until the first session shows up.
        case .connected: 24 * 3600
        case .firstSession: 8
        case .unreachable: 4
        }
    }

    var gem: Gem {
        switch kind {
        case .permission, .question: .amber
        case .done: .amethyst
        case .allowed, .ruleAdded, .replied: .emerald
        case .denied, .connected, .unreachable: .obsidian
        case .replyNotSent, .replySentAsNote: .amber
        case .firstSession: .emerald
        }
    }

    /// A finished turn shows Claude's closing line, which takes up to two lines.
    var isTall: Bool {
        if case .done(_, _, _, let summary?) = kind { return !summary.isEmpty }
        if case .firstSession = kind { return true }
        if case .replyNotSent = kind { return true }
        if case .replySentAsNote = kind { return true }
        return false
    }

    /// Session a hover should open in detail.
    var sessionId: String? {
        if case let .done(sessionId, _, _, _) = kind { return sessionId }
        return nil
    }
}

extension PanelPage {
    /// Lists Code sessions, whose rows can be removed.
    var listsSessions: Bool { self == .code }
}

@MainActor
@Observable
final class IslandModel {
    let store: SessionStore
    /// Background jobs, scheduled tasks and Cowork sessions.
    let jobs: JobsStore
    var isExpanded = false {
        // The idle list closes with the island; the next opening starts on Code.
        didSet {
            if isExpanded != oldValue {
                noteTransition(isExpanded ? Self.expandDuration : Self.collapseDuration)
            }
            if !isExpanded {
                showsIdle = false
                expandedLists = []
                removingSessionId = nil
                selectedRunId = nil
                selectedTaskId = nil
                selectedJobsDay = nil
                page = .home
                pageDrag = 0
                isPageDragging = false
                heldBodyHeight = 0
            }
        }
    }
    /// The page shown while the island is open.
    var page: PanelPage = .home
    /// After a page turn the open panel keeps the taller of the two pages' heights, so a
    /// shorter page never shrinks the island out from under the cursor (which used to read as
    /// the cursor leaving, and collapsed it). Let go on collapse, or once the cursor really
    /// moves inside the page's own height.
    var heldBodyHeight: CGFloat = 0
    /// When the page last turned: for a moment after, nothing collapses the island.
    @ObservationIgnored var pageTurnedAt: Date = .distantPast
    static let pageTurnGrace: TimeInterval = 0.6
    /// How far two fingers have dragged the pages, following them (negative: towards the next).
    var pageDrag: CGFloat = 0
    var isPageDragging = false
    /// Set by the controller: open a link (Claude Desktop, a PR) and fold the island.
    @ObservationIgnored var openURL: ((URL) -> Void)?
    /// Set by the controller: a click found nothing to open (what, why). Logs it and says so.
    @ObservationIgnored var cantOpen: ((String, String) -> Void)?
    /// Set by the controller: open a job or run in its app, as exactly as it can (see OpenTarget),
    /// and fold the island.
    @ObservationIgnored var openTarget: ((OpenTarget) -> Void)?

    /// Where a run opens: its own conversation in Claude Desktop or Cowork, else its job's page.
    func target(for run: DesktopSession) -> OpenTarget? {
        run.openTarget(task: jobs.task(run.scheduledTaskId), sessions: store.listed)
    }

    /// What a click on one of a run's controls does (see JobClicks).
    func click(_ control: JobClicks.RunControl, run: DesktopSession) -> JobClick {
        let local = !run.resultIsElsewhere && response(for: run) != nil
        return JobClicks.run(run, task: jobs.task(run.scheduledTaskId), sessions: store.listed,
                             control: control, localResponse: local, now: .now)
    }

    /// What a click on one of a job's controls does.
    func click(_ control: JobClicks.TaskControl, task: ScheduledTask) -> JobClick {
        JobClicks.task(task, sessions: store.listed, control: control)
    }

    /// Carries out a click on a job or run. Opening a run in Claude reads it, as opening its
    /// report does, and folds the island like every other open action.
    func perform(_ click: JobClick, run: DesktopSession? = nil) {
        switch click {
        case let .open(target):
            if let run {
                engageAutoOpenedRun()
                jobs.markSeen("run:\(run.id)")
            }
            openTarget?(target)
        case let .showRun(id): selectedRunId = id
        case let .showTask(id): selectedTaskId = id
        case let .showDay(day): showJobsDay(day)
        case let .expand(key):
            engageAutoOpenedRun()
            toggleList(key)
        case .showJobs: openJobs()
        case let .cantOpen(what, why):
            if let run { jobs.markSeen("run:\(run.id)") }
            cantOpen?(what, why)
        }
    }

    /// Where a job opens: its page in Claude Desktop or Cowork; a Claude Code cron, the session in
    /// its project.
    func target(for task: ScheduledTask) -> OpenTarget? {
        task.openTarget(sessions: store.listed)
    }
    /// Set by the controller: open a background job where it runs.
    @ObservationIgnored var openJob: ((BackgroundJob) -> Void)?
    var peek: Peek? {
        didSet { if peek?.id != oldValue?.id { noteTransition(Self.expandDuration) } }
    }
    /// When the island's last open, close or peek animation settles. Background results wait
    /// until then (see MainGate), so its frames go to the animation alone.
    @ObservationIgnored var transitionEndsAt: Date = .distantPast
    /// Called when an open, close or peek animation starts, with how long it runs.
    @ObservationIgnored var onTransition: ((TimeInterval) -> Void)?
    /// How long Crystal.expand (a spring) and Crystal.collapse take to settle.
    static let expandDuration: TimeInterval = IslandMotion.expandSettle
    static let collapseDuration: TimeInterval = IslandMotion.collapseSettle

    var isTransitioning: Bool { TransitionClock.isAnimating(until: transitionEndsAt, now: .now) }

    private func noteTransition(_ duration: TimeInterval) {
        transitionEndsAt = max(transitionEndsAt, Date.now.addingTimeInterval(duration))
        onTransition?(duration)
    }
    var notchWidth: CGFloat = NotchGeometry.fallbackSize.width
    /// A MacBook's notch until the screen is measured (screenshots keep it).
    var notchHeight: CGFloat = 32
    /// Session rows in the island view's coordinate space, for hover highlighting. Not observed:
    /// rows report new frames on every animation frame, and re-rendering for that drops frames.
    @ObservationIgnored var rowFrames: [String: CGRect] = [:]
    /// Where the pointer is a hand or text's own cursor, and the scrolling body's visible frame
    /// (island view coordinates). Not observed, like rowFrames.
    @ObservationIgnored var cursorRegions: [CursorRegion] = []
    @ObservationIgnored var scrollFrame: CGRect = .zero
    /// Row under the cursor; changes only when the cursor crosses into another row.
    var hoveredSessionId: String? {
        // Leaving a row slid open on Remove closes it.
        didSet { if removingSessionId != nil, hoveredSessionId != removingSessionId { removingSessionId = nil } }
    }
    /// Row (a session, job, chat or Cowork session) whose ✕ was clicked: slid left on its Remove
    /// button, which removes it from the island.
    /// One row at a time; clicking elsewhere, leaving the row, scrolling or turning the page closes it.
    var removingSessionId: String?
    /// Width of the Remove button the row slides away from.
    static let removeRevealWidth: CGFloat = 96
    /// Natural height of the open panel's scrollable body.
    var panelBodyHeight: CGFloat = 0
    /// Height of the list's footer (limits, today's total) under the body; 0 where none shows.
    var panelFooterHeight: CGFloat = 0
    /// Session opened in detail (last message and reply), nil for the list.
    var selectedSessionId: String? {
        didSet {
            if oldValue != selectedSessionId {
                removingSessionId = nil
                replyDraft = ""
                showsFullMessage = false
            }
            // Opening a session reads its finished turn.
            if let selectedSessionId {
                store.markSeen(sessionId: selectedSessionId)
                selectedRunId = nil
                selectedTaskId = nil
            }
        }
    }
    /// Run of a recurring job opened on its response, nil otherwise.
    var selectedRunId: String? {
        didSet {
            // Opening the run reads its response, unless the island opened it by itself.
            if let selectedRunId {
                if selectedRunId != autoOpenedRunId {
                    autoOpenedRunId = nil
                    jobs.markSeen("run:\(selectedRunId)")
                }
                selectedSessionId = nil
                if let run = jobs.run(selectedRunId) { jobs.fetchResponse(for: run) }
            } else {
                autoOpenedRunId = nil
            }
        }
    }

    /// A run whose report just arrived, opened by the island itself: it stays open until the
    /// cursor has been over it and left, or a click lands outside it, and stays unread unless
    /// they click or scroll in it.
    var autoOpenedRunId: String?

    /// The island is showing a report it opened by itself, not yet engaged with.
    var showsAutoOpenedRun: Bool {
        isExpanded && autoOpenedRunId != nil && selectedRunId == autoOpenedRunId
    }

    /// The cursor has been over the report the island opened by itself. Until then it stays open
    /// wherever the cursor is; from then on, leaving the island folds it as usual (still unread).
    var autoOpenedRunHovered = false

    /// The run opened on its response, while it's still around.
    var selectedRun: DesktopSession? { jobs.run(selectedRunId) }

    /// A job (recurring scheduled task) opened on its own page: schedule, next and last runs.
    /// A run opened from there shows over it, and its back button returns to the job.
    var selectedTaskId: String? {
        didSet { if selectedTaskId != nil { selectedSessionId = nil } }
    }

    var selectedTask: ScheduledTask? { jobs.task(selectedTaskId) }

    /// A day picked in the week strip: the Jobs page shows that day's runs and schedule instead
    /// of its lists. Start of the day; nil for the lists.
    var selectedJobsDay: Date?

    /// A day in the week strip was clicked, on the Jobs page or over a run's response.
    func showJobsDay(_ day: Date?) {
        selectedRunId = nil
        selectedTaskId = nil
        selectedJobsDay = day.map { Calendar.current.startOfDay(for: $0) }
        if pages.contains(.jobs) { show(page: .jobs) }
    }

    /// What Claude said at the end of a run: the hooks' copy when the run's Claude Code session
    /// reported to the island, else the run's record or transcript.
    func response(for run: DesktopSession) -> String? {
        run.cliSessionId.flatMap { store.sessions[$0]?.lastMessage } ?? jobs.response(for: run)
    }
    /// The collapsed "+N idle" row was opened.
    var showsIdle = false
    /// Lists and texts opened past their first rows with "Show more", by key, until the island closes.
    var expandedLists: Set<String> = []

    func toggleList(_ key: String) {
        if expandedLists.remove(key) == nil { expandedLists.insert(key) }
    }
    /// The Jobs page's Upcoming list is open: as Settings say it starts, until folded or opened
    /// by hand; that stays until the app quits or the setting changes.
    var showsUpcoming: Bool {
        get {
            guard let upcomingToggled, upcomingToggled.setting == prefs.upcomingExpanded else { return prefs.upcomingExpanded }
            return upcomingToggled.open
        }
        set { upcomingToggled = (prefs.upcomingExpanded, newValue) }
    }

    private var upcomingToggled: (setting: Bool, open: Bool)?
    /// The plan's usage limits as Claude Code last reported them; nil before the first report.
    var limits: UsageLimits?
    let prefs = Preferences.shared
    /// The reply field has keyboard focus; the island stays open while typing.
    var isComposing = false
    /// Text being typed in the reply field. Cleared when a different session is opened.
    var replyDraft = ""
    /// The reply screen shows Claude's message cut to its first words until this is set.
    var showsFullMessage = false
    /// The cursor is over the session screen's "open" button.
    var hoversOpenButton = false
    /// Its tooltip, shown after the usual macOS hover delay.
    var showsOpenHint = false
    /// First-run step shown in the island, if any.
    /// A newer release. While it isn't installed the island shows only the update (see updateGate).
    var update: ReleaseInfo?
    var isUpdating = false
    var updateError: String?
    /// This app's version; the renderer sets its own.
    var currentVersion = Updater.currentVersion
    /// Set by the controller: downloads and installs `update`.
    @ObservationIgnored var installUpdate: (() -> Void)?
    /// Whether the island is usable, or held behind a required update.
    var updateGate: UpdateGate {
        UpdateGate.decide(current: currentVersion, latest: update?.version, isInstalling: isUpdating, error: updateError)
    }
    var onboarding: OnboardingStep?
    /// Installing the hooks is in progress.
    var isConnecting = false
    /// Why the last connect attempt failed.
    var onboardingError: String?

    /// The connect and jq screens stay open until answered, wherever the cursor goes.
    /// So does a job report the island opened by itself, until the cursor first comes over it.
    var isPinnedOpen: Bool {
        onboarding == .installJQ || onboarding == .connect || (showsAutoOpenedRun && !autoOpenedRunHovered)
    }

    init(store: SessionStore, jobs: JobsStore = JobsStore()) {
        self.store = store
        self.jobs = jobs
    }

    // MARK: Pages

    /// Pages with something on them, in order: Code always, then Desktop and Jobs when they
    /// have something (an empty one is left out, the rest keep their order).
    var pages: [PanelPage] {
        let now = Date()
        // Jobs: recurring scheduled tasks from any source. Background agent jobs stay in the
        // tree, under their session.
        return PanelPage.pages(desktop: !desktopItems(at: now).isEmpty, jobs: !jobs.recurringTasks.isEmpty)
    }

    /// The Desktop page's rows: Cowork sessions, Claude Desktop chats and scheduled runs.
    func desktopItems(at now: Date) -> [NoParentItem] {
        NoParentItem.items(sessions: store.listed, jobs: jobs, now: now, on: .desktop)
    }

    /// The page shown, or Code once its own page has emptied.
    var currentPage: PanelPage { PanelPage.shown(page, among: pages) }

    /// Something on the page waits for the user.
    func needsYou(on page: PanelPage) -> Bool {
        let now = Date()
        switch page {
        case .code:
            return store.needsAttention
                || NoParentItem.items(sessions: store.listed, jobs: jobs, now: now, on: .code).contains { if case let .job(j) = $0 { j.needsYou } else { false } }
        case .desktop:
            return desktopItems(at: now).contains {
                switch $0 {
                case let .cowork(s), let .run(s): s.status(at: now) == .needsYou
                case let .chat(c): jobs.chatStatus(c, at: now) == .needsYou
                case .job: false
                }
            }
        case .jobs: return jobs.recurringRuns.contains { $0.status(at: now) == .needsYou }
        }
    }

    /// Moves `by` pages along, staying within the ends.
    func turnPage(by step: Int) {
        let pages = pages
        guard let i = pages.firstIndex(of: currentPage) else { return }
        show(page: pages[min(max(i + step, 0), pages.count - 1)])
    }

    /// Turns to a page while open, holding the panel's height (see heldBodyHeight).
    func show(page: PanelPage) {
        holdPanelHeight()
        removingSessionId = nil
        self.page = page
    }

    /// Keeps the panel at least as tall as it is now; a swipe calls this as it starts.
    func holdPanelHeight() {
        guard isExpanded else { return }
        pageTurnedAt = .now
        if panelBodyHeight > heldBodyHeight { heldBodyHeight = panelBodyHeight }
    }

    func releasePanelHeight() {
        if heldBodyHeight != 0 { heldBodyHeight = 0 }
    }

    var isInPageTurnGrace: Bool { Date.now.timeIntervalSince(pageTurnedAt) < Self.pageTurnGrace }

    // MARK: Jobs

    /// A blocked job's suggested reply goes out in one click only through the job's own Claude
    /// Code session, when the island holds its waiting Stop hook (Claude is idle); it's typed into
    /// the session like any reply. Nothing else is a safe way to deliver it.
    func replyChannel(for job: BackgroundJob) -> AgentSession? {
        guard job.needsYou, job.suggestedReply != nil, let id = job.sessionId,
              let session = store.sessions[id], session.takesReplyNow else { return nil }
        return session
    }

    func sendSuggestedReply(_ job: BackgroundJob) {
        guard let session = replyChannel(for: job), let text = job.suggestedReply else { return }
        store.reply(sessionId: session.id, text: text)
    }

    typealias Mode = IslandMode

    // Sizes live in IslandLayout, where the checks see them.
    static let coordinateSpace = "island"
    static let compactWidth = IslandLayout.compactWidth
    static let compactRadius = IslandLayout.compactRadius
    /// Bottom corner radius of the MacBook's hardware notch.
    static let notchCornerRadius = IslandLayout.notchCornerRadius
    /// The compact rim's width; the island extends this far below the notch so the line shows.
    static let notchRimWidth = IslandLayout.rimWidth
    static let peekWidth = IslandLayout.peekWidth
    static let peekRowHeight = IslandLayout.peekRowHeight
    static let tallPeekBodyHeight = IslandLayout.tallPeekBodyHeight
    static let peekRadius = IslandLayout.peekRadius
    static let panelWidth = IslandLayout.panelWidth
    static let panelMaxHeight = IslandLayout.panelMaxHeight
    static let panelRadius = IslandLayout.panelRadius
    /// Room around the island inside the window for its shadow.
    static let shadowPadding = IslandLayout.shadowPadding

    var mode: Mode {
        if isExpanded { return .panel }
        // No peeks while an update is required: the island is held to the update.
        return peek == nil || updateGate.blocksIsland ? .compact : .peek
    }

    var hasSessions: Bool { !store.listed.isEmpty }

    /// Sessions worth counting: with idle ones hidden or collapsed, only what runs, waits for
    /// the user or hasn't been read yet.
    var activeCount: Int {
        prefs.idleMode == .show ? store.listed.count : store.listed.filter { !$0.isQuiet }.count
    }

    /// The collapsed island shows beside the notch when there are sessions or jobs, or a lost connection.
    var showsBar: Bool { hasSessions || jobsBadge.count > 0 || onboarding == .disconnected || updateGate.blocksIsland }

    /// With nothing to show the island hides inside the notch. Collapsed, it always has room for
    /// the jobs clock on the left, mirrored by empty room on the right so the badges stay
    /// centred on the notch; the clock grows in place, and hit-testing leaves out the empty
    /// room and a hidden clock's slot (see `compactHitInsets`).
    var compactSize: CGSize {
        IslandLayout.compactSize(notch: notchSize, showsBar: showsBar, dotRoom: compactDotRoom)
    }

    /// The collapsed island without its outer dots: the glyph and count badges sit at its edges.
    var compactBaseWidth: CGFloat { IslandLayout.compactBaseWidth(notchWidth: notchWidth) }

    var notchSize: CGSize { CGSize(width: notchWidth, height: notchHeight) }

    /// Diameter of the collapsed island's round badges and dots.
    var compactBadgeDiameter: CGFloat { IslandLayout.compactBadgeDiameter(notchHeight: notchHeight) }

    /// Gap between a badge and the status dot beyond it.
    static let compactDotGap: CGFloat = 6

    /// Width the jobs clock adds on its side (and the same again on the other).
    var compactDotRoom: CGFloat { compactBadgeDiameter + Self.compactDotGap }

    /// Recurring jobs and their runs as the collapsed clock sees them.
    var jobsBadge: (count: Int, needsYou: Bool, unread: Int, running: Bool) { jobs.badge(at: clock) }

    /// The collapsed clock's state (see JobsLight); nil hides it.
    var jobsLight: JobsLight? { jobs.light(at: clock) }

    /// The outer slot: a clock while there are recurring jobs, lit like the Jobs page's sections.
    /// Amber when a run needs you, amethyst while a finished run's response is unread, emerald
    /// while a run is under way, neutral otherwise; nil hides it.
    var jobsClockGem: Gem? {
        switch jobsLight {
        case .needsYou?: .amber
        case .unread?: .amethyst
        case .running?: .emerald
        case .idle?: .obsidian
        case nil: nil
        }
    }

    /// Frozen brightness of the clock's blink, for the screenshot renderer (layer animations
    /// don't show in an offscreen capture).
    @ObservationIgnored var staticBlinkLevel: Double = 1

    /// Collapsed, the parts beside the island to leave out of hover and clicks: the clock's slot
    /// while it's hidden, and the empty room on the right, so the menu bar there keeps working.
    var compactHitInsets: (leading: CGFloat, trailing: CGFloat) {
        guard mode == .compact, showsBar else { return (0, 0) }
        return (jobsClockGem == nil ? compactDotRoom : 0, compactDotRoom)
    }

    /// Opening the collapsed island goes straight to an unread run's response, unless someone
    /// waits for the user (that comes first).
    var opensJobResponse: Bool {
        ReportOpening.opensResponse(light: jobsLight, sessionNeedsYou: store.needsAttention,
                                    pendingDecisions: !store.pendingDecisions.isEmpty, onboardingShowing: !(onboarding == nil || onboarding == .waiting))
    }

    /// Opens the island on the list, as hovering does.
    func open() {
        peek = nil
        isExpanded = true
    }

    /// From the clock: the Jobs page.
    func openJobs() {
        peek = nil
        selectedSessionId = nil
        selectedRunId = nil
        selectedTaskId = nil
        selectedJobsDay = nil
        isExpanded = true
        page = PanelOpening.jobs.page(among: pages)
    }

    /// The response of the finished run that has waited longest to be read, which reads it;
    /// the Jobs page when there's none.
    func openOldestUnreadJob() {
        guard case let .showRun(id) = JobClicks.clock(blinks: true, oldestUnread: jobs.oldestUnreadRun(at: clock)),
              let run = jobs.run(id) else { return openJobs() }
        peek = nil
        selectedTaskId = nil
        page = PanelOpening.jobReport.page(among: pages)
        selectedRunId = run.id
        isExpanded = true
    }

    /// A report may open by itself only when nothing more urgent is on show: no one waiting for
    /// the user, no open island (it would swap what they're looking at, or flicker between
    /// reports), no first-run screen.
    var canAutoOpenReport: Bool {
        ReportOpening.canOpen(enabled: prefs.openJobReports, islandOpen: isExpanded, sessionNeedsYou: store.needsAttention,
                              pendingDecisions: !store.pendingDecisions.isEmpty, urgentPeek: peek?.gem == .amber,
                              onboardingShowing: !(onboarding == nil || onboarding == .waiting))
    }

    /// Opens a report that just arrived on its response, without reading it.
    func autoOpen(runId: String) {
        peek = nil
        selectedSessionId = nil
        selectedTaskId = nil
        page = PanelOpening.jobReport.page(among: pages)
        autoOpenedRunId = runId
        autoOpenedRunHovered = false
        selectedRunId = runId
        isExpanded = true
    }

    /// A click or scroll in the report the island opened by itself reads it; from then on the
    /// island behaves as if hovered open.
    func engageAutoOpenedRun() {
        guard showsAutoOpenedRun, let id = autoOpenedRunId else { return }
        jobs.markSeen("run:\(id)")
        autoOpenedRunId = nil
    }

    /// Back from a run's response: to the job it was opened from, else the Jobs page. A report
    /// the island opened by itself and left this way stays unread, under Unread.
    func closeRun() {
        selectedRunId = nil
        if pages.contains(.jobs) { show(page: .jobs) }
    }

    /// Back from a job's page to the Jobs page.
    func closeTask() {
        selectedTaskId = nil
        if pages.contains(.jobs) { show(page: .jobs) }
    }

    var peekSize: CGSize {
        IslandLayout.peekSize(notchHeight: notchHeight, tall: peek?.isTall == true)
    }

    var panelSize: CGSize {
        IslandLayout.panelSize(notchHeight: notchHeight, bodyHeight: panelBodyHeight, heldBodyHeight: heldBodyHeight,
                               footerHeight: panelFooterHeight)
    }

    /// The open panel at its current page's own height, ignoring a held height.
    var naturalPanelSize: CGSize {
        IslandLayout.panelSize(notchHeight: notchHeight, bodyHeight: panelBodyHeight, footerHeight: panelFooterHeight)
    }

    var currentSize: CGSize {
        switch mode {
        case .compact: compactSize
        case .peek: peekSize
        case .panel: panelSize
        }
    }

    var currentRadius: CGFloat { IslandLayout.radius(mode) }

    /// Every frame the island's view draws in the current mode.
    func frames(glass: Bool) -> IslandFrames {
        IslandFrames.make(mode: mode, glass: glass, notch: notchSize, compact: compactSize, peek: peekSize, panel: panelSize)
    }

    /// Fixed window size that fits the largest island plus its shadow.
    var windowSize: CGSize {
        IslandLayout.windowSize
    }

    /// How long a finished turn keeps the amethyst light before the island goes to sleep.
    static let finishedGlow: TimeInterval = 5 * 60

    /// Ticks every few seconds so time-based light (the finished glow) fades on schedule.
    var clock = Date()

    /// Light of the collapsed island and open panel, most urgent first: amber while someone
    /// waits, emerald while anyone works, amethyst for a few minutes after a finish, then dark.
    var stateGem: Gem {
        // Without hooks nothing else the island shows is current.
        switch updateGate {
        case .open, .available: break
        case .required: return .amber
        case .installing: return .emerald
        }
        if onboarding == .disconnected { return .ruby }
        if store.needsAttention { return .amber }
        if store.isAnyWorking { return .emerald }
        if store.listed.contains(where: { s in
            // finishedAt survives the idle-prompt notification and is cleared by the next prompt.
            prefs.finishedGlow == .untilOpened
                ? s.isUnseen
                : s.finishedAt.map { clock.timeIntervalSince($0) < Self.finishedGlow } ?? false
        }) { return .amethyst }
        return .obsidian
    }
}
