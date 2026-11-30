import SwiftUI

/// A full-width row that folds part of a list away and opens it again: "3 idle sessions ⌄" under
/// the sessions, "5 upcoming jobs ⌄" on the Jobs page. Laid out like a session row so it reads
/// as part of the list and is as easy to hit; one look wherever something folds.
struct FoldRow: View {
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
        HStack(spacing: 14) {
            Glyph(symbol: symbol, color: Crystal.tertiary, size: 15, weight: .medium)
                .frame(width: 18)
            Text(isOpen ? openLabel : label)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(hovered ? Crystal.text : Crystal.secondary)
            Spacer(minLength: 8)
            if !isOpen, let detail {
                Text(detail)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Crystal.tertiary)
            }
            Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovered ? Crystal.secondary : Crystal.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(hovered ? Crystal.rowHover : .clear))
        .glassEdge(RoundedRectangle(cornerRadius: 14, style: .continuous), strength: 0.6, visible: hovered)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(Crystal.expand) { onToggle() }
        }
        .pointingHand()
        .reportsRowFrame(id)
        .overlay(alignment: .top) {
            Rectangle().fill(Crystal.rowHover).frame(height: 1).padding(.horizontal, 12)
        }
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(label), \(isOpen ? "expanded" : "collapsed")")
    }
}
