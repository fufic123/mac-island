import SwiftUI
import IslandCore

/// The open island's list: one page per source (All, Code, Cowork, Scheduled, Jobs), side by
/// side. Two fingers swipe between them (see IslandController+Swipe); the next page peeks in at
/// the edge, and dots at the bottom show where you are and turn amber where something needs you.
struct PagedPanel: View {
    let model: IslandModel
    let now: Date
    let onFocus: (AgentSession) -> Void

    static let gap: CGFloat = 14
    static let inset: CGFloat = 12
    /// Room on the far side for the neighbouring page to peek in.
    static let peek: CGFloat = 32
    static var pageWidth: CGFloat { IslandModel.panelWidth - inset * 2 - peek }
    /// Height of the dots and hint under the pages.
    static let dotsHeight: CGFloat = 52

    /// Row ids the header and dots strip report, so a swipe starting there turns pages.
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
                strip(pages: pages, index: index)
                dots(pages: pages, index: index)
            }
        }
    }

    private func header(pages: [PanelPage], current: PanelPage, index: Int) -> some View {
        HStack {
            Text(pages.count > 1 ? "Claude" : "Claude Code").fontWeight(.semibold)
            Spacer()
            Text(current == .all ? SessionsPanel.headerCount(model: model, now: now) : "\(current.title) · \(index + 1) of \(pages.count)")
                .monospacedDigit()
        }
        .font(.system(size: 13))
        .foregroundStyle(Crystal.secondary)
        .padding(.horizontal, 22)
        .frame(height: model.notchHeight)
        .reportsRowFrame(Self.headerId)
    }

    /// Where page `index` sits: the first pages keep the left inset and let the next one peek
    /// in on the right; the last one moves over so the previous one peeks in on the left.
    private func offset(index: Int, count: Int) -> CGFloat {
        let stride = Self.pageWidth + Self.gap
        let lead = index == count - 1 && count > 1 ? Self.inset + Self.peek : Self.inset
        return lead - CGFloat(index) * stride
    }

    private func strip(pages: [PanelPage], index: Int) -> some View {
        let x = offset(index: index, count: pages.count) + model.pageDrag
        return HStack(alignment: .top, spacing: Self.gap) {
            ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                let isCurrent = i == index
                MeasuredScroll(extra: Self.dotsHeight) {
                    VStack(spacing: 0) {
                        if p != .all { pageTitle(p) }
                        page(p)
                    }
                    .padding(.bottom, 14)
                }
                .frame(width: Self.pageWidth)
                .opacity(isCurrent ? 1 : 0.45)
                // Only the page shown sizes the island and takes the cursor; a click on a
                // peeking page brings it over.
                .transformPreference(PanelBodyHeightKey.self) { if !isCurrent { $0 = 0 } }
                .transformPreference(RowFramesKey.self) { if !isCurrent { $0 = [:] } }
                .allowsHitTesting(isCurrent)
                .overlay {
                    if !isCurrent {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { model.page = p }
                            .pointingHand()
                    }
                }
            }
        }
        .offset(x: x)
        .frame(width: IslandModel.panelWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .animation(model.isPageDragging ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: x)
        .animation(.easeOut(duration: 0.2), value: index)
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
            if page == .scheduled {
                let paused = model.jobs.tasks.filter { !$0.enabled }.count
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
        case .scheduled: model.jobs.tasks.count
        case .jobs: model.jobs.jobs.count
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
        case .scheduled:
            ScheduledPage(model: model, now: now)
        case .jobs:
            VStack(spacing: 0) {
                ForEach(model.jobs.jobs.sorted { Self.jobOrder($0, $1) }) { JobRow(model: model, job: $0, now: now) }
            }
        }
    }

    private static func jobOrder(_ a: BackgroundJob, _ b: BackgroundJob) -> Bool {
        func rank(_ j: BackgroundJob) -> Int {
            switch j.state {
            case .blocked: 0
            case .working: 1
            case .done: 2
            case .stopped: 3
            }
        }
        if rank(a) != rank(b) { return rank(a) < rank(b) }
        return (a.updatedAt ?? .distantPast) > (b.updatedAt ?? .distantPast)
    }

    private func dots(pages: [PanelPage], index: Int) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                    let isCurrent = i == index
                    Capsule()
                        .fill(isCurrent ? Crystal.text : model.needsYou(on: p) ? Crystal.amber : Self.idleDot)
                        .frame(width: isCurrent ? 18 : 7, height: 7)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture { model.page = p }
                        .pointingHand()
                        .accessibilityLabel(p.title + (model.needsYou(on: p) ? ", needs you" : "") + (isCurrent ? ", current" : ""))
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: index)
            Text(hint(pages: pages, index: index))
                .font(.system(size: 12))
                .foregroundStyle(Crystal.tertiary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.dotsHeight, alignment: .top)
        .contentShape(Rectangle())
        .reportsRowFrame(Self.dotsId)
    }

    private static var idleDot: Color { Theme.isGlass ? .white.opacity(0.28) : Color(hex: 0x48484A) }

    /// "‹ Code · swipe · Scheduled ›".
    private func hint(pages: [PanelPage], index: Int) -> String {
        let back = index > 0 ? "‹ \(pages[index - 1].title) · " : ""
        let next = index < pages.count - 1 ? " · \(pages[index + 1].title) ›" : ""
        return back + "swipe" + next
    }
}
