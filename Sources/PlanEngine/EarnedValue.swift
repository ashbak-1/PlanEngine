// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// How a task's earned value is measured (Project XML `EarnedValueMethod`, SPEC 5.9).
public enum EarnedValueMethod: Int, CaseIterable, Sendable, Hashable {
    case percentComplete = 0
    case physicalPercentComplete = 1

    public var name: String { self == .percentComplete ? "% Complete" : "Physical % Complete" }
}

/// Earned value at the status date (SPEC 5.9). Money in currency units.
public struct EarnedValue: Hashable, Sendable {
    /// Budgeted cost of work scheduled: the planned value.
    public var bcws: Double
    /// Budgeted cost of work performed: the earned value.
    public var bcwp: Double
    /// Actual cost of work performed.
    public var acwp: Double
    /// Budget at completion: the cost in the earned value baseline.
    public var bac: Double

    public init(bcws: Double = 0, bcwp: Double = 0, acwp: Double = 0, bac: Double = 0) {
        self.bcws = bcws
        self.bcwp = bcwp
        self.acwp = acwp
        self.bac = bac
    }

    public static let zero = EarnedValue()

    /// Schedule variance.
    public var sv: Double { bcwp - bcws }
    /// Cost variance.
    public var cv: Double { bcwp - acwp }
    /// Schedule performance index; 0 when nothing was planned yet, as Project shows it.
    public var spi: Double { bcws == 0 ? 0 : bcwp / bcws }
    /// Cost performance index; 0 when nothing was spent yet.
    public var cpi: Double { acwp == 0 ? 0 : bcwp / acwp }
    public var svPercent: Double { bcws == 0 ? 0 : sv / bcws * 100 }
    public var cvPercent: Double { bcwp == 0 ? 0 : cv / bcwp * 100 }
    /// An assignment's estimate at completion: ACWP + (BAC − BCWP) / CPI, taking CPI as 1 while it is 0.
    public var eac: Double { cpi == 0 ? acwp + (bac - bcwp) : acwp + (bac - bcwp) / cpi }
    /// An assignment's variance at completion.
    public var vac: Double { bac - eac }
    /// The estimate at completion of a task or a resource. While its CPI is 0 that is what it costs now, and not its budget.
    public func eac(costing cost: Double) -> Double { cpi == 0 ? cost : eac }
    /// The variance at completion of a task or a resource.
    public func vac(costing cost: Double) -> Double { bac - eac(costing: cost) }
    /// To-complete performance index: (BAC − BCWP) / (BAC − ACWP).
    public var tcpi: Double { bac == acwp ? 0 : (bac - bcwp) / (bac - acwp) }

    public static func + (a: EarnedValue, b: EarnedValue) -> EarnedValue {
        EarnedValue(bcws: a.bcws + b.bcws, bcwp: a.bcwp + b.bcwp, acwp: a.acwp + b.acwp, bac: a.bac + b.bac)
    }
}

/// Money that accrues over a span: some at its start, some spread over its
/// working time, some at its end (SPEC 5.9).
struct Accrual {
    var atStart: Double
    var spread: Double
    var atEnd: Double

    /// Splits `total` into the up-front and end amounts given, and the rest spread.
    init(total: Double, upFront: Double, atEnd: Double) {
        let start = min(max(0, upFront), max(0, total))
        let end = min(max(0, atEnd), max(0, total - start))
        self.atStart = start
        self.atEnd = end
        self.spread = max(0, total - start - end)
    }

    /// How much has accrued by `date` over `start` to `finish` on `clock`.
    func accrued(from start: WallTime, to finish: WallTime, at date: WallTime, on clock: WorkingTime) -> Double {
        guard date >= start else { return 0 }
        if date >= finish { return atStart + spread + atEnd }
        let whole = clock.workingMinutes(from: start, to: finish)
        let fraction: Double
        if whole > 0 {
            fraction = Double(clock.workingMinutes(from: start, to: date)) / Double(whole)
        } else {
            fraction = Double(date.minutes - start.minutes) / Double(max(1, finish.minutes - start.minutes))
        }
        return atStart + spread * min(1, max(0, fraction))
    }
}

extension Project {
    /// Fills in the earned value of every task, assignment and resource from the plan as it stands (SPEC 5.9). Rescheduling does so too.
    public mutating func calculateEarnedValue() { EarnedValueCalculator.apply(to: &self, clocks: ClockFactory(project: self)) }
}

/// Fills in every task's, assignment's and resource's earned value (SPEC 5.9).
struct EarnedValueCalculator {
    let project: Project
    let clocks: ClockFactory
    var resources: [Int: Resource] = [:]

    init(project: Project, clocks: ClockFactory) {
        self.project = project
        self.clocks = clocks
        for resource in project.resources { resources[resource.uid] = resource }
    }

    static func apply(to project: inout Project, clocks: ClockFactory) {
        let calculator = EarnedValueCalculator(project: project, clocks: clocks)
        calculator.fill(&project)
    }

    func fill(_ project: inout Project) {
        let number = project.earnedValueBaseline
        let date = project.earnedValueDate
        var byTask: [Int: [Int]] = [:]
        for index in project.assignments.indices { byTask[project.assignments[index].taskUID, default: []].append(index) }

        // Assignments and leaf tasks.
        for index in project.tasks.indices where !project.tasks[index].isSummary {
            let task = project.tasks[index]
            // Neither a budget nor anything done: nothing earned, planned or spent.
            if task.baselines[number] == nil && task.actualStart == nil
                && !(byTask[task.uid] ?? []).contains(where: { project.assignments[$0].baselines[number] != nil }) {
                for row in byTask[task.uid] ?? [] { project.assignments[row].earnedValue = .zero }
                project.tasks[index].earnedValue = .zero
                continue
            }
            for row in byTask[task.uid] ?? [] {
                project.assignments[row].earnedValue = shown(assignmentValue(project.assignments[row], of: task, baseline: number, at: date), for: project.assignments[row])
            }
            project.tasks[index].earnedValue = taskValue(task, assignments: (byTask[task.uid] ?? []).map { project.assignments[$0] },
                                                         baseline: number, at: date)
        }

        // Summaries, deepest first: their subtasks added up.
        let parents = project.parentIndices()
        var children: [Int: [Int]] = [:]
        for index in project.tasks.indices { if let parent = parents[index] { children[parent, default: []].append(index) } }
        for index in project.tasks.indices.reversed() where project.tasks[index].isSummary {
            var total = (children[index] ?? []).reduce(EarnedValue.zero) { $0 + project.tasks[$1].earnedValue }
            if let cost = project.tasks[index].baselines[number]?.cost { total.bac = cost }
            // What its own people were to do and have done counts for the summary too, but what they
            // have cost only for them (T-009: Manager 360, not in Stage's ACWP; PP-11).
            for row in byTask[project.tasks[index].uid] ?? [] {
                let own = assignmentValue(project.assignments[row], of: project.tasks[index], baseline: number, at: date)
                project.assignments[row].earnedValue = shown(own, for: project.assignments[row])
                total.bcws += own.bcws
                total.bcwp += own.bcwp
            }
            project.tasks[index].earnedValue = total
        }

        // Resources: their assignments added up.
        var byResource: [Int: EarnedValue] = [:]
        for assignment in project.assignments {
            byResource[assignment.resourceUID] = (byResource[assignment.resourceUID] ?? .zero) + assignment.earnedValue
        }
        for index in project.resources.indices {
            project.resources[index].earnedValue = byResource[project.resources[index].uid] ?? .zero
        }
    }

    /// An assignment of a cost resource shows nothing planned, earned or spent, and so neither does the resource. Its task counts them all the same (CONFORMANCE.md 3.31).
    private func shown(_ value: EarnedValue, for assignment: Assignment) -> EarnedValue {
        resources[assignment.resourceUID]?.type == .cost ? EarnedValue(bac: value.bac) : value
    }

    /// The per-use costs of a task's assignments: charged at the start.
    func perUse(_ assignments: [Assignment]) -> Double {
        assignments.reduce(0) { $0 + (resources[$1.resourceUID]?.perUseCost(units: $1.units) ?? 0) }
    }

    /// Where the task's actual progress has reached: its actual finish, or its
    /// start plus % complete of its working span.
    func progressReached(_ task: PlanTask, on clock: WorkingTime) -> WallTime? {
        guard let started = task.actualStart else { return nil }
        if let done = task.actualFinish { return done }
        let clock = task.duration.isElapsed ? clocks.elapsed : clock
        let span = clock.workingMinutes(from: started, to: max(started, task.finish))
        return clock.addWorking(started, Int(rounding: Double(span) * task.doneShare))
    }

    /// The share of the task earned by `date` with % complete (SPEC 5.9): the part
    /// of its progress made by then (E-011: 100% of a 7-day task measured after 3
    /// days earns 3/7); 0 before the actual start (E-005).
    func earnedFraction(_ task: PlanTask, at date: WallTime?, on clock: WorkingTime) -> Double {
        let whole = Double(task.earnedPercent) / 100
        guard let date else { return whole }
        guard let started = task.actualStart, date > started, whole > 0 else { return 0 }
        guard let reached = progressReached(task, on: clock), date < reached else { return whole }
        let span = clock.workingMinutes(from: started, to: max(started, task.actualFinish ?? task.finish))
        guard span > 0 else { return whole }
        return min(whole, Double(clock.workingMinutes(from: started, to: date)) / Double(span))
    }

    /// BCWP with physical % complete: that share of the budget, flat, whatever the
    /// status date and whether the task has started (Project run 2f: E-004, E-009
    /// before the start, E-014, E-017 not started; E-009's per-use cost is not
    /// earned up front). Nil with % complete.
    func physicalEarned(_ task: PlanTask, bac: Double) -> Double? {
        guard task.earnedValueMethod == .physicalPercentComplete else { return nil }
        return bac * Double(task.physicalPercentComplete) / 100
    }

    /// The baseline cost earned at `fraction` of the way through the baseline: up-front
    /// amounts once anything is earned, the spread part in proportion, end amounts at
    /// 100% (E-002: a start-accrued fixed cost is all earned at 30%).
    func earned(_ planned: Accrual, fraction: Double) -> Double {
        if fraction <= 0 { return 0 }
        if fraction >= 1 { return planned.atStart + planned.spread + planned.atEnd }
        return planned.atStart + planned.spread * fraction
    }

    func taskValue(_ task: PlanTask, assignments: [Assignment], baseline number: Int, at date: WallTime?) -> EarnedValue {
        let baseline = task.baselines[number]
        let bac = baseline?.cost ?? 0
        var value = EarnedValue(bac: bac)
        let clock = clocks.base(task)
        let fixedAtStart = task.fixedCostAccrual == .start ? task.fixedCost : 0
        let fixedAtEnd = task.fixedCostAccrual == .end ? task.fixedCost : 0
        let planned = Accrual(total: bac, upFront: perUse(assignments) + fixedAtStart, atEnd: fixedAtEnd)
        value.bcwp = physicalEarned(task, bac: bac) ?? earned(planned, fraction: earnedFraction(task, at: date, on: clock))
        guard let date else { return value }
        if let start = baseline?.start, let finish = baseline?.finish, bac != 0 {
            value.bcws = planned.accrued(from: start, to: max(start, finish), at: date, on: clock)
        }
        if let started = task.actualStart, let reached = progressReached(task, on: clock) {
            // A cost resource's actual cost is not in ACWP (run 2f: R-001, R-012, R-015).
            let costResources = assignments.filter { resources[$0.resourceUID]?.type == .cost }
                .reduce(0) { $0 + $1.actualCost }
            var spent = task.actualCost - costResources
            if task.fixedCostAccrual == .prorated && !task.isFinished && task.percentComplete > 0
                && clock.workingMinutes(from: started, to: reached) == 0 {
                // With no working time to spread it over, a prorated fixed cost counts in
                // full (X-011 Task 28, a milestone; X-026 Task 25, at a weekend).
                spent += task.fixedCost - SchedulingRun.actualFixedCost(task)
            }
            let actual = Accrual(total: spent, upFront: perUse(assignments) + fixedAtStart,
                                 atEnd: task.isFinished ? fixedAtEnd : 0)
            value.acwp = actual.accrued(from: started, to: max(started, reached), at: date, on: clock)
        }
        return value
    }

    func assignmentValue(_ assignment: Assignment, of task: PlanTask, baseline number: Int, at date: WallTime?) -> EarnedValue {
        let baseline = assignment.baselines[number]
        let bac = baseline?.cost ?? 0
        var value = EarnedValue(bac: bac)
        let clock = clocks.base(task)
        let upFront = resources[assignment.resourceUID]?.perUseCost(units: assignment.units) ?? 0
        value.bcwp = physicalEarned(task, bac: bac)
            ?? earned(Accrual(total: bac, upFront: upFront, atEnd: 0), fraction: earnedFraction(task, at: date, on: clock))
        guard let date else { return value }
        let taskBaseline = task.baselines[number]
        if let start = baseline?.start ?? taskBaseline?.start, let finish = baseline?.finish ?? taskBaseline?.finish, bac != 0 {
            value.bcws = Accrual(total: bac, upFront: upFront, atEnd: 0)
                .accrued(from: start, to: max(start, finish), at: date, on: clock)
        }
        if let started = task.actualStart, let reached = progressReached(task, on: clock),
           resources[assignment.resourceUID]?.type != .cost {
            value.acwp = Accrual(total: assignment.actualCost, upFront: upFront, atEnd: 0)
                .accrued(from: started, to: max(started, reached), at: date, on: clock)
        }
        return value
    }
}
