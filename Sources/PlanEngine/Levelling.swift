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
    /// Start by clearing the levelling delays there are on the tasks of the people to level. Without this a task that
    /// moves gets its new delay on top of the one it has.
    public var clearsDelays: Bool

    public init(order: Order = .priorityStandard, onlyWithinSlack: Bool = false, individualAssignments: Bool = false, splitsTasks: Bool = false,
                people: Set<Int>? = nil, movesManualTasks: Bool = true, clearsDelays: Bool = true) {
        self.order = order
        self.onlyWithinSlack = onlyWithinSlack
        self.individualAssignments = individualAssignments
        self.splitsTasks = splitsTasks
        self.people = people
        self.movesManualTasks = movesManualTasks
        self.clearsDelays = clearsDelays
    }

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
    /// Sets every levelling delay back to 0 and reschedules.
    public mutating func clearLeveling() {
        clearLevelingDelays()
        reschedule()
    }

    /// Clears the delays of every task, or of those that have work for some of these people.
    private mutating func clearLevelingDelays(of people: Set<Int>? = nil) {
        let theirs = people.map { people in Set(assignments.lazy.filter { people.contains($0.resourceUID) }.map(\.taskUID)) }
        for index in tasks.indices where theirs.map({ $0.contains(tasks[index].uid) }) ?? true {
            // Levelling moved a manually scheduled task's own start.
            if tasks[index].isManual, tasks[index].levelingDelay.minutes > 0, let start = tasks[index].manualStart {
                tasks[index].manualStart = start.adding(minutes: -tasks[index].levelingDelay.minutes)
                tasks[index].manualFinish = tasks[index].manualFinish.map { $0.adding(minutes: -tasks[index].levelingDelay.minutes) }
            }
            tasks[index].levelingDelay = PlanDuration(minutes: 0, unit: .days, isElapsed: true)
        }
        for index in assignments.indices where theirs.map({ $0.contains(assignments[index].taskUID) }) ?? true { assignments[index].levelingDelay = 0 }
    }

    /// Delays tasks so no work resource has more work on a day than it can do (SPEC 7.1).
    @discardableResult
    public mutating func levelResources(_ options: LevelingOptions = LevelingOptions()) -> LevelingReport {
        if options.clearsDelays { clearLevelingDelays(of: options.people) }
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
/// person. Where someone has more work than the day holds, the task that ranks last moves on to
/// where there is room beside those that rank better, and the plan is looked at again from there.
/// A move is never taken back.
///
/// Moving a task only marks what follows it as stale. A stale task gets its new dates when a day
/// it could be at work on is looked at, so each is worked out about once, not once for every move
/// before it.
struct LevellingRun: ~Copyable {
    private(set) var schedule: SchedulingRun
    private(set) var report = LevelingReport(delayedTasks: [], unresolved: [])

    private let project: Project
    private let options: LevelingOptions
    /// Work resources in the order of the resource sheet, as indexes.
    private let people: [Int]
    /// What puts one of two tasks that want the same time first, apart from where they stand.
    private var keys: [Key] = []
    /// Whether anything follows a task.
    private var isFollowed: [Bool]
    /// Assignment rows of people, by task and by person.
    private var rowsOf: [[Int]]
    private var rowsOfPerson: [[Int]]
    private var taskOf: [Int]

    /// Tasks levelling leaves where they are, and those that count as rivals whatever their rank.
    private var fixed: [Bool]
    private var alwaysCounts: [Bool]
    /// Tasks whose date holds their start, but which can be stopped later on (PL-45).
    private var onlyStops: [Bool]
    /// Whether an assignment is scheduled on its person's calendar, and whether its work is set.
    private var scheduled: [Bool]
    private var keepsWork: [Bool]
    private var bookings: [Booking?]
    /// Each assignment's working time, with the stops its task had before levelling.
    private var lengths: [Int]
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
    private struct Stay: Hashable { var task, person, day: Int }
    private var stays = Set<Stay>()
    /// The day being looked at, the assignments it has no room for, and those of them that have had their turn to move.
    private var clash: (person: Int, day: Int, losers: Set<Int>, hadTurn: Set<Int>) = (-1, 0, [], [])
    /// People already reported as having a day levelling cannot fix.
    private var overloaded = Set<Int>()
    /// Tasks that may be stopped part way.
    private let canSplit: [Bool]
    /// How often each task has moved; a plan that cannot be levelled stops there.
    private var moves: [Int]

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
        let canSplit = options.splitsTasks ? project.tasks.prefix(count).map { options.splits($0) } : Array(repeating: false, count: count)
        self.canSplit = canSplit
        isFollowed = schedule.followers.prefix(count).map { !$0.isEmpty }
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
        keys = ranks()
    }

    // MARK: Who goes first

    /// `group` is compared first, the smaller goes first: priority, number of people, manual, under way.
    private struct Key { var group: (Int, Int), lateFinish: Int, firstStart: WallTime, lateStart: WallTime, priority: Int, isOnPlanTime: Bool }

    /// Minutes of working time since the plan's start, in the plan's own time.
    private func position(_ t: WallTime) -> Int {
        let time = schedule.clocks.projectTime, origin = project.startDate
        return t < origin ? -time.workingMinutes(from: t, to: origin) : time.workingMinutes(from: origin, to: t)
    }

    /// Works out what each task has for Project's order, but for what depends on the day and on moves.
    private func ranks() -> [Key] {
        let priorityFirst = options.order == .priorityStandard
        return project.tasks.indices.map { task in
            let item = project.tasks[task]
            // What is left of a task under way holds its place (PL-08, PL-18, PL-90).
            let underWay = item.actualStart != nil
            let kind = (item.isManual ? 0 : 2) + (underWay ? 0 : 1)
            var group = (priorityFirst ? -item.priority : 0, kind - 4 * rowsOf[task].count)
            if options.order == .idOnly {
                switch item.constraint.kind {
                case .startNoLaterThan, .finishNoLaterThan, .mustStartOn, .mustFinishOn: group = (0, 0)
                default: group = (1, 0)
                }
            }
            return Key(group: group, lateFinish: item.totalSlack + position(item.finish), firstStart: item.start, lateStart: item.lateStart, priority: item.priority,
                       isOnPlanTime: schedule.taskClock[task].base === schedule.clocks.projectTime)
        }
    }

    /// Whether a task goes before another on a day, as both stand by then.
    private func goesFirst(_ a: Int, _ b: Int, onDay day: Int) -> Bool {
        let one = keys[a], two = keys[b]
        if options.order == .idOnly {
            // With splitting off, what began on an earlier day goes on, whatever is higher up the list or has a date (PL-17, PL-88).
            if !options.splitsTasks {
                let held = holdsPlace(a, day)
                if held != holdsPlace(b, day) { return held }
            }
            if options.splitsTasks, one.group == two.group, let first = isAheadOnceMoved(a, of: b) { return first }
            return one.group != two.group ? one.group < two.group : a < b
        }
        if one.group != two.group { return one.group < two.group }
        if !options.splitsTasks, let first = isAheadOnceMoved(a, of: b) { return first }
        let startA = schedule.earlyStart[a], startB = schedule.earlyStart[b]
        if !isFollowed[a], !isFollowed[b] {
            // Where nothing follows either, one that has not moved goes first; of two that have, the one that
            // starts first now, then the one that did before levelling, then the one with less slack (PL-74 to 78, PL-82).
            let moved = moves[a] > 0, other = moves[b] > 0
            if moved != other { return other }
            if moved { return (startA, one.firstStart, one.lateStart, -one.priority, a) < (startB, two.firstStart, two.lateStart, -two.priority, b) }
        }
        // The one that would have less slack left after going behind the other goes first:
        // slack - (other's finish - own start) < other's slack - (own finish - other's start).
        // On the plan's calendar that is the same as comparing late finish + start. On others each wait is
        // measured in the time of the task waited for (all 84 pairs of PL-51, PL-63, PL-95 and PL-97).
        let placeA: Int, placeB: Int
        if one.isOnPlanTime, two.isOnPlanTime {
            (placeA, placeB) = (one.lateFinish + position(startA), two.lateFinish + position(startB))
        } else {
            (placeA, placeB) = (slackLeft(a, behind: b), slackLeft(b, behind: a))
        }
        return placeA != placeB ? placeA < placeB
            : (startA, one.firstStart, one.lateStart, -one.priority, a) < (startB, two.firstStart, two.lateStart, -two.priority, b)
    }

    /// Of two tasks that have both moved, neither of them under way, whether the first starts before the second:
    /// that one goes on (H-224 Tasks 20 and 29, H-300, H-134).
    private func isAheadOnceMoved(_ a: Int, of b: Int) -> Bool? {
        guard moves[a] > 0, moves[b] > 0, project.tasks[a].actualStart == nil, project.tasks[b].actualStart == nil,
              schedule.earlyStart[a] != schedule.earlyStart[b] else { return nil }
        return schedule.earlyStart[a] < schedule.earlyStart[b]
    }

    /// The slack a task would have left if it started when another finishes, as both stand now.
    private func slackLeft(_ task: Int, behind other: Int) -> Int {
        let item = project.tasks[task], start = schedule.earlyStart[task]
        return item.totalSlack - schedule.taskClock[task].base.workingMinutes(from: item.start, to: start)
            - schedule.taskClock[other].base.workingMinutes(from: start, to: schedule.earlyFinish[other])
    }

    private func holdsPlace(_ task: Int, _ day: Int) -> Bool {
        guard let actual = schedule.facts[task].actualStart, actual.dayIndex < day else { return false }
        // Not on the day its progress has got to (PL-89).
        return doneEnd(task, next: true).map { $0.dayIndex < day } ?? true
    }

    /// Where the done part of a task under way ends, or with `next` where work can go on from there.
    private func doneEnd(_ task: Int, next: Bool = false) -> WallTime? {
        guard let actual = schedule.facts[task].actualStart, let row = rowsOf[task].first else { return nil }
        let clock = schedule.taskClock[task], own = pace(row)
        if let underWay = clock.underWay {
            let end = clock.progress(from: actual, done: underWay.done)
            return next ? clock.base.nextWorkingStart(end) : end
        }
        let end = own.addWorking(own.nextWorkingStart(actual), schedule.reached(task, own: true))
        return next ? own.nextWorkingStart(end) : end
    }

    // MARK: Going through the plan

    mutating func run() {
        for person in people { queue(rowsOfPerson[person], person) }
        leaveDaysOff()
        guard let first = people.compactMap({ coming[$0].first?.day }).min() else { return }
        today = first
        while true {
            var again: Int? = nil
            for person in people where !settled[person] {
                again = level(person, today)
                if again != nil { break }
                settled[person] = true
            }
            if let again {
                if again < today { reopen(from: again) }
                continue
            }
            var next: Int? = nil
            for person in people {
                if !begun[person].isEmpty { next = today + 1; break }
                if let first = coming[person].first?.day { next = min(next ?? first, first) }
            }
            guard let next else { return }
            today = max(next, today + 1)
            for person in people { settled[person] = false }
        }
    }

    private mutating func queue(_ rows: [Int], _ person: Int) {
        for row in rows where lengths[row] > 0 { coming[person].insert(row, day: bookings[row]!.start.dayIndex) }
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

    /// Looks at one person's day. Returns the day to go on from when a task moved.
    private mutating func level(_ person: Int, _ day: Int) -> Int? {
        if clash.person != person || clash.day != day { clash = (person, day, [], []) }
        open(person, upTo: day)
        begun[person].removeAll { bookings[$0]!.finish <= WallTime(day: day) }
        let resource = project.resources[person]
        let units = resource.availability.isEmpty ? resource.maxUnits : resource.availableUnits(at: WallTime(day: day))
        var on: [Int] = [], total = 0.0
        for row in begun[person] {
            let work = bookings[row]!.work(onDay: day)
            if work > 0.01 { on.append(row); total += work }
        }
        let room = units * Double(schedule.clocks.calendar(resource.calendarUID).minutes(onDay: day))
        guard total > room + 0.5 else { return nil }
        // Someone's only task that day has nothing to give way to, unless it is a day off (H-026 Task 30).
        var left = on.count == 1 && room > 0 ? [] : on.filter { row in
            let task = taskOf[row]
            guard !fixed[task], moves[task] < mostMoves(person), !stays.contains(Stay(task: task, person: person, day: day)) else { return false }
            // What is done of a task stays where it is.
            guard let rest = restStart(task) else { return true }
            return bookings[row]!.finish > rest && rest < WallTime(day: day + 1)
        }
        left.sort { goesFirst(taskOf[$0], taskOf[$1], onDay: day) }
        // The best stay as long as the day has room, the very best also where it has not, but for work that cannot move.
        let fixedWork = total - left.reduce(0) { $0 + bookings[$1]!.work(onDay: day) }
        var held = fixedWork
        var next = left.firstIndex { held += bookings[$0]!.work(onDay: day); return held > room + 0.5 } ?? 0
        if next == 0, left.count > 1, fixedWork < 0.01 { next = 1 }
        clash.losers = Set(left[next...])
        // Each of the others has its turn, the last first, before one that has just moved within the day goes on (H-192, H-244).
        if clash.losers.isSubset(of: clash.hadTurn) { clash.hadTurn = [] }
        left.removeAll { clash.losers.contains($0) && clash.hadTurn.contains($0) }
        while let row = left.last {
            let task = taskOf[row], item = project.tasks[task]
            if var move = move(row, person, day, beside: on, units: units, over: total - room) {
                var from = place(task, row, move, beside: on, day)
                if from == nil, move.splits, !options.onlyWithinSlack, item.actualStart == nil, item.constraint.kind != .mustFinishOn, item.constraint.kind != .finishNoEarlierThan {
                    // Stopping one its links have finish on a date does not help: all of it moves (H-224 Task 29).
                    move.splits = false
                    from = place(task, row, move, beside: on, day)
                }
                if let from {
                    clash.hadTurn.insert(row)
                    return min(day, from)
                }
            }
            stays.insert(Stay(task: task, person: person, day: day))
            left.removeAll { $0 == row }
        }
        guard overloaded.insert(person).inserted else { return nil }
        report.unresolved.append("\(resource.name) has more work on \(WallTime(day: day).iso8601.prefix(10)) than the day holds, and no task that can move away.")
        return nil
    }

    /// Every move takes a task past another's work, so a plan that can be levelled needs far fewer.
    private func mostMoves(_ person: Int) -> Int { 50 + 2 * rowsOfPerson[person].count }

    /// A manually scheduled task that starts on a day off its people have moves to their next
    /// working day (H-002 Task 9, H-009 Task 11).
    private mutating func leaveDaysOff() {
        for task in 0..<schedule.count where !rowsOf[task].isEmpty {
            let item = project.tasks[task]
            guard item.isManual, item.actualStart == nil, !fixed[task] else { continue }
            let calendars = rowsOf[task].map { schedule.clocks.calendar(project.resources[schedule.resourceOf[$0]!].calendarUID) }
            var start = schedule.earlyStart[task]
            for _ in 0..<100 {
                guard let off = calendars.first(where: { !$0.isWorkingDay(start.dayIndex) }) else { break }
                start = off.nextWorkingStart(start)
            }
            if start > schedule.earlyStart[task] {
                _ = place(task, rowsOf[task][0], Move(from: schedule.earlyStart[task], to: start, splits: false), beside: [], start.dayIndex)
            }
        }
    }

    // MARK: Where a task goes

    /// Work that would go on at `from` goes on at `to`; with `splits` what comes before stays.
    private struct Move { var from: WallTime, to: WallTime, splits: Bool }

    /// Where what is left of a task under way starts.
    private func restStart(_ task: Int) -> WallTime? {
        guard let actual = schedule.facts[task].actualStart, let row = rowsOf[task].first else { return nil }
        let clock = schedule.taskClock[task]
        if let underWay = clock.underWay {
            return clock.resume(after: clock.progress(from: actual, done: underWay.done), stop: underWay.stop)
        }
        let own = pace(row)
        return own.nextWorkingStart(own.addWorking(own.nextWorkingStart(actual), schedule.reached(task)))
    }

    /// The time a task's stops are counted in: a manually scheduled task's own, not its person's.
    private func pace(_ row: Int) -> WorkingTime {
        let task = taskOf[row]
        return schedule.facts[task].isManual ? schedule.taskClock[task].parts[0] : bookings[row]!.clock
    }

    /// Where the assignment goes to give way on a day: the next moment from its first work that
    /// day with room beside the tasks that rank better. One with room at once, because what
    /// fills the day is work that cannot move, waits as long as the work above the day's takes it (PL-16).
    private mutating func move(_ row: Int, _ person: Int, _ day: Int, beside on: [Int], units: Double, over: Double) -> Move? {
        let mine = bookings[row]!, task = taskOf[row]
        // Only moved within its slack, a task under way stays (PL-46 Ann, H-036 Task 12).
        if options.onlyWithinSlack, schedule.facts[task].actualStart != nil { return nil }
        let own = mine.units * (mine.profile?.shape.average ?? 1)
        var from = max(mine.start, mine.clock.nextWorkingStart(WallTime(day: day)))
        if let profile = mine.profile { from = profile.nextWork(from) }
        let rest = restStart(task)
        if let rest { from = max(from, rest) }
        let free = firstRoom(row, person, from: from, beside: on, own: own, units: units)
        // When anyone starts work on what can move.
        let begins = rest ?? rowsOf[task].compactMap { lengths[$0] > 0 ? bookings[$0]!.start : nil }.min() ?? from
        if splits(task) {
            // One at work before the clash stops there and goes on later (PL-12, PL-25, H-009 Task 13).
            let end = mine.span(onDay: day)?.to ?? from
            let clash = free.map { $0 > from } ?? true ? from : busy(person, day, besides: row, on).map(\.from).filter { $0 > from && $0 < end }.min()
            if let clash, begins < clash, let to = firstRoom(row, person, from: clash, beside: on, own: own, units: units), to > clash {
                return Move(from: clash, to: to, splits: true)
            }
        }
        // What is left of one under way moves, date or not (H-214 Task 3).
        guard let free, !onlyStops[task] || rest != nil else { return nil }
        if free > from { return Move(from: from, to: free, splits: false) }
        var clash = from
        if splits(task), let end = mine.span(onDay: day)?.to {
            // One that can be split works on until the work that cannot move begins (PL-108).
            let starts = on.filter { $0 != row && own + bookings[$0]!.units > units + 0.000_5 }.flatMap { bookings[$0]!.parts(onDay: day) }.filter { $0.to > from && $0.from < end }
            clash = max(from, starts.map(\.from).min() ?? from)
        }
        let later = mine.clock.addWorking(clash, max(1, Int((over / own - 0.01).rounded(.up))))
        return firstRoom(row, person, from: later, beside: on, own: own, units: units).map { Move(from: clash, to: $0, splits: splits(task) && begins < clash) }
    }

    /// Whether levelling may stop a task part way. A fixed duration is never split (H-046 Task 27, H-057 Task 19).
    private func splits(_ task: Int) -> Bool { canSplit[task] && !schedule.facts[task].isFixedDuration }

    /// The first moment from `start` on which `own` units fit beside the better tasks of the day the clash is on.
    /// Whom it meets there is looked at when its new day comes (PL-59, PL-74 to PL-83).
    private mutating func firstRoom(_ row: Int, _ person: Int, from start: WallTime, beside on: [Int], own: Double, units: Double) -> WallTime? {
        let clock = bookings[row]!.clock
        var at = clock.nextWorkingStart(start)
        let last = at.adding(days: 3650)
        var day = at.dayIndex
        var spans = busy(person, day, besides: row, on)
        // Those whose own calendar gives them a shorter day than the person's.
        let short = on.filter { $0 != row && hasShortDay($0, person) && !schedule.facts[taskOf[$0]].isFinished && isInTheWay($0, person, of: row, onDay: day) }
        while at < last {
            if at.dayIndex != day { day = at.dayIndex; spans = busy(person, day, besides: row, on) }
            var used = own, until: WallTime? = nil
            for span in spans where !span.isShort && span.from <= at && span.to > at {
                used += span.units
                until = min(until ?? span.to, span.to)
            }
            if used > units + 0.000_5 {
                guard var until else { return nil }
                // One on the same calendar that leaves no room is in the way until it finishes.
                for span in spans where !span.isShort && span.from <= at && span.to > at && own + span.units > units + 0.000_5 { until = max(until, span.through) }
                at = clock.nextWorkingStart(until)
                continue
            }
            if short.isEmpty { return at }
            if splits(taskOf[row]) {
                // One that can be split also starts in a break in it (PL-44).
                for span in spans where span.isShort && span.from <= at && span.to > at { used += span.units }
                if used <= units + 0.000_5 { return at }
            }
            if fitsEveryDay(row, person, from: start, at, beside: on, short, own: own, units: units) { return at }
            // The next to try is where a part of its day ends, by the task's calendar alone.
            var next = WallTime(day: day + 1)
            for other in short where bookings[other]!.finish > at {
                for part in schedule.clocks.calendar(project.tasks[taskOf[other]].calendarUID!).schedule(onDay: day).intervals {
                    let end = min(WallTime(day: day, minuteOfDay: part.end), bookings[other]!.finish)
                    if end > at { next = min(next, end) }
                }
            }
            // Another task goes only that far, and is looked at again there (PL-28 and PL-33 day by day).
            if !splits(taskOf[row]) { return clock.nextWorkingStart(next) }
            at = clock.nextWorkingStart(next)
        }
        return nil
    }

    /// Whether an assignment has to go round another: one that ranks better, or that cannot move from the clash (H-086 Task 5).
    private func isInTheWay(_ other: Int, _ person: Int, of row: Int, onDay day: Int) -> Bool {
        let rival = taskOf[other]
        if alwaysCounts[rival] || options.onlyWithinSlack && schedule.facts[rival].actualStart != nil { return true }
        if stays.contains(Stay(task: rival, person: person, day: clash.day)) { return true }
        // The others that have to move do not count: whoever keeps the day does (H-192, H-244).
        return !clash.losers.contains(other) && goesFirst(rival, taskOf[row], onDay: day)
    }

    /// Whether a task's own calendar leaves out some of the person's time.
    private func hasShortDay(_ row: Int, _ person: Int) -> Bool {
        guard project.tasks[taskOf[row]].calendarUID != nil, !project.tasks[taskOf[row]].ignoresResourceCalendars else { return false }
        let theirs = schedule.clocks.calendar(project.resources[person].calendarUID), clock = bookings[row]!.clock
        let first = bookings[row]!.start.dayIndex
        return (first..<first + 7).contains { clock.schedule(onDay: $0).workingMinutes != theirs.schedule(onDay: $0).workingMinutes }
    }

    /// Whether the work of each day on which one with a shorter day is at work fits the person's day.
    private func fitsEveryDay(_ row: Int, _ person: Int, from start: WallTime, _ at: WallTime, beside on: [Int], _ short: [Int], own: Double, units: Double) -> Bool {
        let mine = bookings[row]!, theirs = schedule.clocks.calendar(project.resources[person].calendarUID)
        // One that stops at `start` still takes what it does before that from its day.
        let stops = splits(taskOf[row]) && mine.start < start
        let done = stops ? mine.parts(onDay: start.dayIndex).filter { $0.from < start }.map { mine.clock.workingMinutes(from: $0.from, to: min($0.to, start)) }.reduce(0, +) : 0
        let finish = mine.clock.addWorking(at, mine.clock.workingMinutes(from: stops ? start : mine.start, to: mine.finish))
        let last = min(finish, short.map { bookings[$0]!.finish }.max()!)
        var day = at.dayIndex
        while WallTime(day: day) < last {
            let rivals = on.reduce(0.0) { $0 + ($1 != row && (short.contains($1) || isInTheWay($1, person, of: row, onDay: day)) ? bookings[$1]!.work(onDay: day) : 0) }
            let work = own * Double(mine.clock.workingMinutes(from: max(at, WallTime(day: day)), to: min(finish, WallTime(day: day + 1))) + (day == start.dayIndex ? done : 0))
            if work > 0, rivals > 0, rivals + work > units * Double(theirs.minutes(onDay: day)) + 0.5 { return false }
            day += 1
        }
        return true
    }

    /// A stretch of a day someone is at work on a task, and until when they are without a break in their calendar.
    private typealias Span = (from: WallTime, to: WallTime, through: WallTime, units: Double, isShort: Bool)

    /// Those of the tasks at work on the day of the clash (`on`) that rank better than an assignment's, each from
    /// its first to its last work of a day: a break in it is not used (PL-26).
    private mutating func busy(_ person: Int, _ day: Int, besides row: Int, _ on: [Int]) -> [Span] {
        let task = taskOf[row], clock = bookings[row]!.clock
        // In ID order a task under way only leaves a day it has done work on (PL-17, PL-89).
        let onlyOverDay = options.order == .idOnly && doneEnd(task).map { $0 > WallTime(day: day) } ?? false
        var out: [Span] = []
        for other in on where other != row {
            let rival = taskOf[other]
            guard !schedule.facts[rival].isFinished else { continue }
            let booking = bookings[other]!
            if !isInTheWay(other, person, of: row, onDay: day) {
                // What is done of it stays where it is: in ID order the other starts after it, or goes round it when
                // that can be split (PL-88, PL-89).
                if splits(task) || options.order == .idOnly, let rest = restStart(rival) {
                    for part in booking.parts(onDay: day) where part.from < rest { out.append((part.from, min(part.to, rest), min(part.to, rest), booking.units, false)) }
                }
                continue
            }
            guard booking.finish > WallTime(day: day), let (from, to) = booking.span(onDay: day) else { continue }
            let isShort = hasShortDay(other, person)
            if splits(task) {
                // One that can be split uses the breaks in it (PL-44).
                for part in booking.parts(onDay: day) { out.append((part.from, part.to, part.to, booking.units, isShort)) }
                continue
            }
            let steady = booking.profile == nil && booking.clock === clock && !onlyOverDay
            out.append((from, to, steady ? booking.finish : to, booking.units, isShort))
        }
        return out
    }

    // MARK: Moving a task

    /// Moves a task, unless that breaks a rule. Returns the first day anything can have moved from.
    private mutating func place(_ task: Int, _ row: Int, _ wanted: Move, beside: [Int], _ day: Int) -> Int? {
        let item = project.tasks[task]
        let facts = schedule.facts[task], clock = schedule.taskClock[task], delay = schedule.delays[task]
        let start = schedule.earlyStart[task], finish = schedule.earlyFinish[task]
        let had = rowsOf[task].map { bookings[$0] }
        let booking = bookings[row]!, pace = pace(row)
        let splits = schedule.splits(of: task)
        var held = false, move = wanted
        if options.onlyWithinSlack, !move.splits {
            // As far as its slack goes, though the clash stays (PL-46 Dee).
            move.to = min(move.to, clock.base.nextWorkingStart(item.totalSlack > 0 ? item.lateStart : item.start))
            guard move.to > max(start, wanted.from) else { return nil }
        }

        if let actual = item.actualStart, !move.splits {
            // Only what is left of a task under way moves: it stops where its progress has got to.
            let done = schedule.done(task)
            var gap: Int
            if let underWay = clock.underWay {
                let reached = clock.progress(from: actual, done: underWay.done)
                gap = ClockFactory.working(clock.parts.map { ($0, reached, move.to) }, from: reached, to: move.to)
            } else {
                let before = splits.reduce(0) { $0 + ($1.offset < done ? $1.length : 0) }
                gap = pace.workingMinutes(from: pace.addWorking(pace.nextWorkingStart(actual), done + before), to: move.to)
            }
            gap = max(0, gap)
            schedule.setSplits((splits.filter { $0.offset != done } + (gap > 0 ? [TaskSplit(offset: done, length: gap)] : [])).sorted { $0.offset < $1.offset },
                               stop: gap, of: task)
            schedule.facts[task].manualFinish = nil
        } else if move.splits {
            let gap = pace.workingMinutes(from: move.from, to: move.to)
            guard gap > 0 else { return nil }
            let profile = WorkProfile(clock: booking.clock, start: booking.start, finish: booking.finish, shape: project.assignments[row].shape, splits: splits)
            let offset = profile.position(move.from)
            var more = splits
            if let index = more.firstIndex(where: { $0.offset == offset }) { more[index].length += gap } else { more.append(TaskSplit(offset: offset, length: gap)) }
            schedule.setSplits(more.sorted { $0.offset < $1.offset }, stop: nil, of: task)
            schedule.facts[task].manualFinish = nil
        } else {
            let first = item.isManual ? item.start : schedule.delayBase[task]
            var minutes = move.to.minutes - first.minutes + (item.isManual ? item.levelingDelay.minutes : 0)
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
        let newStart = schedule.earlyStart[task]
        // The one who has too much to do has to get something out of it (H-003 Task 27).
        var allowed = held || newStart >= start && (bookings[row]!.start, bookings[row]!.finish) != (booking.start, booking.finish)
        if allowed && !held { allowed = !breaksDate(task, delay) && (!options.onlyWithinSlack || isWithinSlack(task, from: start, to: finish)) }
        var from = day
        if allowed && !held {
            let others = beside.map { taskOf[$0] }.filter { $0 != task }
            let starts = others.map { schedule.earlyStart[$0] }
            from = min(from, markFollowers(of: task))
            // Moving it must not take along a task it should give way to (H-026 Task 35, PL-14).
            for (other, was) in zip(others, starts) where alwaysCounts[other] || goesFirst(other, task, onDay: day) {
                bringUpToDate(other)
                guard schedule.earlyStart[other] > was else { continue }
                // It may as long as the other then still starts first, and is not at work where the task lands unless it
                // stays on the day (H-174 Tasks 20 and 32, PL-14, H-235, H-300).
                let isMet = rowsOf[other].contains { rival in
                    schedule.resourceOf[rival] == schedule.resourceOf[row] && bookings[rival]!.parts(onDay: move.to.dayIndex).contains { $0.from <= move.to && $0.to > move.to }
                }
                if schedule.earlyStart[other] >= newStart || isMet && schedule.earlyStart[other].dayIndex > day { allowed = false }
            }
        }
        guard allowed else {
            schedule.facts[task] = facts
            schedule.taskClock[task] = clock
            schedule.delays[task] = delay
            schedule.place(task)
            for (row, booking) in zip(rowsOf[task], had) { bookings[row] = booking }
            _ = markFollowers(of: task)
            for row in beside { bringUpToDate(taskOf[row]) }
            return nil
        }
        if held { stays.insert(Stay(task: task, person: schedule.resourceOf[row]!, day: day)) }
        if moves[task] == 0 { report.delayedTasks.append(item.uid) }
        moves[task] += 1
        return from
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
    private mutating func bringUpToDate(_ task: Int) {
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
        let start = schedule.earlyStart[task], clock = booking.clock
        var splits = schedule.splits(of: task)
        if scheduled[row], let placed = schedule.taskClock[task].placed(from: start) {
            let part = schedule.assignmentsOf[task].filter { scheduled[$0] }.firstIndex(of: row)!
            let own = placed.assignments[part], times = schedule.taskClock[task]
            booking.start = own.start
            booking.finish = own.finish
            if let underWay = times.underWay {
                // Each person stops for their own time in the stop, which their calendars make different (H-082 Task 13).
                let resume = times.resume(after: times.progress(from: start, done: underWay.done), stop: underWay.stop)
                splits = [TaskSplit(offset: own.done, length: max(0, clock.workingMinutes(from: own.start, to: resume) - own.done))]
            }
        } else {
            let gaps = schedule.span(task) - schedule.minutes(task) - (isFixedDuration ? 0 : firstGaps[task])
            booking.start = clock.nextWorkingStart(start)
            let delay = project.assignments[row].delay
            if scheduled[row] && delay > 0 { booking.start = clock.nextWorkingStart(clock.addWorking(booking.start, delay)) }
            booking.finish = clock.addWorking(booking.start, lengths[row] + gaps)
            if isFixedDuration {
                let end = clock.previousWorkingEnd(schedule.earlyFinish[task])
                booking.finish = max(booking.start, keepsWork[row] ? min(end, booking.finish) : end)
            }
        }
        booking.profile = project.assignments[row].isFlat && splits.isEmpty ? nil
            : WorkProfile(clock: clock, start: booking.start, finish: booking.finish, shape: project.assignments[row].shape, splits: splits)
        bookings[row] = booking
    }

    // MARK: Result

    /// Gives the plan the delays, stops and new dates; it still needs rescheduling.
    /// What a moved task gets. Apart from the run, which would keep a second copy of the plan alive.
    struct Result {
        fileprivate var moved: [(task: Int, delay: PlanDuration, splits: [TaskSplit], manualStart: WallTime?, manualFinish: WallTime?)]
        let report: LevelingReport

        func apply(to project: inout Project) {
            for (task, delay, splits, start, finish) in moved {
                project.tasks[task].levelingDelay = delay
                project.tasks[task].splits = splits
                guard project.tasks[task].isManual else { continue }
                project.tasks[task].manualStart = start
                project.tasks[task].manualFinish = finish
            }
        }
    }

    consuming func finish() -> Result {
        Result(moved: moves.indices.filter { moves[$0] > 0 }.map {
            ($0, schedule.delays[$0], schedule.facts[$0].splits, schedule.facts[$0].manualStart, schedule.facts[$0].manualFinish)
        }, report: report)
    }
}

extension SchedulingRun {
    /// Levelling: gives a task other stops. `stop` is the one where a task under way has got to.
    mutating func setSplits(_ splits: [TaskSplit], stop: Int?, of task: Int) {
        facts[task].splits = splits
        let length = minutes(task)
        facts[task].span = length + splits.reduce(0) { $0 + ($1.offset < length ? $1.length : 0) }
        stretched[task] = 0
        stops[task] = nil
        taskClock[task].gaps = facts[task].span - length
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

    /// From the first to the last moment at work on a day.
    func span(onDay day: Int) -> (from: WallTime, to: WallTime)? {
        var first: WallTime? = nil, last: WallTime? = nil
        for interval in clock.schedule(onDay: day).intervals {
            var from = max(start, WallTime(day: day, minuteOfDay: interval.start)), to = min(finish, WallTime(day: day, minuteOfDay: interval.end))
            guard to > from else { continue }
            if let profile, !profile.gaps.isEmpty {
                guard profile.position(to) > profile.position(from) else { continue }
                from = profile.nextWork(from)
                to = profile.lastWork(before: to)
            }
            first = first ?? from
            last = to
        }
        if let first, let last { return (first, last) }
        return nil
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
