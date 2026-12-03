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

    var body: some View {
        let hovered = model.hoveredSessionId == id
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
            DisclosureChevron(isOpen: isOpen, hovered: hovered)
        }
        .frame(height: Disclosure.rowHeight)
        .disclosureToggle(model: model, id: id, isOpen: isOpen, label: label, onToggle: onToggle)
        .overlay(alignment: .top) {
            Rectangle().fill(Disclosure.separator).frame(height: 1).padding(.horizontal, Disclosure.horizontalPadding)
        }
        .padding(.top, Disclosure.topGap)
    }
}

/// "Show more (4)" under a list cut to its first rows, "Show less" once it's all out; the same
/// look and motion as every fold, only smaller, with the chevron where the rows have their glyph.
struct ShowMoreRow: View {
    let model: IslandModel
    let id: String
    /// Rows (or nil for text) still hidden.
    var hiddenCount: Int?
    /// In place of "Show more", where the rest is elsewhere ("Show more in Claude").
    var title: String?
    let isOpen: Bool
    let onToggle: () -> Void

    var body: some View {
        let hovered = model.hoveredSessionId == id
        let label = title ?? hiddenCount.map { "Show more (\($0))" } ?? "Show more"
        HStack(spacing: Disclosure.spacing) {
            DisclosureChevron(isOpen: isOpen, hovered: hovered)
                .frame(width: Disclosure.symbolWidth)
            Text(isOpen ? "Show less" : label)
                .font(Disclosure.moreFont)
                .foregroundStyle(Disclosure.labelColor(hovered: hovered))
            Spacer(minLength: 8)
        }
        .frame(height: Disclosure.moreHeight)
        .disclosureToggle(model: model, id: id, isOpen: isOpen, label: label, onToggle: onToggle)
    }
}

/// The one chevron: down while folded, turned up once open.
struct DisclosureChevron: View {
    let isOpen: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: Disclosure.chevron)
            .font(Disclosure.chevronFont)
            .foregroundStyle(Disclosure.chevronColor(hovered: hovered))
            .rotationEffect(Disclosure.chevronAngle(isOpen: isOpen))
            // The panel's content is laid out unanimated (see IslandView); the chevron turns anyway.
            .animation(Disclosure.animation(reduceMotion: reduceMotion), value: isOpen)
    }
}

extension View {
    /// What makes a row a fold's toggle: hover plate and glass edge, pointing hand, the shared
    /// motion on click, a row frame for hover tracking, and a button for VoiceOver.
    func disclosureToggle(model: IslandModel, id: String, isOpen: Bool, label: String,
                          onToggle: @escaping () -> Void) -> some View {
        modifier(DisclosureToggle(hovered: model.hoveredSessionId == id, id: id, isOpen: isOpen, label: label, onToggle: onToggle))
    }
}

private struct DisclosureToggle: ViewModifier {
    let hovered: Bool
    let id: String
    let isOpen: Bool
    let label: String
    let onToggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Disclosure.cornerRadius, style: .continuous)
        content
            .padding(.horizontal, Disclosure.horizontalPadding)
            .background(shape.fill(hovered ? Disclosure.hoverFill : .clear))
            .glassEdge(shape, strength: Disclosure.hoverEdge, visible: hovered)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(Disclosure.animation(reduceMotion: reduceMotion)) { onToggle() }
            }
            .pointingHand()
            .reportsRowFrame(id)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(label), \(isOpen ? "expanded" : "collapsed")")
    }
}
