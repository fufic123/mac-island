import SwiftUI
import IslandCore

/// Three days back, today, three ahead: a dot per run, coloured by how it went, rings for runs
/// to come. On top of the Jobs page and of a run's response, so the week reads the same in both.
struct WeekStrip: View {
    let tasks: [ScheduledTask]
    let runs: [DesktopSession]
    let now: Date
    /// The day lit up: today on the Jobs page, the run's own day on its response.
    var selected: Date?
    var showsLegend = true
    /// The day picked to see on its own: ringed, besides lit.
    var picked: Date?
    /// Row under the cursor (the model's hovered id), to light the day cell under it.
    var hoveredId: String?
    /// Makes the days clickable.
    var onPick: ((Date) -> Void)?

    private enum Mark: Hashable { case finished, neededYou, stopped, running, upcoming }

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let lit = cal.startOfDay(for: selected ?? now)
        // A run from further back than three days moves the week to it, so its day still shows.
        let shift = min(0, (cal.dateComponents([.day], from: today, to: lit).day ?? 0) + 3)
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach((-3 + shift)...(3 + shift), id: \.self) { offset in
                    let day = cal.date(byAdding: .day, value: offset, to: today) ?? today
                    dayCell(day, offset: offset, isLit: day == lit, isPicked: picked.map { cal.isDate($0, inSameDayAs: day) } ?? false,
                            marks: marks(on: day, calendar: cal))
                }
            }
            if showsLegend {
                HStack(spacing: 11) {
                    legend(.neededYou, "needed you")
                    legend(.finished, "finished")
                    legend(.running, "running")
                    legend(.stopped, "stopped")
                    legend(.upcoming, "upcoming")
                }
                .font(.system(size: 11))
                .foregroundStyle(Crystal.tertiary)
            }
        }
    }

    nonisolated static let stoppedGrey = Color(hex: 0x636366)

    /// Row id a day cell reports for hover highlighting.
    static func cellId(_ day: Date) -> String { "day:\(Int(day.timeIntervalSince1970))" }

    @ViewBuilder
    private func dayCell(_ day: Date, offset: Int, isLit: Bool, isPicked: Bool, marks: [Mark]) -> some View {
        let cell = cellBody(day, offset: offset, isLit: isLit, marks: marks)
            .overlay {
                if isPicked {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Crystal.secondary.opacity(0.6), lineWidth: 1)
                }
            }
        if let onPick {
            let id = Self.cellId(day)
            cell
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(!isLit && hoveredId == id ? Crystal.rowHover : .clear))
                .contentShape(Rectangle())
                .onTapGesture { onPick(day) }
                .pointingHand()
                .reportsRowFrame(id)
                .accessibilityAddTraits(.isButton)
        } else {
            cell
        }
    }

    private func cellBody(_ day: Date, offset: Int, isLit: Bool, marks: [Mark]) -> some View {
        VStack(spacing: 3) {
            Text(offset == 0 ? "Today" : Moment.weekdayName(day))
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.3)
                .textCase(.uppercase)
                // Not green: green dots mean a run under way.
                .foregroundStyle(offset == 0 || isLit ? Crystal.text : Crystal.tertiary)
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(offset < 0 && !isLit ? Crystal.secondary : Crystal.text)
            HStack(spacing: 3) {
                ForEach(Array(marks.prefix(4).enumerated()), id: \.offset) { _, mark in dot(mark) }
            }
            .frame(height: 7)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 7)
        .padding(.bottom, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isLit ? Crystal.button : .clear))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }

    @ViewBuilder
    private func dot(_ mark: Mark) -> some View {
        switch mark {
        case .finished: Circle().fill(Crystal.amethyst).frame(width: 7, height: 7)
        case .neededYou: Circle().fill(Crystal.amber).frame(width: 7, height: 7)
        case .stopped: Circle().fill(Self.stoppedGrey).frame(width: 7, height: 7)
        case .running:
            Circle().fill(Crystal.emerald).frame(width: 7, height: 7)
                .shadow(color: Crystal.emerald.opacity(0.7), radius: 3)
        case .upcoming: Circle().strokeBorder(Self.stoppedGrey, lineWidth: 1.5).frame(width: 7, height: 7)
        }
    }

    /// The same dot as in the strip, so each colour reads the same in both.
    private func legend(_ mark: Mark, _ text: String) -> some View {
        HStack(spacing: 4) {
            dot(mark)
            Text(text)
        }
    }

    /// Past runs that day (and skipped slots as stopped), then the runs still to come.
    private func marks(on day: Date, calendar cal: Calendar) -> [Mark] {
        guard let end = cal.date(byAdding: .day, value: 1, to: day) else { return [] }
        var past: [(Date, Mark)] = runs.compactMap { run in
            guard let at = run.createdAt, at >= day, at < end else { return nil }
            let mark: Mark = switch run.status(at: now) {
            case .running: .running
            case .needsYou: .neededYou
            case .finished: .finished
            case .stopped: .stopped
            }
            return (at, mark)
        }
        for task in tasks {
            for skip in task.skips where skip >= day && skip < end { past.append((skip, .stopped)) }
        }
        let upcoming = tasks.flatMap { $0.runs(after: max(now, day), until: end, calendar: cal) }.sorted()
        return past.sorted { $0.0 < $1.0 }.map(\.1) + upcoming.map { _ in .upcoming }
    }
}
