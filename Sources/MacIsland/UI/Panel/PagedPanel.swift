import SwiftUI
import IslandCore

/// The open island's list: one page per source (Code, Desktop, Jobs), side by side, each
/// exactly as wide as the panel. Two fingers swipe between them (see IslandController+Swipe);
/// dots at the bottom show where you are and turn amber where something needs you.
struct PagedPanel: View {
    let model: IslandModel
    let now: Date
    let onFocus: (AgentSession) -> Void

    static let inset: CGFloat = 12
    /// Each page is exactly as wide as the panel, so nothing of its neighbours shows at rest.
    static var pageWidth: CGFloat { IslandModel.panelWidth }
    /// Height of the page indicator (dots and hint) under the header.
    static let dotsHeight: CGFloat = 24

    /// Row id the header reports, so the cursor over it hovers no session row.
    static let headerId = "__pager-header"

    var body: some View {
        let pages = model.pages
        let current = model.currentPage
        let index = pages.firstIndex(of: current) ?? 0
        VStack(spacing: 0) {
            header(pages: pages, current: current, index: index)
            if pages.count == 1 {
                // Just the one page: the list as it always was, full width.
                MeasuredScroll {
                    page(.code)
                        .padding(.horizontal, Self.inset)
                        .padding(.bottom, Self.bottomPadding)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                dots(pages: pages, index: index)
                strip(pages: pages, index: index)
            }
            // One footer for every page, outside the strip: it doesn't slide or re-render with a
            // swipe, and the page above scrolls clear of it.
            PanelFooterView(footer: Self.footer(model: model, now: now))
                .equatable()
        }
    }

    /// Room under a page's last row; the footer brings its own.
    static let bottomPadding: CGFloat = 8

    /// The footer every page shows: the same value whichever page is current.
    static func footer(model: IslandModel, now: Date) -> PanelFooter {
        PanelFooter.make(limits: model.limits, todayCost: model.store.todayCost,
                         showLimits: model.prefs.showLimits, showCost: model.prefs.showCost, now: now)
    }

    /// The notch row: the page's name in the left ear, a short count in the right one. Both
    /// stay out of the span the camera notch covers (on screens without one, the fallback width).
    private func header(pages: [PanelPage], current: PanelPage, index: Int) -> some View {
        HStack {
            Text(pages.count > 1 ? headerTitle(current) : "Claude Code")
                .fontWeight(.semibold)
                .besideNotch(islandWidth: IslandModel.panelWidth, notchWidth: model.notchWidth,
                             edgeInset: 22, alignment: .leading)
                .animation(nil, value: current)
            Spacer(minLength: 0)
            Text(headerCount(current))
                .monospacedDigit()
                .besideNotch(islandWidth: IslandModel.panelWidth, notchWidth: model.notchWidth,
                             edgeInset: 22, alignment: .trailing)
        }
        .font(.system(size: 13))
        .foregroundStyle(Crystal.secondary)
        .padding(.horizontal, 22)
        .frame(height: model.notchHeight)
        .reportsRowFrame(Self.headerId)
    }

    private func headerTitle(_ page: PanelPage) -> String {
        switch page {
        case .code: "Claude Code"
        case .desktop: "Claude Desktop"
        case .jobs: page.title
        }
    }

    /// "3 active", "4 sessions", "2 jobs": short enough for the ear.
    private func headerCount(_ page: PanelPage) -> String {
        switch page {
        case .code: return SessionsPanel.headerCount(model: model, now: now)
        case .desktop:
            let n = count(page)
            return n == 1 ? "1 session" : "\(n) sessions"
        case .jobs:
            let n = count(page)
            return n == 1 ? "1 job" : "\(n) jobs"
        }
    }

    private func strip(pages: [PanelPage], index: Int) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                let isCurrent = i == index
                MeasuredScroll(extra: Self.dotsHeight) {
                    VStack(spacing: 0) {
                        pageTitle(p)
                        page(p)
                    }
                    .padding(.horizontal, Self.inset)
                    .padding(.bottom, Self.bottomPadding)
                }
                .frame(width: Self.pageWidth)
                // Only the page shown sizes the island and takes the cursor.
                .transformPreference(PanelBodyHeightKey.self) { if !isCurrent { $0 = 0 } }
                .transformPreference(RowFramesKey.self) { if !isCurrent { $0 = [:] } }
                .transformPreference(CursorRegionsKey.self) { if !isCurrent { $0 = [] } }
                .transformPreference(ScrollFrameKey.self) { if !isCurrent { $0 = .zero } }
                .allowsHitTesting(isCurrent)
            }
        }
        .modifier(PageStripOffset(model: model, index: index))
        .frame(width: IslandModel.panelWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        // Pages slide through the panel's bounds while turning; at rest only the current one
        // is inside them.
        .clipped()
    }

    private func pageTitle(_ page: PanelPage) -> some View {
        HStack(spacing: 8) {
            Text(page.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Crystal.text)
            Text("\(count(page))")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(Crystal.tertiary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Crystal.rowHover))
            Spacer()
            if page == .jobs {
                let paused = model.jobs.recurringTasks.filter { !$0.enabled }.count
                if paused > 0 {
                    Text("\(paused) paused").font(.system(size: 12)).foregroundStyle(Crystal.tertiary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func count(_ page: PanelPage) -> Int {
        switch page {
        case .code: model.store.listed.count
        case .desktop: model.desktopItems(at: now).count
        case .jobs: model.jobs.recurringTasks.count
        }
    }

    @ViewBuilder
    private func page(_ page: PanelPage) -> some View {
        switch page {
        case .code:
            SessionsPanel(model: model, now: now, onFocus: onFocus)
        case .desktop:
            // Claude Desktop chats, Cowork sessions and scheduled runs under way, each badged.
            VStack(spacing: 0) {
                ForEach(model.desktopItems(at: now)) { $0.view(model: model, now: now) }
            }
        case .jobs:
            ScheduledPage(model: model, now: now)
        }
    }

    /// Under the header, below the notch: "‹ Code", the dots, "Jobs ›", centred on the dots.
    /// Every part is a button: a dot opens its page, a label the page beside. They turn the
    /// pages as a swipe does, holding the panel's height (see IslandModel.show(page:)).
    private func dots(pages: [PanelPage], index: Int) -> some View {
        HStack(spacing: 0) {
            // Both sides always take half the room, so the dots stay centred at either end.
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if index > 0 {
                    pageLink("‹ \(pages[index - 1].title)", id: Self.prevId, step: -1)
                }
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                    dot(p, isCurrent: i == index)
                }
            }
            .fixedSize()
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: index)
            HStack(spacing: 0) {
                if index < pages.count - 1 {
                    pageLink("\(pages[index + 1].title) ›", id: Self.nextId, step: 1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 22)
        .frame(height: Self.dotsHeight)
    }

    /// Row ids the strip's buttons report, for their hover highlight (and so the cursor over the
    /// strip hovers no session row).
    static let prevId = "__pager-prev"
    static let nextId = "__pager-next"
    static func dotId(_ page: PanelPage) -> String { "__pager-dot-\(page.rawValue)" }

    /// A dot, with room around it to hit: the full height of the strip and half the gap to
    /// its neighbours on each side.
    private func dot(_ p: PanelPage, isCurrent: Bool) -> some View {
        let id = Self.dotId(p)
        let hovered = model.hoveredSessionId == id && !isCurrent
        let needsYou = model.needsYou(on: p)
        return Capsule()
            .fill(isCurrent ? Crystal.text : needsYou ? Crystal.amber : hovered ? Crystal.secondary : Self.idleDot)
            .frame(width: isCurrent ? 16 : 6, height: 6)
            .padding(.horizontal, 5)
            .frame(height: Self.dotsHeight)
            .contentShape(Rectangle())
            .onTapGesture { if !isCurrent { model.show(page: p) } }
            .pointingHand(!isCurrent)
            .reportsRowFrame(id)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(p.title + (needsYou ? ", needs you" : "") + (isCurrent ? ", current" : ""))
    }

    /// "‹ Code", "Jobs ›": the page beside this one, a click away.
    private func pageLink(_ title: String, id: String, step: Int) -> some View {
        let hovered = model.hoveredSessionId == id
        return Text(title)
            .foregroundStyle(hovered ? Crystal.text : Crystal.tertiary)
            .padding(.horizontal, 6)
            .frame(height: Self.dotsHeight - 4)
            .background(Capsule().fill(hovered ? Crystal.rowHover : .clear))
            .contentShape(Rectangle())
            .onTapGesture { model.turnPage(by: step) }
            .pointingHand()
            .reportsRowFrame(id)
            .accessibilityAddTraits(.isButton)
    }

    private static var idleDot: Color { Theme.isGlass ? .white.opacity(0.28) : Color(hex: 0x48484A) }
}

/// Slides the strip of pages to the current one and with the fingers. Only this modifier reads
/// the drag, and a modifier's body never rebuilds the content it wraps, so a swipe's hundred-odd
/// scroll events move the strip without re-rendering every page (rows, trees, measurements) on
/// each of them. The drag follows the fingers unanimated; lift-off settles with one spring.
private struct PageStripOffset: ViewModifier {
    let model: IslandModel
    let index: Int

    func body(content: Content) -> some View {
        let x = -CGFloat(index) * PagedPanel.pageWidth + model.pageDrag
        content
            .offset(x: x)
            .animation(model.isPageDragging ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: x)
    }
}
