import SwiftUI

/// Everything that folds part of the island away and opens it again ("3 idle sessions ⌄",
/// "5 upcoming jobs · next 16:00 ⌄") looks and moves the same: these are its only tokens.
/// Colours come from Crystal, so both designs (Crystal and Liquid Glass) follow on their own.
enum Disclosure {
    // MARK: Header row

    /// Laid out like a session row, so the fold reads as part of the list and is as easy to hit.
    static let rowHeight: CGFloat = 48
    static let cornerRadius: CGFloat = 14
    static let horizontalPadding: CGFloat = 12
    static let spacing: CGFloat = 14
    /// Gap above the hairline that separates the fold from the rows over it.
    static let topGap: CGFloat = 6
    /// Strength of the Liquid Glass edge on a hovered header.
    static let hoverEdge = 0.6

    static let symbolSize: CGFloat = 15
    static let symbolWidth: CGFloat = 18
    static let labelFont = Font.system(size: 14, weight: .medium)
    /// The short note beside the chevron while folded ("next 16:00").
    static let detailFont = Font.system(size: 12).monospacedDigit()

    /// "Show more" under a list cut short: the same row, smaller.
    static let moreHeight: CGFloat = 32
    static let moreFont = Font.system(size: 13, weight: .medium)
    /// Rows a list shows before "Show more".
    static let previewCount = 3
    /// Lines of a long text before "Show more", and how long counts as long.
    static let previewLines = 6
    static func isLong(_ text: String) -> Bool {
        text.count > 360 || text.split(separator: "\n", omittingEmptySubsequences: false).count > previewLines
    }

    /// One chevron, pointing down while folded and turned up once open.
    static let chevron = "chevron.down"
    static let chevronFont = Font.system(size: 12, weight: .semibold)
    static func chevronAngle(isOpen: Bool) -> Angle { .degrees(isOpen ? 180 : 0) }

    static func labelColor(hovered: Bool) -> Color { hovered ? Crystal.text : Crystal.secondary }
    static func chevronColor(hovered: Bool) -> Color { hovered ? Crystal.secondary : Crystal.tertiary }
    static var symbolColor: Color { Crystal.tertiary }
    static var detailColor: Color { Crystal.tertiary }
    static var hoverFill: Color { Crystal.rowHover }
    static var separator: Color { Crystal.rowHover }

    // MARK: Motion

    /// The one motion of every fold: the island's own expand spring, so the panel's height
    /// (animated by IslandView on the body's measured height) and the chevron move together.
    /// Nothing moves with Reduce Motion on.
    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : Crystal.expand
    }

    /// How folded rows come in: a quick fade while the island grows to reveal them. Going away
    /// they vanish at once, since the shrinking island already hides them and a fade would let
    /// the rows below slide over them. Carries its own animation, because the panel's content
    /// is laid out without one (see IslandView).
    static func reveal(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .identity : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18)), removal: .identity)
    }
}

/// A fold's header with what it opens right under it.
struct DisclosureSection<Content: View>: View {
    let header: DisclosureRow
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        header
        if header.isOpen {
            VStack(alignment: .leading, spacing: 0) { content }
                .transition(Disclosure.reveal(reduceMotion: reduceMotion))
        }
    }
}

/// A list cut to its first rows, with "Show more (N)" under them to bring out the rest (and
/// "Show less" to put them away). Nothing extra shows when everything already fits. Open lists
/// are remembered by `key` until the island closes.
struct ShowMoreList<Item, ID: Hashable, Row: View>: View {
    let model: IslandModel
    let key: String
    let items: [Item]
    let id: KeyPath<Item, ID>
    let limit: Int
    let row: (Item) -> Row
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: IslandModel, key: String, items: [Item], id: KeyPath<Item, ID>,
         limit: Int = Disclosure.previewCount, @ViewBuilder row: @escaping (Item) -> Row) {
        self.model = model
        self.key = key
        self.items = items
        self.id = id
        self.limit = max(1, limit)
        self.row = row
    }

    var body: some View {
        let open = model.expandedLists.contains(key)
        ForEach(Array(items.prefix(limit)), id: id) { row($0) }
        if items.count > limit {
            if open {
                ForEach(Array(items.dropFirst(limit)), id: id) {
                    row($0).transition(Disclosure.reveal(reduceMotion: reduceMotion))
                }
            }
            ShowMoreRow(model: model, id: "more:" + key, hiddenCount: items.count - limit, isOpen: open) {
                model.toggleList(key)
            }
        }
    }
}

extension ShowMoreList where Item: Identifiable, ID == Item.ID {
    init(model: IslandModel, key: String, items: [Item], limit: Int = Disclosure.previewCount,
         @ViewBuilder row: @escaping (Item) -> Row) {
        self.init(model: model, key: key, items: items, id: \.id, limit: limit, row: row)
    }
}

extension View {
    /// A row a fold elsewhere in the list opens (an idle session among the others): it comes in
    /// as every fold's content does. Rows that are always there pass `false`.
    func disclosed(_ isFolded: Bool) -> some View {
        modifier(DisclosedRow(isFolded: isFolded))
    }
}

private struct DisclosedRow: ViewModifier {
    let isFolded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(isFolded ? Disclosure.reveal(reduceMotion: reduceMotion) : .identity)
    }
}
