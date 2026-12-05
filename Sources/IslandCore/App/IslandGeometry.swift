import CoreGraphics

/// Where the island sits and where the cursor opens it. Pure, so it can be checked; the app feeds
/// it the screen's metrics and acts on what it returns.
public enum IslandGeometry {
    /// Screens without a notch (external displays) get a fake one this wide.
    public static let fallbackNotchWidth: CGFloat = 200
    /// The compact rim's width; the collapsed island extends this far below the notch so the line shows.
    public static let rimWidth: CGFloat = 2
    /// The menu bar's usual height, for when it can't be measured (auto-hidden).
    public static let defaultMenuBarHeight: CGFloat = 24
    /// Extra slack beside the collapsed island so it's easy to hit. Never below it: there the
    /// cursor is over the window under the menu bar (a browser's tabs), and opening would eat the click.
    public static let hoverSlop: CGFloat = 8
    /// Short dwell before the cursor opens the island, so a quick pass doesn't open it.
    public static let expandDelay: Double = 0.12

    /// The menu bar's height from the screen's top edge and its visible frame's top. An
    /// auto-hidden menu bar leaves no gap, and an implausible one isn't trusted: then the system's
    /// status bar thickness, or the usual height.
    public static func menuBarHeight(screenMaxY: CGFloat, visibleMaxY: CGFloat, statusBarThickness: CGFloat?) -> CGFloat {
        let measured = screenMaxY - visibleMaxY
        if (18...50).contains(measured) { return measured }
        if let thickness = statusBarThickness, (18...50).contains(thickness) { return thickness }
        return defaultMenuBarHeight
    }

    /// The header height the island uses for the notch. A real notch is matched; without one the
    /// collapsed island (this plus its rim) stays inside the menu bar instead of hanging over the
    /// window below.
    public static func notchHeight(hasNotch: Bool, safeAreaTop: CGFloat, menuBarHeight: CGFloat) -> CGFloat {
        hasNotch && safeAreaTop > 0 ? safeAreaTop : menuBarHeight - rimWidth
    }

    /// Hover hit zone in screen coordinates for an island of `size` hanging from the top edge,
    /// centered on `midX`. It reaches past the top edge (a cursor pinned there reports y == maxY)
    /// and, collapsed, a little to the sides; below the island's bottom edge only with `slopBelow`.
    public static func hoverRect(screenMaxY: CGFloat, midX: CGFloat, size: CGSize, expanded: Bool,
                                 leadingInset: CGFloat = 0, trailingInset: CGFloat = 0,
                                 slopBelow: Bool = false) -> CGRect {
        let side = expanded ? 0 : hoverSlop
        let top = screenMaxY + hoverSlop
        let bottom = screenMaxY - size.height - (slopBelow ? side : 0)
        return CGRect(
            x: midX - size.width / 2 - side + leadingInset,
            y: bottom,
            width: size.width + side * 2 - leadingInset - trailingInset,
            height: top - bottom
        )
    }
}
