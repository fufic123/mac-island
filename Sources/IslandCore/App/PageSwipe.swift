import Foundation

/// One two-finger swipe on the trackpad over the open island, from touch-down to lift-off: which
/// scroll events turn the pages (and are swallowed) and which scroll the list. Pure, so it can be
/// checked; the controller feeds it the events' phases and deltas and acts on what it returns.
public struct PageSwipe: Sendable {
    public enum Axis: Sendable { case horizontal, vertical }

    /// A scroll event's gesture phase (NSEvent.phase, reduced to what matters here).
    public enum Phase: Sendable { case began, changed, ended, other }

    public enum Outcome: Equatable, Sendable {
        /// Not a page swipe: the list scrolls as usual.
        case pass
        /// Part of a page swipe, with nothing to move (momentum, a run's response).
        case swallow
        /// The pages follow the fingers this far (points, negative towards the next page).
        case drag(Double)
        /// The fingers lifted: turn this many pages (0 springs back), settling with one animation.
        case settle(turn: Int)
        /// The fingers lifted after a swipe to the right over a run's response: back to Jobs.
        case closeRun
    }

    /// How far the fingers go before the axis locks.
    public static let axisLockDistance = 6.0

    /// The swipe turns pages; false when it can't (one page, or not on the list).
    public private(set) var turnsPages = false
    /// A run's response is open: the pages under it stay put, a swipe right goes back.
    public private(set) var closesRun = false
    public private(set) var dx = 0.0
    public private(set) var dy = 0.0
    public private(set) var axis: Axis?
    /// How far the fingers go before a swipe turns the page.
    public let threshold: Double

    public init(threshold: Double) {
        self.threshold = threshold
    }

    /// The fingers touched down. `dx` follows the fingers (negative is a swipe to the left).
    public mutating func begin(turnsPages: Bool, closesRun: Bool, dx: Double = 0, dy: Double = 0) -> Outcome {
        self.turnsPages = turnsPages
        self.closesRun = closesRun
        self.dx = 0
        self.dy = 0
        axis = nil
        // The first event carries the first bit of movement; dropping it lags the page behind.
        return turnsPages || closesRun ? move(dx: dx, dy: dy) : .pass
    }

    /// Any scroll event after the first (`.began` goes to `begin`). `momentum` is true for the inertia AppKit adds after
    /// lift-off; it never moves the pages, and after a sideways swipe it mustn't scroll the list.
    public mutating func handle(phase: Phase, momentum: Bool, dx: Double, dy: Double) -> Outcome {
        if momentum { return axis == .horizontal ? .swallow : .pass }
        guard turnsPages || closesRun else { return .pass }
        switch phase {
        case .changed:
            return move(dx: dx, dy: dy)
        case .ended:
            let pages = turnsPages, run = closesRun
            turnsPages = false
            closesRun = false
            guard axis == .horizontal else { return .pass }
            if pages { return .settle(turn: turn) }
            return run && self.dx >= threshold ? .closeRun : .swallow
        // A new touch-down goes through `begin`, which decides afresh what the swipe can do.
        case .began, .other:
            return .pass
        }
    }

    /// Pages to turn for the distance swiped: one either way past the threshold.
    public var turn: Int {
        if dx <= -threshold { return 1 }
        if dx >= threshold { return -1 }
        return 0
    }

    private mutating func move(dx: Double, dy: Double) -> Outcome {
        self.dx += dx
        self.dy += dy
        // The axis locks once, early: a swipe that starts sideways stays a page turn.
        if axis == nil, hypot(self.dx, self.dy) > Self.axisLockDistance {
            axis = abs(self.dx) > abs(self.dy) * 1.5 ? .horizontal : .vertical
        }
        guard axis == .horizontal else { return .pass }
        return turnsPages ? .drag(self.dx) : .swallow
    }

    /// Where the pages sit for a drag of `dx` on page `index` of `count`: with the fingers,
    /// giving only a quarter as much past the first and last.
    public static func offset(dx: Double, index: Int, count: Int) -> Double {
        let pastEnd = (index <= 0 && dx > 0) || (index >= count - 1 && dx < 0)
        return pastEnd ? dx * 0.25 : dx
    }
}
