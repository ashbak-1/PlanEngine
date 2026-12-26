// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// An assignment's work laid over its time (SPEC 6.14): the working minutes from
/// its start to its finish on its own calendar, less the task's splits, shaped by
/// its contour.
struct WorkProfile {
    let clock: WorkingTime
    let start: WallTime
    let finish: WallTime
    let shape: WorkShape
    /// Split gaps in working minutes of clock time from the start.
    let gaps: [(from: Int, to: Int)]
    /// Working minutes of work time, gaps left out.
    let length: Int

    /// `splits` in the assignment's own time, from its start.
    init(clock: WorkingTime, start: WallTime, finish: WallTime, shape: WorkShape, splits: [TaskSplit]) {
        var gaps: [(from: Int, to: Int)] = []
        var shift = 0
        for split in splits.sorted(by: { $0.offset < $1.offset }) where split.length > 0 {
            gaps.append((split.offset + shift, split.offset + shift + split.length))
            shift += split.length
        }
        self.init(clock: clock, start: start, finish: finish, shape: shape, gaps: gaps)
    }

    /// `stops`: when the task stops. Someone who starts later than the task, or works other hours, stops then
    /// (H-009 Tasks 13 and 16, H-015 Task 4).
    init(clock: WorkingTime, start: WallTime, finish: WallTime, shape: WorkShape, stops: [(from: WallTime, to: WallTime)]) {
        func own(_ time: WallTime) -> Int { time > start ? clock.workingMinutes(from: start, to: time) : 0 }
        var gaps: [(from: Int, to: Int)] = []
        for stop in stops {
            let from = own(stop.from), to = own(stop.to)
            guard to > from else { continue }
            // Two stops between which only someone else works are one (H-086 Task 14).
            if let last = gaps.last, last.to >= from { gaps[gaps.count - 1].to = to } else { gaps.append((from, to)) }
        }
        self.init(clock: clock, start: start, finish: finish, shape: shape, gaps: gaps)
    }

    private init(clock: WorkingTime, start: WallTime, finish: WallTime, shape: WorkShape, gaps: [(from: Int, to: Int)]) {
        self.clock = clock
        self.start = start
        self.finish = finish
        self.shape = shape
        self.gaps = gaps
        let total = finish > start ? clock.workingMinutes(from: start, to: finish) : 0
        self.length = max(0, total - WorkProfile.gapTime(gaps, upTo: total))
    }

    /// Working minutes of clock time from the start to `t`, as the gaps have them.
    func clockTime(_ t: WallTime) -> Int { t > start ? clock.workingMinutes(from: start, to: t) : 0 }

    static func gapTime(_ gaps: [(from: Int, to: Int)], upTo clockTime: Int) -> Int {
        gaps.reduce(0) { $0 + max(0, min($1.to, clockTime) - min($1.from, clockTime)) }
    }

    /// Working minutes of work time from the start to `t`, 0 to `length`.
    func position(_ t: WallTime) -> Int {
        guard t > start else { return 0 }
        let clockTime = clock.workingMinutes(from: start, to: min(t, finish))
        return min(length, max(0, clockTime - WorkProfile.gapTime(gaps, upTo: clockTime)))
    }

    /// The share of the work done by work time `w`.
    func done(_ w: Double) -> Double {
        guard length > 0 else { return w > 0 ? 1 : 0 }
        return shape.done(at: w / Double(length))
    }

    /// The highest share of the assignment's units worked between `a` and `b`;
    /// nil when no work falls between them (a split, or outside the assignment).
    func peak(from a: WallTime, to b: WallTime) -> Double? {
        guard length > 0 else { return nil }
        let low = position(a), high = position(b)
        guard high > low else { return nil }
        return shape.peak(from: Double(low) / Double(length), to: Double(high) / Double(length))
    }
}

/// Assignment costs from cost rate tables, overtime and the work's spread over
/// time (SPEC 5.6, 5.10).
enum Costing {
    /// What a scheduled assignment costs and has cost, by its own and its task's dates.
    /// `clock` is the working time it is scheduled on, `base` its task's, and `people` those the task's splits count in.
    static func costs(of assignment: Assignment, resource: Resource?, task: PlanTask,
                      from start: WallTime, to finish: WallTime,
                      clock: WorkingTime, base: WorkingTime, people: @autoclosure () -> [WorkingTime], share: Double? = nil) -> (cost: Double, actual: Double) {
        let costs = prorated(assignment, resource: resource, task: task, taskStart: start, taskFinish: finish, share: share) {
            WorkProfile(clock: clock, start: assignment.start, finish: assignment.finish,
                        shape: assignment.shape, stops: task.splits.isEmpty ? [] : ClockFactory.stops(of: task, from: start, on: people()))
        } stopTime: {
            // Where % complete has got to, on the task's own time (R-006).
            base.addWorking(start, Int(rounding: task.doneShare * Double(SchedulingRun.span(task))))
        }
        switch resource?.accrual ?? .prorated {
        case .prorated: return costs
        case .start: return (costs.cost, task.actualStart != nil || task.percentComplete > 0 ? costs.cost : 0)
        case .end: return (costs.cost, task.isFinished ? costs.cost : 0)
        }
    }

    private static func prorated(_ assignment: Assignment, resource: Resource?, task: PlanTask,
                      taskStart: WallTime, taskFinish: WallTime, share: Double?,
                      profile: () -> WorkProfile?, stopTime: () -> WallTime) -> (cost: Double, actual: Double) {
        let percent = share ?? task.doneShare
        let started = task.actualStart != nil || task.percentComplete > 0
        guard let resource, resource.type != .cost else {
            let cost = resource?.type == .cost ? assignment.costAmount : 0
            return (cost, cost * percent)
        }
        let entries = resource.rateEntries(table: assignment.costRateTable)
        let first = entries.first { $0.covers(assignment.start) } ?? entries[0]
        // The per-use cost of a work resource scales with its units (Project run 1: R-013,
        // R-018); it is charged in full once the task starts (R-006).
        let upFront = resource.type == .work ? first.costPerUse * assignment.units : first.costPerUse
        let regular = Double(max(0, assignment.work - assignment.overtimeWork)) / 60
        let overtime = Double(assignment.overtimeWork) / 60
        func amount(_ entry: RateEntry) -> Double {
            resource.type == .work ? regular * entry.standardRate + overtime * entry.overtimeRate
                : assignment.units * entry.standardRate
        }
        func flat(_ entry: RateEntry) -> (cost: Double, actual: Double) {
            let cost = amount(entry) + upFront
            return (cost, (started ? upFront : 0) + (cost - upFront) * percent)
        }
        // An assignment that spans its task does its share of the work by % complete.
        let spansTask = assignment.start == taskStart && assignment.finish == taskFinish
        if entries.count == 1 && assignment.isFlat && (share != nil || task.splits.isEmpty && spansTask) { return flat(entries[0]) }
        guard let shape = profile(), shape.length > 0 else { return flat(first) }
        // Regular and overtime work are spread alike, so each dated rate is charged on
        // the share of the work inside its dates (O-002: $6,216.11), and the actual
        // cost on the share done by the % complete point.
        // Otherwise its actual work is what it had done by the point % complete has
        // reached on the task's time (R-006: 40% of a 3-day task is 9.6 of the 16
        // hours of someone off on day 3).
        let stop = spansTask ? percent * Double(shape.length)
            : task.percentComplete >= 100 ? Double(shape.length) : Double(shape.position(stopTime()))
        var cost = upFront
        var actual = started ? upFront : 0
        for entry in entries {
            let low = Double(entry.from.map(shape.position) ?? 0)
            let high = Double(entry.to.map(shape.position) ?? shape.length)
            guard high > low else { continue }
            cost += (shape.done(high) - shape.done(low)) * amount(entry)
            let doneHigh = min(high, stop)
            if doneHigh > low { actual += (shape.done(doneHigh) - shape.done(low)) * amount(entry) }
        }
        return (cost, actual)
    }
}

extension Project {
    /// Works out what every assignment, task, summary and resource costs, and has cost, from
    /// the dates and work the plan has now. Nothing moves; `Scheduler.schedule` does this too.
    public mutating func recalculateCosts() {
        let clocks = ClockFactory(project: self)
        let rows = Dictionary(tasks.enumerated().map { ($1.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let parents = parentIndices()
        // Inactive tasks, and those under them, count for nothing above them unless nothing
        // else is there (SPEC 6.12).
        var inactive = [Bool](repeating: false, count: tasks.count)
        var hasActive = [Bool](repeating: false, count: tasks.count)
        for row in tasks.indices {
            inactive[row] = !tasks[row].isActive || parents[row].map { inactive[$0] } == true
            tasks[row].cost = tasks[row].fixedCost
            tasks[row].actualCost = SchedulingRun.actualFixedCost(tasks[row])
            if let parent = parents[row], !inactive[row] { hasActive[parent] = true }
        }
        var byResource: [Int: Double] = [:]
        let split = Set(tasks.filter { !$0.splits.isEmpty }.map(\.uid))
        let onSplit = split.isEmpty ? [:] : Dictionary(grouping: assignments.filter { split.contains($0.taskUID) }, by: \.taskUID)
        for index in assignments.indices {
            guard let row = rows[assignments[index].taskUID] else { continue }
            let task = tasks[row], assignment = assignments[index]
            let base = clocks.base(task)
            let own = !task.isSummary && task.duration.minutes > 0 && clocks.isScheduled(assignment, of: task)
            let costs = Costing.costs(of: assignment, resource: clocks.resource(assignment.resourceUID), task: task,
                                      from: task.start, to: task.finish,
                                      clock: own ? clocks.clock(for: assignment, of: task) : base, base: base,
                                      people: clocks.splitClocks(task, onSplit[task.uid] ?? []))
            assignments[index].cost = costs.cost
            assignments[index].actualCost = costs.actual
            tasks[row].cost += costs.cost
            tasks[row].actualCost += costs.actual
            if !inactive[row] { byResource[assignment.resourceUID, default: 0] += costs.cost }
        }
        for row in tasks.indices.reversed() {
            guard let parent = parents[row], !inactive[row] || !hasActive[parent] else { continue }
            tasks[parent].cost += tasks[row].cost
            tasks[parent].actualCost += tasks[row].actualCost
        }
        for row in resources.indices { resources[row].cost = byResource[resources[row].uid] ?? 0 }
    }
}
