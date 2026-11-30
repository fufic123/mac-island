import Foundation

/// A standard 5-field cron expression (minute hour day-of-month month day-of-week), as Claude
/// Desktop's scheduled tasks store it. Lists, ranges, steps, `*`, month and day names, and 7 for
/// Sunday. When both day fields are restricted a day matching either one counts, like cron.
public struct CronSchedule: Sendable, Equatable {
    public let expression: String
    let minutes: [Int]
    let hours: [Int]
    let days: Set<Int>
    let months: Set<Int>
    /// 0 = Sunday … 6 = Saturday.
    let weekdays: Set<Int>
    let daysRestricted: Bool
    let weekdaysRestricted: Bool

    public init?(_ expression: String) {
        let fields = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5,
              let minutes = Self.field(fields[0], 0...59),
              let hours = Self.field(fields[1], 0...23),
              let days = Self.field(fields[2], 1...31),
              let months = Self.field(fields[3], 1...12, names: Self.monthNames),
              let weekdays = Self.field(fields[4], 0...7, names: Self.weekdayNames)
        else { return nil }
        self.expression = expression
        self.minutes = minutes.sorted()
        self.hours = hours.sorted()
        self.days = Set(days)
        self.months = Set(months)
        self.weekdays = Set(weekdays.map { $0 == 7 ? 0 : $0 })
        daysRestricted = fields[2] != "*" && fields[2] != "?"
        weekdaysRestricted = fields[4] != "*" && fields[4] != "?"
    }

    private static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    /// English like the rest of the island, whatever the system language.
    private static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let weekdayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    /// Values of one field, or nil when it can't be read.
    private static func field(_ text: String, _ range: ClosedRange<Int>, names: [String] = []) -> [Int]? {
        var values: Set<Int> = []
        for part in text.lowercased().split(separator: ",") {
            let pieces = part.split(separator: "/", omittingEmptySubsequences: false)
            guard pieces.count <= 2 else { return nil }
            let step = pieces.count == 2 ? Int(pieces[1]) : 1
            guard let step, step > 0 else { return nil }
            let base = String(pieces[0])
            var lower = range.lowerBound, upper = range.upperBound
            if base != "*" && base != "?" {
                let bounds = base.split(separator: "-", omittingEmptySubsequences: false).map { value(String($0), names: names, offset: range.lowerBound == 1 ? 1 : 0) }
                guard bounds.count <= 2, let first = bounds.first, let low = first else { return nil }
                lower = low
                if bounds.count == 2 {
                    guard let high = bounds[1] else { return nil }
                    upper = high
                } else if pieces.count == 1 {
                    upper = low
                }
            }
            guard range.contains(lower), range.contains(upper), lower <= upper else { return nil }
            values.formUnion(stride(from: lower, through: upper, by: step))
        }
        return values.isEmpty ? nil : Array(values)
    }

    private static func value(_ text: String, names: [String], offset: Int) -> Int? {
        if let n = Int(text) { return n }
        return names.firstIndex(of: text).map { $0 + offset }
    }

    private func matches(day: Date, calendar: Calendar) -> Bool {
        let c = calendar.dateComponents([.day, .month, .weekday], from: day)
        guard let d = c.day, let m = c.month, let w = c.weekday, months.contains(m) else { return false }
        let dayOK = days.contains(d), weekdayOK = weekdays.contains(w - 1)
        switch (daysRestricted, weekdaysRestricted) {
        case (true, true): return dayOK || weekdayOK
        case (true, false): return dayOK
        case (false, true): return weekdayOK
        case (false, false): return true
        }
    }

    /// The first time after `date` the schedule fires (to the minute), within about a year.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        let startOfDay = calendar.startOfDay(for: date)
        for offset in 0..<400 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfDay),
                  matches(day: day, calendar: calendar) else { continue }
            for hour in hours {
                for minute in minutes {
                    guard let at = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { continue }
                    if at > date { return at }
                }
            }
        }
        return nil
    }

    /// Every firing from `start` (exclusive) up to `end`, at most `limit` of them.
    public func occurrences(after start: Date, until end: Date, limit: Int = 200, calendar: Calendar = .current) -> [Date] {
        var result: [Date] = []
        var cursor = start
        while result.count < limit, let next = next(after: cursor, calendar: calendar), next <= end {
            result.append(next)
            cursor = next
        }
        return result
    }

    /// "Daily 22:00", "Weekdays 08:00", "Sundays 14:00", "Every 15 min"; the expression itself
    /// for anything less regular.
    public var summary: String {
        let f = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        let anyDay = f[2] == "*" && f[3] == "*"
        if minutes.count == 1, hours.count == 1 {
            let time = String(format: "%02d:%02d", hours[0], minutes[0])
            if anyDay && !weekdaysRestricted { return "Daily \(time)" }
            if anyDay && weekdays == [1, 2, 3, 4, 5] { return "Weekdays \(time)" }
            if anyDay && weekdays == [0, 6] { return "Weekends \(time)" }
            if anyDay && weekdays.count == 1, let w = weekdays.first {
                return "\(Self.dayNames[w])s \(time)"
            }
            if f[3] == "*", !weekdaysRestricted, days.count == 1, let d = days.first { return "Monthly on day \(d), \(time)" }
        }
        if anyDay && !weekdaysRestricted && f[1] == "*" {
            if f[0].hasPrefix("*/"), let n = Int(f[0].dropFirst(2)) { return "Every \(n) min" }
            if minutes.count == 1 { return String(format: "Hourly at :%02d", minutes[0]) }
        }
        if anyDay && !weekdaysRestricted && minutes.count == 1 && f[1].hasPrefix("*/"), let n = Int(f[1].dropFirst(2)) {
            return "Every \(n) h"
        }
        return expression
    }
}
