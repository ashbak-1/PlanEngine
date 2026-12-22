// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// How often a recurring task repeats (SPEC 7.6, phase 6), as in Project's
/// Recurring Task Information dialog.
public enum RecurrenceRule: Hashable, Sendable {
    /// Every `every` calendar days.
    case daily(every: Int)
    /// Every `every` weeks on the given days.
    case weekly(every: Int, on: Set<Weekday>)
    /// Day `day` of every `every` months (the month's last day when it is shorter).
    case monthlyDay(every: Int, day: Int)
    /// The `ordinal`th (1 to 4; 5 is the last) `weekday` of every `every` months.
    case monthlyWeekday(every: Int, ordinal: Int, weekday: Weekday)
}

/// When a recurring task stops repeating.
public enum RecurrenceEnd: Hashable, Sendable {
    case after(occurrences: Int)
    case on(WallTime)
}

extension RecurrenceRule {
    /// The days (day indexes) the rule falls on from `first`, up to `end`.
    public func days(from first: Int, end: RecurrenceEnd) -> [Int] {
        var out: [Int] = []
        let limit: Int
        let count: Int
        switch end {
        case .after(let n): count = max(0, n); limit = first + 366 * 20
        case .on(let t): count = Int.max; limit = t.dayIndex
        }
        let firstYMD = WallTime(day: first).ymd
        let firstWeek = WallTime.floorWeek(first)
        var day = first
        while day <= limit && out.count < count {
            if matches(day, first: first, firstYMD: firstYMD, firstWeek: firstWeek) { out.append(day) }
            day += 1
        }
        return out
    }

    func matches(_ day: Int, first: Int, firstYMD: (year: Int, month: Int, day: Int), firstWeek: Int) -> Bool {
        let t = WallTime(day: day)
        func monthStep(_ every: Int) -> Bool {
            let ymd = t.ymd
            let months = (ymd.year - firstYMD.year) * 12 + ymd.month - firstYMD.month
            return months % max(1, every) == 0
        }
        switch self {
        case .daily(let every):
            return (day - first) % max(1, every) == 0
        case .weekly(let every, let days):
            let weeks = (WallTime.floorWeek(day) - firstWeek) / 7
            return days.contains(t.weekday) && weeks % max(1, every) == 0
        case .monthlyDay(let every, let dayOfMonth):
            let ymd = t.ymd
            let last = WallTime.daysInMonth(year: ymd.year, month: ymd.month)
            return ymd.day == min(dayOfMonth, last) && monthStep(every)
        case .monthlyWeekday(let every, let ordinal, let weekday):
            let ymd = t.ymd
            guard t.weekday == weekday, monthStep(every) else { return false }
            if ordinal >= 5 { return ymd.day + 7 > WallTime.daysInMonth(year: ymd.year, month: ymd.month) }
            return (ymd.day - 1) / 7 + 1 == ordinal
        }
    }
}

extension WallTime {
    /// The day index of the Sunday that starts `day`'s week.
    static func floorWeek(_ day: Int) -> Int {
        day - (WallTime.weekday(ofDay: day).rawValue - 1)
    }
}

extension Project {
    /// Inserts a recurring task at the end of the plan (SPEC 7.6): a summary row
    /// marked recurring with one subtask per occurrence, "Name 1", "Name 2" and so
    /// on, each Start No Earlier Than its date at the start of the working day. An
    /// occurrence on a non-working day moves to the next working day [verify: run 2f
    /// Y-006]. Returns the summary's UID, or nil when the rule gives no dates.
    @discardableResult
    public mutating func insertRecurringTask(name: String, duration: PlanDuration, rule: RecurrenceRule,
                                             from first: WallTime, end: RecurrenceEnd) -> Int? {
        let days = rule.days(from: first.dayIndex, end: end)
        guard !days.isEmpty else { return nil }
        let calendar = ClockFactory(project: self).calendar(nil)
        let summaryUID = nextTaskUID
        var summary = PlanTask(uid: summaryUID, name: name, outlineLevel: 1, duration: duration, start: first)
        summary.isRecurring = true
        tasks.append(summary)
        for (n, day) in days.enumerated() {
            let start = calendar.nextWorkingStart(WallTime(day: day, minuteOfDay: defaultStartTime))
            var occurrence = PlanTask(uid: nextTaskUID, name: "\(name) \(n + 1)", outlineLevel: 2,
                                      duration: duration, start: start)
            occurrence.constraint = Constraint(.startNoEarlierThan, date: start)
            tasks.append(occurrence)
        }
        reschedule()
        return summaryUID
    }
}
