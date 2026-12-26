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
    /// When set, working time is only where every part has working time, or where any has.
    private let parts: [WorkingTime]
    private let joinsParts: Bool
    /// A day off that counts as a working day, with these hours.
    private var counted: (day: Int, hours: DaySchedule)?
    /// The days looked at so far, one after another from `firstDay`, and the working
    /// minutes from the first day ever asked for to the start of each (one more than
    /// there are days). Two dates years apart then compare as fast as two days (SPEC 11).
    private var days: ContiguousArray<DaySchedule> = []
    private var totals: ContiguousArray<Int> = [0]
    private var firstDay = 0
    /// The days a calendar is looked up on: 1900 to 2299, more than the 1984 to 2149 Project
    /// allows. Outside them time runs 24 x 7, so an absurd duration in a damaged file can't
    /// fill the memory with days.
    static let knownDays = -25_567..<120_530

    /// Where `day` is in `days`, reading the calendar up to it when it is new.
    @inline(__always) private func index(_ day: Int) -> Int {
        let index = day - firstDay
        return index >= 0 && index < days.count ? index : extend(to: day)
    }

    @inline(never) private func extend(to day: Int) -> Int {
        if days.isEmpty { firstDay = day }
        if day < firstDay {
            // Backwards in growing steps, as each one moves the whole list along.
            let from = min(day, firstDay - max(32, days.count))
            let head = ContiguousArray((from..<firstDay).map(resolve))
            var before = ContiguousArray(repeating: 0, count: head.count)
            var total = totals[0]
            for index in head.indices.reversed() {
                total -= head[index].workingMinutes
                before[index] = total
            }
            days = head + days
            totals = before + totals
            firstDay = from
        }
        while firstDay + days.count <= day {
            let schedule = resolve(firstDay + days.count)
            days.append(schedule)
            totals.append(totals[totals.count - 1] + schedule.workingMinutes)
        }
        return day - firstDay
    }

    private func minutes(beforeDay day: Int) -> Int {
        totals[index(min(WorkingTime.knownDays.upperBound, max(WorkingTime.knownDays.lowerBound, day)))]
    }

    private func minutes(intoDay t: WallTime) -> Int {
        let minute = t.minuteOfDay
        if minute == 0 || !WorkingTime.knownDays.contains(t.dayIndex) { return 0 }
        return schedule(onDay: t.dayIndex).intervals.reduce(0) { $0 + max(0, min($1.end, minute) - $1.start) }
    }

    /// Set when a calculation found no working time within ten years and fell
    /// back to the 24 x 7 clock.
    public private(set) var fellBackToElapsed = false

    static let searchLimitDays = 3660

    /// The calendar with `uid`, resolved against its base calendars in `calendars`.
    /// An unknown UID uses the Standard calendar.
    public convenience init(calendarUID: Int?, calendars: [ProjectCalendar]) {
        self.init(calendarUID: calendarUID, byUID: WorkingTime.byUID(calendars))
    }

    static func byUID(_ calendars: [ProjectCalendar]) -> [Int: ProjectCalendar] {
        Dictionary(calendars.map { ($0.uid, $0) }, uniquingKeysWith: { $1 })
    }

    /// The same with the calendars by their UID: a plan has one for each of its people, and none needs a list of them all.
    init(calendarUID: Int?, byUID: [Int: ProjectCalendar]) {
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
        self.joinsParts = false
    }

    /// Working time common to all of `parts`, for a task calendar combined with
    /// a resource calendar (SPEC 6.6).
    public init(intersecting parts: [WorkingTime]) {
        self.chain = []
        self.isElapsed = false
        self.parts = parts
        self.joinsParts = false
    }

    /// Working time of any of `parts`: that of several people on a task together.
    init(joining parts: [WorkingTime]) {
        self.chain = []
        self.isElapsed = false
        self.parts = parts
        self.joinsParts = true
    }

    public convenience init(calendar: ProjectCalendar, others: [ProjectCalendar] = []) {
        self.init(calendarUID: calendar.uid, calendars: [calendar] + others.filter { $0.uid != calendar.uid })
    }

    private init(elapsed: Bool) {
        self.chain = []
        self.isElapsed = elapsed
        self.parts = []
        self.joinsParts = false
    }

    /// The 24 x 7 clock.
    public static func elapsed() -> WorkingTime { WorkingTime(elapsed: true) }

    // MARK: Which schedule applies

    public func schedule(onDay day: Int) -> DaySchedule {
        if isElapsed || !WorkingTime.knownDays.contains(day) { return .allDay }
        return days[index(day)]
    }

    private func resolve(_ day: Int) -> DaySchedule {
        if let counted, counted.day == day { return counted.hours }
        if !parts.isEmpty {
            if joinsParts { return DaySchedule(parts.flatMap { $0.schedule(onDay: day).intervals }) }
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
    func minutes(onDay day: Int) -> Int { schedule(onDay: day).workingMinutes }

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

    /// The same working time on a manually scheduled task that starts then: the day it was put on counts as a working day,
    /// with the hours of the next one, also when it is a day off (DF-08, H-019 Task 20; SPEC 6.9).
    func counting(_ start: WallTime) -> WorkingTime {
        guard !isElapsed, schedule(onDay: start.dayIndex).intervals.isEmpty else { return self }
        let time = WorkingTime(joining: [self])
        time.counted = (start.dayIndex, schedule(onDay: nextWorkingStart(start).dayIndex))
        return time
    }

    /// The same on a task that has its dates.
    func counting(_ task: PlanTask) -> WorkingTime { task.isManual ? counting(task.start) : self }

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
            while idleDays < WorkingTime.searchLimitDays, WorkingTime.knownDays.contains(day) {
                var used = false
                if minute == 0 {
                    // A whole day that is not enough needs no look at its hours.
                    let place = index(day)
                    let whole = totals[place + 1] - totals[place]
                    if whole < remaining {
                        remaining -= whole
                        idleDays = whole > 0 ? 0 : idleDays + 1
                        day += 1
                        continue
                    }
                }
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
            while idleDays < WorkingTime.searchLimitDays, WorkingTime.knownDays.contains(day) {
                var used = false
                if minute == 1440 {
                    let place = index(day)
                    let whole = totals[place + 1] - totals[place]
                    if whole < remaining {
                        remaining -= whole
                        idleDays = whole > 0 ? 0 : idleDays + 1
                        day -= 1
                        continue
                    }
                }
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
        return minutes(beforeDay: b.dayIndex) + minutes(intoDay: b) - minutes(beforeDay: a.dayIndex) - minutes(intoDay: a)
    }
}
