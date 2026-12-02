import Foundation

/// The open panel's pages, in order: Code (Claude Code sessions, where the island opens),
/// Desktop (Claude Desktop chats and Cowork), Jobs (scheduled tasks). Swiped with two fingers.
public enum PanelPage: String, CaseIterable, Identifiable, Sendable {
    case code, desktop, jobs

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .code: "Code"
        case .desktop: "Desktop"
        case .jobs: "Jobs"
        }
    }

    /// Where the island opens: on first launch, after a restart, each time it opens.
    public static let home: PanelPage = .code

    /// A page saved by any version, by its raw name. Earlier versions had All (now Code, which
    /// lists the same sessions) and Cowork (now part of Desktop); anything unknown is Code.
    public init(stored: String?) {
        switch stored?.lowercased() {
        case "code", "all": self = .code
        case "desktop", "cowork", "chats": self = .desktop
        case "jobs", "scheduled": self = .jobs
        default: self = .home
        }
    }

    /// The pages with something on them, in order. Code always shows; an empty Desktop or Jobs
    /// page is left out, and the rest keep their order.
    public static func pages(desktop: Bool, jobs: Bool) -> [PanelPage] {
        allCases.filter { $0 == .code || ($0 == .desktop && desktop) || ($0 == .jobs && jobs) }
    }

    /// The page to show: the one asked for while it's there, else Code.
    public static func shown(_ page: PanelPage, among pages: [PanelPage]) -> PanelPage {
        pages.contains(page) ? page : home
    }
}

/// Why the island opens, which decides the page under whatever it shows.
public enum PanelOpening: Sendable, CaseIterable {
    /// Hovered or clicked open.
    case hover
    /// A session's detail, from a "Done" peek.
    case session
    /// A permission request or question: answered over the list, which is Code's.
    case permission
    /// The collapsed jobs clock.
    case jobs
    /// A finished job's report, opened on its response (by itself or from the clock).
    case jobReport

    /// The page for this opening among the pages showing: Jobs for anything about jobs while it
    /// has jobs, otherwise Code.
    public func page(among pages: [PanelPage]) -> PanelPage {
        switch self {
        case .hover, .session, .permission: PanelPage.home
        case .jobs, .jobReport: PanelPage.shown(.jobs, among: pages)
        }
    }
}
