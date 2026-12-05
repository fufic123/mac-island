import Foundation

/// How a workflow shows in the tree and on the closed island ("Orbit"): a progress ring (emerald
/// for agents back, a ruby slice for ones that stopped, amethyst once the run is over) and a dot
/// per agent, wrapped into a small grid.
public enum WorkflowOrbit {
    /// One agent's dot.
    public enum Dot: Equatable, Sendable {
        /// Known to the script but not started yet.
        case queued
        /// At work: an emerald ring that breathes.
        case running
        /// Back: emerald, amethyst once the run is over.
        case done
        /// Stopped without a result: ruby.
        case failed
    }

    /// The ring's colour: emerald while the run goes on, amethyst once it's over.
    public enum Tint: Equatable, Sendable {
        case running
        case finished
    }

    /// The ring: `done` of it lit (from twelve o'clock, clockwise), then `failed` in ruby, the rest
    /// a dim track. Fractions of a full turn.
    public struct Ring: Equatable, Sendable {
        public var done: Double
        public var failed: Double
        public var tint: Tint

        public init(done: Double, failed: Double, tint: Tint) {
            self.done = done
            self.failed = failed
            self.tint = tint
        }

        /// Where the ruby slice ends.
        public var failedEnd: Double { min(1, done + failed) }
    }

    /// The dot grid: `columns` across, `rows` down, dots of `dot` points `gap` apart.
    public struct Grid: Equatable, Sendable {
        public var columns: Int
        public var rows: Int
        public var dot: Double
        public var gap: Double

        public var width: Double { columns > 0 ? Double(columns) * dot + Double(columns - 1) * gap : 0 }
        public var height: Double { rows > 0 ? Double(rows) * dot + Double(rows - 1) * gap : 0 }

        /// Top-left corner of dot `i`, filled row by row.
        public func origin(of i: Int) -> (x: Double, y: Double) {
            guard columns > 0 else { return (0, 0) }
            return (Double(i % columns) * (dot + gap), Double(i / columns) * (dot + gap))
        }
    }

    /// The dots in the order the agents started.
    public static func dots(_ run: WorkflowRun) -> [Dot] {
        run.agents.map { agent in
            switch agent.state {
            case .running: .running
            case .done: .done
            case .stopped: .failed
            }
        }
    }

    public static func failed(_ run: WorkflowRun) -> Int { run.agents.filter { $0.state == .stopped }.count }
    /// Back with a result.
    public static func succeeded(_ run: WorkflowRun) -> Int { run.agents.filter { $0.state == .done }.count }

    public static func ring(_ run: WorkflowRun) -> Ring {
        ring(succeeded: succeeded(run), failed: failed(run), total: run.total, finished: !run.isRunning)
    }

    static func ring(succeeded: Int, failed: Int, total: Int, finished: Bool) -> Ring {
        // A run over with nothing to count still closes its ring.
        guard total > 0 else { return Ring(done: finished ? 1 : 0, failed: 0, tint: finished ? .finished : .running) }
        let failedPart = Double(failed) / Double(total)
        // Over: whatever didn't fail is done, agents never heard back from included.
        let donePart = finished ? 1 - failedPart : Double(succeeded) / Double(total)
        return Ring(done: donePart, failed: failedPart, tint: finished ? .finished : .running)
    }

    /// The widest the grid gets: twelve 6 pt dots 3 pt apart, as the design sets it.
    public static let maxGridWidth: Double = 12 * 6 + 11 * 3

    /// Sizes tried in turn, largest first, until the dots fit in `maxRows`.
    private static let sizes: [(dot: Double, gap: Double)] = [(6, 3), (5, 2.5), (4, 2), (3, 1.5)]
    static let maxRows = 2

    /// Up to twelve dots in a row, wrapping onto a second; beyond two rows the dots shrink (down to
    /// 3 pt) so more fit across, and only past that does the grid grow more rows.
    public static func grid(count: Int) -> Grid {
        guard count > 0 else { return Grid(columns: 0, rows: 0, dot: 6, gap: 3) }
        for (i, size) in sizes.enumerated() {
            let fit = Int((maxGridWidth + size.gap) / (size.dot + size.gap))
            let columns = min(count, fit)
            let rows = (count + columns - 1) / columns
            if rows <= maxRows || i == sizes.count - 1 {
                // Balanced rows: 13 dots go 7 + 6 rather than 12 + 1.
                let even = (count + rows - 1) / rows
                return Grid(columns: even, rows: rows, dot: size.dot, gap: size.gap)
            }
        }
        return Grid(columns: 0, rows: 0, dot: 6, gap: 3)
    }

    /// The line under the name: what's going on, then what stopped, e.g.
    /// ("Areas", " · 5 of 8", " · i18n stopped") or ("Done", " · 8 agents · 4:07", "").
    public struct Summary: Equatable, Sendable {
        public var lead: String
        public var detail: String
        public var failure: String

        public init(lead: String, detail: String, failure: String) {
            self.lead = lead
            self.detail = detail
            self.failure = failure
        }
    }

    public static func summary(_ run: WorkflowRun, elapsed: String) -> Summary {
        let failedAgents = run.agents.filter { $0.state == .stopped }
        let failure: String = switch failedAgents.count {
        case 0: ""
        case 1: " · \(failedAgents[0].label) stopped"
        default: " · \(failedAgents.count) stopped"
        }
        if !run.isRunning {
            let agents = run.total == 1 ? "1 agent" : "\(run.total) agents"
            return Summary(lead: "Done", detail: (run.total > 0 ? " · \(agents)" : "") + " · \(elapsed)", failure: failure)
        }
        guard run.total > 0 else { return Summary(lead: "Starting…", detail: "", failure: "") }
        let count = "\(succeeded(run)) of \(run.total)"
        if let phase = run.phase {
            return Summary(lead: phase, detail: " · " + count, failure: failure)
        }
        return Summary(lead: count, detail: "", failure: failure)
    }

    /// The closed island's ring around its glyph: the workflows still running, taken together;
    /// once none runs, a full amethyst ring while a finished one is still shown. Nil with no
    /// workflow to show.
    public static func compact(_ runs: [WorkflowRun]) -> Ring? {
        let running = runs.filter(\.isRunning)
        if !running.isEmpty {
            return ring(succeeded: running.reduce(0) { $0 + succeeded($1) }, failed: running.reduce(0) { $0 + failed($1) },
                        total: running.reduce(0) { $0 + $1.total }, finished: false)
        }
        let finished = runs.filter { !$0.isRunning }
        guard !finished.isEmpty else { return nil }
        return ring(succeeded: finished.reduce(0) { $0 + succeeded($1) }, failed: finished.reduce(0) { $0 + failed($1) },
                    total: finished.reduce(0) { $0 + $1.total }, finished: true)
    }

    /// What sits inside the closed island's ring.
    public enum CompactCenter: Equatable, Sendable {
        /// The state's own glyph, as without a workflow.
        case glyph
        /// The number of agents at work, in emerald.
        case count(Int)
        /// A check in amethyst: the run is done.
        case check
    }

    /// The closed island's glyph bubble with its ring. The island's state decides first: while it
    /// asks for the user or has lost its hooks, its glyph stays (the ring still shows). Running,
    /// the centre counts the agents at work; a finished run shows its check, and its amethyst
    /// ring goes once something else is running again.
    public static func compactBubble(_ runs: [WorkflowRun], agents: Int, islandRunning: Bool,
                                     islandAlert: Bool) -> (ring: Ring?, center: CompactCenter) {
        guard let ring = compact(runs) else { return (nil, .glyph) }
        if islandAlert { return (ring, .glyph) }
        switch ring.tint {
        case .running: return (ring, islandRunning && agents > 0 ? .count(agents) : .glyph)
        case .finished: return islandRunning ? (nil, .glyph) : (ring, .check)
        }
    }
}
