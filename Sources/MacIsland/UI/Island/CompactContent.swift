import SwiftUI
import IslandCore

/// Answers one question: "am I needed right now". Glyph on the left, session count on the right,
/// and beyond the glyph a clock while there are jobs, blinking while a run's response is unread.
struct CompactContent: View {
    let model: IslandModel

    var body: some View {
        if model.updateGate.blocksIsland {
            updateRequired
        } else {
            sessions
        }
    }

    /// A required update: its glyph and "Update required" / "Updating…" beside the notch.
    private var updateRequired: some View {
        let gem = model.stateGem
        let height = model.compactSize.height
        let diameter = model.compactBadgeDiameter
        let margin = (height - diameter) / 2
        let installing = { if case .installing = model.updateGate { return true } else { return false } }()
        return HStack(spacing: IslandModel.compactDotGap) {
            Color.clear.frame(width: diameter, height: diameter)
            Bubble(gem: gem, diameter: diameter) {
                Glyph(symbol: installing ? "arrow.triangle.2.circlepath" : "arrow.down", color: gem.color, size: 12)
            }
            Spacer(minLength: 0)
            Bubble(gem: gem, diameter: diameter) {
                Glyph(symbol: installing ? "ellipsis" : "exclamationmark", color: gem.color, size: 11)
            }
            Color.clear.frame(width: diameter, height: diameter)
        }
        .padding(.horizontal, margin)
        .frame(height: height)
        .help(installing ? "Updating Mac Island…" : "Update required")
    }

    @ViewBuilder
    private var sessions: some View {
        let gem = model.stateGem
        let height = model.compactSize.height
        let diameter = model.compactBadgeDiameter
        // Same gap to the side as to the bottom, so the circles sit evenly in the corners.
        let margin = (height - diameter) / 2
        HStack(spacing: IslandModel.compactDotGap) {
            jobsClock(diameter: diameter)
            let agents = model.store.listed.reduce(0) { $0 + $1.runningAgents }
            // A workflow's progress rings the glyph's own bubble (see WorkflowOrbit).
            let orbit = WorkflowOrbit.compactBubble(model.store.listed.flatMap { $0.workflowsShown(at: model.clock) },
                                                    agents: agents, islandRunning: gem == .emerald,
                                                    islandAlert: gem == .amber || gem == .ruby)
            Bubble(gem: orbit.center == .check ? .amethyst : gem, diameter: diameter) { center(orbit.center, gem: gem) }
                .overlay {
                    if let ring = orbit.ring {
                        OrbitRing(ring: ring, diameter: diameter + 4, lineWidth: 2.5)
                            .transition(.opacity)
                    }
                }
                .animation(Crystal.expand, value: orbit.ring == nil)
                .overlay(alignment: .topTrailing) {
                    // Running subagents and workflow agents across all sessions; inside the ring
                    // when it counts them itself.
                    if agents > 0, orbit.center != .count(agents) {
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
            // Room mirroring the clock's, so the badges stay centred on the notch; never hit.
            Color.clear.frame(width: diameter, height: diameter)
        }
        .padding(.horizontal, margin)
        .frame(height: height)
    }

    /// Popping in and out of its slot; the slot itself is always laid out, so nothing else moves.
    private static let dotTransition = AnyTransition.scale(scale: 0.3).combined(with: .opacity)

    /// A clock while there are jobs, lit like the Jobs page's sections (see JobsLight): a steady
    /// amber glow when a run needs you, amethyst and blinking slowly while a finished run's
    /// response is unread (a steady glow with Reduce Motion), a faint emerald glow while one
    /// runs, neutral otherwise. Clicking opens the unread response, or else the jobs.
    private func jobsClock(diameter: CGFloat) -> some View {
        let gem = model.jobsClockGem
        // Only the unread state blinks: a run needing you outranks it and glows steadily.
        let blinks = gem == .amethyst
        return ZStack {
            if let gem {
                Bubble(gem: gem, diameter: diameter) {
                    ZStack {
                        if blinks {
                            BlinkHalo(color: gem.color, diameter: diameter, staticLevel: model.staticBlinkLevel)
                                .transition(.opacity)
                        } else if let glow = Self.glow(gem) {
                            Circle().fill(gem.color.opacity(glow))
                                .frame(width: diameter, height: diameter)
                                .transition(.opacity)
                        }
                        // Drawn rather than an SF Symbol, which came out white whatever the tint.
                        ClockGlyph()
                            .stroke(gem == .obsidian ? Crystal.secondary : gem.color,
                                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                            .frame(width: 12, height: 12)
                    }
                }
                .contentShape(Circle())
                .onTapGesture { blinks ? model.openOldestUnreadJob() : model.openJobs() }
                .pointingHand()
                .accessibilityElement()
                .accessibilityLabel(label(gem: gem, blinks: blinks))
                .accessibilityAddTraits(.isButton)
                .transition(Self.dotTransition)
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(Crystal.expand, value: gem)
        .animation(Crystal.expand, value: blinks)
    }

    /// Steady glow inside the clock's circle, by state; none at rest.
    private static func glow(_ gem: Gem) -> Double? {
        switch gem {
        case .amber: 0.3
        case .emerald: 0.2
        case .amethyst: 0.42
        case .obsidian, .ruby: nil
        }
    }

    private func label(gem: Gem, blinks: Bool) -> String {
        if gem == .amber { return "Jobs, one needs you" }
        if blinks { return "Jobs, a finished run's response is unread" }
        return gem == .emerald ? "Jobs running" : "Jobs"
    }

    /// Inside the glyph's bubble: its glyph, or with a workflow ringing it, the agents at work or
    /// a check once it's done.
    @ViewBuilder
    private func center(_ center: WorkflowOrbit.CompactCenter, gem: Gem) -> some View {
        switch center {
        case .glyph:
            glyph(for: gem)
        case .count(let n):
            Text("\(n)")
                .font(.system(size: n > 99 ? 8 : 10, weight: .bold).monospacedDigit())
                .foregroundStyle(Crystal.emerald)
                .contentTransition(.numericText())
        case .check:
            Glyph(symbol: "checkmark", color: Crystal.amethyst, size: 12, weight: .bold)
        }
    }

    @ViewBuilder
    private func glyph(for gem: Gem) -> some View {
        switch gem {
        case .amber:
            let question = model.store.listed.contains { $0.status == .question }
                && !model.store.listed.contains { $0.status == .needsPermission }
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
