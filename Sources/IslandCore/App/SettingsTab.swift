import Foundation

/// The Settings window's sections, shown as a tab bar at its top like macOS's own Settings.
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, island, sessions, jobs, usage, about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General"
        case .island: "Island"
        case .sessions: "Sessions"
        case .jobs: "Jobs"
        case .usage: "Usage"
        case .about: "About"
        }
    }

    /// SF Symbol shown above the title.
    public var symbol: String {
        switch self {
        case .general: "gearshape"
        case .island: "capsule"
        case .sessions: "terminal"
        case .jobs: "clock"
        case .usage: "chart.bar"
        case .about: "info.circle"
        }
    }

    /// Opened when nothing (or something unknown) was saved.
    public static let fallback: SettingsTab = .general
    /// Where the last selected tab is kept.
    public static let defaultsKey = "settingsTab"

    /// A saved value back to its tab; unknown or missing values open the fallback.
    public static func restore(_ raw: String?) -> SettingsTab {
        raw.flatMap(SettingsTab.init(rawValue:)) ?? fallback
    }

    public static func load(from defaults: UserDefaults) -> SettingsTab {
        restore(defaults.string(forKey: defaultsKey))
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}
