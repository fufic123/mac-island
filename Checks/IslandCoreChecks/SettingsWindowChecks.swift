// The Settings window opens at a Terminal window's size, fitted to the screen, resizable down to
// a minimum; its settings sit in tabs picked from a bar at the top, each scrolling inside.
import CoreGraphics
import Foundation
import IslandCore

@MainActor
func runSettingsWindowChecks() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/MacIsland")
    // MARK: Settings window: a Terminal window's size, fitted to the screen
    let preferred = SettingsWindowLayout.preferredSize
    let minimum = SettingsWindowLayout.minimumSize
    let margin = SettingsWindowLayout.margin
    check(SettingsWindowLayout.terminalContentSize == CGSize(width: 877, height: 439),
          "Settings' content is a 120×30 SF Mono 12 pt Terminal window's, 877×439 pt")
    check(preferred == CGSize(width: 877, height: 439 + SettingsWindowLayout.titleBarHeight),
          "Settings opens at that Terminal window's frame, title bar included")
    let big = CGRect(x: 0, y: 0, width: 2560, height: 1415)
    let roomy = SettingsWindowLayout.frame(for: preferred, in: big)
    check(roomy.size == preferred && abs(roomy.midX - big.midX) <= 1 && abs(roomy.midY - big.midY) <= 1,
          "on a big screen Settings opens at the Terminal size, centered")
    let air = CGRect(x: 0, y: 25, width: 1280, height: 775)
    check(SettingsWindowLayout.frame(for: preferred, in: air).size == preferred,
          "a 1280×800 laptop still fits the Terminal size")
    let small = CGRect(x: 0, y: 25, width: 800, height: 450)
    let clamped = SettingsWindowLayout.frame(for: preferred, in: small)
    check(clamped.size == CGSize(width: 800 - 2 * margin, height: 450 - 2 * margin)
          && small.insetBy(dx: margin, dy: margin).contains(clamped),
          "on a small screen the Terminal size is clamped to the visible frame less its margins")
    let laptop = CGRect(x: 0, y: 25, width: 1440, height: 600)
    let short = SettingsWindowLayout.frame(for: CGSize(width: 480, height: 2400), in: laptop)
    check(short.height == laptop.height - 2 * margin && laptop.insetBy(dx: margin, dy: margin).contains(short),
          "a size taller than the screen opens shrunk to the visible frame, not full height")
    let offset = CGRect(x: -1920, y: 200, width: 1920, height: 1055)
    check(offset.contains(SettingsWindowLayout.frame(for: preferred, in: offset)),
          "on a second screen it opens inside that screen's visible frame")
    let tiny = SettingsWindowLayout.frame(for: CGSize(width: 10, height: 10), in: big)
    check(tiny.size == minimum, "it never opens below its minimum size")
    let cramped = CGRect(x: 0, y: 0, width: 380, height: 240)
    check(cramped.contains(SettingsWindowLayout.frame(for: preferred, in: cramped)),
          "a screen smaller than the minimum still fits the window")
    check(minimum.width <= preferred.width && minimum.height < preferred.height
          && minimum.width <= 400 && minimum.height <= 260,
          "the minimum is small enough to shrink it and scroll")

    // The window is resizable and SwiftUI's ideal size doesn't drive it.
    let window = (try? String(contentsOf: sources.appendingPathComponent("UI/Settings/SettingsWindow.swift"), encoding: .utf8)) ?? ""
    check(window.contains(".resizable") && window.contains("sizingOptions = []") && !window.contains("fixedSize()\n        .frame"),
          "the Settings window is resizable and doesn't grow to the whole form")

    // MARK: Settings tabs
    check(SettingsTab.allCases == [.general, .island, .sessions, .jobs, .usage, .about],
          "Settings tabs are General, Island, Sessions, Jobs, Usage, About, in that order")
    check(SettingsTab.allCases.map(\.title) == ["General", "Island", "Sessions", "Jobs", "Usage", "About"],
          "each tab is titled for the bar")
    check(Set(SettingsTab.allCases.map(\.symbol)).count == SettingsTab.allCases.count
          && SettingsTab.allCases.allSatisfy { !$0.symbol.isEmpty },
          "each tab has its own symbol")
    check(window.contains("SettingsTab.allCases") && window.contains("case .about:")
          && window.contains(".formStyle(.grouped)") && window.contains(".id(tab)"),
          "the bar lists every tab and each shows a grouped form that scrolls")
    check(window.contains("settingsPointer()") && window.contains("NSCursor.pointingHand"),
          "clickable Settings controls show a pointing hand")
    check(!window.contains("@State"), "Settings keeps its tab outside @State")

    let suite = "mac-island-checks-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    check(SettingsTab.load(from: defaults) == .general, "with nothing saved Settings opens on General")
    SettingsTab.jobs.save(to: defaults)
    check(SettingsTab.load(from: defaults) == .jobs && defaults.string(forKey: SettingsTab.defaultsKey) == "jobs",
          "the selected tab is saved and opens again next time")
    defaults.set("advanced", forKey: SettingsTab.defaultsKey)
    check(SettingsTab.load(from: defaults) == .general, "an unknown saved tab falls back to General")
    check(SettingsTab.restore(nil) == .general && SettingsTab.restore("about") == .about,
          "a missing value falls back and every tab's raw value restores it")
    let prefs = (try? String(contentsOf: sources.appendingPathComponent("State/Preferences.swift"), encoding: .utf8)) ?? ""
    check(prefs.contains("SettingsTab.load(from: defaults)") && prefs.contains("settingsTab.save(to: defaults)"),
          "the preferences keep the selected tab in UserDefaults")
}
