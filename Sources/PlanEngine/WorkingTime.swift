// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// Working-time arithmetic on one calendar (SPEC 3.3 and 3.4).
///
/// Resolves which schedule applies on each day, caches it, and moves through
/// working time forwards and backwards. A `WorkingTime` built with `elapsed()`
/// counts on the 24 x 7 clock.
public final class WorkingTime {
    private let chain: [ProjectCalendar]
    private let isElapsed: Bool
    /// When set, working time is only where every part has working time.
    private let parts: [WorkingTime]
    private var cache: [Int: DaySchedule] = [:]
    /// Running total of working minutes before each day, from `firstTotalDay`, so the
    /// slack between two dates years apart costs the same as between two days (SPEC 11).
    private var totals: [Int] = [0]
    private var firstTotalDay: Int?

    private func minutes(beforeDay day: Int) -> Int {
        if firstTotalDay == nil { firstTotalDay = day }
        if day < firstTotalDay! {
            var head: [Int] = [0]
            for d in day..<firstTotalDay! { head.append(head.last! + schedule(onDay: d).intervals.reduce(0) { $0 + $1.end - $1.start }) }
            let shift = head.removeLast()
            totals = head + totals.map { $0 + shift }
            firstTotalDay = day
        }
        let index = day - firstTotalDay!
        while totals.count <= index {
            let d = firstTotalDay! + totals.count - 1
            totals.append(totals.last! + schedule(onDay: d).intervals.reduce(0) { $0 + $1.end - $1.start })
        }
        return totals[index]
    }

    private func minutes(intoDay t: WallTime) -> Int {
        let minute = t.minuteOfDay
        if minute == 0 { return 0 }
        return schedule(onDay: t.dayIndex).intervals.reduce(0) { $0 + max(0, min($1.end, minute) - $1.start) }
    }

    /// Set when a calculation found no working time within ten years and fell
    /// back to the 24 x 7 clock.
    public private(set) var fellBackToElapsed = false

    static let searchLimitDays = 3660

    /// The calendar with `uid`, resolved against its base calendars in `calendars`.
    /// An unknown UID uses the Standard calendar.
    public init(calendarUID: Int?, calendars: [ProjectCalendar]) {
        var byUID: [Int: ProjectCalendar] = [:]
        for calendar in calendars { byUID[calendar.uid] = calendar }
        var chain: [ProjectCalendar] = []
        var seen = Set<Int>()
        var current: ProjectCalendar? = calendarUID.flatMap { byUID[$0] } ?? ProjectCalendar.standard(uid: -1)
        while let calendar = current, chain.count < 16, !seen.contains(calendar.uid) {
            chain.append(calendar)
            seen.insert(calendar.uid)
            current = calendar.baseCalendarUID.flatMap { byUID[$0] }
        }
        self.chain = chain
        self.isElapsed = false
        self.parts = []
    }

    /// Working time common to all of `parts`, for a task calendar combined with
    /// a resource calendar (SPEC 6.6).
    public init(intersecting parts: [WorkingTime]) {
        self.chain = []
        self.isElapsed = false
        self.parts = parts
    }

    public convenience init(calendar: ProjectCalendar, others: [ProjectCalendar] = []) {
        self.init(calendarUID: calendar.uid, calendars: [calendar] + others.filter { $0.uid != calendar.uid })
    }

    private init(elapsed: Bool) {
        self.chain = []
        self.isElapsed = elapsed
        self.parts = []
    }

    /// The 24 x 7 clock.
    public static func elapsed() -> WorkingTime { WorkingTime(elapsed: true) }

    // MARK: Which schedule applies

    public func schedule(onDay day: Int) -> DaySchedule {
        if isElapsed { return .allDay }
        if let cached = cache[day] { return cached }
        let resolved = resolve(day)
        cache[day] = resolved
        return resolved
    }

    private func resolve(_ day: Int) -> DaySchedule {
        if !parts.isEmpty {
            var common = parts[0].schedule(onDay: day).intervals
            for part in parts.dropFirst() {
                common = WorkingTime.intersect(common, part.schedule(onDay: day).intervals)
            }
            return DaySchedule(common)
        }
        for calendar in chain {
            if let exception = calendar.exceptions.last(where: { $0.matches(day: day) }) {
                return exception.schedule
            }
        }
        let weekday = WallTime.weekday(ofDay: day)
        for calendar in chain {
            if let workWeek = calendar.workWeeks.last(where: { day >= $0.firstDay && day <= $0.lastDay }),
               let schedule = workWeek.days[weekday] {
                return schedule
            }
            if let schedule = calendar.week[weekday] {
                return schedule
            }
        }
        return .nonWorking
    }

    public func isWorkingDay(_ day: Int) -> Bool { schedule(onDay: day).isWorking }

    /// Working minutes in a day.
    func minutes(onDay day: Int) -> Int { schedule(onDay: day).intervals.reduce(0) { $0 + $1.end - $1.start } }

    /// Whether this clock or any of its parts gave up and counted 24 x 7.
    public var anyFellBack: Bool { fellBackToElapsed || parts.contains { $0.anyFellBack } }

    static func intersect(_ a: [WorkInterval], _ b: [WorkInterval]) -> [WorkInterval] {
        var out: [WorkInterval] = []
        var i = 0
        var j = 0
        while i < a.count && j < b.count {
            let start = max(a[i].start, b[j].start)
            let end = min(a[i].end, b[j].end)
            if end > start { out.append(WorkInterval(start: start, end: end)) }
            if a[i].end < b[j].end { i += 1 } else { j += 1 }
        }
        return out
    }

    // MARK: Moving through working time

    /// `t` if it is inside working time and not at the end of an interval,
    /// otherwise the start of the next working interval.
    public func nextWorkingStart(_ t: WallTime) -> WallTime {
        if isElapsed { return t }
        var day = t.dayIndex
        var minute = t.minuteOfDay
        for _ in 0..<WorkingTime.searchLimitDays {
            for interval in schedule(onDay: day).intervals where minute < interval.end {
                return WallTime(day: day, minuteOfDay: max(minute, interval.start))
            }
            day += 1
            minute = 0
        }
        fellBackToElapsed = true
        return t
    }

    /// `t` if it is inside working time and not at the start of an interval,
    /// otherwise the end of the previous working interval.
    public func previousWorkingEnd(_ t: WallTime) -> WallTime {
        if isElapsed { return t }
        var day = t.dayIndex
        var minute = t.minuteOfDay
        if minute == 0 {
            day -= 1
            minute = 1440
        }
        for _ in 0..<WorkingTime.searchLimitDays {
            for interval in schedule(onDay: day).intervals.reversed() where minute > interval.start {
                return WallTime(day: day, minuteOfDay: min(minute, interval.end))
            }
            day -= 1
            minute = 1440
        }
        fellBackToElapsed = true
        return t
    }

    /// The time at which `amount` working minutes after `t` have been used.
    /// Forwards it stops at the end of an interval when the count runs out
    /// there; backwards (negative `amount`) it stops at the start of one.
    public func addWorking(_ t: WallTime, _ amount: Int) -> WallTime {
        if amount == 0 || isElapsed { return t.adding(minutes: amount) }
        if amount > 0 {
            var remaining = amount
            var day = t.dayIndex
            var minute = t.minuteOfDay
            var idleDays = 0
            while idleDays < WorkingTime.searchLimitDays {
                var used = false
                for interval in schedule(onDay: day).intervals where interval.end > minute {
                    let from = max(minute, interval.start)
                    let available = interval.end - from
                    if available >= remaining {
                        return WallTime(day: day, minuteOfDay: from + remaining)
                    }
                    remaining -= available
                    used = true
                }
                idleDays = used ? 0 : idleDays + 1
                day += 1
                minute = 0
            }
            fellBackToElapsed = true
            return t.adding(minutes: amount)
        } else {
            var remaining = -amount
            var day = t.dayIndex
            var minute = t.minuteOfDay
            if minute == 0 {
                day -= 1
                minute = 1440
            }
            var idleDays = 0
            while idleDays < WorkingTime.searchLimitDays {
                var used = false
                for interval in schedule(onDay: day).intervals.reversed() where interval.start < minute {
                    let to = min(minute, interval.end)
                    let available = to - interval.start
                    if available >= remaining {
                        return WallTime(day: day, minuteOfDay: to - remaining)
                    }
                    remaining -= available
                    used = true
                }
                idleDays = used ? 0 : idleDays + 1
                day -= 1
                minute = 1440
            }
            fellBackToElapsed = true
            return t.adding(minutes: amount)
        }
    }

    /// Working minutes from `a` to `b`; negative when `b` is earlier.
    public func workingMinutes(from a: WallTime, to b: WallTime) -> Int {
        if a == b { return 0 }
        if isElapsed { return b.minutes - a.minutes }
        if b < a { return -workingMinutes(from: b, to: a) }
        let before = minutes(beforeDay: a.dayIndex) + minutes(intoDay: a) // first: it may move firstTotalDay back
        return minutes(beforeDay: b.dayIndex) + minutes(intoDay: b) - before
    }
}
