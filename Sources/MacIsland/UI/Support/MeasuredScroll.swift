import SwiftUI
import IslandCore

/// Measures the scrollable body so the island can size itself to it (up to 620 pt).
struct MeasuredScroll<Content: View>: View {
    /// Fixed height under the scroll (the page dots), counted into the island's size.
    var extra: CGFloat = 0
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical) {
            content.background(
                GeometryReader { geo in
                    Color.clear.preference(key: PanelBodyHeightKey.self, value: geo.size.height + extra)
                }
            )
        }
        .scrollIndicators(.automatic)
        // Cursor regions inside only count where the body shows (see CursorRegion.scrolls).
        .transformPreference(CursorRegionsKey.self) { regions in
            for i in regions.indices { regions[i].scrolls = true }
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: ScrollFrameKey.self, value: geo.frame(in: .named(IslandModel.coordinateSpace)))
            }
        )
    }
}
