import SwiftUI
import IslandCore

/// One list row drawn from a RowLook: glyph, name and badge, the line under it, the time (and
/// cost) on the right, swapped on hover for what a click does, ↩ and the ✕. The Code page's
/// sessions and the Jobs page's finished runs both use it, so they look and behave the same.
struct ListRow<Kids: View>: View {
    let id: String
    let look: RowLook
    var height: CGFloat = 52
    var radius: CGFloat = 14
    let isHovered: Bool
    /// Under the time, small: the session's cost.
    var cost: String?
    let onTap: () -> Void
    /// The ✕ and right-click Remove; nil where rows can't be removed.
    var removal: RowRemoval?
    @ViewBuilder let kids: Kids

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mainLine
            kids
        }
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(isHovered ? Crystal.rowHover : .clear))
        .glassEdge(RoundedRectangle(cornerRadius: radius, style: .continuous), strength: 0.6, visible: isHovered)
        .contentShape(Rectangle())
        .onTapGesture {
            // A row slid open on Remove: a click on a row just closes it again.
            if let removal, removal.isAnyRemoving { removal.close() } else { onTap() }
        }
        .pointingHand()
        .removable(removal, radius: radius)
        .reportsRowFrame(id)
    }

    private var mainLine: some View {
        HStack(spacing: 14) {
            RowMark(mark: look.mark).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(look.title)
                        .font(.system(size: 15, weight: .semibold))
                        .tracking(-0.15)
                    if let badge = look.badge { SourceBadge(text: badge) }
                }
                Text(look.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Self.color(look.subtitleTone))
                    .truncationMode(.tail)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if isHovered {
                HStack(spacing: 6) {
                    Text(look.hint)
                        .font(.system(size: 13))
                    Text("↩")
                        .font(.system(size: 12))
                        .foregroundStyle(Crystal.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Crystal.keyCap))
                    if let removal { RowRemoveButton(removal: removal) }
                }
            } else {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(look.time)
                        .font(.system(size: 15).monospacedDigit())
                        .foregroundStyle(Self.color(look.timeTone))
                    if let cost {
                        Text(cost)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Crystal.tertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
    }

    static func color(_ tone: RowLook.Tone) -> Color {
        switch tone {
        case .primary: Crystal.text
        case .secondary: Crystal.secondary
        case .tertiary: Crystal.tertiary
        case .attention: Crystal.amberText
        case .unread: Crystal.amethystText
        }
    }
}

extension ListRow where Kids == EmptyView {
    init(id: String, look: RowLook, height: CGFloat = 52, radius: CGFloat = 14, isHovered: Bool, cost: String? = nil,
         onTap: @escaping () -> Void, removal: RowRemoval? = nil) {
        self.init(id: id, look: look, height: height, radius: radius, isHovered: isHovered, cost: cost,
                  onTap: onTap, removal: removal) { EmptyView() }
    }
}

/// The row's glyph for its state: the same marks as StatusGlyph, plus stopped.
struct RowMark: View {
    let mark: RowLook.Mark

    var body: some View {
        switch mark {
        case .permission: StatusGlyph(status: .needsPermission)
        case .question: StatusGlyph(status: .question)
        case .working: StatusGlyph(status: .working)
        case .finished: StatusGlyph(status: .done)
        case .idle: StatusGlyph(status: .idle)
        case .stopped: Glyph(symbol: "stop.circle", color: Crystal.tertiary, size: 17, weight: .medium)
        }
    }
}
