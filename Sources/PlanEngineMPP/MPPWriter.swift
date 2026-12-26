// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation
import PlanEngine

/// Writes Microsoft Project files (docs/MPP.md). A new file is made from a blank plan saved
/// by Project, which gives it its views, its styles and the layout of its rows; every task,
/// resource, link, assignment, calendar and option in it is replaced.
///
/// What Project needs besides the plain values was first worked out, by opening files in
/// Project, for pymppwriter by Kevin McAleer (MIT licence; see NOTICE.md).
public enum MPPWriter {
    /// `template` is a plan saved by a current version of Project that holds a summary task
    /// with two tasks under it, the second linked to the first.
    public static func data(_ project: Project, details: MPPDetails = MPPDetails(), template: Data) throws -> Data {
        let file: MPPFile
        do { file = try MPPFile([UInt8](template)) } catch { throw MPPError.unusableTemplate }
        var writing = try Writing(project, details: details, file: file)
        return Data(writing.bytes())
    }
}

/// The rows of the blank plan that new ones are copied from.
private struct Prototypes {
    let projectSummary, task, resource, assignment, link, baseCalendar, ownCalendar: RowBuilder

    init(_ file: MPPFile) throws {
        // Versions before 365 don't have all the fields.
        guard TaskField.alwaysOn.allSatisfy({ file.tasks.map[$0] != nil }) else { throw MPPError.unusableTemplate }
        func first(_ rows: [RecordTable.Row], size: Int, where matches: (RecordTable.Row) -> Bool) throws -> RowBuilder {
            guard let row = rows.first(where: { $0.fixed.0.count >= size && matches($0) }), row.flags.0.count > 8, row.flags.1.count > 8 else { throw MPPError.unusableTemplate }
            return RowBuilder(row)
        }
        let tasks = file.tasks, resources = file.resources, assignments = file.assignments
        projectSummary = try first(tasks.rows, size: 100) { $0.int(TaskField.uid) == 0 }
        task = try first(tasks.rows, size: 100) { $0.int(TaskField.uid) ?? 0 > 0 && $0.flag(TaskField.summary) != true }
        resource = try first(resources.rows, size: 100) { $0.int(ResourceField.uid) == 0 }
        assignment = try first(assignments.rows, size: 80) { $0.int(AssignmentField.task) ?? 0 > 0 }
        link = try first(file.links.rows, size: 20) { $0.int(LinkField.from) ?? 0 > 0 }
        baseCalendar = try first(file.calendars.rows, size: 12) { $0.fixed.0.count == 12 && $0.int(CalendarField.base) ?? 0 <= 0 }
        ownCalendar = try first(file.calendars.rows, size: 12) { $0.fixed.0.count == 12 && $0.int(CalendarField.base) ?? 0 > 0 }
    }
}

/// An amount as Project keeps it: in the currency's hundredths.
private func money(_ value: Double) -> Double { (value * 10_000).rounded() / 100 }

private struct Writing {
    let project: Project
    let details: MPPDetails
    let file: MPPFile
    let prototypes: Prototypes
    var container: CompoundFile
    var settings: PropertyStream
    let now = WallTime(utcDate: Date())

    /// The GUID each row is given, or keeps.
    private var taskGUIDs: [Int: [UInt8]] = [:], resourceGUIDs: [Int: [UInt8]] = [:]
    private var calendars = CalendarPlan()
    private let progress: (assignments: [Int: WorkProgress], unassigned: [Int: WorkProgress])
    private let resumingByDate: Set<Int>
    /// How far each task and summary that has begun has got, and where it goes on.
    private let reached: [Int: Reached]
    /// The assignments' UIDs by task, and their places in the plan by resource.
    private let finishes: [Int: WallTime]
    /// Where the subtasks of each manually scheduled summary task begin and end, by its UID.
    private let spans: [Int: (start: WallTime, finish: WallTime)]
    private let taskAssignments: [Int: [Int]], resourceRows: [Int: [Int]]
    private let inactive: Set<Int>
    private let outlineCodes: OutlineCodeWriter
    /// The work of each task's assignments, and of those under it; 0 is the project's.
    private let totals: [Int: Amounts]

    init(_ project: Project, details: MPPDetails, file: MPPFile) throws {
        self.project = project
        self.details = details
        self.file = file
        prototypes = try Prototypes(file)
        container = file.container
        settings = file.settings
        progress = WorkProgress.of(project)
        resumingByDate = WorkProgress.resumingByDate(project, progress)
        finishes = Dictionary(project.tasks.map { ($0.uid, $0.finish) }, uniquingKeysWith: { first, _ in first })
        spans = Writing.manualSummarySpans(project.tasks)
        taskAssignments = Dictionary(grouping: project.assignments, by: \.taskUID).mapValues { $0.map(\.uid) }
        reached = Writing.reached(project.tasks, taskAssignments, progress)
        resourceRows = Dictionary(grouping: project.assignments.indices) { project.assignments[$0].resourceUID }
        inactive = Set(project.tasks.filter { !$0.isActive }.map(\.uid))
        outlineCodes = OutlineCodeWriter(project.passThrough.elements("OutlineCodes"))
        totals = Amounts.byTask(project, progress.assignments)
    }

    mutating func bytes() -> [UInt8] {
        writeCalendars()
        writeTasks()
        writeResources()
        writeAssignments()
        writeLinks()
        writeCustomFields()
        writeSettings()
        writeDocumentProperties()
        writeViews()
        container.root.classID = MPPFile.classID
        container.set([MPPFile.project, "Props"], settings.bytes())
        return container.bytes()
    }

    /// A table's name, its number in the settings, and the numbers of its fields and of their map.
    private enum Table {
        case tasks, resources, calendars, assignments, links, outlineCodes
        var name: String {
            switch self {
            case .tasks: return "TBkndTask"
            case .resources: return "TBkndRsc"
            case .calendars: return "TBkndCal"
            case .assignments: return "TBkndAssn"
            case .links: return "TBkndCons"
            case .outlineCodes: return "TBkndOutlCode"
            }
        }
        var number: Int {
            switch self {
            case .tasks: return 1
            case .resources: return 2
            case .calendars: return 3
            case .assignments: return 4
            case .links: return 5
            case .outlineCodes: return 8
            }
        }
        var fieldClass: Int {
            switch self {
            case .tasks: return 0x0B40
            case .resources: return 0x0C40
            case .calendars: return 0x0D40
            case .assignments: return 0x0F40
            case .links: return 0x0E40
            case .outlineCodes: return 0x1640
            }
        }
        var map: Int {
            switch self {
            case .tasks: return ProjectKey.taskMap
            case .resources: return ProjectKey.resourceMap
            case .calendars: return ProjectKey.calendarMap
            case .assignments: return ProjectKey.assignmentMap
            case .links: return ProjectKey.linkMap
            case .outlineCodes: return ProjectKey.outlineCodeMap
            }
        }
    }

    /// A table to fill, starting with the places Project keeps at its front.
    private func builder(_ table: Table) -> TableBuilder {
        var out = TableBuilder(fieldClass: table.fieldClass)
        guard let node = container.root.child(MPPFile.project)?.child(table.name) else { return out }
        func stream(_ name: String) -> Bytes { Bytes(node.child(name)?.data ?? []) }
        let lengths = FieldMap(settings[table.map]).flagLengths
        let first = RecordTable.records(flags: stream("FixedMeta"), data: stream("FixedData"), length: lengths.0)
        let second = RecordTable.records(flags: stream("Fixed2Meta"), data: stream("Fixed2Data"), length: lengths.1)
        for (index, record) in first.enumerated() where index < second.count {
            guard record.data.count == 16, record.data.u16(2) == 0xFFFF else { break }
            out.add(flags: (record.flags.array, second[index].flags.array), data: (record.data.array, second[index].data.array))
        }
        return out
    }

    private mutating func finish(_ table: TableBuilder, _ kind: Table) {
        let length = table.write(MPPFile.project, table: kind.name, into: &container)
        // Project reads only as many rows, and as much of their values, as it is told there are.
        settings.set(0x100_0000 + kind.number, .le32(table.count))
        settings.set(0x1_0000 + kind.number, .le32(length))
        // None of them deleted, and no room left by values that are gone.
        settings.set(0x80_0000 + kind.number, .le32(0))
        settings.set(0x200_0000 + kind.number, .le32(0))
    }

    // MARK: Calendars

    /// The calendars as the file has them: one of its own for every resource.
    private struct CalendarPlan {
        struct Row { var uid: Int, base: Int, resource: Int, guid: [UInt8], calendar: ProjectCalendar? }
        var rows: [Row] = []
        /// By the plan's UID for a base calendar, and by resource.
        var bases: [Int: Int] = [:], own: [Int: Int] = [:]
        var guids: [Int: [UInt8]] = [:]
        var defaultName = "Standard", defaultUID = 1
    }

    private mutating func writeCalendars() {
        var plan = CalendarPlan(), used: Set<Int> = [], next = 1, names: Set<String> = []
        let wanted = Set(project.calendars.map(\.uid))
        func place(_ uid: Int?) -> Int {
            if let uid, uid > 0, used.insert(uid).inserted { return uid }
            while used.contains(next) || wanted.contains(next) { next += 1 }
            used.insert(next)
            return next
        }
        var bases = project.calendars.filter(\.isBaseCalendar)
        if bases.isEmpty { bases = [.standard(uid: project.calendarUID)] }
        for calendar in bases {
            var calendar = calendar
            // Project finds calendars by name.
            let name = calendar.name.isEmpty ? "Calendar" : calendar.name
            var number = 2
            calendar.name = name
            while !names.insert(calendar.name.lowercased()).inserted {
                calendar.name = "\(name) \(number)"
                number += 1
            }
            let uid = place(calendar.uid), guid = GUIDText.own(calendar.passThrough.value("GUID"))
            if plan.bases[calendar.uid] == nil { plan.bases[calendar.uid] = uid }
            plan.guids[uid] = guid
            plan.rows.append(CalendarPlan.Row(uid: uid, base: 0, resource: -1, guid: guid, calendar: calendar))
        }
        let main = plan.rows.first { $0.uid == plan.bases[project.calendarUID] } ?? plan.rows[0]
        plan.defaultName = main.calendar?.name ?? "Standard"
        plan.defaultUID = main.uid
        // The calendar of the resource that stands for nobody.
        let nobody = place(nil), nobodyGUID = prototypes.resource.bytes(ResourceField.calendarGUID) ?? GUIDText.own(nil)
        plan.rows.append(CalendarPlan.Row(uid: nobody, base: main.uid, resource: 0, guid: nobodyGUID, calendar: nil))
        plan.own[0] = nobody
        var taken: Set<Int> = []
        for resource in project.resources where resource.uid > 0 {
            let calendar = resource.calendarUID.flatMap { project.calendar(uid: $0) }
            let isOwn = calendar?.isBaseCalendar == false
            let uid = place(isOwn && taken.insert(calendar!.uid).inserted ? calendar!.uid : nil)
            let base = isOwn ? calendar?.baseCalendarUID : calendar?.uid
            plan.own[resource.uid] = uid
            // A resource and its calendar have the same GUID.
            let guid = GUIDText.own(resource.passThrough.value("GUID"))
            plan.rows.append(CalendarPlan.Row(uid: uid, base: base.flatMap { plan.bases[$0] } ?? main.uid, resource: resource.uid, guid: guid,
                                              calendar: isOwn ? calendar : nil))
            resourceGUIDs[resource.uid] = guid
        }
        var table = builder(.calendars)
        for row in plan.rows {
            let isBase = row.base <= 0
            var out = isBase ? prototypes.baseCalendar : prototypes.ownCalendar
            out.set(CalendarField.uid, row.uid)
            out.set(CalendarField.base, row.base)
            out.set(CalendarField.resource, row.resource)
            out.set(CalendarField.guid, bytes: row.guid)
            out.set(CalendarField.resourceGUID, bytes: isBase ? .zeros(16) : row.guid)
            out.set(CalendarField.baseGUID, bytes: isBase ? .zeros(16) : plan.guids[row.base] ?? .zeros(16))
            out.set(CalendarField.isBase, isBase)
            if isBase {
                let name = row.calendar?.name ?? "Standard"
                out.set(CalendarField.name, name)
                out.set(CalendarField.isBuiltIn, ["Standard", "24 Hours", "Night Shift"].contains(name))
            }
            out.set(CalendarField.hours, bytes: row.calendar.flatMap { CalendarHours.bytes($0) })
            table.add(out, uid: row.uid)
        }
        finish(table, .calendars)
        calendars = plan
    }

    // MARK: Tasks

    private mutating func writeTasks() {
        var table = builder(.tasks)
        let numbers = project.outlineNumbers(), clocks = CalendarClocks(project)
        for task in project.tasks { taskGUIDs[task.uid] = GUIDText.own(task.passThrough.value("GUID")) }
        taskGUIDs[0] = GUIDText.own(nil)
        table.add(projectSummary(clocks), uid: 0)

        // The task each is under, by the outline.
        var above: [Int] = [0]
        for (index, task) in project.tasks.enumerated() {
            let level = min(max(1, task.outlineLevel), above.count)
            above = Array(above.prefix(level)) + [task.uid]
            table.add(row(task, id: index + 1, level: level, parent: above[level - 1], number: numbers[index], clock: clocks[task.calendarUID]), uid: task.uid)
        }
        finish(table, .tasks)
    }

    /// Where the subtasks of each manually scheduled summary task begin and end, those at every level under it.
    private static func manualSummarySpans(_ tasks: [PlanTask]) -> [Int: (start: WallTime, finish: WallTime)] {
        guard tasks.contains(where: { $0.isSummary && $0.isManual }) else { return [:] }
        var out: [Int: (start: WallTime, finish: WallTime)] = [:]
        // From the bottom up: what is under each level so far, waiting for the task above it.
        var under: [(start: WallTime, finish: WallTime)?] = []
        func join(_ own: (start: WallTime, finish: WallTime)?, _ other: (start: WallTime, finish: WallTime)?) -> (start: WallTime, finish: WallTime)? {
            guard let own, let other else { return own ?? other }
            return (min(own.start, other.start), max(own.finish, other.finish))
        }
        for task in tasks.reversed() {
            let level = max(1, task.outlineLevel)
            while under.count <= level + 1 { under.append(nil) }
            let span = under[level + 1]
            for deeper in (level + 1)..<under.count { under[deeper] = nil }
            if task.isSummary, task.isManual, let span { out[task.uid] = span }
            under[level] = join(under[level], join((task.start, task.finish), task.isSummary ? span : nil))
        }
        return out
    }

    private typealias Reached = (stop: WallTime, resume: WallTime)

    /// A task has got as far as the one on it who has done least, and a summary as far as the subtask that is behind the others.
    private static func reached(_ tasks: [PlanTask], _ rows: [Int: [Int]], _ progress: (assignments: [Int: WorkProgress], unassigned: [Int: WorkProgress])) -> [Int: Reached] {
        guard tasks.contains(where: { $0.percentComplete > 0 || $0.actualStart != nil }) else { return [:] }
        func first(_ own: Reached?, _ other: Reached?) -> Reached? {
            guard let own, let other else { return own ?? other }
            return (min(own.stop, other.stop), min(own.resume, other.resume))
        }
        var out: [Int: Reached] = [:]
        // From the bottom up, as above: what is under each level so far, and whether any of it has begun.
        var under: [(reached: Reached?, hasBegun: Bool)] = []
        for task in tasks.reversed() {
            let level = max(1, task.outlineLevel), hasBegun = task.percentComplete > 0 || task.actualStart != nil || task.actualFinish != nil
            while under.count <= level + 1 { under.append((nil, false)) }
            var own: (reached: Reached?, hasBegun: Bool) = ((task.start, task.start), hasBegun)
            if task.isSummary {
                own = under[level + 1]
            } else if task.isFinished {
                own.reached = (task.finish, task.finish)
            } else if hasBegun {
                let each = progress.unassigned[task.uid].map { [$0] } ?? rows[task.uid]?.compactMap { progress.assignments[$0] } ?? []
                own.reached = each.reduce(nil) { first($0, ($1.stop, $1.resume)) } ?? own.reached
            }
            for deeper in (level + 1)..<under.count { under[deeper] = (nil, false) }
            if own.hasBegun { out[task.uid] = own.reached }
            under[level] = (first(under[level].reached, own.reached), under[level].hasBegun || own.hasBegun)
        }
        return out
    }

    private func projectSummary(_ clocks: CalendarClocks) -> RowBuilder {
        var out = prototypes.projectSummary
        let top = project.tasks.filter { $0.outlineLevel == 1 }
        let start = top.map(\.start).min() ?? project.startDate
        let finish = max(top.map(\.finish).max() ?? start, start)
        let minutes = clocks[nil].workingMinutes(from: start, to: finish)
        let percent = MSPDIWriter.overallPercent(project)
        var task = PlanTask(uid: 0, name: project.title.isEmpty ? project.name : project.title, outlineLevel: 0,
                            duration: PlanDuration(minutes: minutes), start: start)
        // Without this Project takes a plan scheduled from its finish for one that has just been turned round, and clears levelling's delays.
        if !project.scheduleFromStart { task.constraint = Constraint(.asLateAsPossible) }
        task.finish = finish
        task.earlyStart = start
        task.earlyFinish = finish
        task.lateStart = top.map(\.lateStart).min() ?? start
        task.lateFinish = top.map(\.lateFinish).max() ?? finish
        task.totalSlack = top.map(\.totalSlack).min() ?? 0
        task.isSummary = true
        task.isCritical = true
        task.percentComplete = percent
        if percent > 0 { task.actualStart = top.compactMap(\.actualStart).min() ?? start }
        if percent == 100 { task.actualFinish = finish }
        task.work = top.reduce(0) { $0 + $1.work }
        task.cost = project.cost
        task.actualCost = project.actualCost
        fill(&out, task, id: 0, level: 0, clock: clocks[nil])
        out.set(TaskField.guid, bytes: taskGUIDs[0])
        out.set(TaskField.earnedValueMethod, bytes: .le16(project.defaultEarnedValueMethod.rawValue))
        out.set(TaskField.type, 1)
        out.set(TaskField.parent, -1)
        out.set(TaskField.manualDuration, -1)
        out.set(133, true)
        return out
    }

    private func row(_ task: PlanTask, id: Int, level: Int, parent: Int, number: String, clock: WorkingTime) -> RowBuilder {
        var out = prototypes.task
        fill(&out, task, id: id, level: level, clock: clock)
        out.set(TaskField.parent, parent)
        out.set(TaskField.guid, bytes: taskGUIDs[task.uid])
        out.set(TaskField.parentGUID, bytes: taskGUIDs[parent])
        if let calendar = task.calendarUID.flatMap({ calendars.bases[$0] }) { out.set(1144, bytes: calendars.guids[calendar]) }
        if let wbs = task.passThrough.value("WBS"), wbs != number { out.set(TaskField.wbs, wbs) }
        out.set(TaskField.contact, task.passThrough.elements("Contact").first?.text)
        if !task.notes.isEmpty { out.set(TaskField.notes, bytes: RichText.bytes(task.notes)) }
        if task.passThrough.value("IsSubproject") == "1", let name = task.passThrough.value("SubprojectName") {
            out.set(TaskField.subproject, name)
            out.set(TaskField.subprojectReadOnly, task.passThrough.value("IsSubprojectReadOnly") == "1")
        }
        for (number, baseline) in task.baselines where TaskField.baselines.indices.contains(number) {
            let fields = TaskField.baselines[number]
            out.set(fields.start, bytes: baseline.start.map(MPPDate.bytes))
            out.set(fields.finish, bytes: baseline.finish.map(MPPDate.bytes))
            if let duration = baseline.duration {
                out.set(fields.duration, bytes: .le32(duration.minutes * 10))
                out.set(fields.units, bytes: .le16(DurationFormatCode.of(duration).code))
            }
            out.set(fields.work, bytes: .le(Double(baseline.work ?? 0) * 1000))
            out.set(fields.cost, bytes: .le((baseline.cost ?? 0) * 100))
        }
        for (field, value) in task.customValues { custom(&out, field, value.value) }
        for code in OutlineCodeWriter.choices(task.passThrough.elements("OutlineCode"), base: CustomFieldID.taskBase) where outlineCodes.has(code.guid) {
            out.set(code.field + 1, bytes: .joined([1, 7], .le32(outlineCodes.number(code.guid)), code.guid, .zeros(4)))
        }
        return out
    }

    /// What every row of the task table has, the project's own too.
    private func fill(_ out: inout RowBuilder, _ task: PlanTask, id: Int, level: Int, clock: WorkingTime) {
        let isSummary = task.isSummary, minutes = task.duration.minutes, percent = task.percentComplete
        out.set(TaskField.uid, task.uid)
        out.set(TaskField.id, id)
        out.set(TaskField.name, bytes: .text(task.name))
        out.set(TaskField.outlineLevel, level)
        out.set(TaskField.parent, 0)
        out.set(1145, Double(id + 1))
        out.set(TaskField.created, task.passThrough.value("CreateDate").flatMap { WallTime(iso8601: $0) } ?? now)

        // Dates and durations.
        // The file has a manually scheduled summary task where its subtasks are, and the dates it was given beside them.
        let span = spans[task.uid]
        out.set(TaskField.start, span?.start ?? task.start)
        out.set(TaskField.finish, span?.finish ?? task.finish)
        out.set(TaskField.earlyStart, task.earlyStart)
        out.set(TaskField.earlyFinish, task.earlyFinish)
        out.set(TaskField.lateStart, task.lateStart)
        out.set(TaskField.lateFinish, task.lateFinish)
        out.set(TaskField.freeSlack, task.freeSlack * 10)
        out.set(TaskField.startSlack, task.totalSlack * 10)
        out.set(TaskField.finishSlack, task.totalSlack * 10)
        let driver = driver(of: task, clock)
        out.set(1250, driver.kind)
        out.set(387, driver.unleveled)
        out.set(1255, driver.moment)
        // The time done, where % complete only says so roughly (SPEC 6.5).
        let done = task.actualDuration.map { $0 * 10 } ?? Int(rounding: Double(minutes) * Double(percent) / 10)
        out.set(TaskField.duration, minutes * 10)
        out.set(TaskField.actualDuration, done)
        out.set(TaskField.remainingDuration, max(0, minutes * 10 - done))
        // A summary's days are Project's own reckoning, which has a code of its own.
        let code = DurationFormatCode.of(task.duration).code
        let units = isSummary && task.duration.unit == .days && !task.duration.isElapsed ? (task.duration.isEstimated ? 53 : 21) : code
        out.set(TaskField.durationUnits, units)

        // Progress.
        out.set(TaskField.percentComplete, percent)
        let total = totals[task.uid] ?? Amounts(), share = total.work > 0 ? total.worked / total.work : Double(percent) / 100
        out.set(TaskField.percentWorkComplete, Int(rounding: share * 100))
        out.set(TaskField.actualStart, task.actualStart ?? (percent > 0 ? task.start : nil))
        out.set(TaskField.actualFinish, task.actualFinish ?? (percent >= 100 ? task.finish : nil))
        out.set(TaskField.stop, reached[task.uid]?.stop)
        out.set(TaskField.resume, reached[task.uid]?.resume)
        if task.physicalPercentComplete > 0 { out.set(TaskField.physicalPercentComplete, bytes: .le16(task.physicalPercentComplete)) }
        if task.earnedValueMethod == .physicalPercentComplete { out.set(TaskField.earnedValueMethod, bytes: .le16(task.earnedValueMethod.rawValue)) }

        // Work and costs.
        let work = Double(task.work) * 1000, worked = work * share
        out.set(TaskField.work, work)
        out.set(TaskField.actualWork, worked)
        out.set(TaskField.remainingWork, work - worked)
        out.set(TaskField.cost, money(task.cost))
        out.set(TaskField.actualCost, money(task.actualCost))
        out.set(TaskField.remainingCost, money(max(0, task.cost - task.actualCost)))
        out.set(TaskField.fixedCost, money(task.fixedCost))
        out.set(171, money(task.spentFixedCost))
        out.set(172, money(task.fixedCost - task.spentFixedCost))
        out.set(TaskField.fixedCostAccrual, task.fixedCostAccrual.rawValue)
        out.set(1173, 3)

        // How it is scheduled.
        let constraint = task.constraint
        out.set(TaskField.constraintType, constraint.kind.rawValue)
        out.set(TaskField.constraintDate, constraint.kind.needsDate ? constraint.date : nil)
        out.set(TaskField.deadline, task.deadline)
        out.set(TaskField.priority, task.priority)
        out.set(TaskField.type, task.type.rawValue)
        out.set(TaskField.calendar, task.calendarUID.flatMap { calendars.bases[$0] } ?? -1)
        out.set(TaskField.levelingDelay, task.levelingDelay.minutes * 10)
        out.set(178, 8)
        out.set(TaskField.manualStart, task.isManual ? task.manualStart : nil)
        out.set(TaskField.manualFinish, task.isManual && task.manualStart != nil ? task.manualFinish ?? task.finish : nil)
        // A manually scheduled summary task's duration is its subtasks' own; the one it was given is its dates'.
        let given = isSummary ? task.manualFinish.map { clock.workingMinutes(from: task.manualStart ?? task.start, to: $0) } : nil
        out.set(TaskField.manualDuration, task.isManual ? (given ?? minutes) * 10 : 0)
        out.set(TaskField.manualDurationUnits, code)

        // Project's own notes on the row: what it has been given and what to work out again. The plan's own row has no progress of its own.
        out.set(201, bytes: .le32(0x80 | (isSummary ? 0 : 0x2000) | (percent > 0 && task.uid != 0 ? 0x9000 : 0) | (task.fixedCost != 0 ? 0x20 : 0)))

        for field in TaskField.alwaysOn { out.set(field, true) }
        out.set(377, total.isAssigned)
        let spreads = task.splits.isEmpty ? [] : own(task).map(\.spread), isRestLeveled = spreads.contains(where: \.isRestLeveled)
        out.set(TaskField.isLeveled, task.levelingDelay.minutes != 0 || isRestLeveled || spreads.contains { $0.left.contains(where: \.isLeveling) })
        out.set(TaskField.isRestLeveled, isRestLeveled)
        out.set(TaskField.resumesByDate, resumingByDate.contains(task.uid))
        out.set(380, !isSummary && total.isAssigned)
        out.set(381, false)
        out.set(TaskField.hasStops, isSummary || !task.splits.isEmpty)
        out.set(TaskField.hasNoStops, !isSummary && task.splits.isEmpty)
        out.set(TaskField.summary, isSummary)
        out.set(TaskField.milestone, task.isShownAsMilestone || isSummary && minutes == 0)
        out.set(TaskField.critical, task.isCritical)
        out.set(TaskField.active, task.isActive)
        out.set(TaskField.manual, task.isManual)
        out.set(TaskField.effortDriven, task.isEffortDriven)
        out.set(TaskField.recurring, task.isRecurring)
        out.set(TaskField.ignoresResourceCalendar, task.ignoresResourceCalendars)
        out.set(TaskField.levelAssignments, task.passThrough.value("LevelAssignments") != "0")
        out.set(TaskField.levelingCanSplit, task.passThrough.value("LevelingCanSplit") != "0")
        out.set(TaskField.hideBar, task.passThrough.value("HideBar") == "1")
        out.set(TaskField.rollup, task.passThrough.value("Rollup") == "1")

        // Overtime work and cost, and values Project never leaves out.
        for (field, value) in [164: total.overtimeWorked, 165: total.overtime - total.overtimeWorked, 168: total.overtimeCost,
                               169: total.overtimeSpent, 170: total.overtimeCost - total.overtimeSpent] {
            out.set(field, bytes: .le(value))
        }
        for field in [1379, 1380] { out.set(field, bytes: [255, 255, 255, 255]) }
    }

    /// What decides when a task starts, as Project notes it for its Task Inspector: bits for
    /// progress (1), levelling (2), its constraint (4), its predecessors (8), the project's start
    /// (16), its calendar (32) and the tasks under it (64). With it, when that was, and when the
    /// task would start without levelling.
    private func driver(of task: PlanTask, _ clock: WorkingTime) -> (kind: Int, moment: WallTime?, unleveled: WallTime?) {
        let isDated = task.constraint.kind.needsDate
        if task.isSummary { return (isDated ? 4 : 64, nil, nil) }
        if task.isFinished { return (1, nil, nil) }
        if task.percentComplete > 0 || task.actualStart != nil { return (1, task.start, task.start) }
        // In a plan scheduled from its finish levelling makes a task earlier, and what counts is its finish without that.
        let unleveled = WallTime(minutes: (task.levelingDelay.minutes < 0 ? task.finish : task.start).minutes - task.levelingDelay.minutes)
        let isConstrained = isDated && (task.constraint.date == unleveled || task.constraint.date == task.finish)
        let last = task.predecessors.compactMap { link in finishes[link.predecessorUID] }.max()
        if task.levelingDelay.minutes > 0 { return (2 | (isConstrained ? 4 : last != nil ? 8 : 16), task.start, unleveled) }
        if task.levelingDelay.minutes < 0 { return (isConstrained ? 4 : last != nil ? 8 : 16, task.start, unleveled) }
        if isConstrained { return (4, task.start, last) }
        if last != nil {
            let moment = last == task.start ? task.start : clock.previousWorkingEnd(task.start)
            return (moment == task.start ? 8 : 40, moment, moment)
        }
        return task.start == project.startDate ? (16, task.start, nil) : (48, min(project.startDate, task.start), nil)
    }

    /// How far each of a task's assignments has got, or the task itself where nobody is on it.
    private func own(_ task: PlanTask) -> [WorkProgress] {
        if let own = progress.unassigned[task.uid] { return [own] }
        return taskAssignments[task.uid]?.compactMap { progress.assignments[$0] } ?? []
    }

    // MARK: Resources

    private mutating func writeResources() {
        var table = builder(.resources)
        table.add(resource(nil, id: 0), uid: 0)
        var id = 0
        for resource in project.resources where resource.uid > 0 {
            id += 1
            table.add(self.resource(resource, id: id), uid: resource.uid)
        }
        finish(table, .resources)
    }

    /// A resource's row; the one Project keeps for nobody when there is no resource.
    private func resource(_ resource: Resource?, id: Int) -> RowBuilder {
        var out = prototypes.resource
        let uid = resource?.uid ?? 0, type = resource?.type ?? .work
        out.set(ResourceField.uid, uid)
        out.set(ResourceField.id, id)
        out.set(ResourceField.position, Double(id + 1))
        out.set(ResourceField.calendar, calendars.own[uid] ?? -1)
        for field in [ResourceField.isWork, ResourceField.canLevel] { out.set(field, type == .work) }
        for field in ResourceField.alwaysOn { out.set(field, true) }
        out.set(ResourceField.created, now)
        out.set(739, bytes: .zeros(16))
        guard let resource else { return out }
        let guid = resourceGUIDs[uid]
        out.set(ResourceField.guid, bytes: guid)
        out.set(ResourceField.calendarGUID, bytes: guid)
        out.set(ResourceField.name, bytes: .text(resource.name))
        out.set(ResourceField.initials, resource.initials)
        out.set(ResourceField.group, resource.group)
        out.set(ResourceField.code, resource.passThrough.value("Code"))
        out.set(ResourceField.email, resource.email)
        if !resource.notes.isEmpty { out.set(ResourceField.notes, bytes: RichText.bytes(resource.notes)) }
        if type == .material { out.set(ResourceField.materialLabel, resource.materialLabel) }
        out.set(85, bytes: .le32(2))
        out.set(ResourceField.isCost, type == .cost)
        out.set(ResourceField.canLevel, type == .work && resource.passThrough.value("CanLevel") != "0")
        out.set(25, resource.isOverallocated)
        out.set(ResourceField.maxUnits, resource.maxUnits * 10_000)
        out.set(26, resource.peakUnits * 10_000)
        out.set(ResourceField.accrueAt, resource.accrual.rawValue)
        if resource.passThrough.value("BookingType") == "1" { out.set(ResourceField.bookingType, bytes: .le16(1)) }
        if type != .cost {
            let first = resource.rateEntries(table: 0)[0]
            out.set(ResourceField.standardRate, first.standardRate)
            out.set(ResourceField.overtimeRate, first.overtimeRate)
            out.set(ResourceField.costPerUse, first.costPerUse * 100)
            out.set(70, first.standardRateFormat)
            out.set(71, first.overtimeRateFormat)
            for number in 0...4 {
                let entries = number == 0 ? resource.rateEntries(table: 0) : resource.rates.filter { $0.table == number }.isEmpty ? [] : resource.rateEntries(table: number)
                // Table A with one rate is the resource's own rate.
                if number == 0 ? entries.count > 1 : !entries.isEmpty { out.set(ResourceField.rateTables + number, bytes: RateTables.bytes(entries)) }
            }
            if !resource.availability.isEmpty { out.set(ResourceField.availability, bytes: RateTables.bytes(resource.availability)) }
        }
        // Its work and cost, added up from its assignments but those of inactive tasks.
        var work = 0.0, worked = 0.0, overtime = 0.0, overtimeWorked = 0.0, cost = 0.0, spent = 0.0
        for index in resourceRows[uid] ?? [] where !inactive.contains(project.assignments[index].taskUID) {
            let assignment = project.assignments[index], amounts = Amounts(assignment, progress.assignments[assignment.uid], isCost: type == .cost)
            work += amounts.work
            worked += amounts.worked
            overtime += amounts.overtime
            overtimeWorked += amounts.overtimeWorked
            cost += money(assignment.cost)
            spent += money(assignment.actualCost)
        }
        out.set(ResourceField.cost, cost)
        out.set(ResourceField.actualCost, spent)
        out.set(ResourceField.remainingCost, max(0, cost - spent))
        out.set(ResourceField.work, work)
        out.set(14, worked)
        out.set(22, work - worked)
        out.set(38, work - overtime)
        out.set(16, overtime)
        out.set(39, overtimeWorked)
        out.set(40, overtime - overtimeWorked)
        for item in resource.passThrough.elements("Baseline") {
            guard let number = item.int("Number"), ResourceField.baselines.indices.contains(number) else { continue }
            let fields = ResourceField.baselines[number]
            out.set(fields.work, bytes: .le((item.string("Work").flatMap(XSDDuration.exactMinutes) ?? 0) * 1000))
            out.set(fields.cost, bytes: .le(item.double("Cost") ?? 0))
        }
        for item in resource.passThrough.elements("ExtendedAttribute") {
            guard let field = item.int("FieldID"), let value = item.text("Value") else { continue }
            custom(&out, field, value)
        }
        for code in OutlineCodeWriter.choices(resource.passThrough.elements("OutlineCode"), base: CustomFieldID.resourceBase) where outlineCodes.has(code.guid) {
            out.set(code.field + 1, bytes: .joined([1, 7], .le32(outlineCodes.number(code.guid)), code.guid, .zeros(4)))
        }
        return out
    }

    /// The work of assignments in thousandths of a minute, and what their overtime costs in cents.
    private struct Amounts {
        var work = 0.0, worked = 0.0, overtime = 0.0, overtimeWorked = 0.0, overtimeCost = 0.0, overtimeSpent = 0.0
        var isAssigned = false

        init() {}

        init(_ assignment: Assignment, _ progress: WorkProgress?, isCost: Bool) {
            let spread = progress?.spread ?? WorkSpread()
            func sum(_ value: (WorkSpread.Step) -> Double) -> Double {
                let done = spread.done.reduce(0) { $0 + value($1) }, all = spread.left.reduce(done) { $0 + value($1) }
                return all > 0 ? done / all : -1
            }
            let byWork = sum(\.work), byTime = sum(\.minutes)
            let share = byWork >= 0 ? byWork : byTime >= 0 ? byTime : 0
            // Project gives an amount of money a little work of its own.
            work = isCost ? assignment.costAmount * 6 : Double(assignment.work) * 1000
            overtime = isCost ? 0 : Double(min(assignment.work, assignment.overtimeWork)) * 1000
            overtimeWorked = overtime * share
            worked = work * share
            isAssigned = true
        }

        mutating func price(_ rate: Double) {
            overtimeCost = overtime / 60_000 * rate * 100
            overtimeSpent = overtimeWorked / 60_000 * rate * 100
        }

        mutating func add(_ other: Amounts) {
            work += other.work
            worked += other.worked
            overtime += other.overtime
            overtimeWorked += other.overtimeWorked
            overtimeCost += other.overtimeCost
            overtimeSpent += other.overtimeSpent
            isAssigned = isAssigned || other.isAssigned
        }

        /// Added up for every task with those under it; only work resources do work.
        static func byTask(_ project: Project, _ progress: [Int: WorkProgress]) -> [Int: Amounts] {
            let resources = Dictionary(project.resources.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
            var out: [Int: Amounts] = [:]
            for assignment in project.assignments {
                guard let resource = resources[assignment.resourceUID], resource.uid > 0 else { continue }
                var amounts = Amounts(assignment, progress[assignment.uid], isCost: resource.type == .cost)
                if resource.type != .work {
                    amounts = Amounts()
                    amounts.isAssigned = true
                } else if amounts.overtime > 0 {
                    amounts.price(resource.rateEntries(table: assignment.costRateTable).first?.overtimeRate ?? 0)
                }
                out[assignment.taskUID, default: Amounts()].add(amounts)
            }
            // From the bottom up, each task's go to the one it is under.
            var above: [Int] = [0], parents: [(uid: Int, parent: Int)] = []
            for task in project.tasks {
                let level = min(max(1, task.outlineLevel), above.count)
                parents.append((task.uid, above[level - 1]))
                above = Array(above.prefix(level)) + [task.uid]
            }
            for (uid, parent) in parents.reversed() where uid != parent { if let own = out[uid] { out[parent, default: Amounts()].add(own) } }
            return out
        }
    }

    // MARK: Assignments

    private mutating func writeAssignments() {
        var table = builder(.assignments)
        let tasks = Dictionary(project.tasks.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let resources = Dictionary(project.resources.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        var used: Set<Int> = [], next = (project.assignments.map(\.uid).max() ?? 0) + 1
        func place(_ uid: Int?) -> Int {
            if let uid, uid > 0, used.insert(uid).inserted { return uid }
            next = max(1, next)
            defer { next += 1 }
            return next
        }
        for assignment in project.assignments {
            guard let task = tasks[assignment.taskUID], let resource = resources[assignment.resourceUID], resource.uid > 0 else { continue }
            let uid = place(assignment.uid)
            table.add(row(assignment, uid: uid, of: task, resource: resource, progress.assignments[assignment.uid]), uid: uid)
        }
        // Every task without assignments has one all the same, with nobody on it.
        for task in project.tasks {
            guard let progress = progress.unassigned[task.uid] else { continue }
            var assignment = Assignment(uid: 0, taskUID: task.uid, resourceUID: -65535, work: task.duration.minutes)
            assignment.start = task.start
            assignment.finish = task.finish
            let uid = place(nil)
            table.add(row(assignment, uid: uid, of: task, resource: nil, progress), uid: uid)
        }
        finish(table, .assignments)
    }

    private func row(_ assignment: Assignment, uid: Int, of task: PlanTask, resource: Resource?, _ progress: WorkProgress?) -> RowBuilder {
        var out = prototypes.assignment
        let isCost = resource?.type == .cost, isStarted = progress?.spread.done.isEmpty == false || (task.percentComplete > 0 && task.duration.minutes == 0) || (resource == nil && task.actualStart != nil)
        var amounts = Amounts(assignment, progress, isCost: isCost)
        out.set(AssignmentField.uid, uid)
        out.set(AssignmentField.task, task.uid)
        out.set(AssignmentField.resource, resource?.uid ?? -65535)
        out.set(AssignmentField.guid, bytes: GUIDText.own(assignment.passThrough.value("GUID")))
        out.set(AssignmentField.taskGUID, bytes: taskGUIDs[task.uid])
        out.set(AssignmentField.resourceGUID, bytes: resource.map { resourceGUIDs[$0.uid] ?? [] } ?? GUIDText.nobody)
        out.set(AssignmentField.start, assignment.start)
        out.set(AssignmentField.finish, assignment.finish)
        out.set(AssignmentField.stop, progress?.stop ?? assignment.start)
        out.set(AssignmentField.resume, progress?.resume ?? assignment.start)
        out.set(AssignmentField.units, isCost ? 6 : assignment.units * 10_000)
        out.set(AssignmentField.work, amounts.work)
        out.set(AssignmentField.regularWork, amounts.work - amounts.overtime)
        out.set(AssignmentField.actualWork, amounts.worked)
        out.set(AssignmentField.remainingWork, amounts.work - amounts.worked)
        out.set(AssignmentField.delay, assignment.delay * 10)
        out.set(AssignmentField.levelingDelay, assignment.levelingDelay * 10)
        out.set(55, 7)
        out.set(AssignmentField.rateTable, assignment.costRateTable)
        out.set(AssignmentField.cost, money(assignment.cost))
        out.set(AssignmentField.actualCost, money(assignment.actualCost))
        out.set(AssignmentField.remainingCost, money(max(0, assignment.cost - assignment.actualCost)))
        // Material used by the day or the week instead of all told.
        let scale = assignment.passThrough.value("RateScale").flatMap { Int($0) } ?? 0
        out.set(AssignmentField.rateScale, scale)
        out.set(AssignmentField.marks, bytes: .le32((scale > 0 ? 0x01 : 0) | (amounts.overtime > 0 ? 0x04 : 0) | (isCost ? 0x4000 : 0) | (assignment.levelingDelay > 0 ? 0x20000 : 0)))
        for field in AssignmentField.alwaysOn { out.set(field, true) }
        for field in AssignmentField.isCost { out.set(field, isCost) }
        out.set(41, isStarted)
        out.set(42, isStarted && task.isFinished)

        out.set(AssignmentField.created, now)
        out.set(267, bytes: .zeros(8))
        out.set(665, bytes: .zeros(16))
        if resource == nil { out.set(667, bytes: .zeros(16)) }
        if amounts.overtime > 0 {
            amounts.price(resource?.rateEntries(table: assignment.costRateTable).first?.overtimeRate ?? 0)
            out.set(AssignmentField.overtimeWork, bytes: .le(amounts.overtime))
            out.set(13, bytes: .le(amounts.overtimeWorked))
            out.set(14, bytes: .le(amounts.overtime - amounts.overtimeWorked))
            out.set(30, bytes: .le(amounts.overtimeSpent))
            out.set(31, bytes: .le(amounts.overtimeCost - amounts.overtimeSpent))
        }
        for (number, baseline) in assignment.baselines where AssignmentField.baselines.indices.contains(number) {
            let fields = AssignmentField.baselines[number]
            out.set(fields.start, bytes: baseline.start.map(MPPDate.bytes))
            out.set(fields.finish, bytes: baseline.finish.map(MPPDate.bytes))
            out.set(fields.work, bytes: .le(Double(baseline.work ?? 0) * 1000))
            out.set(fields.cost, bytes: .le(money(baseline.cost ?? 0)))
        }
        if isCost { out.set(652, bytes: RateTables.amount(work: amounts.work)) }
        guard let progress else { return out }
        // An amount of money has only its made-up work to spread.
        let spread = isCost ? progress.spread.level(work: amounts.work / 1000) : progress.spread
        out.set(AssignmentField.remainingSpread, bytes: WorkSpreadBytes.left(spread, units: assignment.work == 0 && task.duration.minutes > 0 ? 0 : assignment.units))
        for field in AssignmentField.levelingStops { out.set(field, spread.left.contains(where: \.isLeveling)) }
        if isStarted {
            out.set(AssignmentField.actualSpread, bytes: WorkSpreadBytes.done(spread.done))
            // Without the first day's hours Project loses what was done (pymppwriter #1221).
            if !progress.firstHours.isEmpty { out.set(87, bytes: WorkSpreadBytes.hours(progress.firstHours)) }
        }
        if amounts.overtimeWorked > 0 {
            let share = amounts.overtimeWorked / 1000 / max(1e-9, spread.done.reduce(0) { $0 + $1.work })
            out.set(51, bytes: WorkSpreadBytes.done(spread.done.map { WorkSpread.Step(minutes: $0.minutes, work: $0.work * share) }))
        }
        return out
    }

    // MARK: Links

    private mutating func writeLinks() {
        var table = builder(.links), uid = 0
        let known = Set(project.tasks.map(\.uid))
        for task in project.tasks {
            for link in task.predecessors where known.contains(link.predecessorUID) && link.predecessorUID != task.uid {
                uid += 1
                var out = prototypes.link
                out.set(LinkField.uid, uid)
                out.set(LinkField.from, link.predecessorUID)
                out.set(LinkField.to, task.uid)
                out.set(LinkField.type, link.type.rawValue)
                out.set(LinkField.lag, link.percentLag?.linkLag ?? link.lag.minutes * 10)
                out.set(LinkField.lagUnits, link.percentLag?.format ?? DurationFormatCode.of(link.lag).code)
                out.set(LinkField.guid, bytes: GUIDText.own(nil))
                out.set(LinkField.fromGUID, bytes: taskGUIDs[link.predecessorUID] ?? .zeros(16))
                out.set(LinkField.toGUID, bytes: taskGUIDs[task.uid] ?? .zeros(16))
                table.add(out, uid: uid)
            }
        }
        finish(table, .links)
    }

    // MARK: Custom fields

    /// A custom field's value, as its kind of field holds it.
    private func custom(_ out: inout RowBuilder, _ fieldID: Int, _ value: String) {
        guard let kind = CustomFieldID.field(fieldID)?.kind else { return }
        let field = fieldID & 0xFFFF, text = value.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .text: out.set(field, value)
        case .number, .cost: if let number = Double(text), number.isFinite { out.set(field, bytes: .le(number)) }
        case .date, .start, .finish: if let date = WallTime(iso8601: text) { out.set(field, bytes: MPPDate.bytes(date)) }
        case .flag: out.set(field, text == "1" || text.lowercased() == "true")
        case .duration: if let tenths = DurationText.tenths(of: text) { out.set(field, bytes: .le32(tenths)) }
        case .outlineCode: break
        }
    }

    private mutating func writeCustomFields() {
        var table = builder(.outlineCodes)
        outlineCodes.fill(&table)
        if container.stream(MPPFile.project, Table.outlineCodes.name, "FixedMeta") != nil { finish(table, .outlineCodes) }

        var names: [Int: String] = [:]
        for field in project.customFields where !field.alias.isEmpty { names[field.fieldID] = field.alias }
        names.merge(outlineCodes.aliases) { first, _ in first }
        let tasks = names.filter { $0.key < CustomFieldID.resourceBase }, resources = names.filter { $0.key >= CustomFieldID.resourceBase }
        // A task field is there twice, in the tasks' definitions and in the assignments'.
        let defined = Set(tasks.keys).union(outlineCodes.lists.keys).filter { $0 < CustomFieldID.resourceBase }.sorted()
        let definitions = defined.compactMap { CustomFieldDefinition($0, list: outlineCodes.lists[$0]) }
        func write(_ kind: Table, _ names: [Int: String], _ rows: [[UInt8]]) {
            guard let stream = container.stream(MPPFile.project, kind.name, "Props") else { return }
            var props = PropertyStream(stream)
            props.set(ProjectKey.customFields, CustomFieldDefinition.block(names: names, rows: rows), type: 0)
            container.set([MPPFile.project, kind.name, "Props"], props.bytes())
        }
        write(.tasks, tasks, definitions.map { $0.bytes(forTasks: true) })
        write(.resources, resources, [])
        write(.assignments, [:], definitions.map { $0.bytes(forTasks: false) })
        settings.set(0x240_13C5, .joined(.le32(0), .le32(definitions.count), definitions.flatMap { [UInt8].le32($0.field) + .le32($0.companion) }))
        settings.set(0x240_138C, outlineCodes.masks)
        // The blank plan's formulas and indicators.
        settings.set(0x240_1390, .le32(8) + .le32(0))
    }

    // MARK: Project

    private mutating func writeSettings() {
        func number(_ key: Int, _ value: Int?) {
            guard let value, let old = settings[key] else { return }
            settings.set(key, old.count >= 4 ? .le32(value) : .le16(value))
        }
        func flag(_ key: Int, _ value: Bool?) { number(key, value.map { $0 ? 1 : 0 }) }
        func date(_ key: Int, _ value: WallTime?) { settings.set(key, MPPDate.bytes(value), type: 4) }
        // Settings that are text end with two NULs.
        func text(_ key: Int, _ value: String) { settings.set(key, .text(value) + [0, 0], type: 0) }
        func kept(_ name: String) -> String? { project.passThrough.value(name) }
        func keptNumber(_ name: String) -> Int? { kept(name).flatMap { Int($0) } }
        func keptFlag(_ name: String) -> Bool? { kept(name).map { $0 == "1" || $0.lowercased() == "true" } }
        func keptDate(_ name: String) -> WallTime? { kept(name).flatMap { WallTime(iso8601: $0) } }

        text(ProjectKey.title, project.title.isEmpty ? project.name : project.title)
        settings.set(ProjectKey.guid, GUIDText.own(kept("GUID")))
        date(ProjectKey.start, project.startDate)
        date(ProjectKey.finish, project.finishDate)
        flag(ProjectKey.scheduleFromStart, project.scheduleFromStart)
        date(ProjectKey.created, keptDate("CreationDate") ?? now)
        date(ProjectKey.lastSaved, now)
        date(0x240_13B1, now)
        date(ProjectKey.statusDate, project.statusDate)
        text(ProjectKey.calendarName, calendars.defaultName)
        settings.set(0x240_13C2, calendars.guids[calendars.defaultUID] ?? .zeros(16))
        // A calendar older versions kept for baselines.
        settings.remove([0x240_1393])
        settings.set(0x240_13BD, .zeros(16))
        text(ProjectKey.currencySymbol, project.currencySymbol)
        // Not the blank plan's currency when the plan names none.
        text(ProjectKey.currencyCode, kept("CurrencyCode") ?? "")
        number(ProjectKey.currencyPosition, keptNumber("CurrencySymbolPosition"))
        number(ProjectKey.currencyDigits, keptNumber("CurrencyDigits"))
        number(ProjectKey.criticalSlack, project.criticalSlackLimit)
        number(ProjectKey.durationUnit, keptNumber("DurationFormat"))
        number(ProjectKey.workUnit, keptNumber("WorkFormat"))
        flag(ProjectKey.splitsInProgress, project.splitsInProgressTasks)
        flag(ProjectKey.autolink, keptFlag("Autolink"))
        number(ProjectKey.startTime, project.defaultStartTime * 10)
        number(ProjectKey.finishTime, project.defaultFinishTime * 10)
        number(ProjectKey.minutesPerDay, project.minutesPerDay)
        number(ProjectKey.minutesPerWeek, project.minutesPerWeek)
        number(ProjectKey.daysPerMonth, project.daysPerMonth)
        number(ProjectKey.firstWeekday, keptNumber("WeekStartDay"))
        number(ProjectKey.fiscalStartMonth, keptNumber("FYStartDate"))
        flag(ProjectKey.fiscalYearByStart, keptFlag("FiscalYearStart"))
        number(ProjectKey.taskType, keptNumber("DefaultTaskType"))
        flag(ProjectKey.effortDriven, keptFlag("NewTasksEffortDriven"))
        flag(ProjectKey.estimated, keptFlag("NewTasksEstimated"))
        flag(ProjectKey.newTasksManual, keptFlag("NewTasksAreManual"))
        flag(ProjectKey.multipleCriticalPaths, project.multipleCriticalPaths)
        flag(ProjectKey.linksWin, !project.honorConstraints)
        flag(ProjectKey.entersActualCosts, keptFlag("EditableActualCosts"))
        flag(ProjectKey.spreadsActualCost, keptFlag("SpreadActualCost"))
        date(ProjectKey.levelFrom, keptDate("LevelingFrom"))
        date(ProjectKey.levelTo, keptDate("LevelingTo"))
        number(ProjectKey.earnedValueMethod, project.defaultEarnedValueMethod.rawValue)
        if project.earnedValueBaseline > 0 { number(ProjectKey.earnedValueBaseline, project.earnedValueBaseline + 11) }
        for number in 0...10 {
            let isSaved = project.tasks.contains { $0.baselines[number]?.start != nil }
            date(ProjectKey.baselineSaved + number, isSaved ? details.baselineDates[number] ?? now : nil)
        }
        // Counters that Project 2010 left, which make later versions renumber the tasks.
        settings.remove([0x240_00AE])
    }

    private mutating func writeDocumentProperties() {
        func kept(_ name: String) -> String? { project.passThrough.value(name) }
        let summaryName = "\u{5}SummaryInformation", moreName = "\u{5}DocumentSummaryInformation"
        if var summary = PropertySet(container.stream(summaryName)) {
            summary.set(PropertySet.title, project.title.isEmpty ? project.name : project.title)
            summary.set(PropertySet.subject, kept("Subject"))
            summary.set(PropertySet.author, kept("Author"))
            summary.set(PropertySet.keywords, kept("Keywords"))
            summary.set(PropertySet.comments, kept("Comments"))
            // Who last saved the blank plan, and how often.
            summary.remove([PropertySet.lastAuthor, PropertySet.revision, PropertySet.printed])
            summary.set(PropertySet.created, date: Date())
            summary.set(PropertySet.saved, date: Date())
            container.set([summaryName], summary.bytes())
        }
        if var more = PropertySet(container.stream(moreName)) {
            more.set(PropertySet.category, kept("Category"))
            more.set(PropertySet.manager, kept("Manager"))
            more.set(PropertySet.company, kept("Company"))
            more.setCustom(details.customProperties)
            container.set([moreName], more.bytes())
        }
        // The blank plan's own file name.
        if let stream = container.stream("Props14") {
            var file = PropertyStream(stream)
            if file[ProjectKey.fileName] != nil { file.set(ProjectKey.fileName, .text("Project.mpp")) }
            container.set(["Props14"], file.bytes())
        }
    }

    // MARK: Views

    /// The views remember the blank plan's tasks and dates.
    private mutating func writeViews() {
        guard container.root.child(MPPFile.views) != nil else { return }
        let uids = project.tasks.map(\.uid), guids = taskGUIDs, onTimeline = details.timelineTasks, start = project.startDate
        let oldStart = file.settings[ProjectKey.start]?.array ?? []
        Writing.change(ViewStorage.viewName, number: 1, in: &container) { value in
            if value.field == ViewStorage.timelineField {
                let text = Bytes(value.data).text()
                guard text.contains("<TLViewData") else { return nil }
                return .text(ViewStorage.timeline(text, tasks: uids.filter(onTimeline.contains).map { ($0, GUIDText.text(guids[$0] ?? [])) }))
            }
            // The chart opens where it was scrolled to: the blank plan's start.
            return oldStart.count == 4 ? value.data.replacing(oldStart, with: MPPDate.bytes(start)) : nil
        }
        Writing.change("CEdl", number: 7, in: &container) { value in
            guard value.field == 6 else { return nil }
            let data = ViewStorage.withoutPath(value.data)
            return ViewStorage.paintedRows(data, tasks: uids) ?? data
        }
    }

    /// Changes values in a table of the views, and says how long they are now.
    private static func change(_ table: String, number: Int, in container: inout CompoundFile, _ change: ((uid: Int, field: Int, fieldClass: Int, data: [UInt8])) -> [UInt8]?) {
        var values = TableBuilder.values(MPPFile.views, table, in: container), isChanged = false
        for index in values.indices {
            guard let data = change(values[index]) else { continue }
            values[index].data = data
            isChanged = true
        }
        guard isChanged else { return }
        let length = TableBuilder.write(values, MPPFile.views, table, into: &container)
        guard let stream = container.stream(MPPFile.views, "Props") else { return }
        var props = PropertyStream(stream)
        props.set(0x1_0000 + number, .le32(length))
        container.set([MPPFile.views, "Props"], props.bytes())
    }
}

/// Working time by calendar, each worked out once.
private final class CalendarClocks {
    private let project: Project
    private var known: [Int: WorkingTime] = [:]

    init(_ project: Project) { self.project = project }

    subscript(_ uid: Int?) -> WorkingTime {
        let uid = uid ?? project.calendarUID
        if let clock = known[uid] { return clock }
        let clock = WorkingTime(calendarUID: uid, calendars: project.calendars)
        known[uid] = clock
        return clock
    }
}
