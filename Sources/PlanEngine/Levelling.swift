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

    public init(order: Order = .priorityStandard, onlyWithinSlack: Bool = false, individualAssignments: Bool = false) {
        self.order = order
        self.onlyWithinSlack = onlyWithinSlack
        self.individualAssignments = individualAssignments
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
        for index in tasks.indices {
            tasks[index].levelingDelay = PlanDuration(minutes: 0, unit: .days, isElapsed: true)
        }
        for index in assignments.indices { assignments[index].levelingDelay = 0 }
        reschedule()
    }

    /// Delays tasks so no work resource has more work on a day than it can do (SPEC 7.1).
    @discardableResult
    public mutating func levelResources(_ options: LevelingOptions = LevelingOptions()) -> LevelingReport {
        clearLeveling()
        guard scheduleFromStart else {
            return LevelingReport(delayedTasks: [], unresolved: ["Levelling a plan scheduled from its finish date is not supported."])
        }
        var run = LevellingRun(project: self, options: options)
        run.run()
        for index in tasks.indices { tasks[index].levelingDelay = run.schedule.delays[index] }
        for (row, wait) in run.waits { assignments[row].levelingDelay = wait }
        reschedule()
        return run.report
    }
}

/// One levelling of a plan: the forward pass (SPEC 6.3) taken in order of time. A task
/// that needs people waits until everything it follows is placed; then the earliest day
/// any task wants is given to the task that ranks first, and the others that no longer
/// fit move on to the next day.
///
/// Ranking, from Project's own results (L and V families), for `standard`:
/// 1. a task already under way through another assignment (V-002, V-004, V-009);
/// 2. more people, unless assignments are levelled one by one (L-003, L-005, L-008, V-003);
/// 3. the earlier start before levelling (L-002, L-007, V-006, V-010);
/// 4. less total slack before levelling (L-004, L-006, L-010);
/// 5. higher priority; 6. the higher row.
struct LevellingRun: ~Copyable {
    var schedule: SchedulingRun
    let options: LevelingOptions
    var report = LevelingReport(delayedTasks: [], unresolved: [])
    /// Assignment rows to the working minutes they wait after their task.
    var waits: [Int: Int] = [:]

    private let project: Project
    /// Work booked, in minutes, by resource and day.
    private var booked: [Int: [Int: Double]] = [:]
    private var before: [Int]

    /// Something to find time for: a task's assignments together, or one of them.
    private struct Item {
        var task: Int
        /// Assignment rows, and for each the working time it needs and its clock.
        var rows: [Int]
        var start: WallTime
        /// Where it goes if no time is found.
        var first: WallTime
    }
    /// Items waiting, by the day they want to start.
    private var waiting: [Int: [Item]] = [:]
    /// Items of a task not placed yet, and its earliest placed start.
    private var open: [Int: Int] = [:]
    private var begun: [Int: WallTime] = [:]
    private var starts: [Int: WallTime] = [:]

    init(project: Project, options: LevelingOptions) {
        self.project = project
        self.options = options
        schedule = SchedulingRun(project: project)
        schedule.run()
        before = schedule.before
    }

    mutating func run() {
        // What can't move is there first.
        for task in 0..<schedule.count where !schedule.isSummary[task] && !schedule.isInactive[task] && !canMove(task) {
            for row in workRows(task) { book(row, from: project.assignments[row].start, to: project.assignments[row].finish) }
        }
        var ready: [Int] = []
        for node in schedule.order where before[node] == 0 { ready.append(node) }
        release(ready)
        while let day = waiting.keys.min(), var items = waiting.removeValue(forKey: day) {
            while !items.isEmpty {
                var best = 0
                for index in items.indices.dropFirst() where goesFirst(items[index], items[best]) { best = index }
                var item = items[best]
                items[best] = items[items.count - 1]
                items.removeLast()
                if let name = tooMuch(item) {
                    report.unresolved.append("“\(project.tasks[item.task].name)”: \(name) is assigned above their maximum units, so delaying the task cannot fix it.")
                } else if let clash = clash(item) {
                    let later = WallTime(day: clash + 1)
                    if clash - item.first.dayIndex > 3650 {
                        report.unresolved.append("“\(project.tasks[item.task].name)”: no free time was found within ten years.")
                        item.start = item.first
                    } else if options.onlyWithinSlack && nextStart(item, from: later) > schedule.lateStart[item.task] {
                        report.unresolved.append("“\(project.tasks[item.task].name)”: delaying it further would use more than its slack.")
                        item.start = item.first
                    } else {
                        item.start = nextStart(item, from: later)
                        if item.start.dayIndex == day { items.append(item) } else { waiting[item.start.dayIndex, default: []].append(item) }
                        continue
                    }
                }
                settle(item)
            }
        }
    }

    // MARK: What can move

    private func canMove(_ task: Int) -> Bool {
        let item = project.tasks[task]
        return !item.isFinished && item.actualStart == nil && !item.isManual
            && item.constraint.kind != .mustStartOn && item.constraint.kind != .mustFinishOn
            && item.priority < 1000 && !item.duration.isElapsed && item.duration.minutes > 0
    }

    private func workRows(_ task: Int) -> [Int] {
        schedule.assignmentsOf[task].filter {
            project.assignments[$0].units > 0 && schedule.clocks.resource(project.assignments[$0].resourceUID)?.type == .work
        }
    }

    private func calendar(_ row: Int) -> WorkingTime {
        schedule.clocks.calendar(schedule.clocks.resource(project.assignments[row].resourceUID)?.calendarUID)
    }

    /// Minutes of work the assignment's resource can do on a day.
    private func capacity(_ row: Int, day: Int) -> Double {
        guard let resource = schedule.clocks.resource(project.assignments[row].resourceUID) else { return .infinity }
        let units = resource.availability.isEmpty ? resource.maxUnits : resource.availableUnits(at: WallTime(day: day))
        return units * Double(calendar(row).minutes(onDay: day))
    }

    // MARK: Going through the plan

    /// Places nodes whose predecessors are all placed, and everything that frees in turn.
    private mutating func release(_ nodes: [Int]) {
        var queue = nodes[...]
        while let node = queue.popFirst() {
            schedule.place(node)
            if node < schedule.count && !schedule.isSummary[node] && !schedule.isInactive[node] && canMove(node) {
                let rows = workRows(node)
                if !rows.isEmpty {
                    want(node, rows)
                    continue
                }
            }
            queue.append(contentsOf: done(node))
        }
    }

    /// The nodes that can go once `node` is placed.
    private mutating func done(_ node: Int) -> [Int] {
        var freed: [Int] = []
        for next in schedule.followers[node] {
            before[next] -= 1
            if before[next] == 0 { freed.append(next) }
        }
        return freed
    }

    private mutating func want(_ task: Int, _ rows: [Int]) {
        let start = schedule.earlyStart[task]
        starts[task] = start
        // A fixed-duration task's assignments only fit inside its dates, so they go together.
        let alone = options.individualAssignments && project.tasks[task].type != .fixedDuration
        let items = alone ? rows.map { Item(task: task, rows: [$0], start: start, first: start) }
            : [Item(task: task, rows: rows, start: start, first: start)]
        open[task] = items.count
        for item in items { waiting[start.dayIndex, default: []].append(item) }
    }

    private func nextStart(_ item: Item, from t: WallTime) -> WallTime {
        item.rows.map { clock($0, item.task).nextWorkingStart(t) }.min() ?? t
    }

    private func clock(_ row: Int, _ task: Int) -> WorkingTime {
        schedule.clocks.isScheduled(project.assignments[row], of: project.tasks[task])
            ? schedule.clocks.clock(for: project.assignments[row], of: project.tasks[task]) : schedule.clocks.base(project.tasks[task])
    }

    private func span(_ row: Int, _ task: Int, from start: WallTime) -> (WallTime, WallTime) {
        let clock = clock(row, task)
        let own = clock.nextWorkingStart(start)
        let length = clock.workingMinutes(from: project.assignments[row].start, to: project.assignments[row].finish)
        return (own, clock.addWorking(own, length))
    }

    /// Someone who could not do the item's work even with nothing else to do.
    private func tooMuch(_ item: Item) -> String? {
        for row in item.rows {
            let (start, finish) = span(row, item.task, from: item.start)
            guard finish > start, let resource = schedule.clocks.resource(project.assignments[row].resourceUID) else { continue }
            let most = resource.availability.isEmpty ? resource.maxUnits : resource.availability.map(\.units).max() ?? 0
            if project.assignments[row].units > most + 0.000_5 { return resource.name }
        }
        return nil
    }

    /// The last day the item would give someone more work than the day holds, if any.
    private func clash(_ item: Item) -> Int? {
        var last: Int? = nil
        for row in item.rows {
            let (start, finish) = span(row, item.task, from: item.start)
            guard finish > start else { continue }
            let units = project.assignments[row].units
            let clock = clock(row, item.task)
            let used = booked[project.assignments[row].resourceUID] ?? [:]
            for day in start.dayIndex...finish.dayIndex {
                guard let already = used[day], already > 0 else { continue }
                let work = units * Double(clock.workingMinutes(from: max(start, WallTime(day: day)), to: min(finish, WallTime(day: day + 1))))
                if work > 0 && already + work > capacity(row, day: day) + 0.5 { last = max(last ?? day, day) }
            }
        }
        return last
    }

    private mutating func book(_ row: Int, from start: WallTime, to finish: WallTime) {
        guard finish > start else { return }
        let assignment = project.assignments[row]
        guard let task = project.taskIndex(uid: assignment.taskUID) else { return }
        let clock = clock(row, task)
        for day in start.dayIndex...finish.dayIndex {
            let work = clock.workingMinutes(from: max(start, WallTime(day: day)), to: min(finish, WallTime(day: day + 1)))
            if work > 0 { booked[assignment.resourceUID, default: [:]][day, default: 0] += assignment.units * Double(work) }
        }
    }

    private func goesFirst(_ a: Item, _ b: Item) -> Bool {
        let one = project.tasks[a.task], two = project.tasks[b.task]
        if options.order != .idOnly {
            if options.order == .priorityStandard && one.priority != two.priority { return one.priority > two.priority }
            if options.individualAssignments {
                let from = min(a.start, begun[a.task] ?? a.start), other = min(b.start, begun[b.task] ?? b.start)
                if from != other { return from < other }
            } else if a.rows.count != b.rows.count {
                return a.rows.count > b.rows.count
            }
            if one.earlyStart != two.earlyStart { return one.earlyStart < two.earlyStart }
            if one.totalSlack != two.totalSlack { return one.totalSlack < two.totalSlack }
            if one.priority != two.priority { return one.priority > two.priority }
        }
        return a.task != b.task ? a.task < b.task : a.rows[0] < b.rows[0]
    }

    /// Books an item where it is and, once its whole task is placed, lets its successors go.
    private mutating func settle(_ item: Item) {
        let task = item.task
        for row in item.rows {
            let (start, finish) = span(row, task, from: item.start)
            book(row, from: start, to: finish)
            waits[row] = 0
            starts[-1 - row] = start
        }
        begun[task] = min(begun[task] ?? item.start, item.start)
        open[task]! -= 1
        guard open[task] == 0, let start = begun[task], let wanted = starts[task] else { return }
        let rows = workRows(task)
        for row in rows where options.individualAssignments {
            let clock = clock(row, task)
            waits[row] = max(0, clock.workingMinutes(from: clock.nextWorkingStart(start), to: starts[-1 - row]!))
        }
        let days = start.dayIndex - wanted.dayIndex
        if start > wanted {
            // Whole elapsed days when the time of day is the same, as Project writes them.
            let minutes = start.minuteOfDay == wanted.minuteOfDay ? days * 1440 : start.minutes - wanted.minutes
            schedule.delays[task] = PlanDuration(minutes: minutes, unit: .days, isElapsed: true)
        }
        if start > wanted || rows.contains(where: { waits[$0] ?? 0 > 0 }) {
            report.delayedTasks.append(project.tasks[task].uid)
            schedule.setWaits(rows.map { waits[$0] ?? 0 }, of: task)
            schedule.place(task)
        }
        release(done(task))
    }
}
