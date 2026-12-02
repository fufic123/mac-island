import CoreGraphics

/// Where the Settings window opens: its preferred size, shrunk to fit the screen it opens on.
public enum SettingsWindowLayout {
    /// The size it opens at on a screen with room for it.
    public static let preferredSize = CGSize(width: 480, height: 760)
    /// The smallest it can be resized to; the form scrolls inside.
    public static let minimumSize = CGSize(width: 420, height: 320)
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
