// The Settings window opens at a size that fits the screen, resizable down to a minimum with the
// form scrolling inside, never grown to the whole form's height.
import CoreGraphics
import Foundation
import IslandCore

@MainActor
func runSettingsWindowChecks() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/MacIsland")
    // MARK: Settings window fits the screen
    let preferred = SettingsWindowLayout.preferredSize
    let minimum = SettingsWindowLayout.minimumSize
    let margin = SettingsWindowLayout.margin
    let big = CGRect(x: 0, y: 0, width: 2560, height: 1415)
    let roomy = SettingsWindowLayout.frame(for: preferred, in: big)
    check(roomy.size == preferred && abs(roomy.midX - big.midX) <= 1 && abs(roomy.midY - big.midY) <= 1,
          "on a big screen Settings opens at its preferred size, centered")
    let laptop = CGRect(x: 0, y: 25, width: 1440, height: 600)
    let short = SettingsWindowLayout.frame(for: CGSize(width: 480, height: 2400), in: laptop)
    check(short.height == laptop.height - 2 * margin && laptop.insetBy(dx: margin, dy: margin).contains(short),
          "a form taller than the screen opens shrunk to the visible frame, not full height")
    let offset = CGRect(x: -1920, y: 200, width: 1920, height: 1055)
    check(offset.contains(SettingsWindowLayout.frame(for: preferred, in: offset)),
          "on a second screen it opens inside that screen's visible frame")
    let tiny = SettingsWindowLayout.frame(for: CGSize(width: 10, height: 10), in: big)
    check(tiny.size == minimum, "it never opens below its minimum size")
    let cramped = CGRect(x: 0, y: 0, width: 400, height: 300)
    check(cramped.contains(SettingsWindowLayout.frame(for: preferred, in: cramped)),
          "a screen smaller than the minimum still fits the window")
    check(minimum.width <= preferred.width && minimum.height < preferred.height && minimum.height <= 400,
          "the minimum is small enough to shrink it and scroll")

    // The window is resizable and SwiftUI's ideal size doesn't drive it.
    let window = (try? String(contentsOf: sources.appendingPathComponent("UI/Settings/SettingsWindow.swift"), encoding: .utf8)) ?? ""
    check(window.contains(".resizable") && window.contains("sizingOptions = []") && !window.contains("fixedSize("),
          "the Settings window is resizable and doesn't grow to the whole form")
}
