import AppKit
import SwiftUI

/// One two-finger swipe on the trackpad, from touch-down to lift-off.
final class SwipeState {
    enum Axis { case horizontal, vertical }
    /// The swipe turns pages; false when it can't (one page, or not on the list).
    var turnsPages = false
    /// A run's response is open: the swipe never turns the pages under it, and a swipe to the
    /// right goes back to the Jobs page.
    var closesRun = false
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var axis: Axis?

    func reset() {
        turnsPages = false
        closesRun = false
        dx = 0
        dy = 0
        axis = nil
    }
}

/// A two-finger horizontal swipe anywhere on the open list turns the pages. Rows never move
/// with it: removing a session is the ✕ on its hovered row or its context menu, so the two
/// gestures can't fight over the same scroll. A mostly vertical swipe scrolls the list. Over a
/// run's response the pages underneath stay put; a swipe to the right goes back to the Jobs page.
/// Scroll events reach the panel even though its app is never active, so a local monitor sees them.
extension IslandController {
    func startSwipeTracking() {
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            // NSEvent isn't Sendable; decide on the main actor from its values, return it out here.
            let phase = event.phase, momentum = event.momentumPhase, precise = event.hasPreciseScrollingDeltas
            let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            let consume = MainActor.assumeIsolated {
                self?.handleScroll(phase: phase, momentum: momentum, precise: precise, dx: dx, dy: dy) ?? false
            }
            return consume ? nil : event
        }) {
            addMonitor(monitor)
        }
    }

    /// Returns true to swallow the event (it moved the pages instead of scrolling the list).
    /// `dx` follows the fingers: negative is a swipe to the left.
    private func handleScroll(phase: NSEvent.Phase, momentum: NSEvent.Phase, precise: Bool, dx: CGFloat, dy: CGFloat) -> Bool {
        // Scrolling or swiping pages closes a row slid open on Remove, without removing.
        if model.removingSessionId != nil { model.removingSessionId = nil }
        guard precise else { return false }
        let swipe = swipeState
        if phase == .began {
            swipe.reset()
            let onList = model.isExpanded && model.selectedSessionId == nil && model.selectedRunId == nil
                && model.store.pendingDecisions.isEmpty
            swipe.turnsPages = onList && model.pages.count > 1
            swipe.closesRun = model.isExpanded && model.selectedRunId != nil && model.store.pendingDecisions.isEmpty
            return false
        }
        // Momentum after a horizontal swipe would scroll the list; swallow it.
        if momentum != [] { return swipe.axis == .horizontal }
        guard swipe.turnsPages || swipe.closesRun else { return false }

        if phase == .changed {
            swipe.dx += dx
            swipe.dy += dy
            // The axis locks once, early: a swipe that starts sideways stays a page turn.
            if swipe.axis == nil, hypot(swipe.dx, swipe.dy) > 6 {
                swipe.axis = abs(swipe.dx) > abs(swipe.dy) * 1.5 ? .horizontal : .vertical
            }
            guard swipe.axis == .horizontal else { return false }
            if swipe.turnsPages { dragPages(swipe.dx) }
            return true
        }
        if phase == .ended || phase == .cancelled {
            defer { swipe.turnsPages = false; swipe.closesRun = false }
            guard swipe.axis == .horizontal else { return false }
            if swipe.turnsPages {
                finishPageSwipe(swipe.dx)
            } else if swipe.dx >= Self.swipeThreshold {
                model.closeRun()
            }
            return true
        }
        return false
    }

    /// The pages follow the fingers, giving only a little past the first and last.
    private func dragPages(_ dx: CGFloat) {
        let pages = model.pages
        let i = pages.firstIndex(of: model.currentPage) ?? 0
        let pastEnd = (i == 0 && dx > 0) || (i == pages.count - 1 && dx < 0)
        // The height at the swipe's start holds until the cursor next moves (see heldBodyHeight).
        if !model.isPageDragging { model.holdPanelHeight() }
        model.isPageDragging = true
        model.pageDrag = pastEnd ? dx * 0.25 : dx
    }

    /// How far the fingers go before a swipe counts.
    private static var swipeThreshold: CGFloat { min(60, PagedPanel.pageWidth / 3) }

    /// Past 60 pt turns the page; a shorter swipe springs back.
    private func finishPageSwipe(_ dx: CGFloat) {
        let threshold = Self.swipeThreshold
        model.isPageDragging = false
        if dx <= -threshold { model.turnPage(by: 1) } else if dx >= threshold { model.turnPage(by: -1) }
        model.pageDrag = 0
    }
}
