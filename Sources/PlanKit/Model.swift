// PlanKit: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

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

/// A lag Project stores as a percentage of the predecessor's duration. Kept
/// verbatim and scheduled as zero lag in v1 (SPEC 5.4).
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
    /// Kept as written, since v1 does not calculate costs.
    public var cost: String?
    public var passThrough: [PassThrough]

    public init(start: WallTime? = nil, finish: WallTime? = nil, duration: PlanDuration? = nil,
                work: Int? = nil, cost: String? = nil, passThrough: [PassThrough] = []) {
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
    public var duration: PlanDuration
    /// Project's Milestone flag. A zero-length task is drawn as a milestone either way.
    public var isMilestone: Bool
    public var priority: Int
    public var constraint: Constraint
    public var deadline: WallTime?
    /// A task calendar, or nil to use the project calendar.
    public var calendarUID: Int?
    public var percentComplete: Int
    public var actualStart: WallTime?
    public var actualFinish: WallTime?
    public var notes: String
    public var predecessors: [Dependency]
    /// Baseline number (0 to 10) to baseline.
    public var baselines: [Int: Baseline]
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

    public var id: Int { uid }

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
        self.actualStart = nil
        self.actualFinish = nil
        self.notes = ""
        self.predecessors = []
        self.baselines = [:]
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
    /// The resource's own calendar. Kept and written, not used for scheduling in v1 (SPEC 6.6).
    public var calendarUID: Int?
    public var notes: String
    public var passThrough: [PassThrough]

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
        self.passThrough = []
    }
}

public struct Assignment: Identifiable, Hashable, Sendable {
    public var uid: Int
    public var taskUID: Int
    public var resourceUID: Int
    /// 1.0 is 100%.
    public var units: Double
    /// Minutes of work.
    public var work: Int
    public var passThrough: [PassThrough]

    // Calculated: the task's dates and progress.
    public var start: WallTime
    public var finish: WallTime

    public var id: Int { uid }

    public init(uid: Int, taskUID: Int, resourceUID: Int, units: Double = 1, work: Int = 0) {
        self.uid = uid
        self.taskUID = taskUID
        self.resourceUID = resourceUID
        self.units = units
        self.work = work
        self.passThrough = []
        self.start = WallTime(minutes: 0)
        self.finish = WallTime(minutes: 0)
    }
}

/// Something the reader dropped or approximated, or the scheduler had to work around.
public struct PlanWarning: Hashable, Sendable, CustomStringConvertible {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// A whole plan (SPEC 4.2).
public struct Project: Hashable, Sendable {
    public var name: String
    public var title: String
    public var startDate: WallTime
    public var statusDate: WallTime?
    /// v1 schedules forward only; a plan scheduled from its finish is read-only (SPEC 6.1).
    public var scheduleFromStart: Bool
    public var calendarUID: Int
    /// Minutes from midnight.
    public var defaultStartTime: Int
    public var defaultFinishTime: Int
    public var minutesPerDay: Int
    public var minutesPerWeek: Int
    public var daysPerMonth: Int
    public var honorConstraints: Bool
    /// Days.
    public var criticalSlackLimit: Int
    public var currencySymbol: String
    public var calendars: [ProjectCalendar]
    /// In outline order.
    public var tasks: [PlanTask]
    public var resources: [Resource]
    public var assignments: [Assignment]
    public var passThrough: [PassThrough]

    // Calculated
    public var finishDate: WallTime
    public var scheduleWarnings: [PlanWarning]

    public init(name: String = "New Plan", startDate: WallTime) {
        self.name = name
        self.title = ""
        self.startDate = startDate
        self.statusDate = nil
        self.scheduleFromStart = true
        self.calendarUID = 1
        self.defaultStartTime = 8 * 60
        self.defaultFinishTime = 17 * 60
        self.minutesPerDay = 480
        self.minutesPerWeek = 2400
        self.daysPerMonth = 20
        self.honorConstraints = true
        self.criticalSlackLimit = 0
        self.currencySymbol = "$"
        self.calendars = [.standard(uid: 1)]
        self.tasks = []
        self.resources = []
        self.assignments = []
        self.passThrough = []
        self.finishDate = startDate
        self.scheduleWarnings = []
    }

    public var unitSizes: UnitSizes {
        UnitSizes(minutesPerDay: minutesPerDay, minutesPerWeek: minutesPerWeek, daysPerMonth: daysPerMonth)
    }

    public var isReadOnly: Bool { !scheduleFromStart }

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
