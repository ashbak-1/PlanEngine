// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation

/// Levelling a plan scheduled from its finish (SPEC 7.1): the same rules the other way round. The
/// plan is gone through from its last day back, and where someone has too much work a task moves
/// earlier, to where there is room before those that stay.
struct FinishLevellingRun: ~Copyable {
    private var schedule: SchedulingRun
    private(set) var report = LevelingReport(delayedTasks: [], unresolved: [])

    private let project: Project
    private let options: LevelingOptions
    private let people: [Int]
    /// Each task's place among those that want the same time: 0 stays first.
    private var rank: [Rank] = []
    private typealias Rank = (Int, Int, Int, Int, Int, Int)
    private var rowsOf: [[Int]]
    private var rowsOfPerson: [[Int]]
    private var taskOf: [Int]
    private var fixed: [Bool]
    private var bookings: [Booking?]
    private var lengths: [Int]
    private var moves: [Int]
    /// What each node of the order graph waits for.
    private var sources: [[Int]]

    init(project: Project, options: LevelingOptions) {
        self.project = project
        self.options = options
        schedule = SchedulingRun(project: project)
        schedule.passes()
        let count = schedule.count
        people = project.resources.indices.filter { options.levels(project.resources[$0]) }
            .sorted { project.resources[$0].uid < project.resources[$1].uid }
        rowsOf = Array(repeating: [], count: count)
        rowsOfPerson = Array(repeating: [], count: project.resources.count)
        taskOf = Array(repeating: 0, count: project.assignments.count)
        fixed = Array(repeating: true, count: count)
        bookings = Array(repeating: nil, count: project.assignments.count)
        lengths = Array(repeating: 0, count: project.assignments.count)
        moves = Array(repeating: 0, count: count)
        sources = Array(repeating: [], count: count * 2)
        for (node, followers) in schedule.followers.enumerated() {
            for next in followers { sources[next].append(node) }
        }
        for task in 0..<count where !schedule.isSummary[task] && !schedule.isInactive[task] {
            let item = project.tasks[task]
            // One that is As Soon As Possible is not where the finish puts it, and one under way stays (PL-40 Fay, PL-57 Hal).
            fixed[task] = item.isFinished || item.actualStart != nil || item.isManual || item.priority >= 1000 || item.duration.isElapsed
                || item.duration.minutes == 0 || item.constraint.kind == .asSoonAsPossible
            for row in schedule.assignmentsOf[task] {
                guard project.assignments[row].units > 0, let person = schedule.resourceOf[row], project.resources[person].type == .work else { continue }
                let booking = schedule.clocks.booking(project.assignments[row], of: item, others: schedule.assignmentsOf[task].map { project.assignments[$0] })
                rowsOf[task].append(row)
                rowsOfPerson[person].append(row)
                taskOf[row] = task
                bookings[row] = booking
                lengths[row] = booking.finish > booking.start ? booking.clock.workingMinutes(from: booking.start, to: booking.finish) : 0
            }
        }
        rank = ranks()
    }

    /// Of two tasks the one stays that would have less slack left after going before the other
    /// (PL-53 to PL-56); alike, the one that starts earlier, has the lower priority or the lower row.
    /// A task that has moved is compared again where it is now, with the slack it had before (PL-40, PL-41).
    private func ranks() -> [Rank] {
        project.tasks.indices.map { place(of: $0, from: project.tasks[$0].start, to: project.tasks[$0].finish) }
    }

    private func place(of task: Int, from start: WallTime, to finish: WallTime) -> Rank {
        let item = project.tasks[task], time = schedule.clocks.projectTime, end = project.finishDate
        func beforeEnd(_ t: WallTime) -> Int { t > end ? -time.workingMinutes(from: end, to: t) : time.workingMinutes(from: t, to: end) }
        guard options.order != .idOnly else { return (0, 0, 0, 0, 0, -task) }
        return (options.order == .priorityStandard ? item.priority : 0, -rowsOf[task].count,
                item.totalSlack + beforeEnd(start) + beforeEnd(finish), item.start.minutes, item.priority, -task)
    }

    mutating func run() {
        guard let last = bookings.compactMap({ $0?.finish.dayIndex }).max() else { return }
        var day = min(last, options.lastDay)
        var overloaded = Set<Int>()
        // Nothing moves later, so once nobody has work left before a day, the plan is done.
        while day >= options.firstDay, bookings.contains(where: { $0 != nil && $0!.start.dayIndex <= day }) {
            var stuck = Set<Int>()
            var person = 0
            while person < people.count {
                if move(people[person], day, &stuck, &overloaded) { person = 0 } else { person += 1 }
            }
            day -= 1
        }
    }

    /// Looks at one person's day. Returns whether a task moved.
    private mutating func move(_ person: Int, _ day: Int, _ stuck: inout Set<Int>, _ overloaded: inout Set<Int>) -> Bool {
        let resource = project.resources[person]
        let units = resource.availability.isEmpty ? resource.maxUnits : resource.availableUnits(at: WallTime(day: day))
        var on: [Int] = [], total = 0.0
        for row in rowsOfPerson[person] {
            guard let booking = bookings[row], booking.start < WallTime(day: day + 1), booking.finish > WallTime(day: day) else { continue }
            let work = booking.work(onDay: day)
            if work > 0.01 { on.append(row); total += work }
        }
        let room = units * Double(schedule.clocks.calendar(resource.calendarUID).minutes(onDay: day))
        guard on.count > 1, total > room + 0.5 else { return false }
        let limit = 50 + 2 * rowsOfPerson[person].count
        for row in on.sorted(by: { rank[taskOf[$0]] > rank[taskOf[$1]] }) {
            let task = taskOf[row]
            guard !fixed[task], moves[task] < limit, !stuck.contains(row) else { continue }
            if let to = lastRoom(for: row, person, day, units: units), place(task, finishingAt: to, beside: on) { return true }
            stuck.insert(row)
        }
        if overloaded.insert(person).inserted {
            report.unresolved.append("\(resource.name) has more work on \(WallTime(day: day).iso8601.prefix(10)) than the day holds, and no task that can move away.")
        }
        return false
    }

    /// The last moment, back from its own on that day, at which an assignment can end beside those that stay.
    private func lastRoom(for row: Int, _ person: Int, _ day: Int, units: Double) -> WallTime? {
        let mine = bookings[row]!, clock = mine.clock, own = mine.units * (mine.profile?.shape.average ?? 1)
        var at = clock.previousWorkingEnd(min(mine.finish, WallTime(day: day + 1)))
        let last = at.adding(days: -3650)
        while at > last {
            var used = own, until: WallTime? = nil
            for other in rowsOfPerson[person] where other != row {
                let rival = taskOf[other]
                guard let booking = bookings[other], !project.tasks[rival].isFinished, fixed[rival] || rank[rival] < rank[taskOf[row]],
                      booking.start < at, booking.finish >= at else { continue }
                used += booking.units
                // One that leaves no room is in the way to its start, one that shares the person to the start of its day.
                let from = own + booking.units > units + 0.000_5 ? booking.start : max(booking.start, WallTime(day: at.adding(minutes: -1).dayIndex))
                until = max(until ?? from, from)
            }
            guard used > units + 0.000_5 else { return at }
            guard let until else { return nil }
            at = clock.previousWorkingEnd(until)
            // Days before the range aren't looked at: it only leaves this one.
            if let from = options.from, at <= from { return clock.previousWorkingEnd(WallTime(day: day)) }
        }
        return nil
    }

    /// Moves a task to finish at a time, unless that breaks a rule.
    private mutating func place(_ task: Int, finishingAt end: WallTime, beside: [Int]) -> Bool {
        let item = project.tasks[task], delay = schedule.delays[task]
        let start = schedule.scheduledStart[task], finish = schedule.scheduledFinish[task]
        guard end < finish else { return false }
        let others = beside.map { taskOf[$0] }.filter { $0 != task && rank[$0] < rank[task] }
        let had = others.map { schedule.scheduledStart[$0] }
        schedule.delays[task] = PlanDuration(minutes: delay.minutes + end.minutes - finish.minutes, unit: .days, isElapsed: true)
        let gone = replace(task)
        let first = schedule.scheduledStart[task], last = schedule.scheduledFinish[task]
        var allowed = first < start
        if let date = item.constraint.date {
            if item.constraint.kind == .startNoEarlierThan { allowed = allowed && first >= date }
            if item.constraint.kind == .finishNoEarlierThan { allowed = allowed && last >= date }
        }
        if options.onlyWithinSlack {
            allowed = allowed && schedule.taskClock[task].base.workingMinutes(from: first, to: item.start) <= max(0, item.totalSlack)
        }
        // Moving it must not take along a task it should give way to.
        for (other, was) in zip(others, had) where schedule.scheduledStart[other] < was { allowed = false }
        guard allowed else {
            schedule.delays[task] = delay
            _ = replace(task)
            return false
        }
        if moves[task] == 0 { report.delayedTasks.append(item.uid) }
        moves[task] += 1
        for other in 0..<schedule.count where gone[other] && !rowsOf[other].isEmpty { book(other) }
        // The further it has gone, the more it gives way to those it meets there (PL-40, PL-41).
        rank[task] = place(of: task, from: first, to: last)
        return true
    }

    /// Works out a task's place again, and that of what it moves. Returns the nodes gone over.
    private mutating func replace(_ task: Int) -> [Bool] {
        var stale = Array(repeating: false, count: schedule.count * 2)
        stale[task] = true
        schedule.backwardPass(over: &stale, sources: sources)
        return stale
    }

    /// Works out when a task's people work from its dates.
    private mutating func book(_ task: Int) {
        let start = schedule.scheduledStart[task]
        guard !project.tasks[task].isFinished, project.tasks[task].actualStart == nil else { return }
        for row in rowsOf[task] {
            var booking = bookings[row]!
            var at = booking.clock.nextWorkingStart(start)
            if schedule.worksUpToFinish(task) { at = max(at, booking.clock.addWorking(schedule.scheduledFinish[task], -lengths[row])) }
            guard at != booking.start else { continue }
            booking.start = at
            booking.finish = booking.clock.addWorking(at, lengths[row])
            booking.profile = project.assignments[row].isFlat ? nil
                : WorkProfile(clock: booking.clock, start: at, finish: booking.finish, shape: project.assignments[row].shape, splits: [])
            bookings[row] = booking
        }
    }

    /// Gives the plan the delays; it still needs rescheduling.
    func apply(to project: inout Project) {
        for task in project.tasks.indices where moves[task] > 0 { project.tasks[task].levelingDelay = schedule.delays[task] }
    }
}
