// The workflow's "Orbit" look: its ring, its dots and their grid, the line under its name, and
// the closed island's ring around its glyph.
import Foundation
import IslandCore

@MainActor
func runOrbitChecks() {
    let t0 = Date(timeIntervalSince1970: 0)
    func agents(_ states: String, phase: String? = "Areas") -> [WorkflowAgent] {
        states.enumerated().map { i, c in
            WorkflowAgent(id: "a\(i)", label: "fe:\(i)", phase: phase,
                          state: c == "d" ? .done : c == "f" ? .stopped : .running)
        }
    }
    func run(_ states: String, finished: Bool = false, phase: String? = "Areas") -> WorkflowRun {
        WorkflowRun(id: "wf", name: "pure-trace", agents: agents(states, phase: phase), startedAt: t0,
                    finishedAt: finished ? t0.addingTimeInterval(247) : nil)
    }

    // MARK: Dots
    check(WorkflowOrbit.dots(run("ddrrf")) == [.done, .done, .running, .running, .failed],
          "[orbit] a dot per agent, in start order: back, at work, stopped")
    check(WorkflowOrbit.dots(run("")).isEmpty, "[orbit] no agents yet: no dots")

    // MARK: Ring
    let early = WorkflowOrbit.ring(run("ddrrrrrr"))
    check(early == .init(done: 0.25, failed: 0, tint: .running), "[orbit] 2 of 8 back: a quarter of the ring lit, emerald")
    let mid = WorkflowOrbit.ring(run("ddddfrrd"))
    check(mid.done == 5.0 / 8 && mid.failed == 1.0 / 8 && mid.failedEnd == 0.75 && mid.tint == .running,
          "[orbit] 5 back, 1 stopped of 8: emerald to 5/8, then a ruby slice to 6/8")
    let done = WorkflowOrbit.ring(run("dddddddd", finished: true))
    check(done == .init(done: 1, failed: 0, tint: .finished), "[orbit] over: a full amethyst ring")
    let doneFailed = WorkflowOrbit.ring(run("dddrdddf", finished: true))
    check(doneFailed.done == 7.0 / 8 && doneFailed.failed == 1.0 / 8 && doneFailed.tint == .finished,
          "[orbit] over with one stopped: amethyst all round but its ruby slice, an agent never heard from counted done")
    check(WorkflowOrbit.ring(run("")) == .init(done: 0, failed: 0, tint: .running)
          && WorkflowOrbit.ring(run("", finished: true)) == .init(done: 1, failed: 0, tint: .finished),
          "[orbit] no agents: an empty track while running, a closed ring once over")

    // MARK: Grid
    let g8 = WorkflowOrbit.grid(count: 8)
    check(g8.columns == 8 && g8.rows == 1 && g8.dot == 6 && g8.gap == 3 && g8.width == 69 && g8.height == 6,
          "[orbit] 8 agents: one row of 6 pt dots, 3 pt apart")
    let g12 = WorkflowOrbit.grid(count: 12)
    check(g12.columns == 12 && g12.rows == 1 && g12.width == WorkflowOrbit.maxGridWidth, "[orbit] 12 agents fill one row")
    let g24 = WorkflowOrbit.grid(count: 24)
    check(g24.columns == 12 && g24.rows == 2 && g24.dot == 6 && g24.height == 15, "[orbit] 24 agents: two rows of 12")
    let g13 = WorkflowOrbit.grid(count: 13)
    check(g13.columns == 7 && g13.rows == 2, "[orbit] 13 agents wrap evenly, 7 + 6")
    let g30 = WorkflowOrbit.grid(count: 30)
    check(g30.dot < 6 && g30.rows == 2 && g30.columns * g30.rows >= 30 && g30.width <= WorkflowOrbit.maxGridWidth,
          "[orbit] 30 agents: smaller dots, still two rows, no wider")
    let g200 = WorkflowOrbit.grid(count: 200)
    check(g200.dot == 3 && g200.columns * g200.rows >= 200 && g200.width <= WorkflowOrbit.maxGridWidth,
          "[orbit] 200 agents: 3 pt dots, more rows, never wider than the design's grid")
    check((1...120).allSatisfy { n in
        let g = WorkflowOrbit.grid(count: n)
        return g.columns * g.rows >= n && (g.columns - 1) * g.rows < n && g.width <= WorkflowOrbit.maxGridWidth
    }, "[orbit] any count: every dot has a place, no empty column, within the width")
    check(g24.origin(of: 0) == (0, 0) && g24.origin(of: 11) == (99, 0) && g24.origin(of: 12) == (0, 9),
          "[orbit] dots fill row by row")
    check(WorkflowOrbit.grid(count: 0).width == 0, "[orbit] no agents: an empty grid")

    // MARK: Summary
    check(WorkflowOrbit.summary(run("ddrrrrrr"), elapsed: "0:48") == .init(lead: "Areas", detail: " · 2 of 8", failure: ""),
          "[orbit] running: phase, then agents back of all")
    check(WorkflowOrbit.summary(run("ddddfrrd"), elapsed: "2:31") == .init(lead: "Areas", detail: " · 5 of 8", failure: " · fe:4 stopped"),
          "[orbit] one stopped: not counted as back, named in ruby")
    check(WorkflowOrbit.summary(run("dfdfrr"), elapsed: "2:31").failure == " · 2 stopped", "[orbit] more stopped: counted")
    check(WorkflowOrbit.summary(run("dddddddd", finished: true), elapsed: "4:07") == .init(lead: "Done", detail: " · 8 agents · 4:07", failure: ""),
          "[orbit] over: Done, how many agents, how long")
    check(WorkflowOrbit.summary(run(""), elapsed: "0:01").lead == "Starting…", "[orbit] no agents yet: starting")
    check(WorkflowOrbit.summary(run("dr", phase: nil), elapsed: "0:10") == .init(lead: "1 of 2", detail: "", failure: ""),
          "[orbit] no phase: just the count")

    // MARK: Closed island
    let two = [run("ddrrrrrr"), run("ddddfrrd")]
    let combined = WorkflowOrbit.compact(two)
    check(combined == .init(done: 7.0 / 16, failed: 1.0 / 16, tint: .running), "[orbit] closed: running workflows' agents taken together")
    check(WorkflowOrbit.compact([run("dd", finished: true), run("drr")]) == .init(done: 1.0 / 3, failed: 0, tint: .running),
          "[orbit] closed: a finished run doesn't count while another runs")
    check(WorkflowOrbit.compact([run("dd", finished: true)])?.tint == .finished && WorkflowOrbit.compact([]) == nil,
          "[orbit] closed: amethyst once all are over; no ring without a workflow")
    let bubble = WorkflowOrbit.compactBubble(two, agents: 9, islandRunning: true, islandAlert: false)
    check(bubble.ring != nil && bubble.center == .count(9), "[orbit] closed, running: the centre counts agents at work")
    check(WorkflowOrbit.compactBubble(two, agents: 9, islandRunning: false, islandAlert: true).center == .glyph
          && WorkflowOrbit.compactBubble(two, agents: 9, islandRunning: false, islandAlert: true).ring != nil,
          "[orbit] closed, asking for the user: its glyph stays inside the ring")
    let over = [run("dddddddd", finished: true)]
    check(WorkflowOrbit.compactBubble(over, agents: 0, islandRunning: false, islandAlert: false).center == .check,
          "[orbit] closed, done: a check in the amethyst ring")
    let busy = WorkflowOrbit.compactBubble(over, agents: 2, islandRunning: true, islandAlert: false)
    check(busy.ring == nil && busy.center == .glyph,
          "[orbit] closed, done while another session works: no ring, the running glyph")
    check(WorkflowOrbit.compactBubble([run("dd")], agents: 0, islandRunning: true, islandAlert: false).center == .glyph,
          "[orbit] closed, every agent back, the script still going: the running glyph")
}
