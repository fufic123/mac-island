import Foundation
import IslandCore
import Observation

/// What to do with sessions where nothing is happening (Claude finished and you've seen it, or
/// the terminal is just open).
enum IdleMode: String, CaseIterable, Identifiable {
    case hide, collapse, show
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hide: "Hide"
        case .collapse: "Collapse"
        case .show: "Show all"
        }
    }
}

/// How long a finished session keeps the amethyst light.
enum FinishedGlow: String, CaseIterable, Identifiable {
    case fiveMinutes, untilOpened
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fiveMinutes: "5 minutes"
        case .untilOpened: "Until opened"
        }
    }
}

/// How long a quiet Claude Desktop chat stays in the idle fold. Desktop keeps a chat's process
/// alive, so without a limit old chats never leave.
enum DesktopIdleLimit: String, CaseIterable, Identifiable {
    case hour, eightHours, day, threeDays, never
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hour: "1 hour"
        case .eightHours: "8 hours"
        case .day: "24 hours"
        case .threeDays: "3 days"
        case .never: "Never"
        }
    }
    var interval: TimeInterval? {
        switch self {
        case .hour: 3600
        case .eightHours: 8 * 3600
        case .day: 24 * 3600
        case .threeDays: 3 * 24 * 3600
        case .never: nil
        }
    }
}

/// The island's look. Crystal: an obsidian island lit only at its rim. Liquid Glass: a smoked
/// glass body over a blur of the desktop, with a specular edge and slow liquid color.
enum Design: String, CaseIterable, Identifiable {
    case crystal, liquidGlass
    var id: String { rawValue }
    var title: String {
        switch self {
        case .crystal: "Crystal"
        case .liquidGlass: "Liquid Glass"
        }
    }
}

/// User settings, kept in UserDefaults. Observable so the island redraws when they change.
@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()

    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Costs at API prices. Off by default: on a subscription plan nothing is actually billed.
    var showCost: Bool {
        didSet { defaults.set(showCost, forKey: "showCost") }
    }

    /// The subscription's 5-hour and weekly usage limits under the session list.
    var showLimits: Bool {
        didSet { defaults.set(showLimits, forKey: "showLimits") }
    }

    var design: Design {
        didSet {
            defaults.set(design.rawValue, forKey: "design")
            Theme.design = design
        }
    }

    var idleMode: IdleMode {
        didSet { defaults.set(idleMode.rawValue, forKey: "idleMode") }
    }

    var desktopIdleLimit: DesktopIdleLimit {
        didSet { defaults.set(desktopIdleLimit.rawValue, forKey: "desktopIdleLimit") }
    }

    var finishedGlow: FinishedGlow {
        didSet { defaults.set(finishedGlow.rawValue, forKey: "finishedGlow") }
    }

    /// Finds sessions the hooks missed (started before the island, or in a client without hooks)
    /// from Claude Code's transcripts.
    var discoverSessions: Bool {
        didSet { defaults.set(discoverSessions, forKey: "discoverSessions") }
    }

    /// Background agent jobs (`claude --bg`), shown in the tree under their session.
    var trackJobs: Bool {
        didSet { defaults.set(trackJobs, forKey: "trackJobs") }
    }

    /// Jobs (recurring scheduled tasks), one switch per source: Claude Desktop's Code tab,
    /// Cowork, and Claude Code's saved crons.
    var trackScheduled: Bool {
        didSet { defaults.set(trackScheduled, forKey: "trackScheduled") }
    }

    var trackCoworkScheduled: Bool {
        didSet { defaults.set(trackCoworkScheduled, forKey: "trackCoworkScheduled") }
    }

    var trackCliCrons: Bool {
        didSet { defaults.set(trackCliCrons, forKey: "trackCliCrons") }
    }

    /// The scheduled sources switched on.
    var scheduledSources: Set<DesktopSource> {
        var result: Set<DesktopSource> = []
        if trackScheduled { result.insert(.code) }
        if trackCoworkScheduled { result.insert(.cowork) }
        if trackCliCrons { result.insert(.cli) }
        return result
    }

    /// Cowork's own sessions, on the Desktop page.

    var trackCowork: Bool {
        didSet { defaults.set(trackCowork, forKey: "trackCowork") }
    }

    /// Claude Desktop's regular chats, on the Desktop page.
    var trackChats: Bool {
        didSet { defaults.set(trackChats, forKey: "trackChats") }
    }

    /// A finished job run's report opens the island on its response by itself, and stays open
    /// until closed.
    var openJobReports: Bool {
        didSet { defaults.set(openJobReports, forKey: "openJobReports") }
    }

    /// The Jobs page's Upcoming list (the jobs' schedules), and whether it starts unfolded.
    var showUpcoming: Bool {
        didSet { defaults.set(showUpcoming, forKey: "showUpcoming") }
    }

    var upcomingExpanded: Bool {
        didSet { defaults.set(upcomingExpanded, forKey: "upcomingExpanded") }
    }

    /// The Jobs page's Recent runs: the last run of each job, already read, up to this many.
    var showRecentRuns: Bool {
        didSet { defaults.set(showRecentRuns, forKey: "showRecentRuns") }
    }

    static let recentRunsRange = 1...10

    var recentRunsCount: Int {
        didSet {
            let clamped = min(max(recentRunsCount, Self.recentRunsRange.lowerBound), Self.recentRunsRange.upperBound)
            if clamped != recentRunsCount { recentRunsCount = clamped; return }
            defaults.set(recentRunsCount, forKey: "recentRunsCount")
        }
    }

    /// Opens the app at login. Mirrors the login item's state; setting it registers or unregisters.
    var openAtLogin: Bool {
        didSet {
            guard openAtLogin != oldValue else { return }
            LoginItem.setEnabled(openAtLogin)
            openAtLogin = LoginItem.isEnabled
        }
    }

    /// Download and install a newer release by itself. Off, the island still requires the update
    /// but waits for "Update now".
    var autoInstallUpdates: Bool {
        didSet { defaults.set(autoInstallUpdates, forKey: "autoInstallUpdates") }
    }

    /// Hovering the collapsed island opens it; off, only a click does.
    var openOnHover: Bool {
        didSet { defaults.set(openOnHover, forKey: "openOnHover") }
    }

    var hoverDelay: HoverDelay {
        didSet { defaults.set(hoverDelay.rawValue, forKey: "hoverDelay") }
    }

    /// The hover slack below the collapsed island too, not only beside it.
    var hoverSlopBelow: Bool {
        didSet { defaults.set(hoverSlopBelow, forKey: "hoverSlopBelow") }
    }

    var hover: HoverSettings {
        HoverSettings(opensOnHover: openOnHover, delay: hoverDelay, slopBelow: hoverSlopBelow)
    }

    /// The Settings tab last open, shown again next time.
    var settingsTab: SettingsTab {
        didSet { settingsTab.save(to: defaults) }
    }

    private init() {
        settingsTab = SettingsTab.load(from: defaults)
        showCost = defaults.object(forKey: "showCost") as? Bool ?? false
        showLimits = defaults.object(forKey: "showLimits") as? Bool ?? true
        let design = defaults.string(forKey: "design").flatMap(Design.init) ?? .crystal
        self.design = design
        Theme.design = design
        idleMode = defaults.string(forKey: "idleMode").flatMap(IdleMode.init) ?? .collapse
        desktopIdleLimit = defaults.string(forKey: "desktopIdleLimit").flatMap(DesktopIdleLimit.init) ?? .day
        finishedGlow = defaults.string(forKey: "finishedGlow").flatMap(FinishedGlow.init) ?? .untilOpened
        discoverSessions = defaults.object(forKey: "discoverSessions") as? Bool ?? true
        trackJobs = defaults.object(forKey: "trackJobs") as? Bool ?? true
        trackScheduled = defaults.object(forKey: "trackScheduled") as? Bool ?? true
        trackCowork = defaults.object(forKey: "trackCowork") as? Bool ?? true
        trackChats = defaults.object(forKey: "trackChats") as? Bool ?? true
        trackCoworkScheduled = defaults.object(forKey: "trackCoworkScheduled") as? Bool ?? true
        trackCliCrons = defaults.object(forKey: "trackCliCrons") as? Bool ?? true
        openJobReports = defaults.object(forKey: "openJobReports") as? Bool ?? true
        showUpcoming = defaults.object(forKey: "showUpcoming") as? Bool ?? true
        upcomingExpanded = defaults.object(forKey: "upcomingExpanded") as? Bool ?? false
        showRecentRuns = defaults.object(forKey: "showRecentRuns") as? Bool ?? true
        let count = defaults.object(forKey: "recentRunsCount") as? Int ?? 3
        recentRunsCount = min(max(count, Self.recentRunsRange.lowerBound), Self.recentRunsRange.upperBound)
        openAtLogin = LoginItem.isEnabled
        autoInstallUpdates = defaults.object(forKey: "autoInstallUpdates") as? Bool ?? true
        openOnHover = defaults.object(forKey: "openOnHover") as? Bool ?? HoverSettings.default.opensOnHover
        hoverDelay = HoverDelay.restore(defaults.string(forKey: "hoverDelay"))
        hoverSlopBelow = defaults.object(forKey: "hoverSlopBelow") as? Bool ?? HoverSettings.default.slopBelow
    }
}
