// The app runs in the background: no Dock icon and not in ⌘-Tab, even while Settings is open.
import Foundation
import IslandCore

@MainActor
func runAppPresenceChecks() {
    // MARK: Not in the Dock or ⌘-Tab
    check(AppPresence.policy(settingsOpen: false) == .accessory, "the app runs as a background app")
    check(AppPresence.policy(settingsOpen: true) == .accessory, "opening Settings doesn't put the app in the Dock or ⌘-Tab")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let bundle = (try? String(contentsOf: root.appendingPathComponent("scripts/bundle.sh"), encoding: .utf8)) ?? ""
    let plist = bundle.range(of: "<plist").flatMap { start in
        bundle.range(of: "</plist>", range: start.upperBound..<bundle.endIndex).map { String(bundle[start.lowerBound..<$0.upperBound]) }
    } ?? ""
    let compact = plist.filter { !$0.isWhitespace }
    check(compact.contains("<key>LSUIElement</key><true/>"), "the bundle's Info.plist has LSUIElement = true")
    let sources = root.appendingPathComponent("Sources/MacIsland")
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
    let regular = files.filter { url in
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.contains("setActivationPolicy(.regular)")
    }
    check(!files.isEmpty && regular.isEmpty, "nothing switches the app to a regular (Dock) app")
}
