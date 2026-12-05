import SwiftUI
import IslandCore

/// The panel's footer, one for every page: the plan's 5-hour and weekly limits and today's total.
/// PagedPanel draws it once, under the page strip, so it stays put while the pages slide and
/// never scrolls with them. Until limits are reported it says when they will show. Draws nothing
/// when the footer is empty (see PanelFooter.isEmpty).
struct PanelFooterView: View, Equatable {
    let footer: PanelFooter

    var body: some View {
        if !footer.isEmpty {
            VStack(spacing: 10) {
                if !footer.limits.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(footer.limits, id: \.title) { row($0) }
                    }
                    .help("Your Claude plan's usage, as Claude Code last reported it")
                } else if let hint = footer.limitsHint {
                    HStack {
                        Text(hint)
                        Spacer()
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Crystal.tertiary)
                    .help("Claude Code reports your plan's 5-hour and weekly limits (Pro and Max plans) to Mac Island's status line with each reply")
                }
                if let today = footer.today {
                    HStack {
                        Text("Total today")
                        Spacer()
                        Text(today).monospacedDigit()
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Crystal.tertiary)
                    .help("All Claude Code conversations today at API prices")
                }
            }
            .padding(.horizontal, PagedPanel.inset + 12)
            .padding(.top, 10)
            .padding(.bottom, 14)
            .overlay(alignment: .top) {
                Rectangle().fill(Crystal.rowHover).frame(height: 1).padding(.horizontal, PagedPanel.inset + 12)
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: PanelFooterHeightKey.self, value: geo.size.height)
                }
            )
        }
    }

    private func row(_ limit: PanelFooter.Limit) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(limit.title).foregroundStyle(Crystal.secondary)
                Spacer()
                Text("\(limit.percent)%")
                    .monospacedDigit()
                    .foregroundStyle(limit.level == .room ? Crystal.secondary : color(limit.level))
                if let resets = limit.resets {
                    Text("· \(resets)").monospacedDigit().foregroundStyle(Crystal.tertiary)
                }
            }
            .font(.system(size: 12))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Crystal.button)
                    Capsule()
                        .fill(color(limit.level))
                        .frame(width: max(limit.fraction > 0 ? 4 : 0, geo.size.width * limit.fraction))
                }
            }
            .frame(height: 4)
        }
    }

    /// Green while there's room, amber from 70%, red from 90%.
    private func color(_ level: PanelFooter.Level) -> Color {
        switch level {
        case .room: Crystal.emerald
        case .high: Crystal.amber
        case .critical: Crystal.ruby
        }
    }
}
