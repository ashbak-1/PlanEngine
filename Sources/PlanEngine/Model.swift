// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// How a link ties two tasks together. Raw values are Project XML's.
public enum LinkType: Int, CaseIterable, Sendable, Hashable {
    case finishToFinish = 0
    case finishToStart = 1
    case startToFinish = 2
    case startToStart = 3

    public var code: String {
        switch self {
        case .finishToFinish: return "FF"
        case .finishToStart: return "FS"
        case .startToFinish: return "SF"
        case .startToStart: return "SS"
        }
    }

    public var name: String {
        switch self {
        case .finishToFinish: return "Finish-to-Finish"
        case .finishToStart: return "Finish-to-Start"
        case .startToFinish: return "Start-to-Finish"
        case .startToStart: return "Start-to-Start"
        }
    }

    public init?(code: String) {
        guard let match = LinkType.allCases.first(where: { $0.code == code.uppercased() }) else { return nil }
        self = match
    }

    /// Whether the link is measured from the predecessor's start (SS, SF).
    public var fromStart: Bool { self == .startToStart || self == .startToFinish }
    /// Whether the link limits the successor's finish (FF, SF).
    public var toFinish: Bool { self == .finishToFinish || self == .startToFinish }
}

/// A lag Project stores as a percentage of the predecessor's duration (`linkLag` is
/// the percentage, format 19 or 20 elapsed). Scheduled as that share of the
/// predecessor's duration since phase 2 (SPEC 5.4).
public struct PercentLag: Hashable, Sendable {
    public var linkLag: Int
    public var format: Int

    public init(linkLag: Int, format: Int) {
        self.linkLag = linkLag
        self.format = format
    }
}

/// A link from a predecessor to the task that holds it.
public struct Dependency: Hashable, Sendable {
    public var predecessorUID: Int
    public var type: LinkType
    /// Working or elapsed lag; negative for a lead.
    public var lag: PlanDuration
    public var percentLag: PercentLag?
    public var passThrough: [PassThrough]

    public init(predecessorUID: Int, type: LinkType = .finishToStart, lag: PlanDuration = .zero,
                percentLag: PercentLag? = nil, passThrough: [PassThrough] = []) {
        self.predecessorUID = predecessorUID
        self.type = type
        self.lag = lag
        self.percentLag = percentLag
        self.passThrough = passThrough
    }
}

/// Project XML's `ConstraintType` values.
public enum ConstraintKind: Int, CaseIterable, Sendable, Hashable {
    case asSoonAsPossible = 0
    case asLateAsPossible = 1
    case mustStartOn = 2
    case mustFinishOn = 3
    case startNoEarlierThan = 4
    case startNoLaterThan = 5
    case finishNoEarlierThan = 6
    case finishNoLaterThan = 7

    public var needsDate: Bool { self != .asSoonAsPossible && self != .asLateAsPossible }

    /// The four kinds that can win over links when constraint dates are honoured (SPEC 6.4).
    var isHard: Bool { self == .mustStartOn || self == .mustFinishOn || self == .startNoLaterThan || self == .finishNoLaterThan }

    public var shortName: String {
        ["ASAP", "ALAP", "MSO", "MFO", "SNET", "SNLT", "FNET", "FNLT"][rawValue]
    }

    public var name: String {
        ["As Soon As Possible", "As Late As Possible", "Must Start On", "Must Finish On",
         "Start No Earlier Than", "Start No Later Than", "Finish No Earlier Than", "Finish No Later Than"][rawValue]
    }
}

public struct Constraint: Hashable, Sendable {
    public var kind: ConstraintKind
    public var date: WallTime?

    public init(_ kind: ConstraintKind, date: WallTime? = nil) {
        self.kind = kind
        self.date = date
    }

    public static let asSoonAsPossible = Constraint(.asSoonAsPossible)
}

/// When a task's fixed cost, or a resource's cost, counts as spent (Project XML
/// `FixedCostAccrual` and `AccrueAt`). Project 16
/// reads and writes 1 start, 2 end, 3 prorated, as its `PjAccrueAt` values, not the
/// order Microsoft's element page gives (Project run 2, family E; SPEC 4.4).
public enum CostAccrual: Int, CaseIterable, Sendable, Hashable {
    case start = 1
    case prorated = 3
    case end = 2

    public var name: String {
        switch self {
        case .start: return "Start"
        case .prorated: return "Prorated"
        case .end: return "End"
        }
    }
}

/// Project XML's task `Type` values.
public enum TaskType: Int, CaseIterable, Sendable, Hashable {
    case fixedUnits = 0
    case fixedDuration = 1
    case fixedWork = 2

    public var name: String { ["Fixed Units", "Fixed Duration", "Fixed Work"][rawValue] }
}

/// A saved snapshot of a task's dates and amounts (SPEC 4.6).
public struct Baseline: Hashable, Sendable {
    public var start: WallTime?
    public var finish: WallTime?
    public var duration: PlanDuration?
    /// Minutes of work.
    public var work: Int?
    /// In currency units.
    public var cost: Double?
    public var passThrough: [PassThrough]

    public init(start: WallTime? = nil, finish: WallTime? = nil, duration: PlanDuration? = nil,
                work: Int? = nil, cost: Double? = nil, passThrough: [PassThrough] = []) {
        self.start = start
        self.finish = finish
        self.duration = duration
        self.work = work
        self.cost = cost
        self.passThrough = passThrough
    }
}

public struct PlanTask: Identifiable, Hashable, Sendable {
    // Entered
    public var uid: Int
    public var name: String
    /// 1 for a top-level task.
    public var outlineLevel: Int
    public var type: TaskType
    public var isEffortDriven: Bool
    public var duration: PlanDuration {
        // A new length moves the finish a manual task was given.
        didSet { if duration.minutes != oldValue.minutes { manualFinish = nil; actualDuration = nil } }
    }
    /// Project's Milestone flag. A zero-length task is drawn as a milestone either way.
    public var isMilestone: Bool
    public var priority: Int
    public var constraint: Constraint
    public var deadline: WallTime?
    /// A task calendar, or nil to use the project calendar.
    public var calendarUID: Int?
    public var percentComplete: Int {
        didSet { if percentComplete != oldValue { actualDuration = nil } }
    }
    /// The working minutes a started task has done, where % complete, a whole number, only says so
    /// roughly (SPEC 6.5). Nil: % complete of the duration. A new duration or % complete clears it.
    public var actualDuration: Int?
    public var actualStart: WallTime?
    public var actualFinish: WallTime?
    public var notes: String
    public var hyperlink: Hyperlink?
    public var predecessors: [Dependency]
    /// Baseline number (0 to 10) to baseline.
    public var baselines: [Int: Baseline]
    /// A manually scheduled task keeps `manualStart` whatever its links say (SPEC 6.9).
    public var isManual: Bool
    /// An inactive task stays in the plan but its progress cannot be edited (SPEC 6.12).
    public var isActive: Bool
    public var manualStart: WallTime?
    /// The finish a manually scheduled task was given with its start. Nil, or once it has
    /// started, it finishes where its duration ends.
    public var manualFinish: WallTime?
    /// Schedule on the task calendar only, not the resources' (SPEC 6.6).
    public var ignoresResourceCalendars: Bool
    /// Added to the early start by levelling, or, negative, to the finish in a plan scheduled from its finish (SPEC 6.10, 7.1).
    public var levelingDelay: PlanDuration
    /// In currency units.
    public var fixedCost: Double
    public var fixedCostAccrual: CostAccrual
    /// Entered by hand for earned value; 0 to 100 (SPEC 5.9).
    public var physicalPercentComplete: Int
    public var earnedValueMethod: EarnedValueMethod
    /// Values in custom fields by Project field number (SPEC 5.12); formula fields
    /// are recalculated with the schedule.
    public var customValues: [Int: CustomValue]
    /// The summary row of a recurring task, or one of its occurrences (SPEC 7.6).
    public var isRecurring: Bool
    /// What a recurring task's occurrences were made from, on its summary row. Project XML has no place for it.
    public var recurrence: RecurringPattern?
    /// Where the work stops and for how long (SPEC 6.15). Not saved in Project XML
    /// yet: Project keeps splits in timephased data.
    public var splits: [TaskSplit]
    public var passThrough: [PassThrough]

    // Calculated by the scheduler
    public var start: WallTime
    public var finish: WallTime
    public var earlyStart: WallTime
    public var earlyFinish: WallTime
    public var lateStart: WallTime
    public var lateFinish: WallTime
    /// Working minutes; negative when the task is late against a constraint or deadline.
    public var totalSlack: Int
    public var freeSlack: Int
    public var isCritical: Bool
    public var isSummary: Bool
    /// Minutes of work over all assignments.
    public var work: Int
    /// In currency units (SPEC 5.6).
    public var cost: Double
    public var actualCost: Double
    /// At the status date (SPEC 5.9).
    public var earnedValue: EarnedValue

    public var id: Int { uid }

    /// The share of its duration a task has done, 0 to 1.
    public var doneShare: Double {
        if let actualDuration, duration.minutes > 0 { return min(1, Double(actualDuration) / Double(duration.minutes)) }
        return Double(percentComplete) / 100
    }

    public init(uid: Int, name: String, outlineLevel: Int = 1,
                duration: PlanDuration = PlanDuration(minutes: 480, unit: .days),
                start: WallTime = WallTime(minutes: 0)) {
        self.uid = uid
        self.name = name
        self.outlineLevel = outlineLevel
        self.type = .fixedUnits
        self.isEffortDriven = false
        self.duration = duration
        self.isMilestone = duration.minutes == 0
        self.priority = 500
        self.constraint = .asSoonAsPossible
        self.deadline = nil
        self.calendarUID = nil
        self.percentComplete = 0
        self.actualDuration = nil
        self.actualStart = nil
        self.actualFinish = nil
        self.notes = ""
        self.hyperlink = nil
        self.predecessors = []
        self.baselines = [:]
        self.isManual = false
        self.isActive = true
        self.manualStart = nil
        self.manualFinish = nil
        self.ignoresResourceCalendars = false
        self.levelingDelay = PlanDuration(minutes: 0, unit: .days, isElapsed: true)
        self.fixedCost = 0
        self.fixedCostAccrual = .prorated
        self.physicalPercentComplete = 0
        self.earnedValueMethod = .percentComplete
        self.splits = []
        self.customValues = [:]
        self.isRecurring = false
        self.recurrence = nil
        self.passThrough = []
        self.start = start
        self.finish = start
        self.earlyStart = start
        self.earlyFinish = start
        self.lateStart = start
        self.lateFinish = start
        self.totalSlack = 0
        self.freeSlack = 0
        self.isCritical = false
        self.isSummary = false
        self.work = 0
        self.cost = 0
        self.actualCost = 0
        self.earnedValue = .zero
    }

    /// The percentage earned value is measured by (SPEC 5.9).
    public var earnedPercent: Int {
        earnedValueMethod == .physicalPercentComplete ? physicalPercentComplete : percentComplete
    }

    /// Drawn as a diamond: a non-summary task with no duration or with the Milestone flag.
    public var isShownAsMilestone: Bool { !isSummary && (duration.minutes == 0 || isMilestone) }

    public var isFinished: Bool { actualFinish != nil || percentComplete >= 100 }
}

/// Project XML resource `Type`, plus `IsCostResource`.
public enum ResourceType: Int, CaseIterable, Sendable, Hashable {
    case material = 0
    case work = 1
    case cost = 2

    public var name: String { ["Material", "Work", "Cost"][rawValue] }
}

public struct Resource: Identifiable, Hashable, Sendable {
    public var uid: Int
    public var name: String
    public var type: ResourceType
    public var initials: String
    public var group: String
    public var email: String
    public var materialLabel: String
    /// 1.0 is 100%.
    public var maxUnits: Double
    /// The resource's own calendar; its tasks are scheduled on it (SPEC 6.6).
    public var calendarUID: Int?
    public var notes: String
    public var hyperlink: Hyperlink?
    /// Per hour for a work resource, per unit for a material resource (SPEC 4.7).
    public var standardRate: Double
    public var overtimeRate: Double
    public var costPerUse: Double
    /// How Project shows the rate (Project XML `StandardRateFormat`); 2 is per hour.
    public var standardRateFormat: Int
    /// When its cost becomes actual cost (SPEC 5.6).
    public var accrual: CostAccrual
    /// Cost rate tables A to E (0 to 4) with their dated rates (SPEC 5.10). Empty
    /// when the plan has none: table A is then the rates above.
    public var rates: [RateEntry]
    /// Units available by date (SPEC 5.11); empty means `maxUnits` throughout.
    public var availability: [AvailabilityPeriod]
    /// Values in custom fields by Project field number (SPEC 5.12); formula fields
    /// are recalculated with the schedule.
    public var customValues: [Int: CustomValue]
    public var passThrough: [PassThrough]

    // Calculated (SPEC 5.6, 5.7)
    public var cost: Double
    /// Minutes of work over all assignments.
    public var work: Int
    /// The highest units booked on any day; 1.0 is 100%.
    public var peakUnits: Double
    public var isOverallocated: Bool
    /// Its assignments' earned value added up (SPEC 5.9).
    public var earnedValue: EarnedValue

    public var id: Int { uid }

    public init(uid: Int, name: String, type: ResourceType = .work) {
        self.uid = uid
        self.name = name
        self.type = type
        self.initials = String(name.prefix(1))
        self.group = ""
        self.email = ""
        self.materialLabel = ""
        self.maxUnits = 1
        self.calendarUID = nil
        self.notes = ""
        self.hyperlink = nil
        self.standardRate = 0
        self.overtimeRate = 0
        self.costPerUse = 0
        self.standardRateFormat = type == .material ? 8 : 2
        self.accrual = .prorated
        self.rates = []
        self.availability = []
        self.customValues = [:]
        self.passThrough = []
        self.cost = 0
        self.work = 0
        self.peakUnits = 0
        self.isOverallocated = false
        self.earnedValue = .zero
    }

    /// The per-use cost an assignment at these units is charged (SPEC 5.6).
    public func perUseCost(units: Double) -> Double {
        switch type {
        case .work: return costPerUse * units
        case .material: return costPerUse
        case .cost: return 0
        }
    }

    /// The dated rates of cost rate table `table` (0 is A), earliest first (SPEC 5.10).
    /// Table A with at most one rate is the resource's own rates, so editing those
    /// edits it; a table the plan doesn't have falls back to table A.
    public func rateEntries(table: Int) -> [RateEntry] {
        let own = rates.filter { $0.table == table }
            .sorted { ($0.from?.minutes ?? Int.min) < ($1.from?.minutes ?? Int.min) }
        if table == 0 && own.count <= 1 {
            return [RateEntry(table: 0, standardRate: standardRate, standardRateFormat: standardRateFormat,
                              overtimeRate: overtimeRate, overtimeRateFormat: own.first?.overtimeRateFormat ?? passThrough.value("OvertimeRateFormat").flatMap { Int($0) } ?? 2,
                              costPerUse: costPerUse)]
        }
        return own.isEmpty ? rateEntries(table: 0) : own
    }

    /// The units available at `t` (SPEC 5.11).
    public func availableUnits(at t: WallTime) -> Double {
        for period in availability {
            if let from = period.from, t < from { continue }
            if let to = period.to, t >= to { continue }
            return period.units
        }
        return maxUnits
    }
}

/// One dated rate in a cost rate table (SPEC 5.10). `from` nil: from the start of
/// time; `to` nil: on and on. Rates are per hour (work) or per unit (material);
/// `costPerUse` is in currency units.
public struct RateEntry: Hashable, Sendable {
    public var table: Int
    public var from: WallTime?
    public var to: WallTime?
    public var standardRate: Double
    public var standardRateFormat: Int
    public var overtimeRate: Double
    public var overtimeRateFormat: Int
    public var costPerUse: Double

    public init(table: Int, from: WallTime? = nil, to: WallTime? = nil, standardRate: Double, standardRateFormat: Int = 2,
                overtimeRate: Double = 0, overtimeRateFormat: Int = 2, costPerUse: Double = 0) {
        self.table = table
        self.from = from
        self.to = to
        self.standardRate = standardRate
        self.standardRateFormat = standardRateFormat
        self.overtimeRate = overtimeRate
        self.overtimeRateFormat = overtimeRateFormat
        self.costPerUse = costPerUse
    }

    func covers(_ t: WallTime) -> Bool {
        if let from, t < from { return false }
        if let to, t >= to { return false }
        return true
    }
}

/// Units a resource has from `from` to `to` (SPEC 5.11); nil ends are open.
public struct AvailabilityPeriod: Hashable, Sendable {
    public var from: WallTime?
    public var to: WallTime?
    public var units: Double

    public init(from: WallTime?, to: WallTime?, units: Double) {
        self.from = from
        self.to = to
        self.units = units
    }
}

/// How an assignment's work is spread over its time (SPEC 6.14; Project XML `WorkContour`).
public enum WorkContour: Int, CaseIterable, Sendable, Hashable {
    case flat = 0, backLoaded, frontLoaded, doublePeak, earlyPeak, latePeak, bell, turtle

    public var name: String {
        ["Flat", "Back Loaded", "Front Loaded", "Double Peak", "Early Peak", "Late Peak", "Bell", "Turtle"][rawValue]
    }

    /// The share of the assignment's units worked in each tenth of its time, as
    /// Project 16 saved them (run 2, C family timephased work).
    public var tenths: [Double] {
        switch self {
        case .flat: return Array(repeating: 1, count: 10)
        case .backLoaded: return [0.10, 0.15, 0.25, 0.50, 0.50, 0.75, 0.75, 1, 1, 1]
        case .frontLoaded: return [1, 1, 1, 0.75, 0.75, 0.50, 0.50, 0.25, 0.15, 0.10]
        case .doublePeak: return [0.25, 0.50, 1, 0.50, 0.25, 0.25, 0.50, 1, 0.50, 0.25]
        case .earlyPeak: return [0.25, 0.50, 1, 1, 0.75, 0.50, 0.50, 0.25, 0.15, 0.10]
        case .latePeak: return [0.10, 0.15, 0.25, 0.50, 0.50, 0.75, 1, 1, 0.50, 0.25]
        case .bell: return [0.10, 0.20, 0.40, 0.80, 1, 1, 0.80, 0.40, 0.20, 0.10]
        case .turtle: return [0.25, 0.50, 0.75, 1, 1, 1, 1, 0.75, 0.50, 0.25]
        }
    }

    /// The average share: the assignment takes 1/average times as long as flat.
    public var average: Double { shape.average }

    /// The share of the work done when `x` (0 to 1) of the assignment's time has passed.
    public func done(at x: Double) -> Double { shape.done(at: x) }

    private static let shapes = WorkContour.allCases.map { WorkShape(shares: $0.tenths.map { (1, $0) }) }

    /// The contour as a shape.
    public var shape: WorkShape { WorkContour.shapes[rawValue] }
}

/// How an assignment's work is spread over its time: steps of time, each with the share
/// of the assignment's units at work in it (SPEC 6.14). Project's own contours have ten
/// equal steps; work spread by hand or by progress has as many as it needs.
public struct WorkShape: Hashable, Sendable {
    /// Where each step ends, as a share (0 to 1) of the whole time.
    public let ends: [Double]
    /// The share of the units worked in each step.
    public let shares: [Double]
    /// The average share over the whole time.
    public let average: Double
    /// The steps' lengths added up, in the unit they were given in.
    public let length: Double
    /// Share-weighted time up to each step's start, one more than there are steps.
    private let reached: [Double]

    /// Steps in order, each with its length in any one unit and its share of the units.
    public init(shares steps: [(length: Double, share: Double)]) {
        let total = steps.reduce(0) { $0 + $1.length }
        var ends: [Double] = [], reached = [0.0], time = 0.0
        for step in steps {
            time += step.length
            ends.append(total > 0 ? time / total : 1)
            reached.append(reached.last! + step.length * step.share)
        }
        self.ends = ends
        self.shares = steps.map(\.share)
        self.average = total > 0 ? reached.last! / total : 1
        self.length = total
        self.reached = reached
    }

    /// The step at work just after `x`.
    private func step(at x: Double) -> Int {
        var low = 0, high = ends.count - 1
        while low < high {
            let middle = (low + high) / 2
            if ends[middle] <= x + 1e-9 { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The share of the work done when `x` (0 to 1) of the time has passed.
    public func done(at x: Double) -> Double {
        guard x > 0, let all = reached.last, all > 0 else { return 0 }
        guard x < 1 else { return 1 }
        let step = step(at: x)
        let from = step == 0 ? 0 : ends[step - 1]
        let part = ends[step] > from ? (x - from) / (ends[step] - from) : 1
        return (reached[step] + (reached[step + 1] - reached[step]) * min(1, part)) / all
    }

    /// The highest share worked between `x0` and `x1` (0 to 1) of the time.
    public func peak(from x0: Double, to x1: Double) -> Double {
        guard !shares.isEmpty else { return 1 }
        let first = step(at: x0)
        var best = shares[first], index = first + 1
        while index < shares.count, ends[index - 1] < x1 - 1e-9 {
            best = max(best, shares[index])
            index += 1
        }
        return best
    }
}

/// A stop in a task's work (SPEC 6.15): after `offset` working minutes of work,
/// the task stops for `length` working minutes.
public struct TaskSplit: Hashable, Sendable {
    public var offset: Int
    public var length: Int
    /// How much of `length` levelling made, which is the last of it (SPEC 7.1). Clearing levelling,
    /// or levelling again, takes only this away. Project XML has no place for it; an `.mpp` file has.
    public var levelingLength: Int

    public init(offset: Int, length: Int, levelingLength: Int = 0) {
        self.offset = offset
        self.length = length
        self.levelingLength = levelingLength
    }
}

public struct Assignment: Identifiable, Hashable, Sendable {
    public var uid: Int
    public var taskUID: Int
    public var resourceUID: Int
    /// 1.0 is 100%.
    public var units: Double
    /// Minutes of work. A material's is its quantity, an hour for each unit (SPEC 5.6).
    public var work: Int
    /// The amount, for a cost resource (SPEC 5.6).
    public var costAmount: Double
    /// Minutes of the work done as overtime (SPEC 5.10); part of `work`.
    public var overtimeWork: Int
    /// The cost rate table it is charged at, 0 (A) to 4 (E) (SPEC 5.10).
    public var costRateTable: Int
    public var contour: WorkContour
    /// How its work is spread when no contour says it: edited by hand, or read from the
    /// file's timephased data (SPEC 6.14). Nil follows `contour`.
    public var customShape: WorkShape?
    /// Working minutes, on the assignment's calendar, it starts after its task does: as
    /// entered (Assignment Delay), and as levelling added.
    public var delay: Int
    public var levelingDelay: Int
    /// Baseline number (0 to 10) to the assignment's saved dates, work and cost (SPEC 4.7).
    public var baselines: [Int: Baseline]
    public var hyperlink: Hyperlink?
    public var passThrough: [PassThrough]

    // Calculated
    /// When this assignment works, on its own calendar (SPEC 6.6). Scheduling again starts from both: they alone say how
    /// far fixed work is spread, and when somebody on a task of fixed duration is there (SPEC 5.5).
    public var start: WallTime
    public var finish: WallTime
    public var cost: Double
    public var actualCost: Double
    public var earnedValue: EarnedValue

    public var id: Int { uid }

    /// How the work is spread over the assignment's time.
    public var shape: WorkShape { customShape ?? contour.shape }
    /// Whether it works at its full units all the way through.
    public var isFlat: Bool { customShape == nil && contour == .flat }

    public init(uid: Int, taskUID: Int, resourceUID: Int, units: Double = 1, work: Int = 0) {
        self.uid = uid
        self.taskUID = taskUID
        self.resourceUID = resourceUID
        self.units = units
        self.work = work
        self.costAmount = 0
        self.overtimeWork = 0
        self.costRateTable = 0
        self.contour = .flat
        self.customShape = nil
        self.delay = 0
        self.levelingDelay = 0
        self.baselines = [:]
        self.hyperlink = nil
        self.passThrough = []
        self.start = WallTime(minutes: 0)
        self.finish = WallTime(minutes: 0)
        self.cost = 0
        self.actualCost = 0
        self.earnedValue = .zero
    }
}

/// Something the reader dropped or approximated, or the scheduler had to work around.
public struct PlanWarning: Hashable, Sendable, CustomStringConvertible {
    public enum Kind: Hashable, Sendable {
        case other
        /// A link into `successor` names a task that isn't in the plan, or the task itself.
        case unknownPredecessor(Int, successor: Int)
        /// The link is part of a loop.
        case loop(predecessor: Int, successor: Int)
    }

    public var message: String
    public var kind: Kind

    public init(_ message: String, kind: Kind = .other) {
        self.message = message
        self.kind = kind
    }

    public var description: String { message }
}

/// A whole plan (SPEC 4.2).
public struct Project: Hashable, Sendable {
    public var name: String
    public var title: String
    public var startDate: WallTime
    /// The date earned value is measured at; `currentDate` when there is none (SPEC 5.9).
    public var statusDate: WallTime?
    /// Project's "current date", saved in the file.
    public var currentDate: WallTime?
    /// The baseline earned value is measured against, 0 to 10.
    public var earnedValueBaseline: Int
    /// The method new tasks get.
    public var defaultEarnedValueMethod: EarnedValueMethod
    /// False to schedule backwards from `finishDate` (SPEC 6.1, 6.11).
    public var scheduleFromStart: Bool
    public var calendarUID: Int
    /// Minutes from midnight.
    public var defaultStartTime: Int
    public var defaultFinishTime: Int
    public var minutesPerDay: Int
    public var minutesPerWeek: Int
    public var daysPerMonth: Int
    public var honorConstraints: Bool
    /// "Split in-progress tasks": what is left of a started task waits for its predecessors (SPEC 6.5).
    public var splitsInProgressTasks: Bool
    /// Days.
    public var criticalSlackLimit: Int
    /// Every chain ends critical: a task without successors finishes late on its early finish (SPEC 6.8).
    public var multipleCriticalPaths: Bool
    public var currencySymbol: String
    public var calendars: [ProjectCalendar]
    /// In outline order.
    public var tasks: [PlanTask]
    public var resources: [Resource]
    public var assignments: [Assignment]
    public var passThrough: [PassThrough]

    /// Calculated, or entered when the plan is scheduled from its finish.
    public var finishDate: WallTime
    // Calculated
    public var scheduleWarnings: [PlanWarning]
    /// Custom field definitions and their formulas (SPEC 5.12).
    public var customFields: [CustomField]
    /// How formulas read and write dates and numbers. Project takes this from Windows and no file has it, so set it before the plan is
    /// calculated. The day comes first unless it is set.
    public var region: Region

    public init(name: String = "New Plan", startDate: WallTime) {
        self.name = name
        self.title = ""
        self.startDate = startDate
        self.statusDate = nil
        self.currentDate = nil
        self.earnedValueBaseline = 0
        self.defaultEarnedValueMethod = .percentComplete
        self.scheduleFromStart = true
        self.calendarUID = 1
        self.defaultStartTime = 8 * 60
        self.defaultFinishTime = 17 * 60
        self.minutesPerDay = 480
        self.minutesPerWeek = 2400
        self.daysPerMonth = 20
        self.honorConstraints = true
        self.splitsInProgressTasks = true
        self.criticalSlackLimit = 0
        self.multipleCriticalPaths = false
        self.currencySymbol = "$"
        self.calendars = [.standard(uid: 1)]
        self.tasks = []
        self.resources = []
        self.assignments = []
        self.passThrough = []
        self.finishDate = startDate
        self.scheduleWarnings = []
        self.customFields = []
        self.region = .dayFirst
    }

    public var unitSizes: UnitSizes {
        UnitSizes(minutesPerDay: minutesPerDay, minutesPerWeek: minutesPerWeek, daysPerMonth: daysPerMonth)
    }

    /// The cost of the whole plan (SPEC 5.6).
    public var cost: Double {
        let parents = parentIndices()
        return tasks.indices.filter { parents[$0] == nil }.reduce(0) { $0 + tasks[$1].cost }
    }

    public var actualCost: Double {
        let parents = parentIndices()
        return tasks.indices.filter { parents[$0] == nil }.reduce(0) { $0 + tasks[$1].actualCost }
    }

    /// The whole plan's earned value: its top-level tasks added up (SPEC 5.9).
    public var earnedValue: EarnedValue {
        let parents = parentIndices()
        return tasks.indices.filter { parents[$0] == nil }.reduce(EarnedValue.zero) { $0 + tasks[$1].earnedValue }
    }

    /// The date earned value is measured at.
    public var earnedValueDate: WallTime? { statusDate ?? currentDate }

    public func taskIndex(uid: Int) -> Int? { tasks.firstIndex { $0.uid == uid } }
    public func task(uid: Int) -> PlanTask? { tasks.first { $0.uid == uid } }
    public func resource(uid: Int) -> Resource? { resources.first { $0.uid == uid } }
    public func calendar(uid: Int) -> ProjectCalendar? { calendars.first { $0.uid == uid } }

    public var projectCalendar: ProjectCalendar { calendar(uid: calendarUID) ?? .standard(uid: calendarUID) }

    public func assignments(ofTask uid: Int) -> [Assignment] { assignments.filter { $0.taskUID == uid } }
    public func assignments(ofResource uid: Int) -> [Assignment] { assignments.filter { $0.resourceUID == uid } }

    /// The tasks that list `uid` as a predecessor, with the link.
    public func successors(of uid: Int) -> [(task: PlanTask, link: Dependency)] {
        var out: [(task: PlanTask, link: Dependency)] = []
        for task in tasks {
            for link in task.predecessors where link.predecessorUID == uid {
                out.append((task, link))
            }
        }
        return out
    }
}
