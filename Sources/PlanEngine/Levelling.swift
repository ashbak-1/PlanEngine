// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// How Project's Resource Leveling dialog is set (SPEC 7.1).
public struct LevelingOptions: Hashable, Sendable {
    /// Which of the tasks that want the same time goes first.
    public enum Order: Hashable, Sendable {
        /// The task higher up the list, whatever its priority (V-011).
        case idOnly
        /// Links, dates and slack before priority (V-003).
        case standard
        /// Priority, then as `standard`.
        case priorityStandard
    }

    public var order: Order
    /// Never delay a task past its total slack, so the plan's finish holds.
    public var onlyWithinSlack: Bool
    /// Delay one assignment of a task without its others (V-002, V-004 to V-006, V-009).
    public var individualAssignments: Bool
    /// Stop a task where someone is needed elsewhere and go on with it later, rather than delay
    /// all of it (PL-12). Not used when individual assignments are levelled.
    public var splitsTasks: Bool
    /// The UIDs of the people to level, or nil for everyone. The work of the others doesn't count, and a task moves only
    /// for these, though everyone on it moves with it.
    public var people: Set<Int>?
    /// Move manually scheduled tasks as well.
    public var movesManualTasks: Bool
    /// Start by clearing the levelling delays there are on the tasks of the people to level, and the stops levelling
    /// made. Without this a task that moves gets its new delay on top of the one it has.
    public var clearsDelays: Bool
    /// Stop a fixed duration under way where what is left of it moves, so that clearing levelling can take that back.
    /// Project lets the duration take in the wait instead, and it stays that long.
    public var stopsFixedDurations: Bool
    /// The first and the last moment to level, or nil for the start and the end of the plan. For whole days, as Project's dialog
    /// takes them, use the plan's default start time on the first day and its default finish time on the last.
    public var from: WallTime?
    public var to: WallTime?

    public init(order: Order = .priorityStandard, onlyWithinSlack: Bool = false, individualAssignments: Bool = false, splitsTasks: Bool = false,
                people: Set<Int>? = nil, movesManualTasks: Bool = true, clearsDelays: Bool = true, stopsFixedDurations: Bool = false,
                from: WallTime? = nil, to: WallTime? = nil) {
        self.order = order
        self.onlyWithinSlack = onlyWithinSlack
        self.individualAssignments = individualAssignments
        self.splitsTasks = splitsTasks
        self.people = people
        self.movesManualTasks = movesManualTasks
        self.clearsDelays = clearsDelays
        self.stopsFixedDurations = stopsFixedDurations
        self.from = from
        self.to = to
    }

    /// The first and the last day levelling looks at. An end at midnight leaves out the day it begins.
    var firstDay: Int { from?.dayIndex ?? .min }
    var lastDay: Int { to?.adding(minutes: -1).dayIndex ?? .max }

    /// Whether a moment is in the dates to level.
    func covers(_ moment: WallTime) -> Bool { from.map { moment >= $0 } ?? true && to.map { moment < $0 } ?? true }

    /// Whether the plan is levelled for a resource: a person asked for, whose *Can Level* is on.
    func levels(_ resource: Resource) -> Bool {
        resource.type == .work && people.map { $0.contains(resource.uid) } ?? true && resource.passThrough.value("CanLevel") != "0"
    }

    /// Whether levelling may stop a task part way: its *Leveling Can Split* is on.
    func splits(_ task: PlanTask) -> Bool {
        splitsTasks && task.passThrough.value("LevelingCanSplit") != "0"
    }
}

/// What levelling did (SPEC 7.1).
public struct LevelingReport: Hashable, Sendable {
    /// UIDs of the tasks that were delayed, in the order they were placed.
    public var delayedTasks: [Int]
    /// Tasks levelling could not fix by delaying them, with the reason.
    public var unresolved: [String]

    public var summary: String {
        var parts: [String] = []
        switch delayedTasks.count {
        case 0: parts.append("No tasks needed to move.")
        case 1: parts.append("1 task was delayed.")
        default: parts.append("\(delayedTasks.count) tasks were delayed.")
        }
        parts.append(contentsOf: unresolved)
        return parts.joined(separator: "\n")
    }
}

extension Project {
    /// Takes levelling out of the plan, or out of the tasks with these UIDs, and reschedules: their levelling delays go
    /// back to 0, and the stops levelling made go. Stops made by hand stay, and so do those that work has already got past.
    /// - Parameter reschedules: Off when the dates are worked out later, with other changes.
    public mutating func clearLeveling(of uids: Set<Int>? = nil, reschedules: Bool = true) {
        clearLevelingDelays { uids?.contains($0) ?? true }
        if reschedules { reschedule() }
    }

    /// Delays tasks so no work resource has more work on a day than it can do (SPEC 7.1).
    @discardableResult
    public mutating func levelResources(_ options: LevelingOptions = LevelingOptions()) -> LevelingReport {
        if options.clearsDelays { clearLevelingDelays(for: options) } else { keepRests() }
        let first = Scheduler.scheduled(&self)
        guard scheduleFromStart else {
            guard !options.individualAssignments else {
                return LevelingReport(delayedTasks: [], unresolved: ["Levelling individual assignments is not supported in a plan scheduled from its finish date."])
            }
            var run = FinishLevellingRun(project: self, options: options)
            run.run()
            run.apply(to: &self)
            Scheduler.schedule(&self, justStarted: nil, isLevelled: true)
            return run.report
        }
        guard options.individualAssignments else {
            // The passes just made serve levelling too, unless rescheduling changed what they started
            // from: the work left on a task under way, or a manually scheduled task's finish.
            let isPlain = tasks.allSatisfy { !$0.isManual && $0.actualStart == nil }
            var run = isPlain ? LevellingRun(project: self, schedule: first, options: options) : LevellingRun(project: self, options: options)
            run.run()
            let result = run.finish()
            result.apply(to: &self)
            Scheduler.schedule(&self, justStarted: nil, isLevelled: true)
            if !options.stopsFixedDurations { takeWaitsIntoDurations() }
            return result.report
        }
        var run = AssignmentLevellingRun(project: self, options: options)
        run.run()
        for index in tasks.indices { tasks[index].levelingDelay = run.schedule.delays[index] }
        for (row, wait) in run.waits { assignments[row].levelingDelay = wait }
        Scheduler.schedule(&self, justStarted: nil, isLevelled: true)
        return run.report
    }
}

/// Levelling whole tasks (SPEC 7.1): the plan is gone through day by day, and on each day person by
/// person. Where someone has more work than the day holds, that day is worked out as a whole: who has
/// to leave a moment at which there is too much to do, and where they go on (`LevellingDay`).
///
/// Moving a task only marks what follows it as stale. A stale task gets its new dates when a day
/// it could be at work on is looked at, so each is worked out about once, not once for every move
/// before it.
struct LevellingRun: ~Copyable {
    private(set) var schedule: SchedulingRun
    private var report = LevelingReport(delayedTasks: [], unresolved: [])

    let project: Project
    let options: LevelingOptions
    /// Work resources in the order of the resource sheet, as indexes.
    private let people: [Int]
    /// What puts one of two tasks that want the same time first, apart from where they stand.
    private(set) var ranks: [Rank] = []
    /// The tasks each has as its own predecessors, and whether it is one itself: links of its summary tasks don't count.
    private(set) var predecessors: [[Int]]
    private(set) var isFollowed: [Bool]
    /// Assignment rows of people, by task and by person.
    private(set) var rowsOf: [[Int]]
    private var rowsOfPerson: [[Int]]
    private(set) var taskOf: [Int]

    /// Tasks levelling leaves where they are, and those of them whatever rank they have holds against the others.
    private(set) var fixed: [Bool]
    private var alwaysCounts: [Bool]
    /// Tasks whose date holds their start, but which can be stopped later on (PL-45).
    private(set) var onlyStops: [Bool]
    /// Whether an assignment is scheduled on its person's calendar, and whether its work is set.
    private var scheduled: [Bool]
    private var keepsWork: [Bool]
    private(set) var bookings: [Booking?]
    /// Each assignment's working time, with the stops its task had before levelling.
    private(set) var lengths: [Int]
    private var firstGaps: [Int]

    /// What each node of the order graph waits for, and whether one of those has moved since.
    private var sources: [[Int]]
    private var stale: [Bool]
    /// Each person's assignments still to come, by the first day they could be on, and those
    /// that had begun by the day being looked at.
    private var coming: [DayQueue]
    private var begun: [[Int]]
    /// The people whose day needs no more looking at, until something on it changes.
    private var settled: [Bool]
    private var today = Int.min

    /// The days a task was found unable to leave.
    struct Stay: Hashable { var task, person, day: Int }
    var stays = Set<Stay>()
    /// Those of them that were tried once more after others had moved.
    var retried = Set<Stay>()
    /// People already reported as having a day levelling cannot fix.
    private var overloaded = Set<Int>()
    /// Tasks that may be stopped part way.
    private let canSplit: [Bool]
    /// How often each task has moved; a plan that cannot be levelled stops there.
    private(set) var moves: [Int]
    /// The tasks that have moved, in the order they first did.
    private var delayed: [Int] = []
    /// Manually scheduled tasks to move off a day off when that day comes: that is no move by levelling (PL-91, H-642).
    private var daysOff: [Int: [(task: Int, isStart: Bool)]] = [:]
    private(set) var leftDayOff = Set<Int>()

    /// What a move changed, to take it back.
    struct Undo { var task: Int, facts: TaskFacts, clock: TaskClock, delay: PlanDuration, had: [Booking?], beside: [Int] }
    var undos: [Undo] = []
    /// The day being worked out, and where each task is on it, or -1.
    var look = LevellingDay()
    var places: [Int]
    /// How each person's day was left when it was last worked out.
    var left: [Int: (day: Int, work: [Int: Double])] = [:]
    /// Where one went on within the day being worked out, by task.
    var placed: [Int: (day: Int, at: WallTime)] = [:]

    init(project: Project, options: LevelingOptions) {
        var schedule = SchedulingRun(project: project)
        schedule.run()
        self.init(project: project, schedule: schedule, options: options)
    }

    /// Goes on from a schedule already worked out for the plan.
    init(project: Project, schedule first: consuming SchedulingRun, options: LevelingOptions) {
        self.project = project
        self.options = options
        schedule = first
        schedule.keepsGrowth = true
        let count = schedule.count
        people = project.resources.indices.filter { options.levels(project.resources[$0]) }
            .sorted { project.resources[$0].uid < project.resources[$1].uid }
        rowsOf = Array(repeating: [], count: count)
        rowsOfPerson = Array(repeating: [], count: project.resources.count)
        taskOf = Array(repeating: 0, count: project.assignments.count)
        fixed = Array(repeating: false, count: count)
        alwaysCounts = Array(repeating: false, count: count)
        onlyStops = Array(repeating: false, count: count)
        scheduled = Array(repeating: false, count: project.assignments.count)
        keepsWork = Array(repeating: false, count: project.assignments.count)
        bookings = Array(repeating: nil, count: project.assignments.count)
        lengths = Array(repeating: 0, count: project.assignments.count)
        firstGaps = Array(repeating: 0, count: count)
        sources = Array(repeating: [], count: count * 2)
        stale = Array(repeating: false, count: count * 2)
        coming = Array(repeating: DayQueue(), count: project.resources.count)
        settled = Array(repeating: false, count: project.resources.count)
        begun = Array(repeating: [], count: project.resources.count)
        moves = Array(repeating: 0, count: count)
        places = Array(repeating: -1, count: count)
        predecessors = Array(repeating: [], count: count)
        isFollowed = Array(repeating: false, count: count)
        let canSplit = options.splitsTasks ? project.tasks.prefix(count).map { options.splits($0) } : Array(repeating: false, count: count)
        self.canSplit = canSplit
        let index = Dictionary(project.tasks.prefix(count).enumerated().map { ($1.uid, $0) }, uniquingKeysWith: { first, _ in first })
        for (task, item) in project.tasks.prefix(count).enumerated() where item.isActive {
            predecessors[task] = item.predecessors.compactMap { index[$0.predecessorUID] }
            for before in predecessors[task] { isFollowed[before] = true }
        }
        for (node, followers) in schedule.followers.enumerated() {
            for next in followers { sources[next].append(node) }
        }
        for task in 0..<count where !schedule.isSummary[task] && !schedule.isInactive[task] {
            let item = project.tasks[task]
            firstGaps[task] = SchedulingRun.span(item) - item.duration.minutes
            let must = item.constraint.kind == .mustStartOn || item.constraint.kind == .mustFinishOn, isLate = item.constraint.kind == .asLateAsPossible
            fixed[task] = item.isFinished || item.priority >= 1000 || item.duration.isElapsed || item.duration.minutes == 0
                || project.honorConstraints && must || isLate || item.isManual && !options.movesManualTasks
            if fixed[task], canSplit[task], item.constraint.kind == .mustStartOn, !item.isFinished, item.priority < 1000, !item.duration.isElapsed, item.duration.minutes > 0,
               !item.isManual || options.movesManualTasks {
                fixed[task] = false
                onlyStops[task] = true
            }
            // Within its slack, what is under way stays (PL-46 Ann, H-036 Task 12).
            if options.onlyWithinSlack, item.actualStart != nil { fixed[task] = true }
            alwaysCounts[task] = item.priority >= 1000 || isLate
            for row in schedule.assignmentsOf[task] {
                guard project.assignments[row].units > 0, let person = schedule.resourceOf[row], project.resources[person].type == .work else { continue }
                let booking = schedule.clocks.booking(project.assignments[row], of: item, others: schedule.assignmentsOf[task].map { project.assignments[$0] })
                scheduled[row] = schedule.clocks.isScheduled(project.assignments[row], of: item)
                keepsWork[row] = schedule.clocks.keepsWork(project.assignments[row], of: item)
                rowsOf[task].append(row)
                rowsOfPerson[person].append(row)
                taskOf[row] = task
                bookings[row] = booking
                lengths[row] = booking.finish > booking.start ? booking.clock.workingMinutes(from: booking.start, to: booking.finish) : 0
                let assignment = project.assignments[row]
                if item.isManual, assignment.isFlat, item.splits.isEmpty, !booking.clock.isWorkingDay(booking.start.dayIndex) {
                    // Its work on a day off is done on a working day once it has moved (PL-91 to PL-93).
                    lengths[row] = max(lengths[row], Int((Double(assignment.work) / assignment.units).rounded()))
                }
            }
        }
        for task in project.tasks.indices { ranks.append(rank(task)) }
    }

    // MARK: Going through the plan

    mutating func run() {
        for person in people {
            for row in rowsOfPerson[person] where lengths[row] > 0 { coming[person].insert(row, day: bookings[row]!.start.dayIndex) }
        }
        findDaysOff()
        if options.from != nil { today = options.firstDay - 1 }
        guard let first = nextDay(), first <= options.lastDay else { return }
        today = first
        while true {
            leaveDaysOff()
            if let again = levelDay() {
                if again < today { reopen(from: max(again, options.firstDay)) }
                continue
            }
            guard let next = nextDay(), next <= options.lastDay else { return }
            today = next
            for person in people { settled[person] = false }
        }
    }

    /// Looks at everyone's day. Returns the day to go on from when a task moved.
    private mutating func levelDay() -> Int? {
        for person in people where !settled[person] {
            if let again = level(person, today) { return again }
            settled[person] = true
        }
        return nil
    }

    /// The next day on which someone could be at work, or a task has to leave a day off.
    private func nextDay() -> Int? {
        var next = daysOff.keys.min()
        for person in people {
            if !begun[person].isEmpty { return today + 1 }
            if let first = coming[person].first?.day { next = min(next ?? first, first) }
        }
        return next.map { max($0, today + 1) }
    }

    /// Goes back to a day already looked at.
    private mutating func reopen(from day: Int) {
        today = day
        for person in people {
            coming[person] = DayQueue()
            begun[person] = []
            settled[person] = false
            for row in rowsOfPerson[person] where lengths[row] > 0 {
                let task = taskOf[row]
                coming[person].insert(row, day: stale[task] ? schedule.earlyStart[task].dayIndex : bookings[row]!.start.dayIndex)
            }
        }
    }

    /// The first day an assignment can be at work on. Exact when that is by `day`; one later than
    /// that only needs to be late enough, so what it follows is not worked out for it.
    private mutating func firstDay(_ row: Int, by day: Int) -> Int {
        let task = taskOf[row]
        if stale[task] {
            if followsStale(task) {
                placeLoosely(task)
                let start = schedule.earlyStart[task].dayIndex
                if start > day { return start }
            }
            bringUpToDate(task)
        }
        return bookings[row]!.start.dayIndex
    }

    /// The person's assignments that have begun by a day, up to date.
    private mutating func open(_ person: Int, upTo day: Int) {
        var index = 0
        while index < begun[person].count {
            let row = begun[person][index]
            let start = firstDay(row, by: day)
            if start > day {
                begun[person].swapAt(index, begun[person].count - 1)
                begun[person].removeLast()
                coming[person].insert(row, day: start)
            } else {
                index += 1
            }
        }
        while let first = coming[person].first, first.day <= day {
            coming[person].removeFirst()
            let start = firstDay(first.row, by: day)
            if start <= day { begun[person].append(first.row) } else { coming[person].insert(first.row, day: start) }
        }
    }

    /// The person's assignments at work on a day, as things stand. With `isAll` also those that were over
    /// by that day, as a move on an earlier day can have brought one back to it.
    mutating func atWork(_ person: Int, _ day: Int, isAll: Bool = false) -> [Int] {
        open(person, upTo: day)
        begun[person].removeAll { bookings[$0]!.finish <= WallTime(day: day) }
        var rows = begun[person]
        if isAll {
            rows = []
            for row in rowsOfPerson[person] where lengths[row] > 0 && firstDay(row, by: day) <= day { rows.append(row) }
        }
        return rows.filter { bookings[$0]!.work(onDay: day) > 0.01 }
    }

    /// Looks at one person's day. Returns the day to go on from when a task moved.
    private mutating func level(_ person: Int, _ day: Int) -> Int? {
        let on = atWork(person, day)
        guard !on.isEmpty else { return nil }
        let units = project.resources[person].availability.isEmpty ? project.resources[person].maxUnits : project.resources[person].availableUnits(at: WallTime(day: day))
        let work = on.reduce(0.0) { $0 + bookings[$1]!.work(onDay: day) }
        guard work > units * Double(schedule.clocks.calendar(project.resources[person].calendarUID).minutes(onDay: day)) + 0.5 else { return nil }
        // Nothing has changed since the day was worked out: it stays as it was left.
        if let left = left[person], left.day == day, left.work.count == on.count,
           on.allSatisfy({ row in left.work[row].map { abs($0 - bookings[row]!.work(onDay: day)) < 0.5 } ?? false }) { return nil }
        let moved = options.splitsTasks ? workOutDayStopping(person, day, on: on, units: units) : workOutDay(person, day, on: on, units: units)
        if moved == nil, overloaded.insert(person).inserted {
            report.unresolved.append("\(project.resources[person].name) has more work on \(WallTime(day: day).iso8601.prefix(10)) than the day holds, and no task that can move away.")
        }
        return moved.map { min(day, $0) }
    }

    /// Every move takes a task past another's work, so a plan that can be levelled needs far fewer.
    func mostMoves(_ person: Int) -> Int { 50 + 2 * rowsOfPerson[person].count }

    // MARK: Days off

    /// Finds the manually scheduled tasks that start on a day off of someone on them, or finish on one.
    private mutating func findDaysOff() {
        for task in 0..<schedule.count where !rowsOf[task].isEmpty {
            let item = project.tasks[task], start = schedule.earlyStart[task]
            guard item.isManual, item.actualStart == nil, !fixed[task] else { continue }
            if rowsOf[task].contains(where: { !calendar($0).isWorkingDay(start.dayIndex) }) {
                daysOff[start.dayIndex, default: []].append((task, true))
            } else if item.finish.dayIndex > item.start.dayIndex, item.splits.isEmpty {
                // The day it finishes on counts as worked too, whoever is off.
                let last = item.finish.minuteOfDay == 0 ? item.finish.dayIndex - 1 : item.finish.dayIndex
                let isOver = rowsOf[task].contains { row in
                    let calendar = calendar(row), assignment = project.assignments[row]
                    return !calendar.isWorkingDay(last) && assignment.isFlat
                        && Double(assignment.work) > assignment.units * Double(calendar.workingMinutes(from: item.start, to: item.finish)) + 0.5
                }
                if isOver { daysOff[last, default: []].append((task, false)) }
            }
        }
        if options.from != nil { daysOff = daysOff.filter { $0.key >= options.firstDay } }
    }

    /// Those tasks leave the day off when that day comes, for the next day on which all their people work (H-002 Task 9, H-009 Task 11).
    private mutating func leaveDaysOff() {
        for day in daysOff.keys.sorted() where day <= today {
            for (task, isStart) in daysOff.removeValue(forKey: day)! where moves[task] == 0 {
                let start = schedule.earlyStart[task]
                let next = nextSharedDay(task, from: isStart ? start : WallTime(day: today + 1))
                _ = place(task, rowsOf[task][0], Move(from: start, to: next, splits: false), beside: [], today)
                if isStart { leftDayOff.insert(task) }
            }
        }
    }

    /// The first moment from `start` on at which someone on a task can work, on a day none of its people is off.
    private func nextSharedDay(_ task: Int, from start: WallTime) -> WallTime {
        let calendars = rowsOf[task].map { calendar($0) }
        var start = start
        for _ in 0..<100 {
            guard let off = calendars.first(where: { !$0.isWorkingDay(start.dayIndex) }) else { break }
            start = off.nextWorkingStart(start)
        }
        return start.minuteOfDay > 0 ? start : calendars.map { $0.nextWorkingStart(start) }.min() ?? start
    }

    private func calendar(_ row: Int) -> WorkingTime { schedule.clocks.calendar(project.resources[schedule.resourceOf[row]!].calendarUID) }

    // MARK: Moving a task

    /// Work that would go on at `from` goes on at `to`; with `splits` what comes before stays.
    struct Move { var from: WallTime, to: WallTime, splits: Bool }

    /// Whether levelling may stop a task part way. A fixed duration is never split (H-046 Task 27, H-057 Task 19).
    func splits(_ task: Int) -> Bool { canSplit[task] && !schedule.facts[task].isFixedDuration }

    /// Where the done part of a task under way ends, or with `next` where work can go on from there.
    func doneEnd(_ task: Int, next: Bool = false) -> WallTime? {
        guard let actual = schedule.facts[task].actualStart, let row = rowsOf[task].first else { return nil }
        let clock = schedule.taskClock[task], own = pace(row)
        if let underWay = clock.underWay {
            let end = clock.progress(from: actual, done: underWay.done)
            return next ? clock.base.nextWorkingStart(end) : end
        }
        let end = own.addWorking(own.nextWorkingStart(actual), schedule.reached(task, own: true))
        return next ? own.nextWorkingStart(end) : end
    }

    /// Where what is left of a task under way starts.
    func restStart(_ task: Int) -> WallTime? {
        guard let actual = schedule.facts[task].actualStart, let row = rowsOf[task].first else { return nil }
        let clock = schedule.taskClock[task]
        if let underWay = clock.underWay { return clock.resume(after: clock.progress(from: actual, done: underWay.done), stop: underWay.stop) }
        let own = pace(row), rest = own.nextWorkingStart(own.addWorking(own.nextWorkingStart(actual), schedule.reached(task)))
        return max(rest, schedule.goesOn[task].map(own.nextWorkingStart) ?? rest)
    }

    /// The time a task's stops are counted in: a manually scheduled task's own, not its person's.
    private func pace(_ row: Int) -> WorkingTime {
        let task = taskOf[row]
        return schedule.facts[task].isManual ? schedule.taskClock[task].parts[0] : bookings[row]!.clock
    }

    /// Moves a task, unless that breaks a rule. Returns the first day anything can have moved from.
    mutating func place(_ task: Int, _ row: Int, _ wanted: Move, beside: [Int], _ day: Int) -> Int? {
        let item = project.tasks[task]
        let undo = Undo(task: task, facts: schedule.facts[task], clock: schedule.taskClock[task], delay: schedule.delays[task],
                        had: rowsOf[task].map { bookings[$0] }, beside: beside)
        let start = schedule.earlyStart[task], finish = schedule.earlyFinish[task], booking = bookings[row]!
        var held = false, move = wanted
        if options.onlyWithinSlack, !move.splits {
            // As far as its slack goes, though the clash stays (PL-46 Dee).
            move.to = min(move.to, undo.clock.base.nextWorkingStart(item.totalSlack > 0 ? item.lateStart : item.start))
            guard move.to > max(start, wanted.from) else { return nil }
        }
        if let actual = item.actualStart, !move.splits {
            moveRest(of: task, from: actual, to: move.to, pace: pace(row))
        } else if move.splits {
            guard stop(task, row, from: move.from, to: move.to) else { return nil }
        } else {
            let first = item.isManual ? item.start : schedule.delayBase[task], delay = undo.delay
            var minutes = move.to.minutes - first.minutes + (item.isManual ? item.levelingDelay.minutes : 0)
            // A fixed duration whose first person starts later than the task counts its first delay from its own start,
            // but has it from when that person starts.
            if !item.isManual, delay.minutes == 0, start < first, start == item.start { minutes += first.minutes - start.minutes }
            if schedule.isHeldByDate(task), delay.minutes > 0, start.minutes < first.minutes + delay.minutes {
                // Its date holds it, but each day it clashes on still adds to its delay (PL-22 Task 6, H-015 Task 9).
                minutes = delay.minutes + move.to.minutes - move.from.minutes
                held = true
            }
            schedule.delays[task] = PlanDuration(minutes: minutes, unit: .days, isElapsed: true)
            if item.isManual { schedule.facts[task].manualStart = move.to; schedule.facts[task].manualFinish = nil }
        }
        schedule.place(task)
        for row in rowsOf[task] { book(row) }
        unsettle(task)
        var from = day
        if held {
            stays.insert(Stay(task: task, person: schedule.resourceOf[row]!, day: day))
        } else {
            // The one who has too much to do has to get something out of it (H-003 Task 27).
            let hasMoved = schedule.earlyStart[task] >= start && (bookings[row]!.start, bookings[row]!.finish) != (booking.start, booking.finish)
            let isAllowed = hasMoved && !breaksDate(task, undo.delay) && (!options.onlyWithinSlack || isWithinSlack(task, from: start, to: finish))
            let taken = isAllowed ? takesAlong(task, row, to: move.to, beside: beside, day) : nil
            if let taken { from = min(from, taken.from) }
            guard let taken, !taken.isTooMuch else {
                restore(undo)
                return nil
            }
        }
        undos.append(undo)
        if moves[task] == 0 { delayed.append(task) }
        moves[task] += 1
        return from
    }

    /// What is left of a task under way goes on later: it stops where its progress has got to.
    private mutating func moveRest(of task: Int, from actual: WallTime, to: WallTime, pace: WorkingTime) {
        let done = schedule.done(task), clock = schedule.taskClock[task], splits = schedule.splits(of: task)
        var gap: Int
        if let underWay = clock.underWay {
            let reached = clock.progress(from: actual, done: underWay.done)
            gap = ClockFactory.working(clock.parts.map { ($0, reached, to) }, from: reached, to: to)
        } else {
            let before = splits.reduce(0) { $0 + ($1.offset < done ? $1.length : 0) }
            gap = pace.workingMinutes(from: pace.addWorking(pace.nextWorkingStart(actual), done + before), to: to)
        }
        gap = max(0, gap)
        schedule.setSplits((splits.filter { $0.offset != done } + (gap > 0 ? [TaskSplit(offset: done, length: gap)] : [])).sorted { $0.offset < $1.offset },
                           stop: gap, of: task)
        schedule.facts[task].manualFinish = nil
    }

    /// Stops a task between two moments. Returns whether that is any working time.
    private mutating func stop(_ task: Int, _ row: Int, from: WallTime, to: WallTime) -> Bool {
        let clock = schedule.taskClock[task], clocks = clock.splitClocks, splits = schedule.splits(of: task), booking = bookings[row]!
        // People who stop at different points of their own work: counted from the task's start, in the time in which anyone on it works.
        let isShared = clock.stopsApart || clock.underWay != nil, pace = pace(row)
        let gap = isShared ? ClockFactory.minutes(from: from, to: to, on: clocks) : pace.workingMinutes(from: from, to: to)
        guard gap > 0 else { return false }
        var offset: Int
        if isShared {
            let passed = ClockFactory.minutes(from: schedule.earlyStart[task], to: from, on: clocks)
            var shift = 0
            offset = passed
            for split in splits.sorted(by: { $0.offset < $1.offset }) where split.length > 0 {
                offset -= max(0, min(split.offset + shift + split.length, passed) - min(split.offset + shift, passed))
                shift += split.length
            }
        } else {
            offset = WorkProfile(clock: booking.clock, start: booking.start, finish: booking.finish, shape: project.assignments[row].shape, splits: splits).position(from)
        }
        var more = splits
        if let index = more.firstIndex(where: { $0.offset == offset }) { more[index].length += gap } else { more.append(TaskSplit(offset: offset, length: gap)) }
        schedule.setSplits(more.sorted { $0.offset < $1.offset }, stop: nil, of: task)
        schedule.facts[task].manualFinish = nil
        return true
    }

    /// Whether moving a task takes along one of the day it should give way to (H-026 Task 35, PL-14), and the first day anything can have moved from.
    /// It may as long as the other then still starts first, and is not at work where the task lands unless it stays on the day
    /// (H-174 Tasks 20 and 32, H-235, H-300); what is left of one under way may not move at all.
    private mutating func takesAlong(_ task: Int, _ row: Int, to: WallTime, beside: [Int], _ day: Int) -> (isTooMuch: Bool, from: Int) {
        let from = markFollowers(of: task), start = schedule.earlyStart[task]
        var isTooMuch = false, others: [(task: Int, was: WallTime)] = []
        // Only what is still to be worked out again can have moved.
        for row in beside where taskOf[row] != task && stale[taskOf[row]] { others.append((taskOf[row], restStart(taskOf[row]) ?? schedule.earlyStart[taskOf[row]])) }
        for (other, was) in others {
            // One that had to leave too, or is under way, only counts as the task's own follower, not through others (H-1793 Task 2, H-1905 Task 2).
            let isNext = predecessors[other].contains(task)
            guard isNext || schedule.facts[other].actualStart == nil, alwaysCounts[other] || isNext && hasTurned(other) || goesFirst(other, task, onDay: day) else { continue }
            bringUpToDate(other)
            let now = restStart(other) ?? schedule.earlyStart[other]
            guard now > was else { continue }
            let isMet = rowsOf[other].contains { rival in
                schedule.resourceOf[rival] == schedule.resourceOf[row] && bookings[rival]!.parts(onDay: to.dayIndex).contains { $0.from <= to && $0.to > to }
            }
            if now >= start || isMet && now.dayIndex > day || schedule.facts[other].actualStart != nil { isTooMuch = true }
        }
        return (isTooMuch, from)
    }

    /// Takes back a move that was made.
    mutating func putBack(_ undo: Undo) {
        moves[undo.task] -= 1
        restore(undo)
    }

    private mutating func restore(_ undo: Undo) {
        let task = undo.task
        schedule.facts[task] = undo.facts
        schedule.taskClock[task] = undo.clock
        schedule.delays[task] = undo.delay
        schedule.place(task)
        for (row, booking) in zip(rowsOf[task], undo.had) { bookings[row] = booking }
        _ = markFollowers(of: task)
        for row in undo.beside { bringUpToDate(taskOf[row]) }
    }

    /// Where dates win, a task does not take a first step past the start it may not pass (PL-11, PL-22).
    private func breaksDate(_ task: Int, _ delay: PlanDuration) -> Bool {
        let limit = project.tasks[task].constraint
        guard project.honorConstraints, limit.kind == .startNoLaterThan, delay.minutes == 0, let date = limit.date, let first = schedule.shownEarlyStart[task] else { return false }
        return first.adding(minutes: schedule.delays[task].minutes) > date
    }

    /// Whether a move leaves a task that has slack left no later than its late dates before levelling (H-257, H-238, H-186).
    private func isWithinSlack(_ task: Int, from start: WallTime, to finish: WallTime) -> Bool {
        let item = project.tasks[task], clock = schedule.taskClock[task].base
        let used = max(clock.workingMinutes(from: item.start, to: max(item.start, start)), clock.workingMinutes(from: item.finish, to: max(item.finish, finish)))
        return item.totalSlack > used && schedule.earlyFinish[task] >= finish
            && schedule.earlyFinish[task] <= clock.nextWorkingStart(item.lateFinish)
            && schedule.earlyStart[task] <= schedule.normalizedStart(of: task, item.lateStart)
    }

    /// Marks everything after a task as stale. Returns the first day any of it was on.
    private mutating func markFollowers(of task: Int) -> Int {
        var first = Int.max
        var queue = [task]
        while let node = queue.popLast() {
            for next in schedule.followers[node] where !stale[next] {
                stale[next] = true
                queue.append(next)
                guard next < schedule.count, !rowsOf[next].isEmpty else { continue }
                let day = schedule.earlyStart[next].dayIndex
                first = min(first, day)
                if day <= today { unsettle(next) }
            }
        }
        return first
    }

    private mutating func unsettle(_ task: Int) {
        for row in rowsOf[task] { settled[schedule.resourceOf[row]!] = false }
    }

    private func followsStale(_ node: Int) -> Bool {
        for source in sources[node] where stale[source] { return true }
        return false
    }

    /// Gives a stale task the dates it has by those of what it follows as they stand. As nothing
    /// moves back, it cannot start before them.
    private mutating func placeLoosely(_ node: Int) {
        for source in sources[node] where stale[source] && (source >= schedule.count || schedule.isSummary[source]) { placeLoosely(source) }
        schedule.place(node)
    }

    /// Works out a stale task's dates again, after those of everything it follows.
    mutating func bringUpToDate(_ task: Int) {
        guard stale[task] else { return }
        var stack = [task]
        while let node = stack.last {
            let height = stack.count
            if stale[node] && height <= stale.count {
                for source in sources[node] where stale[source] { stack.append(source) }
                if stack.count > height { continue }
            }
            stack.removeLast()
            guard stale[node] else { continue }
            stale[node] = false
            schedule.place(node)
            if node < schedule.count { for row in rowsOf[node] { book(row) } }
        }
    }

    /// Works out when an assignment works from its task's dates.
    private mutating func book(_ row: Int) {
        let task = taskOf[row]
        let isFixedDuration = schedule.facts[task].isFixedDuration
        var booking = bookings[row]!
        let start = schedule.earlyStart[task], clock = booking.clock, times = schedule.taskClock[task]
        var splits = schedule.splits(of: task)
        if scheduled[row], let placed = times.placed(from: start) {
            let own = placed.assignments[part(of: row)]
            booking.start = own.start
            booking.finish = own.finish
            if let underWay = times.underWay {
                // Each person stops for their own time in the stop, which their calendars make different (H-082 Task 13).
                let resume = times.resume(after: times.progress(from: start, done: underWay.done), stop: underWay.stop)
                splits = [TaskSplit(offset: own.done, length: max(0, clock.workingMinutes(from: own.start, to: resume) - own.done))]
            }
        } else if scheduled[row], !times.contours.isEmpty {
            // Someone who starts later than the task, or works other hours, stops when the task does.
            let part = part(of: row)
            (booking.start, booking.finish) = times.stopped(part, from: start)
            booking.profile = WorkProfile(clock: clock, start: booking.start, finish: booking.finish, shape: project.assignments[row].shape,
                                          stops: times.stops(part, from: start))
            bookings[row] = booking
            return
        } else {
            let gaps = schedule.span(task) - schedule.minutes(task) - (isFixedDuration ? 0 : firstGaps[task])
            booking.start = clock.nextWorkingStart(start)
            let delay = project.assignments[row].delay
            if scheduled[row] && delay > 0 { booking.start = clock.nextWorkingStart(clock.addWorking(booking.start, delay)) }
            booking.finish = clock.addWorking(booking.start, lengths[row] + gaps)
            if isFixedDuration {
                let end = clock.previousWorkingEnd(schedule.earlyFinish[task])
                booking.finish = max(booking.start, keepsWork[row] ? min(end, booking.finish) : end)
                if let next = schedule.goesOn[task], let reached = doneEnd(task), reached > booking.start {
                    // Nobody is on it while what is left waits for its links (H-604 Task 10).
                    splits = [TaskSplit(offset: clock.workingMinutes(from: booking.start, to: reached), length: clock.workingMinutes(from: reached, to: next))]
                }
            }
        }
        booking.profile = project.assignments[row].isFlat && splits.isEmpty ? nil
            : WorkProfile(clock: clock, start: booking.start, finish: booking.finish, shape: project.assignments[row].shape, splits: splits)
        bookings[row] = booking
    }

    /// Where an assignment stands among those its task's clock is made of.
    private func part(of row: Int) -> Int { schedule.assignmentsOf[taskOf[row]].filter { scheduled[$0] }.firstIndex(of: row)! }

    // MARK: Result

    /// What the moved tasks get. Apart from the run, which would keep a second copy of the plan alive.
    struct Result {
        fileprivate var moved: [(task: Int, delay: PlanDuration, splits: [TaskSplit], manualStart: WallTime?, manualFinish: WallTime?)]
        /// Fixed durations that grew with their longest assignment.
        fileprivate var grown: [(task: Int, minutes: Int)]
        let report: LevelingReport

        /// Gives the plan the delays, stops and new dates; it still needs rescheduling.
        func apply(to project: inout Project) {
            for (task, minutes) in grown { project.tasks[task].duration.minutes = minutes }
            for (task, delay, splits, start, finish) in moved {
                project.tasks[task].levelingDelay = delay
                project.tasks[task].setLevelledStops(splits)
                guard project.tasks[task].isManual else { continue }
                project.tasks[task].manualStart = start
                project.tasks[task].manualFinish = finish
            }
        }
    }

    consuming func finish() -> Result {
        var seen = Set<Int>()
        report.delayedTasks = delayed.filter { moves[$0] > 0 && seen.insert($0).inserted }.map { project.tasks[$0].uid }
        return Result(moved: moves.indices.filter { moves[$0] > 0 }.map {
            ($0, schedule.delays[$0], schedule.facts[$0].splits, schedule.facts[$0].manualStart, schedule.facts[$0].manualFinish)
        }, grown: moves.indices.filter { schedule.facts[$0].duration != project.tasks[$0].duration }.map { ($0, schedule.minutes($0)) }, report: report)
    }
}

extension SchedulingRun {
    /// Levelling: gives a task other stops. `stop` is the one where a task under way has got to.
    mutating func setSplits(_ splits: [TaskSplit], stop: Int?, of task: Int) {
        facts[task].splits = splits
        let length = minutes(task)
        // One that is stopped again after what is done of it goes by its people's own stops from then on.
        if let done = taskClock[task].underWay?.done, splits.contains(where: { $0.length > 0 && $0.offset > done + 1 }) { taskClock[task].underWay = nil }
        let isApart = taskClock[task].stopsApart
        facts[task].span = length + splits.reduce(0) { $0 + ($1.offset < length || isApart ? $1.length : 0) }
        stretched[task] = 0
        goesOn[task] = nil
        stops[task] = nil
        taskClock[task].gaps = facts[task].span - length
        taskClock[task].setStops(splits, from: earlyStart[task])
        if let stop { taskClock[task].underWay?.stop = stop }
    }

    /// Whether a task has a latest date that wins over its links and its levelling delay.
    func isHeldByDate(_ task: Int) -> Bool {
        project.honorConstraints && (facts[task].constraint.kind == .startNoLaterThan || facts[task].constraint.kind == .finishNoLaterThan)
    }
}

extension Booking {
    /// The times at work on a day.
    func parts(onDay day: Int) -> [(from: WallTime, to: WallTime)] {
        clock.schedule(onDay: day).intervals.compactMap { interval in
            var from = max(start, WallTime(day: day, minuteOfDay: interval.start)), to = min(finish, WallTime(day: day, minuteOfDay: interval.end))
            guard to > from else { return nil }
            if let profile, !profile.gaps.isEmpty {
                guard profile.position(to) > profile.position(from) else { return nil }
                from = profile.nextWork(from)
                to = profile.lastWork(before: to)
            }
            return (from, to)
        }
    }

    /// Work between two moments, in minutes.
    func work(from: WallTime, to: WallTime) -> Double {
        let low = max(start, from), high = min(finish, to)
        guard high > low else { return 0 }
        guard let profile else { return units * Double(clock.workingMinutes(from: low, to: high)) }
        return units * profile.shape.average * Double(profile.length) * (profile.done(Double(profile.position(high))) - profile.done(Double(profile.position(low))))
    }
}

extension WorkProfile {
    /// The first moment from `t` on at which there is work, stops left out.
    func nextWork(_ t: WallTime) -> WallTime {
        var minutes = clock.workingMinutes(from: start, to: t)
        for gap in gaps where gap.from <= minutes && gap.to > minutes { minutes = gap.to }
        return max(t, clock.nextWorkingStart(clock.addWorking(start, minutes)))
    }

    /// The last moment up to `t` until which there is work.
    func lastWork(before t: WallTime) -> WallTime {
        var minutes = clock.workingMinutes(from: start, to: t)
        for gap in gaps.reversed() where gap.from < minutes && gap.to >= minutes { minutes = gap.from }
        return min(t, clock.addWorking(start, minutes))
    }
}

/// Assignment rows by day, the earliest first.
struct DayQueue {
    private var heap: [(day: Int, row: Int)] = []

    var first: (day: Int, row: Int)? { heap.first }

    mutating func insert(_ row: Int, day: Int) {
        heap.append((day, row))
        var at = heap.count - 1
        while at > 0, heap[(at - 1) / 2].day > heap[at].day {
            heap.swapAt(at, (at - 1) / 2)
            at = (at - 1) / 2
        }
    }

    mutating func removeFirst() {
        heap.swapAt(0, heap.count - 1)
        heap.removeLast()
        siftDown(0)
    }

    private mutating func siftDown(_ start: Int) {
        var at = start
        while true {
            var least = at
            for child in (2 * at + 1)...(2 * at + 2) where child < heap.count && heap[child].day < heap[least].day { least = child }
            if least == at { return }
            heap.swapAt(at, least)
            at = least
        }
    }
}
