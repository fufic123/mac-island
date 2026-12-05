import Foundation

/// How long the cursor rests on the collapsed island before it opens.
public enum HoverDelay: String, CaseIterable, Identifiable, Sendable {
    case instant, standard, short, half, second

    public var id: String { rawValue }

    public var seconds: Double {
        switch self {
        case .instant: 0
        case .standard: IslandGeometry.expandDelay
        case .short: 0.25
        case .half: 0.5
        case .second: 1
        }
    }

    public var title: String {
        switch self {
        case .instant: "Instant"
        case .standard: "0.12 s"
        case .short: "0.25 s"
        case .half: "0.5 s"
        case .second: "1 s"
        }
    }

    /// A saved value back to its delay; unknown or missing values get the default.
    public static func restore(_ raw: String?) -> HoverDelay {
        raw.flatMap(HoverDelay.init(rawValue:)) ?? HoverSettings.default.delay
    }
}

/// What the cursor does to the collapsed island. Pure, so it can be checked; the app keeps it in
/// its preferences and asks it on every mouse move, so a change applies at once.
public struct HoverSettings: Equatable, Sendable {
    /// Off, the island opens only on a click.
    public var opensOnHover: Bool
    public var delay: HoverDelay
    /// The side slack below the collapsed island too. Off by default: there the cursor is over the
    /// window under the menu bar (a browser's tabs), and opening would eat the click.
    public var slopBelow: Bool

    public init(opensOnHover: Bool = true, delay: HoverDelay = .standard, slopBelow: Bool = false) {
        self.opensOnHover = opensOnHover
        self.delay = delay
        self.slopBelow = slopBelow
    }

    public static let `default` = HoverSettings()

    /// The dwell before hovering opens the island, or nil when hovering never opens it.
    public var expandDelay: Double? { opensOnHover ? delay.seconds : nil }
}
