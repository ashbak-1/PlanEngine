// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// One assignment's claim on its resource's time (SPEC 5.7).
struct Booking {
    var start: WallTime
    var finish: WallTime
    var units: Double
    var clock: WorkingTime
    /// The assignment's shape when it has a contour or a split; nil works flat out.
    var profile: WorkProfile?
    var isFinished: Bool

    /// Work booked on a day, in minutes.
    func work(onDay day: Int) -> Double {
        let low = max(start, WallTime(day: day)), high = min(finish, WallTime(day: day + 1))
        guard high > low else { return 0 }
        guard let profile else { return units * Double(clock.workingMinutes(from: low, to: high)) }
        let share = profile.done(Double(profile.position(high))) - profile.done(Double(profile.position(low)))
        return units * profile.contour.average * Double(profile.length) * share
    }
}

/// Peak units and over-allocation of one work resource, by Project's own rules (SPEC 5.7):
/// - the peak is the most units at work at one moment while a task still to finish is at
///   work: tasks that only share a day do not add up (X-016 Ann, X-019 Ann), nor do two
///   whose calendars never work at the same time (X-023 Ann), nor tasks done earlier (X-010 Ann);
/// - it is over-allocated when a day's work is more than its calendar and maximum units
///   hold that day (X-009, X-021 and X-028: 1.5 units for half a day, 8 hours in all, is not).
struct ResourceLoad {
    var peak = 0.0
    var isOverallocated = false

    /// `capacity` is the units the resource has on a day, `calendar` its own calendar.
    init(_ bookings: [Booking], calendar: WorkingTime, capacity: (Int) -> Double) {
        let items = bookings.filter { $0.finish > $0.start && $0.units > 0 }.sorted { $0.start < $1.start }
        guard items.contains(where: { !$0.isFinished }) else { return }
        var ends = items.indices.sorted { items[$0].finish < items[$1].finish }[...]
        var next = 0
        var active: [Int] = []
        var time = items[0].start
        while next < items.count || !active.isEmpty {
            if active.isEmpty { time = max(time, items[next].start) }
            while next < items.count, items[next].start <= time { active.append(next); next += 1 }
            var until = items[ends.first!].finish
            if next < items.count { until = min(until, items[next].start) }
            if until > time { scan(items, active, from: time, to: until, calendar: calendar, capacity: capacity) }
            time = until
            while let first = ends.first, items[first].finish <= time {
                ends.removeFirst()
                active.removeAll { $0 == first }
            }
        }
    }

    /// The stretch from `from` to `to`, all through which the same bookings are open.
    private mutating func scan(_ items: [Booking], _ active: [Int], from: WallTime, to: WallTime,
                               calendar: WorkingTime, capacity: (Int) -> Double) {
        guard active.contains(where: { !items[$0].isFinished }) else { return }
        let most = active.reduce(0) { $0 + items[$1].units }
        let lastDay = to.minuteOfDay == 0 ? to.dayIndex - 1 : to.dayIndex
        if most > peak + 0.000_5 {
            let clock = items[active[0]].clock
            if active.allSatisfy({ items[$0].clock === clock && items[$0].profile == nil }) {
                if clock.workingMinutes(from: from, to: to) > 0 { peak = most }
            } else {
                for day in from.dayIndex...lastDay where peak + 0.000_5 < most {
                    peak = max(peak, SchedulePeak.units(items, active, from: max(from, WallTime(day: day)),
                                                        to: min(to, WallTime(day: day + 1)), day: day))
                }
            }
        }
        guard !isOverallocated else { return }
        for day in from.dayIndex...lastDay {
            let units = capacity(day)
            guard most > units + 0.000_5 else { continue }
            var work = 0.0
            var unfinished = false
            for item in items {
                if item.start >= WallTime(day: day + 1) { break }
                let booked = item.finish > WallTime(day: day) ? item.work(onDay: day) : 0
                work += booked
                if booked > 0 && !item.isFinished { unfinished = true }
            }
            let room = units * Double(calendar.minutes(onDay: day))
            if unfinished && work > room + 0.5 { isOverallocated = true; return }
        }
    }
}

private enum SchedulePeak {
    /// The most units at work at one moment of a day, counting moments when an
    /// unfinished booking is at work.
    static func units(_ items: [Booking], _ active: [Int], from: WallTime, to: WallTime, day: Int) -> Double {
        let low = from.dayIndex == day ? from.minuteOfDay : 0
        let high = to.dayIndex == day ? to.minuteOfDay : 1440
        let schedules = active.map { items[$0].clock.schedule(onDay: day).intervals }
        var cuts = Set([low, high])
        for schedule in schedules {
            for interval in schedule {
                if interval.start > low && interval.start < high { cuts.insert(interval.start) }
                if interval.end > low && interval.end < high { cuts.insert(interval.end) }
            }
        }
        let times = cuts.sorted()
        var best = 0.0
        for (a, b) in zip(times, times.dropFirst()) {
            var units = 0.0
            var unfinished = false
            for (row, index) in active.enumerated() where schedules[row].contains(where: { $0.start <= a && $0.end >= b }) {
                let item = items[index]
                if let profile = item.profile {
                    guard let share = profile.peak(from: WallTime(day: day, minuteOfDay: a), to: WallTime(day: day, minuteOfDay: b)) else { continue }
                    units += item.units * share
                } else {
                    units += item.units
                }
                if !item.isFinished { unfinished = true }
            }
            if unfinished { best = max(best, units) }
        }
        return best
    }
}
