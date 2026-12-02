import CoreGraphics

/// Where the Settings window opens: the size of a Terminal window, shrunk to fit the screen it
/// opens on.
public enum SettingsWindowLayout {
    /// The user's default Terminal profile: 120 columns by 30 rows of SF Mono 12 pt.
    public static let terminalColumns = 120
    public static let terminalRows = 30
    /// One SF Mono 12 pt cell (advance by line height), and Terminal's padding around the text.
    public static let terminalCell = CGSize(width: 7.22, height: 14.3)
    public static let terminalPadding = CGSize(width: 10, height: 10)
    /// A standard window title bar.
    public static let titleBarHeight: CGFloat = 28

    /// The content area of such a Terminal window: 877 by 439 pt, rounded up.
    public static let terminalContentSize = CGSize(
        width: (CGFloat(terminalColumns) * terminalCell.width + terminalPadding.width).rounded(.up),
        height: (CGFloat(terminalRows) * terminalCell.height + terminalPadding.height).rounded(.up))

    /// The window frame it opens at on a screen with room for it: a Terminal window's.
    public static let preferredSize = CGSize(width: terminalContentSize.width,
                                             height: terminalContentSize.height + titleBarHeight)
    /// The smallest it can be resized to: the tab bar still fits, each tab scrolls inside.
    public static let minimumSize = CGSize(width: 400, height: 260)
    /// Space kept free between the window and the screen's edges.
    public static let margin: CGFloat = 40

    /// The window's frame for a wanted size on a screen's visible frame (menu bar and Dock
    /// excluded): never larger than that frame less its margins, never smaller than the minimum
    /// unless the screen itself is smaller, and centered in it.
    public static func frame(for size: CGSize, in visible: CGRect) -> CGRect {
        let w = fit(size.width, minimum: minimumSize.width, visible: visible.width)
        let h = fit(size.height, minimum: minimumSize.height, visible: visible.height)
        return CGRect(x: (visible.midX - w / 2).rounded(), y: (visible.midY - h / 2).rounded(), width: w, height: h)
    }

    private static func fit(_ wanted: CGFloat, minimum: CGFloat, visible: CGFloat) -> CGFloat {
        let room = max(visible - 2 * margin, min(minimum, visible))
        return min(max(wanted, minimum), room)
    }
}
