import Foundation
import IslandCore

/// The panel's pages: their order, where the island opens, old saved pages, auto-open targets.
func runPageChecks() {
    check(PanelPage.allCases == [.code, .desktop, .jobs] && PanelPage.allCases.map(\.title) == ["Code", "Desktop", "Jobs"],
          "the pages are Code, Desktop, Jobs, in that order")
    check(PanelPage.home == .code, "the island opens on Code")
    check(PanelPage.pages(desktop: true, jobs: true) == [.code, .desktop, .jobs]
            && PanelPage.pages(desktop: false, jobs: true) == [.code, .jobs]
            && PanelPage.pages(desktop: true, jobs: false) == [.code, .desktop]
            && PanelPage.pages(desktop: false, jobs: false) == [.code],
          "an empty Desktop or Jobs page is left out, Code always shows and the rest keep their order")
    check(PanelPage.shown(.desktop, among: [.code, .jobs]) == .code && PanelPage.shown(.jobs, among: [.code, .jobs]) == .jobs,
          "a page that emptied falls back to Code")

    // Pages saved by earlier versions.
    let migrated = ["all", "All", "code", "cowork", "Cowork", "desktop", "jobs"].map { PanelPage(stored: $0) }
    check(migrated == [.code, .code, .code, .desktop, .desktop, .desktop, .jobs],
          "an old saved page maps to its new one: All to Code, Cowork to Desktop (got \(migrated))")
    check(PanelPage(stored: nil) == .code && PanelPage(stored: "") == .code && PanelPage(stored: "timeline") == .code,
          "no saved page, or an unknown or removed one, is Code")
    check(PanelPage.allCases.allSatisfy { PanelPage(stored: $0.rawValue) == $0 }, "every page reads back as itself")

    // What opens the island by itself lands on the right page.
    let all = PanelPage.pages(desktop: true, jobs: true)
    check(PanelOpening.jobReport.page(among: all) == .jobs && PanelOpening.jobs.page(among: all) == .jobs,
          "a job report and the jobs clock open on Jobs")
    check(PanelOpening.jobReport.page(among: [.code, .desktop]) == .code && PanelOpening.jobs.page(among: [.code]) == .code,
          "with no Jobs page they open on Code")
    check([PanelOpening.permission, .session, .hover].allSatisfy { $0.page(among: all) == .code },
          "a permission request, a session's detail and a plain hover open on Code")
}
