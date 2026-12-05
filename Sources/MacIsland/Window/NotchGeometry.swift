import AppKit
import IslandCore

/// Physical notch metrics for a screen, in points.
struct NotchGeometry {
    let screenFrame: NSRect
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasNotch: Bool

    /// Screens without a notch (external displays) get a fake one that fits inside the menu bar
    /// (the height here is the usual one, before the screen is measured).
    static let fallbackSize = CGSize(
        width: IslandGeometry.fallbackNotchWidth,
        height: IslandGeometry.notchHeight(hasNotch: false, safeAreaTop: 0, menuBarHeight: IslandGeometry.defaultMenuBarHeight))

    init(screen: NSScreen) {
        screenFrame = screen.frame
        let topInset = screen.safeAreaInsets.top
        if topInset > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            notchWidth = screen.frame.width - left.width - right.width
            notchHeight = topInset
            hasNotch = true
        } else {
            // Fit inside the menu bar so the collapsed island never hangs over the window below.
            let menuBar = IslandGeometry.menuBarHeight(
                screenMaxY: screen.frame.maxY, visibleMaxY: screen.visibleFrame.maxY,
                statusBarThickness: NSStatusBar.system.thickness)
            notchWidth = Self.fallbackSize.width
            notchHeight = IslandGeometry.notchHeight(hasNotch: false, safeAreaTop: 0, menuBarHeight: menuBar)
            hasNotch = false
        }
    }

    /// Prefer the built-in display with a notch, fall back to the main screen.
    static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }
}
