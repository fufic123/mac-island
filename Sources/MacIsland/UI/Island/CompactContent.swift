import SwiftUI
import IslandCore

/// Answers one question: "am I needed right now". Glyph on the left, session count on the right,
/// and beyond them two status dots: what needs you or runs (left) and unread replies (right).
struct CompactContent: View {
    let model: IslandModel

    var body: some View {
        let gem = model.stateGem
        let height = model.compactSize.height
        let diameter = model.compactBadgeDiameter
        // Same gap to the side as to the bottom, so the circles sit evenly in the corners.
        let margin = (height - diameter) / 2
        HStack(spacing: IslandModel.compactDotGap) {
            liveDot(diameter: diameter)
            Bubble(gem: gem, diameter: diameter) { glyph(for: gem) }
                .overlay(alignment: .topTrailing) {
                    let agents = model.store.sessions.values.reduce(0) { $0 + $1.runningSubagents }
                    if agents > 0 {
                        // Running subagents across all sessions.
                        Text("\(agents)")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 3.5)
                            .frame(minWidth: 13, minHeight: 13)
                            .background(Capsule().fill(Crystal.emerald))
                            .overlay(Capsule().strokeBorder(.black, lineWidth: 1.5))
                            .offset(x: 5, y: -3)
                    }
                }
            Spacer(minLength: 0)
            Bubble(gem: gem, diameter: diameter) {
                Text("\(model.activeCount)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(gem == .obsidian ? Crystal.secondary : Crystal.text)
            }
            unreadDot(diameter: diameter)
        }
        .padding(.horizontal, margin)
        .frame(height: height)
    }

    /// Popping in and out of its slot; the slot itself is always laid out, so nothing else moves.
    private static let dotTransition = AnyTransition.scale(scale: 0.3).combined(with: .opacity)

    /// Amber while anything waits for you, emerald while anything runs. Clicking opens the island.
    private func liveDot(diameter: CGFloat) -> some View {
        let live = model.liveDot
        return ZStack {
            if let live {
                Bubble(gem: live, diameter: diameter) {
                    Circle()
                        .fill(live.color)
                        .frame(width: 8, height: 8)
                        .shadow(color: live.color.opacity(0.6), radius: 3)
                }
                .contentShape(Circle())
                .onTapGesture { model.open() }
                .accessibilityElement()
                .accessibilityLabel(live == .amber ? "Needs you" : "Working")
                .accessibilityAddTraits(.isButton)
                .transition(Self.dotTransition)
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(Crystal.expand, value: live)
    }

    /// How many finished replies you haven't read. Clicking opens the oldest of them.
    private func unreadDot(diameter: CGFloat) -> some View {
        let unread = model.unreadCount
        return ZStack {
            if unread > 0 {
                Bubble(gem: .amethyst, diameter: diameter) {
                    Text(unread > 99 ? "99+" : "\(unread)")
                        .font(.system(size: unread > 9 ? 10 : 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Crystal.amethystText)
                        .contentTransition(.numericText())
                }
                .contentShape(Circle())
                .onTapGesture { model.openOldestUnread() }
                .accessibilityElement()
                .accessibilityLabel(unread == 1 ? "1 unread reply" : "\(unread) unread replies")
                .accessibilityAddTraits(.isButton)
                .transition(Self.dotTransition)
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(Crystal.expand, value: unread)
    }

    @ViewBuilder
    private func glyph(for gem: Gem) -> some View {
        switch gem {
        case .amber:
            let question = model.store.sessions.values.contains { $0.status == .question }
                && !model.store.sessions.values.contains { $0.status == .needsPermission }
            Glyph(symbol: question ? "questionmark.bubble" : "lock", color: Crystal.amber, size: 13)
        case .emerald:
            LayerEqualizer(scale: 0.85)
        case .amethyst:
            Glyph(symbol: "sparkle", color: Crystal.amethyst, size: 13)
        case .ruby:
            Glyph(symbol: "exclamationmark.triangle", color: Crystal.ruby, size: 12)
        case .obsidian:
            Glyph(symbol: "moon", color: Crystal.tertiary, size: 13, weight: .medium)
        }
    }
}

/// Tinted circle holding a compact glyph or the session count.
struct Bubble<Content: View>: View {
    let gem: Gem
    let diameter: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let tint = gem == .obsidian ? Color.white : gem.color
        if Theme.isGlass {
            // A glass bead: dark enough to read over a light menu bar, lit along its top edge.
            content
                .frame(width: diameter, height: diameter)
                .background {
                    ZStack {
                        Circle().fill(.black.opacity(0.78))
                        Circle().fill(RadialGradient(colors: [tint.opacity(gem == .obsidian ? 0.08 : 0.26), .clear],
                                                     center: .bottom, startRadius: 0, endRadius: diameter * 0.75))
                        Ellipse().fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0)],
                                                      startPoint: .top, endPoint: .bottom))
                            .frame(width: diameter * 0.7, height: diameter * 0.42)
                            .offset(y: -diameter * 0.22)
                    }
                }
                .overlay(Circle().strokeBorder(tint.opacity(gem == .obsidian ? 0.12 : 0.4), lineWidth: 1))
                .glassEdge(Circle(), strength: 0.8)
        } else {
            content
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(.black))
                .overlay(Circle().strokeBorder(tint.opacity(gem == .obsidian ? 0.1 : 0.28), lineWidth: 1))
        }
    }
}
