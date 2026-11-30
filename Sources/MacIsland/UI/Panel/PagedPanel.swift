import SwiftUI
import IslandCore

/// The open island's list: one page per source (All, Code, Cowork, Jobs), side by side, each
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

    /// Row ids the header and dots strip report, so the cursor over them hovers no session row.
    static let headerId = "__pager-header"
    static let dotsId = "__pager-dots"

    var body: some View {
        let pages = model.pages
        let current = model.currentPage
        let index = pages.firstIndex(of: current) ?? 0
        VStack(spacing: 0) {
            header(pages: pages, current: current, index: index)
            if pages.count == 1 {
                // Just the one page: the list as it always was, full width.
                MeasuredScroll {
                    page(.all)
                        .padding(.horizontal, Self.inset)
                        .padding(.bottom, 14)
                }
            } else {
                dots(pages: pages, index: index)
                strip(pages: pages, index: index)
            }
        }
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
        case .all: "Claude"
        case .code: "Claude Code"
        case .cowork, .jobs: page.title
        }
    }

    /// "3 active", "4 sessions", "2 jobs": short enough for the ear.
    private func headerCount(_ page: PanelPage) -> String {
        switch page {
        case .all: return SessionsPanel.headerCount(model: model, now: now)
        case .code, .cowork:
            let n = count(page)
            return n == 1 ? "1 session" : "\(n) sessions"
        case .jobs:
            let n = count(page)
            return n == 1 ? "1 job" : "\(n) jobs"
        }
    }

    private func strip(pages: [PanelPage], index: Int) -> some View {
        let x = -CGFloat(index) * Self.pageWidth + model.pageDrag
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                let isCurrent = i == index
                MeasuredScroll(extra: Self.dotsHeight) {
                    VStack(spacing: 0) {
                        if p != .all { pageTitle(p) }
                        page(p)
                    }
                    .padding(.horizontal, Self.inset)
                    .padding(.bottom, 14)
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
        .offset(x: x)
        .frame(width: IslandModel.panelWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        // Pages slide through the panel's bounds while turning; at rest only the current one
        // is inside them.
        .clipped()
        .animation(model.isPageDragging ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: x)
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
        case .all, .code: model.store.sessions.count
        case .cowork: model.jobs.coworkSessions(at: now).count
        case .jobs: model.jobs.recurringTasks.count
        }
    }

    @ViewBuilder
    private func page(_ page: PanelPage) -> some View {
        switch page {
        case .all, .code:
            SessionsPanel(model: model, now: now, scope: page, onFocus: onFocus)
        case .cowork:
            VStack(spacing: 0) {
                ForEach(model.jobs.coworkSessions(at: now)) { CoworkRow(model: model, session: $0, now: now) }
            }
        case .jobs:
            ScheduledPage(model: model, now: now)
        }
    }

    /// Under the header, below the notch: "‹ Code", the dots, "Jobs ›", centred on the dots.
    private func dots(pages: [PanelPage], index: Int) -> some View {
        HStack(spacing: 10) {
            Text(index > 0 ? "‹ \(pages[index - 1].title)" : "")
                .frame(maxWidth: .infinity, alignment: .trailing)
            HStack(spacing: 7) {
                ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                    let isCurrent = i == index
                    Capsule()
                        .fill(isCurrent ? Crystal.text : model.needsYou(on: p) ? Crystal.amber : Self.idleDot)
                        .frame(width: isCurrent ? 16 : 6, height: 6)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture { model.show(page: p) }
                        .pointingHand()
                        .accessibilityLabel(p.title + (model.needsYou(on: p) ? ", needs you" : "") + (isCurrent ? ", current" : ""))
                }
            }
            .fixedSize()
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: index)
            Text(index < pages.count - 1 ? "\(pages[index + 1].title) ›" : "")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11))
        .foregroundStyle(Crystal.tertiary)
        .lineLimit(1)
        .padding(.horizontal, 22)
        .frame(height: Self.dotsHeight)
        .contentShape(Rectangle())
        .reportsRowFrame(Self.dotsId)
    }

    private static var idleDot: Color { Theme.isGlass ? .white.opacity(0.28) : Color(hex: 0x48484A) }
}
