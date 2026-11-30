import AppKit
import SwiftUI

/// One two-finger swipe on the trackpad, from touch-down to lift-off.
final class SwipeState {
    enum Axis { case horizontal, vertical }
    /// What the swipe moves: a session row (to remove it) or the pages.
    enum Target { case row, pages }
    var target: Target?
    var sessionId: String?
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var axis: Axis?
    /// Where the row started: 0, or open on its Remove button.
    var base: CGFloat = 0

    func reset() {
        target = nil
        sessionId = nil
        dx = 0
        dy = 0
        axis = nil
        base = 0
    }
}

/// Two-finger horizontal swipes do two things in the open island:
/// - On a Code session row, a swipe to the left removes the session, like a notification.
/// - Anywhere else (the header, the page dots, the space between rows, rows that can't be
///   removed), and a swipe to the right on a closed row, it turns the pages.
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

    /// Returns true to swallow the event (it moved a row or the pages instead of scrolling the list).
    /// `dx` follows the fingers: negative is a swipe to the left.
    private func handleScroll(phase: NSEvent.Phase, momentum: NSEvent.Phase, precise: Bool, dx: CGFloat, dy: CGFloat) -> Bool {
        guard precise else { return false }
        let swipe = swipeState
        if phase == .began {
            swipe.reset()
            let onList = model.isExpanded && model.selectedSessionId == nil && model.store.pendingDecisions.isEmpty
            guard onList else { return false }
            // A row it started on keeps doing what it did: removal. Only Code session rows qualify.
            if let id = model.hoveredSessionId, model.store.sessions[id] != nil, model.currentPage.listsSessions {
                swipe.target = .row
                swipe.sessionId = id
                if model.swipeSessionId == id { swipe.base = model.swipeOffset }
            } else if model.pages.count > 1 {
                swipe.target = .pages
            }
            return false
        }
        // Momentum after a horizontal swipe would scroll the list; swallow it.
        if momentum != [] { return swipe.axis == .horizontal }
        guard swipe.target != nil else { return false }

        if phase == .changed {
            swipe.dx += dx
            swipe.dy += dy
            if swipe.axis == nil, hypot(swipe.dx, swipe.dy) > 6 {
                swipe.axis = abs(swipe.dx) > abs(swipe.dy) * 1.5 ? .horizontal : .vertical
                // A swipe to the right on a closed row can't remove it, so it pages back: a clear
                // page gesture even when it starts on a row.
                if swipe.axis == .horizontal, swipe.target == .row, swipe.dx > 0,
                   model.swipeSessionId != swipe.sessionId, model.pages.count > 1,
                   model.pages.firstIndex(of: model.currentPage) ?? 0 > 0 {
                    swipe.target = .pages
                }
            }
            guard swipe.axis == .horizontal else { return false }
            if swipe.target == .pages {
                dragPages(swipe.dx)
                return true
            }
            guard let id = swipe.sessionId else { return false }
            if model.swipeSessionId != id {
                // Another row was left open; this swipe takes over.
                model.swipeOffset = 0
                swipe.base = 0
            }
            model.swipeSessionId = id
            // Left follows the fingers; past the closed position it only gives a little.
            let x = swipe.base + swipe.dx
            model.swipeOffset = x < 0 ? x : min(12, x * 0.2)
            return true
        }
        if phase == .ended || phase == .cancelled {
            defer { swipe.sessionId = nil; swipe.target = nil }
            guard swipe.axis == .horizontal else { return false }
            if swipe.target == .pages {
                finishPageSwipe(swipe.dx)
                return true
            }
            guard let id = swipe.sessionId else { return false }
            finishSwipe(id: id)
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

    /// Past 60 pt turns the page; a shorter swipe springs back.
    private func finishPageSwipe(_ dx: CGFloat) {
        let threshold = min(60, PagedPanel.pageWidth / 3)
        model.isPageDragging = false
        if dx <= -threshold { model.turnPage(by: 1) } else if dx >= threshold { model.turnPage(by: -1) }
        model.pageDrag = 0
        // Rows of the old page are gone; nothing is left open on Remove.
        model.closeSwipe()
    }

    /// Long swipe: remove. Past half the button: stay open on Remove. Otherwise: close.
    private func finishSwipe(id: String) {
        let spring = Animation.spring(response: 0.3, dampingFraction: 0.85)
        let offset = -model.swipeOffset
        if offset >= IslandModel.swipeRemoveDistance {
            withAnimation(.easeIn(duration: 0.16)) { model.swipeOffset = -(IslandModel.panelWidth + 40) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                guard let self else { return }
                withAnimation(Crystal.collapse) {
                    self.model.store.dismiss(sessionId: id)
                    self.model.closeSwipe()
                }
            }
        } else if offset >= IslandModel.swipeRevealWidth / 2 {
            withAnimation(spring) { model.swipeOffset = -IslandModel.swipeRevealWidth }
        } else {
            withAnimation(spring) { model.swipeOffset = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.model.swipeOffset == 0 else { return }
                self.model.swipeSessionId = nil
            }
        }
    }
}
