import SwiftUI
import IslandCore

// "Orbit": a workflow as a progress ring and a dot per agent (see WorkflowOrbit). The ring
// replaces the tree's icon and, on the closed island, wraps the glyph's own bubble.

extension WorkflowOrbit.Ring {
    var color: Color { tint == .finished ? Crystal.amethyst : Crystal.emerald }
}

/// The progress ring: lit from twelve o'clock for the agents back, a ruby slice for the ones that
/// stopped, a dim track for the rest. Changes ease in; nothing moves in between.
struct OrbitRing: View {
    let ring: WorkflowOrbit.Ring
    let diameter: CGFloat
    let lineWidth: CGFloat
    /// Under the arcs; nil leaves the unlit part clear (on the closed island, around the bubble).
    var track: Color? = Crystal.keyCap

    var body: some View {
        let circle = Circle().inset(by: lineWidth / 2)
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
        ZStack {
            if let track { circle.stroke(track, style: style) }
            circle.trim(from: 0, to: ring.done).stroke(ring.color, style: style)
            circle.trim(from: ring.done, to: ring.failedEnd).stroke(Crystal.ruby, style: style)
        }
        .rotationEffect(.degrees(-90))
        .frame(width: diameter, height: diameter)
        .animation(.easeOut(duration: 0.35), value: ring)
    }
}

/// A dot per agent in a small grid (WorkflowOrbit.grid): emerald when back (amethyst once the run
/// is over), an emerald ring breathing while at work, ruby when stopped, dim while queued.
struct OrbitDots: View {
    let dots: [WorkflowOrbit.Dot]
    let finished: Bool
    @Environment(\.drawsStatically) private var drawsStatically
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let grid = WorkflowOrbit.grid(count: dots.count)
        let size = CGSize(width: grid.width, height: grid.height)
        let running = dots.indices.filter { dots[$0] == .running && !finished }
        ZStack(alignment: .topLeading) {
            ForEach(dots.indices, id: \.self) { i in
                if !running.contains(i) {
                    Circle().fill(fill(dots[i]))
                        .frame(width: grid.dot, height: grid.dot)
                        .offset(x: grid.origin(of: i).x, y: grid.origin(of: i).y)
                }
            }
            if !running.isEmpty {
                if drawsStatically || reduceMotion {
                    runningRings(running, grid: grid, dimmed: false)
                } else {
                    // Two phases a breath, so the content is rebuilt twice per cycle, not per frame;
                    // the animation between them is SwiftUI's.
                    PhaseAnimator([false, true]) { dimmed in
                        runningRings(running, grid: grid, dimmed: dimmed)
                    } animation: { _ in .easeInOut(duration: 0.7) }
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .animation(.easeOut(duration: 0.25), value: dots)
        .accessibilityHidden(true)
    }

    private func fill(_ dot: WorkflowOrbit.Dot) -> Color {
        switch dot {
        case .done, .running: finished ? Crystal.amethyst : Crystal.emerald
        case .failed: Crystal.ruby
        case .queued: Crystal.keyCap
        }
    }

    private func runningRings(_ indices: [Int], grid: WorkflowOrbit.Grid, dimmed: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(indices, id: \.self) { i in
                Circle().strokeBorder(Crystal.emerald, lineWidth: grid.dot >= 5 ? 1.5 : 1)
                    .frame(width: grid.dot, height: grid.dot)
                    .scaleEffect(dimmed ? 0.7 : 1)
                    .opacity(dimmed ? 0.45 : 1)
                    .offset(x: grid.origin(of: i).x, y: grid.origin(of: i).y)
            }
        }
        .frame(width: grid.width, height: grid.height, alignment: .topLeading)
    }
}

/// A dynamic workflow in the tree, in two lines: the ring, its name and time; then its phase and
/// agents back (or what stopped) beside a dot per agent. Over, the ring turns amethyst with a
/// check, and the line says Done.
struct WorkflowNode: View {
    let run: WorkflowRun
    let now: Date

    var body: some View {
        let elapsed = Clock.format((run.finishedAt ?? now).timeIntervalSince(run.startedAt))
        let ring = WorkflowOrbit.ring(run)
        let summary = WorkflowOrbit.summary(run, elapsed: elapsed)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ZStack {
                    OrbitRing(ring: ring, diameter: 16, lineWidth: 2.5)
                    if !run.isRunning {
                        Glyph(symbol: "checkmark", color: Crystal.amethyst, size: 8, weight: .heavy)
                    }
                }
                // As wide as the other tree icons, so the labels line up; the ring spills a point.
                .frame(width: 14, height: 14)
                Text("Workflow")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.4)
                    .textCase(.uppercase)
                    .foregroundStyle(Crystal.tertiary)
                    .fixedSize()
                Text(run.name)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Crystal.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(elapsed)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Crystal.secondary)
                    .fixedSize()
            }
            .frame(height: 20)
            HStack(alignment: .center, spacing: 12) {
                (Text(summary.lead)
                    .fontWeight(.semibold)
                    .foregroundColor(run.isRunning ? Crystal.text : Crystal.amethystText)
                    + Text(summary.detail).foregroundColor(Crystal.tertiary)
                    + Text(summary.failure).foregroundColor(Crystal.rubyText))
                    .font(.system(size: 11.5).monospacedDigit())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(run.runningLabels.isEmpty ? "" : run.runningLabels.joined(separator: "\n"))
                if run.total > 0 {
                    OrbitDots(dots: WorkflowOrbit.dots(run), finished: !run.isRunning)
                        .fixedSize()
                }
            }
            .frame(minHeight: 15)
            .padding(.leading, 22)
        }
        .padding(.top, 5)
        .padding(.bottom, 8)
        .padding(.trailing, 2)
    }
}
