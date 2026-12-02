import AppKit
import IslandCore
import SwiftUI

/// A two-finger horizontal swipe anywhere on the open list turns the pages. Rows never move
/// with it: removing a session is the ✕ on its hovered row or its context menu, so the two
/// gestures can't fight over the same scroll. A mostly vertical swipe scrolls the list. Over a
/// run's response the pages underneath stay put; a swipe to the right goes back to the Jobs page.
/// Scroll events reach the panel even though its app is never active, so a local monitor sees them.
/// Which events do what is PageSwipe's call (IslandCore, checked); this only feeds and applies it.
extension IslandController {
    func startSwipeTracking() {
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            // NSEvent isn't Sendable; decide on the main actor from its values, return it out here.
            let phase = event.phase, momentum = event.momentumPhase != [], precise = event.hasPreciseScrollingDeltas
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
    private func handleScroll(phase: NSEvent.Phase, momentum: Bool, precise: Bool, dx: CGFloat, dy: CGFloat) -> Bool {
        // Scrolling or swiping pages closes a row slid open on Remove, without removing.
        if model.removingSessionId != nil { model.removingSessionId = nil }
        guard precise else { return false }
        let outcome: PageSwipe.Outcome
        if phase == .began, !momentum {
            let open = model.isExpanded && model.store.pendingDecisions.isEmpty
            let onList = open && model.selectedSessionId == nil && model.selectedRunId == nil
            outcome = swipe.begin(turnsPages: onList && model.pages.count > 1, closesRun: open && model.selectedRunId != nil,
                                  dx: Double(dx), dy: Double(dy))
        } else {
            let p: PageSwipe.Phase = phase == .changed ? .changed : phase == .ended || phase == .cancelled ? .ended : .other
            outcome = swipe.handle(phase: p, momentum: momentum, dx: Double(dx), dy: Double(dy))
        }
        switch outcome {
        case .pass: return false
        case .swallow: return true
        case let .drag(dx):
            dragPages(dx)
            return true
        case let .settle(turn):
            settlePages(turning: turn)
            return true
        case .closeRun:
            model.closeRun()
            return true
        }
    }

    /// The pages follow the fingers. Only the strip's offset changes (see PagedPanel's
    /// PageStripOffset), so the pages themselves aren't rebuilt on every event.
    private func dragPages(_ dx: Double) {
        swipeMovedAt = .now
        let pages = model.pages
        let i = pages.firstIndex(of: model.currentPage) ?? 0
        if !model.isPageDragging {
            // The height at the swipe's start holds until the cursor next moves (see heldBodyHeight).
            model.holdPanelHeight()
            model.isPageDragging = true
        }
        let offset = CGFloat(PageSwipe.offset(dx: dx, index: i, count: pages.count))
        if model.pageDrag != offset { model.pageDrag = offset }
    }

    /// Lift-off: the page turn (or spring back) and the drag's end land in one transaction, so
    /// the strip settles with a single spring from where the fingers left it.
    private func settlePages(turning turn: Int) {
        guard model.isPageDragging else {
            if turn != 0 { model.turnPage(by: turn) }
            return
        }
        model.isPageDragging = false
        if turn != 0 { model.turnPage(by: turn) }
        model.pageDrag = 0
    }

    /// How far the fingers go before a swipe counts.
    static var swipeThreshold: Double { Double(min(60, PagedPanel.pageWidth / 3)) }
}
