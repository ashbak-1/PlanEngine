// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// Working time within one day, in minutes from midnight. `end` may be 1440.
public struct WorkInterval: Hashable, Sendable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    /// Hours and minutes, for example `WorkInterval(8, 0, 12, 0)` for 08:00 to 12:00.
    public init(_ fromHour: Int, _ fromMinute: Int, _ toHour: Int, _ toMinute: Int) {
        self.init(start: fromHour * 60 + fromMinute, end: toHour * 60 + toMinute)
    }

    public var length: Int { end - start }
}

/// The working intervals of one day; empty for a day off.
public struct DaySchedule: Hashable, Sendable {
    public private(set) var intervals: [WorkInterval]

    public init(_ intervals: [WorkInterval]) {
        self.intervals = DaySchedule.normalized(intervals)
    }

    public static let nonWorking = DaySchedule([])

    /// 08:00 to 12:00 and 13:00 to 17:00.
    public static let standard = DaySchedule([WorkInterval(8, 0, 12, 0), WorkInterval(13, 0, 17, 0)])

    public static let allDay = DaySchedule([WorkInterval(start: 0, end: 1440)])

    public var isWorking: Bool { !intervals.isEmpty }

    public var workingMinutes: Int { intervals.reduce(0) { $0 + $1.length } }

    /// Sorted, clamped to the day, and with overlapping or touching intervals joined.
    static func normalized(_ input: [WorkInterval]) -> [WorkInterval] {
        let clamped = input
            .map { WorkInterval(start: max(0, min(1440, $0.start)), end: max(0, min(1440, $0.end))) }
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
        var out: [WorkInterval] = []
        for interval in clamped {
            if let last = out.last, interval.start <= last.end {
                out[out.count - 1].end = max(last.end, interval.end)
            } else {
                out.append(interval)
            }
        }
        return out
    }
}

/// Project XML's `MonthItem` values.
public enum MonthItem: Int, CaseIterable, Sendable, Hashable {
    case day = 0, weekday, weekendDay, sunday, monday, tuesday, wednesday, thursday, friday, saturday

    func matches(_ weekday: Weekday) -> Bool {
        switch self {
        case .day: return true
        case .weekday: return !weekday.isWeekend
        case .weekendDay: return weekday.isWeekend
        default: return weekday.rawValue == rawValue - 2
        }
    }
}

/// Which days inside an exception's range it applies to (SPEC 3.2).
public enum Recurrence: Hashable, Sendable {
    /// Every day from the first to the last day.
    case everyDay
    /// Every n days, counted from the first day.
    case daily(every: Int)
    /// On the given weekdays, every n weeks.
    case weekly(every: Int, days: Set<Weekday>)
    /// On a day of the month, every n months.
    case monthlyOnDay(every: Int, day: Int)
    /// On the first to fourth (0 to 3) or last (4) of an item, every n months.
    case monthlyByPosition(every: Int, position: Int, item: MonthItem)
    /// Once a year, month 1 to 12.
    case yearlyOnDay(month: Int, day: Int)
    case yearlyByPosition(month: Int, position: Int, item: MonthItem)
}

/// A holiday or other change to working time over a range of days.
public struct CalendarException: Hashable, Sendable {
    public var name: String
    /// Day indexes (days since 1970-01-01), inclusive.
    public var firstDay: Int
    public var lastDay: Int
    public var recurrence: Recurrence
    /// Non-working for a holiday, or the working hours on matching days.
    public var schedule: DaySchedule

    public init(name: String, firstDay: Int, lastDay: Int, recurrence: Recurrence = .everyDay,
                schedule: DaySchedule = .nonWorking) {
        self.name = name
        self.firstDay = firstDay
        self.lastDay = max(firstDay, lastDay)
        self.recurrence = recurrence
        self.schedule = schedule
    }

    /// A single-day holiday.
    public static func holiday(_ name: String, on day: WallTime) -> CalendarException {
        CalendarException(name: name, firstDay: day.dayIndex, lastDay: day.dayIndex)
    }

    public func matches(day: Int) -> Bool {
        guard day >= firstDay && day <= lastDay else { return false }
        switch recurrence {
        case .everyDay:
            return true
        case let .daily(every):
            return (day - firstDay) % max(1, every) == 0
        case let .weekly(every, days):
            guard days.contains(WallTime.weekday(ofDay: day)) else { return false }
            let firstSunday = firstDay - (WallTime.weekday(ofDay: firstDay).rawValue - 1)
            return ((day - firstSunday) / 7) % max(1, every) == 0
        case let .monthlyOnDay(every, dayOfMonth):
            let date = WallTime.civil(fromDay: day)
            guard monthsFromStart(date) % max(1, every) == 0 else { return false }
            return date.day == min(dayOfMonth, WallTime.daysInMonth(year: date.year, month: date.month))
        case let .monthlyByPosition(every, position, item):
            let date = WallTime.civil(fromDay: day)
            guard monthsFromStart(date) % max(1, every) == 0 else { return false }
            return CalendarException.isDay(day, position: position, of: item, year: date.year, month: date.month)
        case let .yearlyOnDay(month, dayOfMonth):
            let date = WallTime.civil(fromDay: day)
            return date.month == month && date.day == min(dayOfMonth, WallTime.daysInMonth(year: date.year, month: month))
        case let .yearlyByPosition(month, position, item):
            let date = WallTime.civil(fromDay: day)
            return date.month == month && CalendarException.isDay(day, position: position, of: item, year: date.year, month: month)
        }
    }

    /// How many days in the range the exception applies to.
    public var occurrenceCount: Int {
        var count = 0
        var day = firstDay
        while day <= lastDay && day - firstDay < 40_000 {
            if matches(day: day) { count += 1 }
            day += 1
        }
        return count
    }

    private func monthsFromStart(_ date: (year: Int, month: Int, day: Int)) -> Int {
        let start = WallTime.civil(fromDay: firstDay)
        return (date.year - start.year) * 12 + (date.month - start.month)
    }

    static func isDay(_ day: Int, position: Int, of item: MonthItem, year: Int, month: Int) -> Bool {
        let first = WallTime.dayIndex(year: year, month: month, day: 1)
        let count = WallTime.daysInMonth(year: year, month: month)
        var candidates: [Int] = []
        for offset in 0..<count where item.matches(WallTime.weekday(ofDay: first + offset)) {
            candidates.append(first + offset)
        }
        guard !candidates.isEmpty else { return false }
        if position >= 4 { return candidates.last == day }
        guard position >= 0 && position < candidates.count else { return false }
        return candidates[position] == day
    }
}

/// A different work week over a range of days (Project's "work weeks").
public struct WorkWeek: Hashable, Sendable {
    public var name: String
    public var firstDay: Int
    public var lastDay: Int
    /// Only the weekdays this work week changes.
    public var days: [Weekday: DaySchedule]

    public init(name: String, firstDay: Int, lastDay: Int, days: [Weekday: DaySchedule]) {
        self.name = name
        self.firstDay = firstDay
        self.lastDay = max(firstDay, lastDay)
        self.days = days
    }
}

/// A project, task or resource calendar (SPEC 3.1).
public struct ProjectCalendar: Identifiable, Hashable, Sendable {
    public var uid: Int
    public var name: String
    /// Set for a calendar derived from a base calendar.
    public var baseCalendarUID: Int?
    /// Weekdays this calendar sets. A base calendar treats a missing day as
    /// non-working; a derived calendar takes it from its base.
    public var week: [Weekday: DaySchedule]
    public var exceptions: [CalendarException]
    public var workWeeks: [WorkWeek]
    public var passThrough: [PassThrough]

    public var id: Int { uid }
    public var isBaseCalendar: Bool { baseCalendarUID == nil }

    public init(uid: Int, name: String, baseCalendarUID: Int? = nil, week: [Weekday: DaySchedule] = [:],
                exceptions: [CalendarException] = [], workWeeks: [WorkWeek] = [], passThrough: [PassThrough] = []) {
        self.uid = uid
        self.name = name
        self.baseCalendarUID = baseCalendarUID
        self.week = week
        self.exceptions = exceptions
        self.workWeeks = workWeeks
        self.passThrough = passThrough
    }

    /// Monday to Friday, 08:00 to 12:00 and 13:00 to 17:00.
    public static func standard(uid: Int = 1) -> ProjectCalendar {
        var week: [Weekday: DaySchedule] = [:]
        for day in Weekday.allCases {
            week[day] = day.isWeekend ? .nonWorking : .standard
        }
        return ProjectCalendar(uid: uid, name: "Standard", week: week)
    }

    /// Every day, all day.
    public static func twentyFourHours(uid: Int) -> ProjectCalendar {
        var week: [Weekday: DaySchedule] = [:]
        for day in Weekday.allCases { week[day] = .allDay }
        return ProjectCalendar(uid: uid, name: "24 Hours", week: week)
    }
}
