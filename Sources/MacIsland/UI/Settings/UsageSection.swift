import Charts
import IslandCore
import SwiftUI

/// Tokens per day over the last 30 days, read when the tab opens (past days come from the
/// small cache `UsageHistory` keeps, so only new transcripts are read).
struct UsageSection: View {
    nonisolated private static let history = UsageHistory()
    @State private var days: [(day: String, usage: UsageHistory.Day)]?

    var body: some View {
        Section("Daily tokens, last \(UsageHistory.keepDays) days") {
            if let days {
                if days.isEmpty {
                    Text("No Claude Code usage yet.").foregroundStyle(.secondary)
                } else {
                    Chart(days, id: \.day) { item in
                        BarMark(x: .value("Day", item.day), y: .value("Tokens", item.usage.tokens))
                    }
                    .chartXAxis(.hidden)
                    .frame(height: 120)
                    ForEach(days, id: \.day) { item in
                        LabeledContent(item.day) {
                            Text("\(UsageHistory.tokens(item.usage.tokens))  ·  \(PanelFooter.cost(item.usage.cost))")
                                .monospacedDigit()
                        }
                    }
                }
            } else {
                ProgressView("Reading transcripts…").controlSize(.small)
            }
            Text("Input, output and cache tokens from Claude Code's transcripts on this Mac; cost at API prices.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task {
            let result = await Task.detached(priority: .utility) { Self.history.days() }.value
            days = result
        }
    }
}
