import Foundation

/// The open panel's footer: the plan's limits and what today cost. One value for the whole panel,
/// computed once and drawn under whichever page shows (Code, Desktop, Jobs), so it is the same on
/// every page; nothing about it depends on the page.
public struct PanelFooter: Equatable, Sendable {
    public enum Level: Equatable, Sendable {
        /// Under 70%.
        case room
        /// From 70%.
        case high
        /// From 90%.
        case critical
    }

    public struct Limit: Equatable, Sendable {
        public let title: String
        /// 0–100, as shown.
        public let percent: Int
        /// 0–1, the bar's fill.
        public let fraction: Double
        /// "resets in 2h 14m", "resets Tue 14:00"; nil once the reset has passed.
        public let resets: String?
        public let level: Level
    }

    public var limits: [Limit] = []
    /// "Total today" in dollars ("$12.34"); nil when off or nothing was spent.
    public var today: String?
    /// Plan limits are on but none were reported yet: says when they will show, so the setting
    /// doesn't look broken. Claude Code hands them to the island's status line with each reply.
    public var limitsHint: String?

    public static let noLimitsYet = "Limits unavailable: sign in to Claude Code"
    /// The status line ran, but Claude Code passed it no limits.
    public static let noLimitsReported = "No plan limits from Claude Code: needs a Claude subscription login and a recent version"

    /// Nothing to show: limits turned off and no cost. The footer is then left out entirely, on
    /// every page alike: no placeholder, no divider.
    public var isEmpty: Bool { limits.isEmpty && today == nil && limitsHint == nil }

    public init(limits: [Limit] = [], today: String? = nil, limitsHint: String? = nil) {
        self.limits = limits
        self.today = today
        self.limitsHint = limitsHint
    }

    /// The footer for the panel. Takes no page: every page shows this same value.
    public static func make(limits: UsageLimits?, todayCost: Double?, showLimits: Bool, showCost: Bool,
                            now: Date) -> PanelFooter {
        var footer = PanelFooter()
        if showLimits, let limits = limits?.current(at: now) {
            func limit(_ title: String, _ window: UsageLimits.Window?) -> Limit? {
                guard let window else { return nil }
                let used = window.usedPercent
                return Limit(title: title, percent: Int(used.rounded()), fraction: used / 100,
                             resets: resets(window.resetsAt, now: now),
                             level: used >= 90 ? .critical : used >= 70 ? .high : .room)
            }
            footer.limits = [limit("5-hour limit", limits.fiveHour), limit("Weekly limit", limits.sevenDay)].compactMap { $0 }
        }
        if showLimits, footer.limits.isEmpty { footer.limitsHint = limits == nil ? noLimitsYet : noLimitsReported }
        if showCost, let cost = todayCost, cost > 0 { footer.today = Self.cost(cost) }
        return footer
    }

    /// "$0.42", "$12.34", "$140"; "<$0.01" for a fraction of a cent.
    public static func cost(_ usd: Double) -> String {
        usd < 0.01 ? "<$0.01" : String(format: usd < 100 ? "$%.2f" : "$%.0f", usd)
    }

    /// "resets in 2h 14m" within a day, else "resets Tue 14:00"; nothing once the time has passed.
    public static func resets(_ date: Date, now: Date) -> String? {
        let left = date.timeIntervalSince(now)
        guard left > 0 else { return nil }
        if left < 86400 {
            let minutes = Int(left / 60)
            return minutes < 60 ? "resets in \(max(minutes, 1))m" : "resets in \(minutes / 60)h \(minutes % 60)m"
        }
        return "resets " + dayFormatter.string(from: date)
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEE jj:mm")
        return formatter
    }()
}
