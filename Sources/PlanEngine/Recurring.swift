// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// How often a recurring task repeats (SPEC 7.6, phase 6), as in Project's
/// Recurring Task Information dialog.
public enum RecurrenceRule: Hashable, Sendable {
    /// Every `every` calendar days.
    case daily(every: Int)
    /// Every `every` working days.
    case workdays(every: Int)
    /// Every `every` weeks on the given days.
    case weekly(every: Int, on: Set<Weekday>)
    /// Day `day` of every `every` months (the month's last day when it is shorter).
    case monthlyDay(every: Int, day: Int)
    /// The `ordinal`th (1 to 4; 5 is the last) `weekday` of every `every` months.
    case monthlyWeekday(every: Int, ordinal: Int, weekday: Weekday)
    /// Every year on day `day` of month `month` (the month's last day when it is shorter).
    case yearlyDate(month: Int, day: Int)
    /// The `ordinal`th (1 to 4; 5 is the last) `weekday` of month `month`, every year.
    case yearlyWeekday(ordinal: Int, weekday: Weekday, month: Int)
}

/// When a recurring task stops repeating.
public enum RecurrenceEnd: Hashable, Sendable {
    case after(occurrences: Int)
    case on(WallTime)
}

/// What the occurrences of a recurring task were made from: what Project's Recurring Task
/// Information dialog says of the whole series (SPEC 7.6).
public struct RecurringPattern: Hashable, Sendable {
    public var rule: RecurrenceRule
    /// How long each occurrence takes.
    public var duration: PlanDuration
    /// The first day an occurrence can be on.
    public var start: WallTime
    public var end: RecurrenceEnd

    public init(rule: RecurrenceRule, duration: PlanDuration, start: WallTime, end: RecurrenceEnd) {
        self.rule = rule
        self.duration = duration
        self.start = start
        self.end = end
    }

    /// The days (day indexes) of its occurrences, before any that nobody works on moves to the next working day.
    public func days(on calendar: WorkingTime) -> [Int] {
        rule.days(from: start.dayIndex, end: end) { calendar.isWorkingDay($0) }
    }
}

extension RecurrenceRule {
    /// The days (day indexes) the rule falls on from `first`, up to `end`. Only `workdays` asks which days are working days.
    public func days(from first: Int, end: RecurrenceEnd, isWorkingDay: (Int) -> Bool = { _ in true }) -> [Int] {
        var out: [Int] = []
        let limit: Int
        let count: Int
        switch end {
        // Project has no dates after 2149.
        case .after(let n): count = max(0, n); limit = first + 366 * 150
        case .on(let t): count = Int.max; limit = t.dayIndex
        }
        let firstYMD = WallTime(day: first).ymd
        let firstWeek = WallTime.floorWeek(first)
        var day = first, worked = 0
        while day <= limit && out.count < count {
            if case .workdays(let every) = self {
                if isWorkingDay(day) {
                    if worked % max(1, every) == 0 { out.append(day) }
                    worked += 1
                }
            } else if matches(day, first: first, firstYMD: firstYMD, firstWeek: firstWeek) {
                out.append(day)
            }
            day += 1
        }
        return out
    }

    private func matches(_ day: Int, first: Int, firstYMD: (year: Int, month: Int, day: Int), firstWeek: Int) -> Bool {
        let t = WallTime(day: day)
        func monthStep(_ every: Int) -> Bool {
            let ymd = t.ymd
            let months = (ymd.year - firstYMD.year) * 12 + ymd.month - firstYMD.month
            return months % max(1, every) == 0
        }
        func isDay(_ dayOfMonth: Int) -> Bool {
            let ymd = t.ymd
            return ymd.day == min(dayOfMonth, WallTime.daysInMonth(year: ymd.year, month: ymd.month))
        }
        func isWeekday(_ ordinal: Int, _ weekday: Weekday) -> Bool {
            guard t.weekday == weekday else { return false }
            let ymd = t.ymd
            if ordinal >= 5 { return ymd.day + 7 > WallTime.daysInMonth(year: ymd.year, month: ymd.month) }
            return (ymd.day - 1) / 7 + 1 == ordinal
        }
        switch self {
        case .daily(let every):
            return (day - first) % max(1, every) == 0
        case .workdays:
            return false
        case .weekly(let every, let days):
            let weeks = (WallTime.floorWeek(day) - firstWeek) / 7
            return days.contains(t.weekday) && weeks % max(1, every) == 0
        case .monthlyDay(let every, let dayOfMonth):
            return isDay(dayOfMonth) && monthStep(every)
        case .monthlyWeekday(let every, let ordinal, let weekday):
            return isWeekday(ordinal, weekday) && monthStep(every)
        case .yearlyDate(let month, let dayOfMonth):
            return t.ymd.month == month && isDay(dayOfMonth)
        case .yearlyWeekday(let ordinal, let weekday, let month):
            return t.ymd.month == month && isWeekday(ordinal, weekday)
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
    /// Inserts a recurring task at the end of the plan (SPEC 7.6): a summary row with
    /// its pattern and one subtask per occurrence, "Name 1", "Name 2" and so on, all
    /// marked recurring. Each is to Start No Earlier Than its date at the start of the
    /// working day; one on a non-working day keeps that date and is scheduled on the
    /// next working day. Returns the summary's UID, or nil when the rule gives no dates.
    @discardableResult
    public mutating func insertRecurringTask(name: String, duration: PlanDuration, rule: RecurrenceRule,
                                             from first: WallTime, end: RecurrenceEnd) -> Int? {
        let pattern = RecurringPattern(rule: rule, duration: duration, start: WallTime(day: first.dayIndex, minuteOfDay: defaultStartTime), end: end)
        let calendar = ClockFactory(project: self).calendar(nil)
        let days = pattern.days(on: calendar)
        guard !days.isEmpty else { return nil }
        let summaryUID = nextTaskUID
        var summary = PlanTask(uid: summaryUID, name: name, outlineLevel: 1, duration: duration, start: first)
        summary.isRecurring = true
        summary.recurrence = pattern
        tasks.append(summary)
        for (n, day) in days.enumerated() {
            let date = WallTime(day: day, minuteOfDay: defaultStartTime)
            var occurrence = PlanTask(uid: summaryUID + n + 1, name: "\(name) \(n + 1)", outlineLevel: 2,
                                      duration: duration, start: calendar.nextWorkingStart(date))
            occurrence.isRecurring = true
            occurrence.constraint = Constraint(.startNoEarlierThan, date: date)
            tasks.append(occurrence)
        }
        reschedule()
        return summaryUID
    }
}
