import SwiftUI

/// A full-width row that folds part of a list away and opens it again: "3 idle sessions ⌄"
/// under the sessions, "5 upcoming jobs ⌄" on the Jobs page. Styled and animated only by
/// `Disclosure`; wrap it in `DisclosureSection` when what it opens sits right under it.
struct DisclosureRow: View {
    let model: IslandModel
    /// Row id it reports for hover highlighting, alongside the list's rows.
    let id: String
    let symbol: String
    /// What's folded ("3 idle sessions"), and the label once it's open ("Hide idle sessions").
    let label: String
    let openLabel: String
    /// A short note beside the chevron while folded ("next 16:00").
    var detail: String?
    let isOpen: Bool
    let onToggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hovered = model.hoveredSessionId == id
        let shape = RoundedRectangle(cornerRadius: Disclosure.cornerRadius, style: .continuous)
        HStack(spacing: Disclosure.spacing) {
            Glyph(symbol: symbol, color: Disclosure.symbolColor, size: Disclosure.symbolSize, weight: .medium)
                .frame(width: Disclosure.symbolWidth)
            Text(isOpen ? openLabel : label)
                .font(Disclosure.labelFont)
                .foregroundStyle(Disclosure.labelColor(hovered: hovered))
            Spacer(minLength: 8)
            if !isOpen, let detail {
                Text(detail)
                    .font(Disclosure.detailFont)
                    .foregroundStyle(Disclosure.detailColor)
            }
            Image(systemName: Disclosure.chevron)
                .font(Disclosure.chevronFont)
                .foregroundStyle(Disclosure.chevronColor(hovered: hovered))
                .rotationEffect(Disclosure.chevronAngle(isOpen: isOpen))
                // The panel's content is laid out unanimated (see IslandView); the chevron turns anyway.
                .animation(Disclosure.animation(reduceMotion: reduceMotion), value: isOpen)
        }
        .padding(.horizontal, Disclosure.horizontalPadding)
        .frame(height: Disclosure.rowHeight)
        .background(shape.fill(hovered ? Disclosure.hoverFill : .clear))
        .glassEdge(shape, strength: Disclosure.hoverEdge, visible: hovered)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(Disclosure.animation(reduceMotion: reduceMotion)) { onToggle() }
        }
        .pointingHand()
        .reportsRowFrame(id)
        .overlay(alignment: .top) {
            Rectangle().fill(Disclosure.separator).frame(height: 1).padding(.horizontal, Disclosure.horizontalPadding)
        }
        .padding(.top, Disclosure.topGap)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(label), \(isOpen ? "expanded" : "collapsed")")
    }
}
