// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

public enum MSPDIError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case notWellFormed(String)
    case notAProjectFile

    /// The message the system shows when a file cannot be opened.
    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case let .notWellFormed(message): return message
        case .notAProjectFile: return "This is not a Microsoft Project XML file: it has no Project element."
        }
    }
}

/// Reads Microsoft Project XML (SPEC 4). Fails only on XML that is not well
/// formed or has no `Project` root; everything else it had to drop or
/// approximate comes back as warnings.
public enum MSPDIReader {
    public struct Result: Sendable {
        public var project: Project
        public var warnings: [PlanWarning]
    }

    // Elements the model reads. Everything else is kept, except the dropped ones (SPEC 4.7).
    static let projectOwned: Set<String> = [
        "SaveVersion", "Name", "Title", "ScheduleFromStart", "StartDate", "FinishDate", "StatusDate",
        "CalendarUID", "DefaultStartTime", "DefaultFinishTime", "MinutesPerDay", "MinutesPerWeek",
        "DaysPerMonth", "HonorConstraints", "SplitsInProgressTasks", "CriticalSlackLimit", "MultipleCriticalPaths", "CurrencySymbol",
        "Calendars", "Tasks", "Resources", "Assignments", "CurrentDate", "BaselineForEarnedValue", "DefaultTaskEVMethod",
    ]
    /// The writer says it where Project needs it (SPEC 4.7).
    static let projectDropped: Set<String> = ["ProjectExternallyEdited"]
    static let calendarOwned: Set<String> = ["UID", "Name", "IsBaseCalendar", "BaseCalendarUID", "WeekDays", "Exceptions", "WorkWeeks"]
    static let taskOwned: Set<String> = [
        "UID", "ID", "Name", "Type", "IsNull", "OutlineNumber", "OutlineLevel", "Priority", "Start", "Finish",
        "Duration", "DurationFormat", "Work", "EffortDriven", "Estimated", "Milestone", "Summary", "Critical",
        "EarlyStart", "EarlyFinish", "LateStart", "LateFinish", "FreeSlack", "TotalSlack", "PercentComplete",
        "ActualStart", "ActualFinish", "ActualDuration", "RemainingDuration", "ConstraintType", "CalendarUID",
        "ConstraintDate", "Deadline", "Notes", "PredecessorLink", "Baseline", "Manual", "Active", "IgnoreResourceCalendar",
        "LevelingDelay", "LevelingDelayFormat", "FixedCost", "FixedCostAccrual", "Cost", "ActualCost", "RemainingCost",
        "PhysicalPercentComplete", "EarnedValueMethod", "ACWP", "BCWS", "BCWP", "CV", "ExtendedAttribute", "Recurring",
        "ManualStart", "ManualFinish", "ManualDuration", "Hyperlink", "HyperlinkAddress", "HyperlinkSubAddress",
    ]
    static let taskDropped: Set<String> = [
        "WBSLevel", "Stop", "Resume", "ResumeValid", "OverAllocated", "StartVariance", "FinishVariance",
        "WorkVariance", "OvertimeCost", "ActualOvertimeCost", "RemainingOvertimeCost", "ActualWork",
        "RemainingWork", "RegularWork", "PercentWorkComplete", "TimephasedData",
        "PreLeveledStart", "PreLeveledFinish",
    ]
    static let linkOwned: Set<String> = ["PredecessorUID", "Type", "LinkLag", "LagFormat"]
    static let baselineOwned: Set<String> = ["Number", "Start", "Finish", "Duration", "DurationFormat", "Work", "Cost"]
    static let resourceOwned: Set<String> = [
        "UID", "ID", "Name", "Type", "IsNull", "Initials", "MaterialLabel", "Group", "EmailAddress", "MaxUnits",
        "CalendarUID", "Notes", "IsCostResource", "StandardRate", "StandardRateFormat", "OvertimeRate", "CostPerUse",
        "AccrueAt", "Cost", "Work", "SV", "CV", "ACWP", "BCWS", "BCWP", "Rates", "AvailabilityPeriods", "ExtendedAttribute",
        "Hyperlink", "HyperlinkAddress", "HyperlinkSubAddress",
    ]
    static let resourceDropped: Set<String> = [
        "RegularWork", "ActualWork", "RemainingWork", "ActualCost", "RemainingCost", "PeakUnits",
        "OverAllocated", "Start", "Finish", "PercentWorkComplete", "WorkVariance", "CostVariance", "TimephasedData",
    ]
    static let assignmentOwned: Set<String> = [
        "UID", "TaskUID", "ResourceUID", "Units", "Work", "Start", "Finish", "ActualStart", "ActualFinish",
        "PercentWorkComplete", "ActualWork", "RemainingWork", "Cost", "ActualCost", "RemainingCost",
        "SV", "CV", "VAC", "ACWP", "BCWS", "BCWP", "Baseline", "OvertimeWork", "CostRateTable", "WorkContour",
        "Delay", "LevelingDelay", "LevelingDelayFormat", "Hyperlink", "HyperlinkAddress", "HyperlinkSubAddress",
    ]
    static let assignmentDropped: Set<String> = [
        "CostVariance", "WorkVariance", "StartVariance", "FinishVariance",
        "RegularWork", "PeakUnits", "Overallocated", "Stop", "Resume",
        "TimephasedData",
    ]

    /// `region` is where the file was saved: Project writes a date in a formula, `#1/05/2027#`, as that computer shows dates.
    public static func read(_ data: Data, region: Region = .dayFirst) throws -> Result {
        let root: XMLItem
        do {
            root = try XMLItem.parse(data)
        } catch let error as XMLItem.ParseError {
            throw MSPDIError.notWellFormed(error.description)
        }
        guard root.name == "Project" else { throw MSPDIError.notAProjectFile }
        return read(root, region: region)
    }

    /// Reads a `Project` element that is already in memory.
    public static func read(_ root: XMLItem, region: Region = .dayFirst) -> Result {
        var reader = Reading(region: region)
        let project = reader.project(root)
        return Result(project: project, warnings: reader.warnings)
    }

    public static func read(contentsOf url: URL, region: Region = .dayFirst) throws -> Result {
        try read(Data(contentsOf: url), region: region)
    }
}

private struct Reading {
    let region: Region
    var warnings: [PlanWarning] = []
    var noted = Set<String>()
    /// When those tasks go on that have started, done nothing and wait, by UID.
    var resumes: [Int: WallTime] = [:]

    mutating func warn(_ message: String) {
        warnings.append(PlanWarning(message))
    }

    /// Warns once per kind of problem.
    mutating func warnOnce(_ key: String, _ message: String) {
        guard noted.insert(key).inserted else { return }
        warn(message)
    }

    // MARK: Project

    mutating func project(_ root: XMLItem) -> Project {
        let tasksElement = root.child("Tasks")
        let firstTaskStart = tasksElement?.children(named: "Task").compactMap { $0.date("Start") }.min()
        var start = root.date("StartDate") ?? firstTaskStart
        if start == nil {
            warn("The plan has no start date; it was set to 3 January 2000.")
            start = WallTime(year: 2000, month: 1, day: 3, hour: 8)
        }
        var project = Project(name: root.string("Name") ?? "Untitled", startDate: start!)
        project.title = root.string("Title") ?? ""
        project.scheduleFromStart = root.bool("ScheduleFromStart") ?? true
        // The fixed date the plan is scheduled back from (SPEC 6.11), or what it came to.
        let finish = root.date("FinishDate")
        if let finish { project.finishDate = finish }
        if !project.scheduleFromStart {
            if finish == nil {
                warn("The plan is scheduled from its finish date but has none; its start date was used.")
            }
        }
        project.statusDate = root.date("StatusDate")
        project.currentDate = root.date("CurrentDate")
        project.earnedValueBaseline = min(10, max(0, root.int("BaselineForEarnedValue") ?? 0))
        project.defaultEarnedValueMethod = root.int("DefaultTaskEVMethod").flatMap(EarnedValueMethod.init(rawValue:))
            ?? .percentComplete
        project.defaultStartTime = root.string("DefaultStartTime").flatMap(WallTime.minutesOfDay) ?? 480
        project.defaultFinishTime = root.string("DefaultFinishTime").flatMap(WallTime.minutesOfDay) ?? 1020
        project.minutesPerDay = positive(root.int("MinutesPerDay"), upTo: 1440) ?? 480
        project.minutesPerWeek = positive(root.int("MinutesPerWeek"), upTo: 10_080) ?? project.minutesPerDay * 5
        project.daysPerMonth = positive(root.int("DaysPerMonth"), upTo: 31) ?? 20
        // Project's XML holds the opposite of the setting: with 1 in the file links win over
        // constraint dates, with 0 the dates win (answer key: S-008, S-014, X-002 Task 30).
        project.honorConstraints = !(root.bool("HonorConstraints") ?? false)
        project.splitsInProgressTasks = root.bool("SplitsInProgressTasks") ?? true
        project.criticalSlackLimit = root.int("CriticalSlackLimit") ?? 0
        project.multipleCriticalPaths = root.bool("MultipleCriticalPaths") ?? false
        project.currencySymbol = root.text("CurrencySymbol") ?? ""
        project.passThrough = SchemaOrder.keep(root, order: MSPDISchema.projectOrder, owned: MSPDIReader.projectOwned, dropped: MSPDIReader.projectDropped)
        // Custom field definitions stay in the file as they were; PlanEngine reads
        // them for their formulas (SPEC 5.12).
        for node in root.child("ExtendedAttributes")?.children(named: "ExtendedAttribute") ?? [] {
            guard let fieldID = node.int("FieldID") else { continue }
            let formula = node.string("Formula").flatMap { $0.isEmpty ? nil : Formula.withDates($0, of: region, as: .monthFirst) }
            project.customFields.append(CustomField(
                fieldID: fieldID, name: node.string("FieldName") ?? "", alias: node.string("Alias") ?? "", formula: formula,
                summaries: SummaryCalculation(calculationType: node.int("CalculationType"), rollupType: node.int("RollupType"))))
        }

        var calendars: [ProjectCalendar] = []
        for node in root.child("Calendars")?.children(named: "Calendar") ?? [] {
            if let item = calendar(node) { calendars.append(item) }
        }
        project.calendars = calendars
        let calendarUID = root.int("CalendarUID")
        if let uid = calendarUID, project.calendar(uid: uid) != nil {
            project.calendarUID = uid
        } else if let base = project.calendars.first(where: { $0.isBaseCalendar }) {
            project.calendarUID = base.uid
            if calendarUID != nil { warn("The project calendar was not found; “\(base.name)” is used instead.") }
        } else {
            let uid = project.nextCalendarUID
            project.calendars.append(.standard(uid: uid))
            project.calendarUID = uid
            warn("The plan has no base calendar; a Standard calendar (Monday to Friday, 8:00 to 17:00) was added.")
        }

        let sizes = project.unitSizes
        var taskNodes = tasksElement?.children(named: "Task") ?? []
        if taskNodes.allSatisfy({ $0.int("ID") != nil }) {
            taskNodes = taskNodes.enumerated()
                .sorted { ($0.element.int("ID")!, $0.offset) < ($1.element.int("ID")!, $1.offset) }
                .map { $0.element }
        }
        var blankRows = 0
        var seenTasks = Set<Int>()
        for node in taskNodes {
            guard let uid = node.int("UID") else {
                warnOnce("task-uid", "A task without a UID was left out.")
                continue
            }
            if uid == 0 || node.int("OutlineLevel") == 0 { continue }
            guard seenTasks.insert(uid).inserted else {
                warnOnce("task-duplicate", "A task with the same UID as an earlier task was left out.")
                continue
            }
            if node.bool("IsNull") == true {
                blankRows += 1
                continue
            }
            let newTask = task(node, uid: uid, project: project, sizes: sizes)
            project.tasks.append(newTask)
        }
        if blankRows > 0 { warn("\(blankRows) blank row\(blankRows == 1 ? " was" : "s were") left out.") }
        if project.normalizeOutline() > 0 {
            warn("Some outline levels skipped a level and were corrected.")
        }
        checkLinks(&project)

        var resources: [Resource] = []
        var seenResources = Set<Int>()
        for node in root.child("Resources")?.children(named: "Resource") ?? [] {
            guard let item = resource(node) else { continue }
            guard seenResources.insert(item.uid).inserted else {
                warnOnce("resource-duplicate", "A resource with the same UID as an earlier resource was left out.")
                continue
            }
            resources.append(item)
        }
        project.resources = resources
        let lookup = Lookup(project)
        var assignments: [Assignment] = []
        var seenAssignments = Set<Int>()
        var spreads: [Int: [TimephasedWork.Piece]] = [:]
        var unassigned: [Int: [TimephasedWork.Piece]] = [:]
        for node in root.child("Assignments")?.children(named: "Assignment") ?? [] {
            if node.int("ResourceUID") == -65535, let task = node.int("TaskUID") {
                let pieces = TimephasedWork.pieces(node)
                if TimephasedWork.isShaped(node, pieces) { unassigned[task] = pieces }
                continue
            }
            guard let item = assignment(node, lookup: lookup) else { continue }
            guard seenAssignments.insert(item.uid).inserted else {
                warnOnce("assignment-duplicate", "An assignment with the same UID as an earlier one was left out.")
                continue
            }
            assignments.append(item)
            let pieces = TimephasedWork.pieces(node)
            if TimephasedWork.isShaped(node, pieces) { spreads[item.uid] = pieces }
        }
        project.assignments = assignments
        TimephasedWork.apply(spreads, unassigned: unassigned, to: &project)
        TimephasedWork.wait(until: resumes, in: &project)
        return project
    }

    func positive(_ value: Int?, upTo limit: Int) -> Int? {
        guard let value, value > 0, value <= limit else { return nil }
        return value
    }

    // MARK: Calendars (SPEC 4.3)

    mutating func calendar(_ node: XMLItem) -> ProjectCalendar? {
        guard let uid = node.int("UID") else {
            warnOnce("calendar-uid", "A calendar without a UID was left out.")
            return nil
        }
        let baseUID = node.int("BaseCalendarUID")
        let isBase = node.bool("IsBaseCalendar") ?? (baseUID == nil || baseUID == -1)
        var calendar = ProjectCalendar(uid: uid, name: node.text("Name") ?? "Calendar \(uid)",
                                       baseCalendarUID: isBase ? nil : (baseUID == -1 ? nil : baseUID))
        var legacyExceptions: [CalendarException] = []
        for weekDay in node.child("WeekDays")?.children(named: "WeekDay") ?? [] {
            guard let type = weekDay.int("DayType") else { continue }
            let schedule = daySchedule(weekDay)
            if type == 0 {
                if let period = weekDay.child("TimePeriod"), let from = period.date("FromDate") {
                    let to = period.date("ToDate") ?? from
                    legacyExceptions.append(CalendarException(name: "", firstDay: from.dayIndex, lastDay: to.dayIndex,
                                                              schedule: schedule))
                }
            } else if let day = Weekday(rawValue: type) {
                calendar.week[day] = schedule
            }
        }
        if let exceptions = node.child("Exceptions") {
            var list: [CalendarException] = []
            for item in exceptions.children(named: "Exception") {
                if let parsed = exception(item) { list.append(parsed) }
            }
            calendar.exceptions = list
        } else {
            calendar.exceptions = legacyExceptions
        }
        for workWeek in node.child("WorkWeeks")?.children(named: "WorkWeek") ?? [] {
            guard let period = workWeek.child("TimePeriod"), let from = period.date("FromDate") else { continue }
            let to = period.date("ToDate") ?? from
            var days: [Weekday: DaySchedule] = [:]
            for weekDay in workWeek.children(named: "WeekDay") {
                if let type = weekDay.int("DayType"), let day = Weekday(rawValue: type) {
                    days[day] = daySchedule(weekDay)
                }
            }
            calendar.workWeeks.append(WorkWeek(name: workWeek.text("Name") ?? "", firstDay: from.dayIndex,
                                               lastDay: to.dayIndex, days: days))
        }
        calendar.passThrough = SchemaOrder.keep(node, order: MSPDISchema.calendarOrder, owned: MSPDIReader.calendarOwned)
        return calendar
    }

    /// A day's working times. `ToTime` 00:00 is midnight at the end of the day.
    func daySchedule(_ node: XMLItem) -> DaySchedule {
        guard node.bool("DayWorking") == true else { return .nonWorking }
        var intervals: [WorkInterval] = []
        for time in node.child("WorkingTimes")?.children(named: "WorkingTime") ?? [] {
            guard let from = time.string("FromTime").flatMap(WallTime.minutesOfDay),
                  var to = time.string("ToTime").flatMap(WallTime.minutesOfDay)
            else { continue }
            if to == 0 { to = 1440 }
            intervals.append(WorkInterval(start: from, end: to))
        }
        return DaySchedule(intervals)
    }

    mutating func exception(_ node: XMLItem) -> CalendarException? {
        guard let period = node.child("TimePeriod"), let from = period.date("FromDate") else {
            warnOnce("exception-period", "A calendar exception without dates was left out.")
            return nil
        }
        let to = period.date("ToDate") ?? from
        let every = max(1, node.int("Period") ?? 1)
        let month = node.int("Month").map { $0 + 1 }
        let monthDay = node.int("MonthDay")
        let position = node.int("MonthPosition")
        let item = node.int("MonthItem").flatMap(MonthItem.init(rawValue:))
        let recurrence: Recurrence
        switch node.int("Type") ?? 1 {
        case 1:
            recurrence = every <= 1 ? .everyDay : .daily(every: every)
        case 2:
            if let month, let monthDay { recurrence = .yearlyOnDay(month: month, day: monthDay) } else { recurrence = unusable() }
        case 3:
            if let month, let position, let item { recurrence = .yearlyByPosition(month: month, position: position, item: item) } else { recurrence = unusable() }
        case 4:
            if let monthDay { recurrence = .monthlyOnDay(every: every, day: monthDay) } else { recurrence = unusable() }
        case 5:
            if let position, let item { recurrence = .monthlyByPosition(every: every, position: position, item: item) } else { recurrence = unusable() }
        case 6:
            let mask = node.int("DaysOfWeek") ?? 0
            let days = Set(Weekday.allCases.filter { mask & $0.maskBit != 0 })
            recurrence = days.isEmpty ? unusable() : .weekly(every: every, days: days)
        default:
            recurrence = .everyDay
        }
        return CalendarException(name: node.text("Name") ?? "", firstDay: from.dayIndex, lastDay: to.dayIndex,
                                 recurrence: recurrence, schedule: daySchedule(node))
    }

    mutating func unusable() -> Recurrence {
        warnOnce("recurrence", "A recurring calendar exception was missing part of its pattern; it was applied to every day in its range.")
        return .everyDay
    }

    // MARK: Tasks (SPEC 4.4 to 4.6)

    mutating func task(_ node: XMLItem, uid: Int, project: Project, sizes: UnitSizes) -> PlanTask {
        let format = DurationFormatCode(code: node.int("DurationFormat") ?? 7)
        let minutes = node.string("Duration").flatMap(XSDDuration.minutes) ?? 0
        let duration = PlanDuration(minutes: max(0, minutes), unit: format.unit, isElapsed: format.isElapsed,
                                    isEstimated: format.isEstimated || node.bool("Estimated") == true)
        let start = node.date("Start") ?? project.startDate
        var task = PlanTask(uid: uid, name: node.text("Name") ?? "", outlineLevel: node.int("OutlineLevel") ?? 1,
                            duration: duration, start: start)
        task.finish = node.date("Finish") ?? start
        task.earlyStart = node.date("EarlyStart") ?? task.start
        task.earlyFinish = node.date("EarlyFinish") ?? task.finish
        task.lateStart = node.date("LateStart") ?? task.start
        task.lateFinish = node.date("LateFinish") ?? task.finish
        task.freeSlack = (node.int("FreeSlack") ?? 0) / 10
        task.totalSlack = (node.int("TotalSlack") ?? 0) / 10
        task.isCritical = node.bool("Critical") ?? false
        task.type = node.int("Type").flatMap(TaskType.init(rawValue:)) ?? .fixedUnits
        task.isEffortDriven = node.bool("EffortDriven") ?? false
        task.isMilestone = node.bool("Milestone") ?? (minutes == 0)
        task.priority = node.int("Priority") ?? 500
        task.percentComplete = min(100, max(0, node.int("PercentComplete") ?? 0))
        task.actualStart = node.date("ActualStart")
        task.actualFinish = node.date("ActualFinish")
        task.deadline = node.date("Deadline")
        task.notes = node.child("Notes")?.text ?? ""
        task.hyperlink = Hyperlink(node)
        if let calendarUID = node.int("CalendarUID"), calendarUID >= 0 {
            if project.calendar(uid: calendarUID) != nil {
                task.calendarUID = calendarUID
            } else {
                warnOnce("task-calendar", "A task calendar was not found; those tasks use the project calendar.")
            }
        }
        let kind = node.int("ConstraintType").flatMap(ConstraintKind.init(rawValue:)) ?? .asSoonAsPossible
        let constraintDate = node.date("ConstraintDate")
        if kind.needsDate && constraintDate == nil {
            warnOnce("constraint-date", "A date constraint without a date was changed to As Soon As Possible.")
            task.constraint = .asSoonAsPossible
        } else {
            task.constraint = Constraint(kind, date: kind.needsDate ? constraintDate : nil)
        }
        if node.bool("Manual") == true {
            task.isManual = true
            // The dates and duration given to it, where the file tells them from those it was scheduled on.
            task.manualStart = node.date("ManualStart") ?? node.date("Start")
            let isSummary = node.bool("Summary") == true
            if !isSummary, let minutes = node.string("ManualDuration").flatMap(XSDDuration.minutes) { task.duration.minutes = max(0, minutes) }
            task.manualFinish = node.date("ManualFinish") ?? node.date("Finish")
            if !isSummary {
                task.start = task.manualStart ?? task.start
                task.finish = task.manualFinish ?? task.finish
            }
        }
        // Only this says that one waits before it has done anything (SPEC 6.5).
        if task.percentComplete == 0, task.actualFinish == nil, let begun = task.actualStart, node.date("Stop") == begun, let resume = node.date("Resume"),
           resume > begun { resumes[uid] = resume }
        if (1..<100).contains(task.percentComplete), task.duration.minutes > 0,
           let done = node.string("ActualDuration").flatMap(XSDDuration.minutes),
           abs(Double(100 * done) / Double(task.duration.minutes) - Double(task.percentComplete)) <= 1,
           // Kept only where % complete does not already say it.
           done != Int(rounding: Double(task.duration.minutes) * Double(task.percentComplete) / 100) {
            task.actualDuration = done
        }
        task.isActive = node.bool("Active") ?? true
        task.ignoresResourceCalendars = node.bool("IgnoreResourceCalendar") ?? false
        if let delay = node.int("LevelingDelay"), delay != 0 {
            let delayFormat = DurationFormatCode(code: node.int("LevelingDelayFormat") ?? 8)
            if !delayFormat.isPercent {
                // Tenths of a minute, whatever the format, as Project 16 writes it (Project run 1:
                // 3 elapsed days is 43200). The format only says how Project shows it (SPEC 4.4).
                task.levelingDelay = PlanDuration(minutes: delay / 10, unit: delayFormat.unit, isElapsed: delayFormat.isElapsed)
            }
        }
        task.physicalPercentComplete = min(100, max(0, node.int("PhysicalPercentComplete") ?? 0))
        task.earnedValueMethod = node.int("EarnedValueMethod").flatMap(EarnedValueMethod.init(rawValue:)) ?? .percentComplete
        task.fixedCost = node.money("FixedCost") ?? 0
        task.fixedCostAccrual = node.int("FixedCostAccrual").flatMap(CostAccrual.init(rawValue:)) ?? .prorated

        var kept = SchemaOrder.keep(node, order: MSPDISchema.taskOrder, owned: MSPDIReader.taskOwned,
                                    dropped: MSPDIReader.taskDropped)
        let linkOrder = Double(MSPDISchema.taskOrder.position(of: "PredecessorLink") ?? 0)
        for linkNode in node.children(named: "PredecessorLink") {
            if linkNode.bool("CrossProject") == true {
                warnOnce("cross-project", "Links to other projects are kept but not used for scheduling.")
                kept.append(PassThrough(node: linkNode, order: linkOrder))
                continue
            }
            if let link = dependency(linkNode, sizes: sizes) { task.predecessors.append(link) }
        }
        for baselineNode in node.children(named: "Baseline") {
            guard let number = baselineNode.int("Number"), (0...10).contains(number) else {
                kept.append(PassThrough(node: baselineNode, order: Double(MSPDISchema.taskOrder.position(of: "Baseline") ?? 0)))
                continue
            }
            task.baselines[number] = baseline(baselineNode)
        }
        task.customValues = Reading.customValues(node)
        task.isRecurring = node.bool("Recurring") ?? false
        // Project writes every task's WBS code; it only says something when it isn't the outline number.
        if let code = node.string("WBS"), code.isEmpty || code == node.string("OutlineNumber") { kept.removeAll { $0.node.name == "WBS" } }
        task.passThrough = kept
        task.work = node.string("Work").flatMap(XSDDuration.minutes) ?? 0
        task.cost = node.money("Cost") ?? 0
        task.actualCost = node.money("ActualCost") ?? 0
        task.isSummary = node.bool("Summary") ?? false
        return task
    }

    /// A row's values in custom fields.
    static func customValues(_ node: XMLItem) -> [Int: CustomValue] {
        var out: [Int: CustomValue] = [:]
        for attribute in node.children(named: "ExtendedAttribute") {
            guard let fieldID = attribute.int("FieldID") else { continue }
            out[fieldID] = CustomValue(attribute.text("Value") ?? "", durationFormat: attribute.int("DurationFormat"))
        }
        return out
    }

    mutating func dependency(_ node: XMLItem, sizes: UnitSizes) -> Dependency? {
        guard let predecessor = node.int("PredecessorUID") else { return nil }
        let type = node.int("Type").flatMap(LinkType.init(rawValue:)) ?? .finishToStart
        let lagTenths = node.int("LinkLag") ?? 0
        let formatCode = node.int("LagFormat") ?? 7
        let format = DurationFormatCode(code: formatCode)
        var link = Dependency(predecessorUID: predecessor, type: type)
        if format.isPercent {
            // Project writes the percentage itself (run 2): 50 is 50% of the predecessor's duration.
            link.percentLag = PercentLag(linkLag: lagTenths, format: formatCode)
        } else {
            link.lag = PlanDuration(minutes: lagTenths / 10, unit: format.unit, isElapsed: format.isElapsed,
                                    isEstimated: format.isEstimated)
        }
        link.passThrough = SchemaOrder.keep(node, order: MSPDISchema.predecessorLinkOrder, owned: MSPDIReader.linkOwned)
        return link
    }

    func baseline(_ node: XMLItem) -> Baseline {
        var baseline = Baseline(start: node.date("Start"), finish: node.date("Finish"))
        if let minutes = node.string("Duration").flatMap(XSDDuration.minutes) {
            let format = DurationFormatCode(code: node.int("DurationFormat") ?? 7)
            baseline.duration = PlanDuration(minutes: minutes, unit: format.unit, isElapsed: format.isElapsed,
                                             isEstimated: format.isEstimated)
        }
        baseline.work = node.string("Work").flatMap(XSDDuration.minutes)
        baseline.cost = node.money("Cost")
        baseline.passThrough = SchemaOrder.keep(node, order: MSPDISchema.taskBaselineOrder, owned: MSPDIReader.baselineOwned)
        return baseline
    }

    /// Drops links to missing tasks or to the task itself (SPEC 4.5).
    mutating func checkLinks(_ project: inout Project) {
        let uids = Set(project.tasks.map(\.uid))
        var dropped = 0
        for index in project.tasks.indices {
            let own = project.tasks[index].uid
            let before = project.tasks[index].predecessors.count
            project.tasks[index].predecessors.removeAll { !uids.contains($0.predecessorUID) || $0.predecessorUID == own }
            dropped += before - project.tasks[index].predecessors.count
        }
        if dropped > 0 {
            warn("\(dropped) link\(dropped == 1 ? "" : "s") to a missing task or to the task itself \(dropped == 1 ? "was" : "were") left out.")
        }
    }

    // MARK: Resources and assignments (SPEC 4.7)

    mutating func resource(_ node: XMLItem) -> Resource? {
        guard let uid = node.int("UID") else { return nil }
        let name = node.text("Name") ?? ""
        if node.bool("IsNull") == true || (uid == 0 && name.isEmpty) { return nil }
        let type: ResourceType
        if node.bool("IsCostResource") == true || node.int("Type") == 2 {
            type = .cost
        } else {
            type = node.int("Type") == 0 ? .material : .work
        }
        var resource = Resource(uid: uid, name: name, type: type)
        resource.initials = node.string("Initials") ?? ""
        resource.group = node.string("Group") ?? ""
        resource.email = node.string("EmailAddress") ?? ""
        resource.materialLabel = node.string("MaterialLabel") ?? ""
        resource.maxUnits = node.double("MaxUnits") ?? 1
        if let calendarUID = node.int("CalendarUID"), calendarUID >= 0 { resource.calendarUID = calendarUID }
        resource.notes = node.child("Notes")?.text ?? ""
        resource.hyperlink = Hyperlink(node)
        resource.standardRate = node.double("StandardRate") ?? 0
        resource.overtimeRate = node.double("OvertimeRate") ?? 0
        resource.costPerUse = node.money("CostPerUse") ?? 0
        resource.accrual = node.int("AccrueAt").flatMap(CostAccrual.init(rawValue:)) ?? .prorated
        resource.standardRateFormat = node.int("StandardRateFormat") ?? (type == .material ? 8 : 2)
        for rate in node.child("Rates")?.children(named: "Rate") ?? [] {
            guard let table = rate.int("RateTable"), (0...4).contains(table) else { continue }
            resource.rates.append(RateEntry(
                table: table, from: MSPDIReader.openStart(rate.date("RatesFrom")), to: MSPDIReader.openEnd(rate.date("RatesTo")),
                standardRate: rate.double("StandardRate") ?? 0, standardRateFormat: rate.int("StandardRateFormat") ?? 2,
                overtimeRate: rate.double("OvertimeRate") ?? 0, overtimeRateFormat: rate.int("OvertimeRateFormat") ?? 2,
                costPerUse: rate.money("CostPerUse") ?? 0))
        }
        for period in node.child("AvailabilityPeriods")?.children(named: "AvailabilityPeriod") ?? [] {
            resource.availability.append(AvailabilityPeriod(
                from: MSPDIReader.openStart(period.date("AvailableFrom")), to: MSPDIReader.openEnd(period.date("AvailableTo")),
                units: period.double("AvailableUnits") ?? resource.maxUnits))
        }
        resource.customValues = Reading.customValues(node)
        resource.cost = node.money("Cost") ?? 0
        resource.work = node.string("Work").flatMap(XSDDuration.minutes) ?? 0
        resource.passThrough = SchemaOrder.keep(node, order: MSPDISchema.resourceOrder, owned: MSPDIReader.resourceOwned,
                                                dropped: MSPDIReader.resourceDropped)
        return resource
    }

    mutating func assignment(_ node: XMLItem, lookup: Lookup) -> Assignment? {
        guard let uid = node.int("UID"), let taskUID = node.int("TaskUID"), let resourceUID = node.int("ResourceUID")
        else { return nil }
        if resourceUID == -65535 || taskUID == 0 { return nil }
        guard let task = lookup.task(taskUID), let resource = lookup.resource(resourceUID) else {
            warnOnce("assignment", "Assignments to a missing task or resource were left out.")
            return nil
        }
        // Project keeps an internal value in a cost assignment's Work (run 2e probe:
        // PT0H3M0S for $500); it is not work.
        let isCost = resource.type == .cost
        var assignment = Assignment(uid: uid, taskUID: taskUID, resourceUID: resourceUID,
                                    units: isCost ? 1 : node.double("Units") ?? 1,
                                    work: isCost ? 0 : node.string("Work").flatMap(XSDDuration.minutes) ?? 0)
        assignment.overtimeWork = isCost ? 0 : node.string("OvertimeWork").flatMap(XSDDuration.minutes) ?? 0
        assignment.costRateTable = min(4, max(0, node.int("CostRateTable") ?? 0))
        // 8 is "Contoured": its shape is in the timephased data (`TimephasedWork`).
        assignment.contour = WorkContour(rawValue: node.int("WorkContour") ?? 0) ?? .flat
        assignment.delay = max(0, (node.int("Delay") ?? 0) / 10)
        assignment.levelingDelay = max(0, (node.int("LevelingDelay") ?? 0) / 10)
        if isCost {
            assignment.costAmount = node.money("Cost") ?? 0
        }
        for baselineNode in node.children(named: "Baseline") {
            guard let number = baselineNode.int("Number"), (0...10).contains(number) else { continue }
            assignment.baselines[number] = baseline(baselineNode)
        }
        assignment.start = node.date("Start") ?? task.start
        assignment.finish = node.date("Finish") ?? task.finish
        if assignment.work == 0, !isCost, node.date("Start") == nil, node.date("Finish") == nil {
            // Not worked out yet; with the task's dates it would count as having nothing to do (SPEC 6.13).
            assignment.start = WallTime(minutes: 0)
            assignment.finish = assignment.start
        }
        assignment.cost = node.money("Cost") ?? 0
        assignment.actualCost = node.money("ActualCost") ?? 0
        assignment.hyperlink = Hyperlink(node)
        assignment.passThrough = SchemaOrder.keep(node, order: MSPDISchema.assignmentOrder, owned: MSPDIReader.assignmentOwned,
                                                  dropped: MSPDIReader.assignmentDropped)
        return assignment
    }
}

extension MSPDIReader {
    /// Project writes "from the start of time" as 1984-01-01 and "on and on" as
    /// 2049-12-31 23:59 in rate tables and availability.
    static func openStart(_ t: WallTime?) -> WallTime? {
        guard let t, t > WallTime(year: 1984, month: 1, day: 2) else { return nil }
        return t
    }

    static func openEnd(_ t: WallTime?) -> WallTime? {
        guard let t, t < WallTime(year: 2049, month: 12, day: 31) else { return nil }
        return t
    }
}
