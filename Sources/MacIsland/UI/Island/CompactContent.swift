import SwiftUI
import IslandCore

/// Answers one question: "am I needed right now". Glyph on the left, session count on the right,
/// and beyond them the jobs: a clock while there are any (left) and the unread ones (right).
struct CompactContent: View {
    let model: IslandModel

    var body: some View {
        let gem = model.stateGem
        let height = model.compactSize.height
        let diameter = model.compactBadgeDiameter
        // Same gap to the side as to the bottom, so the circles sit evenly in the corners.
        let margin = (height - diameter) / 2
        HStack(spacing: IslandModel.compactDotGap) {
            jobsClock(diameter: diameter)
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
            unreadJobs(diameter: diameter)
        }
        .padding(.horizontal, margin)
        .frame(height: height)
    }

    /// Popping in and out of its slot; the slot itself is always laid out, so nothing else moves.
    private static let dotTransition = AnyTransition.scale(scale: 0.3).combined(with: .opacity)

    /// A clock while there are jobs: amber when one is blocked, emerald while one runs, neutral
    /// otherwise. Clicking opens the island on the jobs.
    private func jobsClock(diameter: CGFloat) -> some View {
        let gem = model.jobsClockGem
        return ZStack {
            if let gem {
                Bubble(gem: gem, diameter: diameter) {
                    // Drawn rather than an SF Symbol, which came out white whatever the tint.
                    ClockGlyph()
                        .stroke(gem == .obsidian ? Crystal.secondary : gem.color,
                                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .frame(width: 12, height: 12)
                }
                .contentShape(Circle())
                .onTapGesture { model.openJobs() }
                .accessibilityElement()
                .accessibilityLabel(gem == .amber ? "Jobs, one needs you" : gem == .emerald ? "Jobs running" : "Jobs")
                .accessibilityAddTraits(.isButton)
                .transition(Self.dotTransition)
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(Crystal.expand, value: gem)
    }

    /// How many finished jobs you haven't read, on a small clock face, blinking slowly in
    /// amethyst. Clicking opens the oldest of them.
    private func unreadJobs(diameter: CGFloat) -> some View {
        let unread = model.unreadJobs
        return ZStack {
            if unread > 0 {
                Bubble(gem: .amethyst, diameter: diameter) {
                    ZStack {
                        BlinkHalo(color: Crystal.amethyst, diameter: diameter, staticLevel: model.staticBlinkLevel)
                        ClockTicks()
                            .stroke(Crystal.amethystText.opacity(0.75), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                            .frame(width: diameter - 4, height: diameter - 4)
                        Text(unread > 99 ? "99+" : "\(unread)")
                            .font(.system(size: unread > 99 ? 7.5 : unread > 9 ? 9.5 : 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(Crystal.text)
                            .contentTransition(.numericText())
                    }
                }
                .contentShape(Circle())
                .onTapGesture { model.openOldestUnreadJob() }
                .accessibilityElement()
                .accessibilityLabel(unread == 1 ? "1 finished job unread" : "\(unread) finished jobs unread")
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

/// A clock face without hands: 12 ticks around the rim, the four at the quarters longer.
struct ClockTicks: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        for i in 0..<12 {
            let angle = Double(i) * .pi / 6
            let inner = outer - (i % 3 == 0 ? 3 : 1.6)
            let dx = CGFloat(sin(angle)), dy = CGFloat(-cos(angle))
            p.move(to: CGPoint(x: c.x + dx * inner, y: c.y + dy * inner))
            p.addLine(to: CGPoint(x: c.x + dx * outer, y: c.y + dy * outer))
        }
        return p
    }
}

/// A small clock: the rim and two hands showing three o'clock.
struct ClockGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(rect.width, rect.height) / 2
        let c = CGPoint(x: rect.midX, y: rect.midY)
        p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        p.move(to: CGPoint(x: c.x, y: c.y - r * 0.58))
        p.addLine(to: c)
        p.addLine(to: CGPoint(x: c.x + r * 0.45, y: c.y))
        return p
    }
}
