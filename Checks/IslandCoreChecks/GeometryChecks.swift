// The island's size against the menu bar, and where the cursor opens it. A teammate on an
// external display saw the collapsed island hang below the menu bar over Chrome's tabs, and aiming
// at a tab opened it and ate the click.
import CoreGraphics
import IslandCore

@MainActor
func runGeometryChecks() {
    let rim = IslandGeometry.rimWidth
    // The menu bar's height: measured when it shows, otherwise the system's, otherwise the usual.
    check(IslandGeometry.menuBarHeight(screenMaxY: 1440, visibleMaxY: 1416, statusBarThickness: 22) == 24,
          "a visible menu bar is measured")
    check(IslandGeometry.menuBarHeight(screenMaxY: 1440, visibleMaxY: 1440, statusBarThickness: 22) == 22,
          "an auto-hidden menu bar falls back to the status bar thickness")
    check(IslandGeometry.menuBarHeight(screenMaxY: 1440, visibleMaxY: 1440, statusBarThickness: nil) == 24,
          "with nothing to measure, the usual 24 pt menu bar")
    check(IslandGeometry.menuBarHeight(screenMaxY: 1440, visibleMaxY: 1300, statusBarThickness: 0) == 24,
          "an implausible gap (Dock on top) isn't taken for the menu bar")

    // Without a notch the collapsed island (header plus rim) fits inside the menu bar.
    for menuBar: CGFloat in [22, 24, 25, 37] {
        let header = IslandGeometry.notchHeight(hasNotch: false, safeAreaTop: 0, menuBarHeight: menuBar)
        check(header + rim <= menuBar, "no notch: the collapsed island fits inside a \(Int(menuBar)) pt menu bar")
        check(header + rim == menuBar, "no notch: the collapsed island fills a \(Int(menuBar)) pt menu bar")
    }
    // With one, it matches the notch.
    check(IslandGeometry.notchHeight(hasNotch: true, safeAreaTop: 32, menuBarHeight: 24) == 32,
          "a notch is matched, not the menu bar")
    check(IslandGeometry.notchHeight(hasNotch: true, safeAreaTop: 0, menuBarHeight: 24) == 24 - rim,
          "a notch without a safe area inset is treated as none")

    // The hover zone never reaches below the collapsed island.
    let top: CGFloat = 1440
    let size = CGSize(width: 300, height: 24)
    let collapsed = IslandGeometry.hoverRect(screenMaxY: top, midX: 1000, size: size, expanded: false)
    check(collapsed.minY == top - size.height, "collapsed: the hover zone ends at the island's bottom edge")
    check(!collapsed.contains(CGPoint(x: 1000, y: top - size.height - 1)),
          "collapsed: a point just below the island (a browser tab) doesn't open it")
    check(collapsed.contains(CGPoint(x: 1000, y: top - size.height + 1)), "collapsed: the island's bottom row opens it")
    check(collapsed.contains(CGPoint(x: 1000, y: top)), "collapsed: a cursor pinned to the top edge opens it")
    check(collapsed.contains(CGPoint(x: 1000 - 150 - 4, y: top - 10)), "collapsed: a little slack beside the island")
    check(!collapsed.contains(CGPoint(x: 1000 - 150 - IslandGeometry.hoverSlop - 1, y: top - 10)),
          "collapsed: no further than the side slack")
    let insetRect = IslandGeometry.hoverRect(screenMaxY: top, midX: 1000, size: size, expanded: false,
                                             leadingInset: 30, trailingInset: 30)
    check(insetRect.width == collapsed.width - 60 && insetRect.minX == collapsed.minX + 30, "hit insets trim the sides")
    let open = IslandGeometry.hoverRect(screenMaxY: top, midX: 1000, size: CGSize(width: 440, height: 300), expanded: true)
    check(open.minY == top - 300 && open.minX == 1000 - 220 && open.width == 440, "open: exactly the panel, no slack")

    // Hover opens the island fast.
    check(IslandGeometry.expandDelay == 0.12, "expand dwell is 0.12 s")

    // Hover options in Settings: by default hover opens after 0.12 s, with no slack below.
    let hover = HoverSettings.default
    check(hover.opensOnHover && hover.delay == .standard && !hover.slopBelow, "hover defaults: on, 0.12 s, nothing below")
    check(hover.expandDelay == 0.12, "hover default dwell is 0.12 s")
    check(HoverSettings(opensOnHover: false).expandDelay == nil, "hover off: hovering never opens the island")
    check(HoverSettings(opensOnHover: false, delay: .instant).expandDelay == nil, "hover off: not even with an instant delay")
    check(HoverDelay.allCases.map(\.seconds) == [0, 0.12, 0.25, 0.5, 1], "hover delays: instant, 0.12, 0.25, 0.5, 1 s")
    check(HoverSettings(delay: .half).expandDelay == 0.5, "the chosen hover delay is applied")
    check(HoverDelay.restore(nil) == .standard && HoverDelay.restore("bogus") == .standard,
          "a missing or unknown saved delay falls back to 0.12 s")
    check(HoverDelay.restore("second") == .second, "a saved delay is restored")
    let slack = IslandGeometry.hoverSlop
    let below = IslandGeometry.hoverRect(screenMaxY: top, midX: 1000, size: size, expanded: false, slopBelow: true)
    check(below.minY == top - size.height - slack, "slack below on: the hover zone reaches the side slack below")
    check(below.contains(CGPoint(x: 1000, y: top - size.height - slack / 2)), "slack below on: just below the island opens it")
    check(!collapsed.contains(CGPoint(x: 1000, y: top - size.height - slack / 2)), "slack below off: just below doesn't")
    let openBelow = IslandGeometry.hoverRect(screenMaxY: top, midX: 1000, size: CGSize(width: 440, height: 300),
                                             expanded: true, slopBelow: true)
    check(openBelow.minY == top - 300, "slack below never applies to the open island")
}
