import AppKit
import SwiftUI

/// Where the island's pointer is not the arrow: a pointing hand over what can be clicked, an
/// I-beam over a field to type in, and over selectable text whatever the text sets (I-beam,
/// a hand on links).
/// Views report these regions; the controller sets the cursor on every mouse move, because
/// SwiftUI's own hover and cursor handling don't run while the island's app is inactive,
/// which it nearly always is.
struct CursorRegion: Equatable {
    enum Kind {
        case hand, iBeam
        /// Selectable text keeps its own cursor; the island doesn't override it there.
        case text
    }
    var rect: CGRect
    var kind: Kind
    /// Inside the scrolling body: only counts where the body is visible, not where it has
    /// scrolled away under the header.
    var scrolls = false
}

struct CursorRegionsKey: PreferenceKey {
    static let defaultValue: [CursorRegion] = []
    static func reduce(value: inout [CursorRegion], nextValue: () -> [CursorRegion]) {
        value += nextValue()
    }
}

/// The visible frame of the scrolling body shown (the current page's), in island coordinates.
struct ScrollFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

extension View {
    /// Pointing hand while hovered, so clickable things read as clickable (and only those).
    func pointingHand(_ enabled: Bool = true) -> some View {
        cursorRegion(enabled ? .hand : nil)
    }

    /// Selectable text (its own cursor, links included) or a field to type in (I-beam).
    func textCursor(editable: Bool = false) -> some View {
        cursorRegion(editable ? .iBeam : .text)
    }

    private func cursorRegion(_ kind: CursorRegion.Kind?) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: CursorRegionsKey.self,
                    value: kind.map { [CursorRegion(rect: geo.frame(in: .named(IslandModel.coordinateSpace)), kind: $0)] } ?? []
                )
            }
        )
    }
}

// Private SkyLight API (exported by CoreGraphics): lets an app that isn't frontmost set the
// cursor while it's over its own windows. The island's app is never frontmost.
@_silgen_name("_CGSDefaultConnection")
private func _CGSDefaultConnection() -> Int32
@_silgen_name("CGSSetConnectionProperty")
private func CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32

enum IslandCursor {
    static func allowInBackground() {
        let cid = _CGSDefaultConnection()
        _ = CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}
