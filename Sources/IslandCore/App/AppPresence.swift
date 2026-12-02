import CoreGraphics
import Foundation

/// How the app shows itself to macOS, mirroring `NSApplication.ActivationPolicy` (IslandCore has
/// no AppKit).
public enum AppPresence: Equatable, Sendable {
    /// In the Dock and in ⌘-Tab.
    case regular
    /// A background app: no Dock icon, not in ⌘-Tab, but it can still show and focus windows.
    case accessory

    /// The island runs in the background like a menu bar app, whatever window is open: Settings
    /// comes forward by activating the app, never by turning it into a Dock app.
    public static func policy(settingsOpen: Bool) -> AppPresence {
        .accessory
    }
}
