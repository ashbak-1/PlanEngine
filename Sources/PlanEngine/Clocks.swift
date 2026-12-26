// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// The calendars one task is scheduled on (SPEC 6.6): one per work assignment,
/// or the task's own calendar when it has none.
struct TaskClock {
    /// One clock per scheduled assignment, or a single task clock.
    let parts: [WorkingTime]
    /// The task calendar, else the project calendar: used for lags and slack.
    let base: WorkingTime
    /// How long each assignment works when they differ: the task then lasts for the time
    /// any of them is at work (R-002, R-014, R-018), so its duration is none of theirs.
    var lengths: [Int]? = nil
    /// The task's duration, and with its splits, that `lengths` stand for.
    var nominal = 0
    var gaps = 0
    /// On a fixed-duration task, the calendars of the people on it that are not its own.
    var people: [WorkingTime] = []
    /// How long each assignment waits after the task starts, when any does.
    var waits: [Int]? = nil
    /// The people on a fixed-duration task whose work was set before, and how long it takes them:
    /// the task lasts at least until they are done when it moves (SPEC 6.13).
    var keptWork: [(clock: WorkingTime, length: Int)]? = nil
    /// A material is there while several people with their own time work on it.
    var suppliesSeveral = false
    /// Someone on it has no work: it starts at the very time its links ask for, 17:00 or a
    /// Saturday, as they do (H-056 Task 34, H-062 Task 21, H-093 Task 21).
    var startsAsAsked = false
    /// Nor is the late finish of such a fixed-duration task moved back into working time (H-155 Task 18, H-222 Task 2, H-941 Task 2).
    var endsAsAsked = false
    /// Set while a task several people work at different times is under way: how much of it is done,
    /// and the stop after that, both in time in which any of them works (SPEC 6.5).
    var underWay: (done: Int, stop: Int)? = nil

    /// When one assignment works on a task that stops, in its own working time from the task's start.
    struct Contour {
        var start, finish: Int
        var stops: [(from: Int, to: Int)]
    }

    /// Each assignment's work on a task that stops, where its people work different hours or start at different times:
    /// each of them stops when the task does, and keeps their own time in the stop when the task moves (H-009, H-523 Task 7).
    var contours: [Contour] = []

    /// Whether its people stop and go on at different points of their own work.
    var stopsApart: Bool { parts.count > 1 && underWay == nil && (waits != nil || parts.contains { $0 !== parts[0] }) }

    /// Gives the task these stops, counted from `start` in the time in which any of its people works.
    mutating func setStops(_ splits: [TaskSplit], from start: WallTime) {
        contours = []
        let splits = splits.filter { $0.length > 0 }
        guard stopsApart, !splits.isEmpty else { return }
        let stops = ClockFactory.stops(of: splits, from: start, on: splitClocks)
        contours = parts.indices.map { part in
            let clock = parts[part], first = clock.nextWorkingStart(start)
            let length = length(part, nominal)
            var at = waits?[part] ?? 0, left = length, own: [(from: Int, to: Int)] = [], begin = at
            for stop in stops {
                let from = stop.from > first ? clock.workingMinutes(from: first, to: stop.from) : 0
                let to = stop.to > first ? clock.workingMinutes(from: first, to: stop.to) : 0
                if to <= from { continue }
                if from <= at && left == length {
                    // It has not begun when the task stops.
                    at += to - from
                    begin = at
                } else if from - at < left {
                    left -= from - at
                    at = to
                    if let last = own.last, last.to >= from { own[own.count - 1].to = to } else { own.append((from, to)) }
                } else { break }
            }
            return Contour(start: begin, finish: at + left, stops: own)
        }
    }

    /// When assignment `part` starts and finishes on a task that starts at `t`, and its stops.
    func stopped(_ part: Int, from t: WallTime) -> (start: WallTime, finish: WallTime) {
        let clock = parts[part], first = clock.nextWorkingStart(t)
        return (clock.nextWorkingStart(clock.addWorking(first, contours[part].start)), clock.addWorking(first, contours[part].finish))
    }

    func stops(_ part: Int, from t: WallTime) -> [(from: WallTime, to: WallTime)] {
        let clock = parts[part], first = clock.nextWorkingStart(t)
        return contours[part].stops.map { (clock.addWorking(first, $0.from), clock.addWorking(first, $0.to)) }
    }

    /// The clocks the task's splits count in.
    var splitClocks: [WorkingTime] { ClockFactory.different(parts) }

    /// Where a started task's progress has got to, when anyone's work counts.
    func progress(from t: WallTime, done: Int) -> WallTime {
        parts.count == 1 ? parts[0].addWorking(parts[0].nextWorkingStart(t), done) : ClockFactory.finish(of: parts, from: t, minutes: done)
    }

    /// When what is left of a started task goes on: at `reached`, or after the stop there.
    func resume(after reached: WallTime, stop: Int) -> WallTime {
        guard stop > 0 else { return reached }
        let end = ClockFactory.finish(of: parts, from: reached, minutes: stop)
        return parts.map { $0.nextWorkingStart(end) }.min() ?? end
    }

    /// Where each assignment of a task under way from `t` works, and the task's duration then.
    func placed(from t: WallTime) -> (assignments: [(start: WallTime, finish: WallTime, done: Int, length: Int)], duration: Int)? {
        guard let underWay else { return nil }
        let reached = progress(from: t, done: underWay.done), next = resume(after: reached, stop: underWay.stop)
        let rows = parts.indices.map { part in
            let own = length(part, nominal), at = placed(part, length: own, from: t, reached: reached, resume: next)
            return (at.start, at.finish, at.done, own)
        }
        let left = parts.indices.filter { rows[$0].2 < rows[$0].3 }
        let end = left.map { rows[$0].1 }.max() ?? reached
        let rest = ClockFactory.working(left.map { (parts[$0], max(rows[$0].0, next), rows[$0].1) }, from: next, to: end)
        return (rows, underWay.done + rest)
    }

    /// When assignment `part` works on a task under way from `t`: what it had time for until the
    /// progress point stays there, and the rest goes on when the task does (PP-09, PP-10).
    func placed(_ part: Int, length: Int, from t: WallTime, reached: WallTime, resume: WallTime) -> (start: WallTime, finish: WallTime, done: Int) {
        let clock = parts[part]
        let first = clock.nextWorkingStart(t)
        let done = min(length, max(0, clock.workingMinutes(from: t, to: reached)))
        if done >= length || resume <= reached { return (first, clock.addWorking(first, length), done) }
        let next = clock.nextWorkingStart(resume)
        return (done > 0 ? first : next, clock.addWorking(next, length - done), done)
    }

    /// From the task's start to the end of assignment `part`'s work.
    func reach(_ part: Int, _ duration: Int) -> Int { length(part, duration) + (waits?[part] ?? 0) }

    /// The working time of assignment `part` when the task's own is `duration`.
    func length(_ part: Int, _ duration: Int) -> Int {
        guard let lengths, nominal > 0 else { return duration }
        if duration == nominal + gaps { return lengths[part] + gaps }
        return Int(rounding: Double(lengths[part]) * Double(duration) / Double(nominal))
    }

    /// When the task starts if it may start at `t`: when its first assignment can.
    func start(from t: WallTime, duration: Int) -> WallTime {
        guard duration > 0 else { return t }
        if parts.count == 1 { return parts[0].nextWorkingStart(t) }
        return parts.map { $0.nextWorkingStart(t) }.min() ?? t
    }

    /// When the task finishes if it may start at `t`: when its last assignment does.
    func finish(from t: WallTime, duration: Int) -> WallTime {
        guard duration > 0 else { return t }
        if parts.count == 1 && waits == nil { return parts[0].addWorking(parts[0].nextWorkingStart(t), duration) }
        if let underWay, underWay.stop > 0 {
            let reached = progress(from: t, done: underWay.done), next = resume(after: reached, stop: underWay.stop)
            return parts.indices.map { placed($0, length: length($0, nominal), from: t, reached: reached, resume: next).finish }.max() ?? t
        }
        if !contours.isEmpty, duration == nominal + gaps { return parts.indices.map { stopped($0, from: t).finish }.max() ?? t }
        return parts.indices.map { parts[$0].addWorking(parts[$0].nextWorkingStart(t), reach($0, duration)) }.max() ?? t
    }

    /// The latest start that lets every assignment finish by `f`. Also the
    /// earliest start at which the task's finish reaches `f`.
    func latestStart(finishingBy f: WallTime, duration: Int) -> WallTime {
        guard duration > 0 else { return f }
        if parts.count == 1 && waits == nil { return parts[0].addWorking(f, -duration) }
        return parts.indices.map { parts[$0].addWorking(f, -reach($0, duration)) }.min() ?? f
    }

    /// The latest moment at or before `t` the task can be finishing: the end of the
    /// last working time before it on any of its assignments' calendars (R-004: a
    /// Monday-to-Wednesday person's task finishes late on Wednesday, not Friday).
    func previousWorkingEnd(_ t: WallTime) -> WallTime {
        if parts.count == 1 { return parts[0].previousWorkingEnd(t) }
        return parts.map { $0.previousWorkingEnd(t) }.max() ?? base.previousWorkingEnd(t)
    }

    var fellBack: Bool { base.anyFellBack || parts.contains { $0.anyFellBack } }
}

/// Builds and caches the working-time clocks for a plan's tasks and assignments.
final class ClockFactory {
    let project: Project
    let projectTime: WorkingTime
    let elapsed = WorkingTime.elapsed()
    private var byCalendar: [Int: WorkingTime] = [:]
    private var combined: [String: WorkingTime] = [:]
    private let resources: [Int: Resource]
    private let calendars: [Int: ProjectCalendar]
    /// The tasks someone has work on, by UID. Only plans with people without work need it.
    private lazy var tasksWithWork = Set(project.assignments.lazy.filter { $0.work > 0 && self.resource($0.resourceUID)?.type == .work }.map(\.taskUID))

    init(project: Project) {
        var plan = project
        plan.tasks = []  // No clock reads them, and holding them would make the scheduler copy them all to write its results.
        self.project = plan
        self.calendars = WorkingTime.byUID(project.calendars)
        self.projectTime = WorkingTime(calendarUID: project.calendarUID, byUID: calendars)
        var resources: [Int: Resource] = [:]
        for resource in project.resources { resources[resource.uid] = resource }
        self.resources = resources
    }

    func calendar(_ uid: Int?) -> WorkingTime {
        guard let uid, uid != project.calendarUID else { return projectTime }
        if let cached = byCalendar[uid] { return cached }
        guard hasCalendar(uid) else { return projectTime }
        let time = WorkingTime(calendarUID: uid, byUID: calendars)
        byCalendar[uid] = time
        return time
    }

    private func hasCalendar(_ uid: Int) -> Bool { calendars.index(forKey: uid) != nil }

    /// The task calendar, else the project calendar.
    func base(_ task: PlanTask) -> WorkingTime { calendar(task.calendarUID) }

    func resource(_ uid: Int) -> Resource? { resources[uid] }

    /// Whether an assignment is scheduled on its resource's calendar. *Scheduling ignores
    /// resource calendars* counts only on a task with its own calendar, as in Project
    /// (run 2b, R-004: set on a task without one, Project still used the part-time calendar).
    func isScheduled(_ assignment: Assignment, of task: PlanTask) -> Bool {
        guard !ignoresResourceCalendars(task), !task.duration.isElapsed, assignment.units > 0,
              let resource = resources[assignment.resourceUID], resource.type == .work
        else { return false }
        return true
    }

    /// Whether the work of an assignment on a fixed-duration task is already set, and stays when the
    /// task moves; one never scheduled has no dates yet.
    func keepsWork(_ assignment: Assignment, of task: PlanTask) -> Bool {
        task.type == .fixedDuration && !task.isManual && assignment.isFlat && assignment.overtimeWork == 0
            && assignment.units > 0 && assignment.finish > assignment.start
    }

    /// Whether a fixed-duration task once left this person nothing to do. They get no work again, also
    /// when the task moves (H-024 Task 12). One never scheduled has no dates yet.
    /// On a task of another type it is one whose work was set to none, beside others who do it (a real plan).
    func hasNoWork(_ assignment: Assignment, of task: PlanTask) -> Bool {
        guard assignment.work == 0, !task.isManual, assignment.isFlat, assignment.units > 0,
              assignment.start.minutes > 0, assignment.finish == assignment.start else { return false }
        return task.type == .fixedDuration || project.scheduleFromStart && !task.duration.isElapsed && task.duration.minutes > 0
            && tasksWithWork.contains(task.uid)
    }

    func ignoresResourceCalendars(_ task: PlanTask) -> Bool {
        guard task.ignoresResourceCalendars, let uid = task.calendarUID else { return false }
        return hasCalendar(uid)
    }

    /// The resource's calendar, intersected with the task calendar when the task has one.
    func clock(for assignment: Assignment, of task: PlanTask) -> WorkingTime {
        let resourceTime = calendar(resources[assignment.resourceUID]?.calendarUID)
        guard let taskCalendar = task.calendarUID, hasCalendar(taskCalendar) else { return resourceTime }
        let key = "\(taskCalendar)/\(resources[assignment.resourceUID]?.calendarUID ?? project.calendarUID)"
        if let cached = combined[key] { return cached }
        let time = WorkingTime(intersecting: [calendar(taskCalendar), resourceTime])
        combined[key] = time
        return time
    }

    /// The time an assignment takes of its resource. One that ignores its resource's
    /// calendar still loads the resource (Project run 1: R-004).
    /// `others`: everyone on the task, whose time its splits count in.
    func booking(_ assignment: Assignment, of task: PlanTask, others: @autoclosure () -> [Assignment]) -> Booking {
        let clock = isScheduled(assignment, of: task) ? clock(for: assignment, of: task)
            : task.duration.isElapsed ? elapsed : base(task)
        let shaped = !assignment.isFlat || !task.splits.isEmpty
        var units = assignment.units
        if !shaped, task.type == .fixedWork, assignment.overtimeWork == 0 {
            // Work spread over a longer duration loads the resource less than its units (H-016 Task 6: 60%),
            // over a shorter one more (PP-18: 200%).
            let time = clock.workingMinutes(from: assignment.start, to: assignment.finish)
            if time > 0, abs(Double(assignment.work) - units * Double(time)) > 1 { units = Double(assignment.work) / Double(time) }
        }
        return Booking(start: assignment.start, finish: assignment.finish, units: units, clock: clock,
                       profile: shaped ? WorkProfile(clock: clock, start: assignment.start, finish: assignment.finish,
                                                     shape: assignment.shape,
                                                     stops: task.splits.isEmpty ? [] : ClockFactory.stops(of: task, from: task.start, on: splitClocks(task, others()))) : nil,
                       isFinished: task.isFinished)
    }

    /// The working time of a task nobody's calendar has a say in.
    func own(_ task: PlanTask) -> WorkingTime { task.duration.isElapsed ? elapsed : base(task) }

    /// The working time of anyone's work on a task: their own, or the task's where it doesn't go by its people's calendars.
    func clock(of assignment: Assignment, on task: PlanTask) -> WorkingTime { isScheduled(assignment, of: task) ? clock(for: assignment, of: task) : own(task) }

    /// The clocks a task's splits count in, together: those that place the task, as in `taskClock` (SPEC 6.15).
    func splitClocks(_ task: PlanTask, _ assignments: [Assignment]) -> [WorkingTime] {
        if task.duration.isElapsed { return [elapsed] }
        if task.isManual { return [base(task).counting(task)] }
        if task.type == .fixedDuration { return [base(task)] }
        let people = ClockFactory.different(assignments.filter { isScheduled($0, of: task) }.map { clock(for: $0, of: task) })
        return people.isEmpty ? [base(task)] : people
    }

    /// The time in which any of these people on a task works, or the task's own without any.
    func joint(_ people: [Assignment], on task: PlanTask) -> WorkingTime {
        let clocks = ClockFactory.different(people.map { clock(for: $0, of: task) })
        return clocks.isEmpty ? own(task) : clocks.count == 1 ? clocks[0] : WorkingTime(joining: clocks)
    }

    /// Each clock once.
    static func different(_ clocks: [WorkingTime]) -> [WorkingTime] {
        clocks.reduce(into: []) { out, clock in if !out.contains(where: { $0 === clock }) { out.append(clock) } }
    }

    /// When the task's splits stop it, from its start.
    static func stops(of task: PlanTask, from start: WallTime, on clocks: [WorkingTime]) -> [(from: WallTime, to: WallTime)] { stops(of: task.splits, from: start, on: clocks) }

    static func stops(of splits: [TaskSplit], from start: WallTime, on clocks: [WorkingTime]) -> [(from: WallTime, to: WallTime)] {
        var gone = 0
        return splits.sorted { $0.offset < $1.offset }.filter { $0.length > 0 }.map { split in
            let from = split.offset + gone
            gone += split.length
            return (time(from, after: start, on: clocks), time(from + split.length, after: start, on: clocks))
        }
    }

    /// The part of each of them that levelling made: the last of it.
    static func levelingStops(of task: PlanTask, from start: WallTime, on clocks: [WorkingTime]) -> [(from: WallTime, to: WallTime)] {
        var gone = 0
        return task.splits.sorted { $0.offset < $1.offset }.compactMap { split in
            guard split.length > 0 else { return nil }
            gone += split.length
            let to = split.offset + gone, length = min(split.length, split.levelingLength)
            return length > 0 ? (time(to - length, after: start, on: clocks), time(to, after: start, on: clocks)) : nil
        }
    }

    /// When any of these clocks has been working for so long.
    static func time(_ minutes: Int, after start: WallTime, on clocks: [WorkingTime]) -> WallTime {
        clocks.count == 1 ? clocks[0].addWorking(start, minutes) : finish(of: clocks, from: start, minutes: minutes)
    }

    /// The time between two dates in which any of these clocks works.
    static func minutes(from start: WallTime, to finish: WallTime, on clocks: [WorkingTime]) -> Int {
        clocks.count == 1 ? clocks[0].workingMinutes(from: start, to: finish) : working(clocks.map { ($0, start, finish) }, from: start, to: finish)
    }

    /// Where a task of this duration finishes from its start when its people's calendars differ
    /// or it is scheduled by hand, and the time each of them works in it, by assignment; nil when
    /// they all work as long as the task (SPEC 5.5).
    func fit(_ task: PlanTask, assignments: [Assignment]) -> (finish: WallTime, time: [Int: Int])? {
        let people = assignments.filter { isScheduled($0, of: task) }
        guard task.isManual || task.type != .fixedDuration, task.splits.isEmpty, !people.isEmpty else { return nil }
        let clocks = people.map { clock(for: $0, of: task) }
        let start = task.isManual ? task.manualStart ?? task.start : task.start
        let finish: WallTime
        if task.isManual {
            finish = base(task).counting(start).addWorking(start, task.duration.minutes)
        } else {
            guard clocks.contains(where: { $0 !== clocks[0] }), people.allSatisfy({ $0.isFlat && $0.overtimeWork == 0 && $0.delay + $0.levelingDelay == 0 }) else { return nil }
            finish = ClockFactory.finish(of: clocks, from: start, minutes: task.duration.minutes)
        }
        var time: [Int: Int] = [:]
        for (person, clock) in zip(people, clocks) { time[person.uid] = clock.workingMinutes(from: start, to: finish) }
        return (finish, time)
    }

    /// The time between two dates in which any of these clocks is working, each between its own dates.
    static func working(_ clocks: [(clock: WorkingTime, from: WallTime, to: WallTime)], from start: WallTime, to finish: WallTime) -> Int {
        guard finish > start, finish.dayIndex - start.dayIndex < WorkingTime.searchLimitDays else { return 0 }
        var total = 0
        for day in start.dayIndex...finish.dayIndex {
            var reached = 0
            let spans = clocks.flatMap { item in
                let low = max(item.from, start), high = min(item.to, finish)
                let from = low.dayIndex < day ? 0 : low.dayIndex > day ? 1440 : low.minuteOfDay
                let to = high.dayIndex > day ? 1440 : high.dayIndex < day ? 0 : high.minuteOfDay
                return item.clock.schedule(onDay: day).intervals.map { (max(from, $0.start), min(to, $0.end)) }.filter { $0.1 > $0.0 }
            }
            for span in spans.sorted(by: { $0.0 < $1.0 }) {
                total += max(0, span.1 - max(reached, span.0))
                reached = max(reached, span.1)
            }
        }
        return total
    }

    /// When any of these clocks has been working for this long.
    static func finish(of clocks: [WorkingTime], from start: WallTime, minutes: Int) -> WallTime {
        var left = minutes, at = start
        for day in start.dayIndex..<(start.dayIndex + WorkingTime.searchLimitDays) {
            var reached = day == start.dayIndex ? start.minuteOfDay : 0
            for interval in clocks.flatMap({ $0.schedule(onDay: day).intervals }).sorted(by: { $0.start < $1.start }) where interval.end > reached {
                let from = max(reached, interval.start)
                if interval.end - from >= left { return WallTime(day: day, minuteOfDay: from + left) }
                left -= interval.end - from
                reached = interval.end
                at = WallTime(day: day, minuteOfDay: reached)
            }
        }
        return at
    }

    /// When any of these clocks, each between its own dates, has been working for this long; nil when they never have.
    static func finish(of clocks: [(clock: WorkingTime, from: WallTime, to: WallTime)], minutes: Int) -> WallTime? {
        guard let start = clocks.map(\.from).min(), let finish = clocks.map(\.to).max(), finish.dayIndex - start.dayIndex < WorkingTime.searchLimitDays else { return nil }
        var left = minutes
        for day in start.dayIndex...finish.dayIndex {
            var reached = 0
            let spans = clocks.flatMap { item in
                let from = item.from.dayIndex < day ? 0 : item.from.dayIndex > day ? 1440 : item.from.minuteOfDay
                let to = item.to.dayIndex > day ? 1440 : item.to.dayIndex < day ? 0 : item.to.minuteOfDay
                return item.clock.schedule(onDay: day).intervals.map { (max(from, $0.start), min(to, $0.end)) }.filter { $0.1 > $0.0 }
            }
            for span in spans.sorted(by: { $0.0 < $1.0 }) where span.1 > reached {
                let from = max(reached, span.0)
                if span.1 - from >= left { return WallTime(day: day, minuteOfDay: from + left) }
                left -= span.1 - from
                reached = span.1
            }
        }
        return nil
    }

    /// The latest time from which any of these clocks works for this long until `finish`.
    static func start(of clocks: [WorkingTime], toFinishAt finish: WallTime, minutes: Int) -> WallTime {
        guard minutes > 0 else { return finish }
        var left = minutes, at = finish
        for back in 0..<WorkingTime.searchLimitDays {
            let day = finish.dayIndex - back
            var reached = back == 0 ? finish.minuteOfDay : 1440
            for interval in clocks.flatMap({ $0.schedule(onDay: day).intervals }).sorted(by: { $0.end > $1.end }) where interval.start < reached {
                let to = min(reached, interval.end)
                if to - interval.start >= left { return WallTime(day: day, minuteOfDay: to - left) }
                left -= to - interval.start
                reached = interval.start
                at = WallTime(day: day, minuteOfDay: reached)
            }
        }
        return at
    }

    func taskClock(_ task: PlanTask, assignments: [Assignment]) -> TaskClock {
        let base = self.base(task)
        if task.duration.isElapsed { return TaskClock(parts: [elapsed], base: base) }
        // A manually scheduled task has the dates it was given; its people work inside them.
        if task.isManual { return TaskClock(parts: [base], base: base) }
        // A fixed-duration task's dates are on its own calendar; its assignments fit
        // inside them (R-004, R-011).
        var scheduled = assignments.filter { isScheduled($0, of: task) }
        if task.type == .fixedDuration {
            var clock = TaskClock(parts: [base], base: base)
            let moves = !task.isFinished
            for assignment in scheduled {
                if hasNoWork(assignment, of: task) {
                    clock.startsAsAsked = true
                    clock.endsAsAsked = true
                    continue
                }
                let own = self.clock(for: assignment, of: task)
                if own === base { continue }
                if !clock.people.contains(where: { $0 === own }) { clock.people.append(own) }
                if moves && keepsWork(assignment, of: task) {
                    clock.keptWork = (clock.keptWork ?? []) + [(own, Int(rounding: Double(assignment.work) / assignment.units))]
                }
            }
            return clock
        }
        if scheduled.isEmpty { return TaskClock(parts: [base], base: base) }
        let everyone = scheduled.count
        if scheduled.contains(where: { $0.work == 0 }) { scheduled.removeAll { hasNoWork($0, of: task) } }
        var clock = TaskClock(parts: scheduled.map { self.clock(for: $0, of: task) }, base: base)
        clock.startsAsAsked = scheduled.count < everyone
        if scheduled.contains(where: { $0.delay + $0.levelingDelay > 0 }) { clock.waits = scheduled.map { $0.delay + $0.levelingDelay } }
        clock.lengths = lengths(of: scheduled, task: task, clocks: clock.parts)
        clock.suppliesSeveral = clock.parts.count > 1 && project.scheduleFromStart
            && (clock.lengths != nil || clock.parts.contains { $0 !== clock.parts[0] })
            && assignments.contains { resource($0.resourceUID)?.type == .material }
        clock.nominal = task.duration.minutes
        clock.gaps = SchedulingRun.span(task) - task.duration.minutes
        if task.actualStart != nil, !task.isFinished, task.percentComplete > 0, clock.parts.count > 1, clock.waits == nil,
           clock.lengths != nil || clock.parts.contains(where: { $0 !== clock.parts[0] }) {
            let done = Int(rounding: task.doneShare * Double(task.duration.minutes))
            if task.splits.allSatisfy({ abs($0.offset - done) <= 1 }) { clock.underWay = (done, clock.gaps) }
        }
        if clock.gaps > 0 { clock.setStops(task.splits, from: task.start) }
        return clock
    }

    /// Each assignment's own working time when a task's assignments differ, in length or
    /// in calendar; nil when they all last as long as the task.
    func lengths(of assignments: [Assignment], task: PlanTask, clocks: [WorkingTime]) -> [Int]? {
        guard assignments.count > 1, task.duration.minutes > 0 else { return nil }
        var out: [Int] = []
        var differs = false
        let spreads = task.type == .fixedWork && task.splits.isEmpty ? zip(assignments, clocks).map { assignment, clock in
            assignment.isFlat && assignment.overtimeWork == 0 && assignment.finish > assignment.start
                ? clock.workingMinutes(from: assignment.start, to: assignment.finish) : 0
        } : []
        // On one calendar somebody is on it for as long as it lasts; if nobody is, the dates are from before the calendar
        // or the task changed. On several, the time each has may not add up to the duration anyway (H-160 Task 32).
        let areCurrent = spreads.contains { $0 >= task.duration.minutes - 1 }
            || !spreads.isEmpty && clocks.contains { $0 !== clocks[0] }
        for (row, assignment) in assignments.enumerated() {
            guard assignment.work > 0, var span = Scheduler.assignmentSpan(assignment) else { return nil }
            // Fixed work spread over another time than its units give takes that time (H-032 Task 17).
            if areCurrent, spreads[row] > 0 { span = spreads[row] }
            // Work is kept in whole minutes, so the span is only that exact.
            let same = Double(abs(span - task.duration.minutes)) <= 1 + 0.5 / (assignment.units * assignment.shape.average)
            out.append(same ? task.duration.minutes : span)
            if !same { differs = true }
        }
        guard differs else { return nil }
        // A duration set by hand spreads the work over it: every assignment is saved at work
        // for as long as the task, whatever its work comes to at its units (SPEC 6.6).
        let span = SchedulingRun.span(task)
        let lastAsLong = zip(assignments, clocks).allSatisfy { assignment, clock in
            assignment.isFlat && assignment.overtimeWork == 0 && assignment.finish > assignment.start
                && abs(clock.workingMinutes(from: assignment.start, to: assignment.finish) - span) <= 1
        }
        return lastAsLong ? nil : out
    }
}
