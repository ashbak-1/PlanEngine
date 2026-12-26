// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation
import PlanEngine

/// Writes Microsoft Project files (docs/MPP.md). A new file is made from a blank plan saved
/// by Project, which gives it its views, its styles and the layout of its rows; every task,
/// resource, link, assignment, calendar and option in it is replaced. A file can also be
/// saved over: then it keeps its own views, whichever version of Project it is from.
///
/// What Project needs besides the plain values was first worked out, by opening files in
/// Project, for pymppwriter by Kevin McAleer (MIT licence; see NOTICE.md).
public enum MPPWriter {
    /// `template` is a plan saved by a current version of Project that holds a summary task
    /// with two tasks under it, the second linked to the first.
    ///
    /// `original` is a file this one is to replace. The new one keeps its views, tables, filters,
    /// groups, reports and macros, and of the tasks and resources that are in both also their
    /// GUIDs and what the views remember of them, such as formatting. Document properties and
    /// options the plan says nothing about stay as they are, too; an empty text clears one.
    /// If it has no Timeline (`MPPDetails.hasTimeline`), it doesn't get one, and the tasks on it are left out.
    /// Throws what reading the original would, and `unknownLayout` where its rows can't be written.
    ///
    /// Only what has changed in the plan is changed in the file. `before` is the plan as it was read
    /// from the original. A program that doesn't keep all that `MPPReader` finds should give what it
    /// would keep of it, or what it dropped is taken for a change. Resources without assignments that
    /// aren't in it stay in the file. A plan that has none of the original's tasks is another one:
    /// then only what it says nothing about stays of custom fields.
    ///
    /// `date` is when the file says it was saved. New rows get it, and baselines whose own isn't known.
    ///
    /// The new file takes `password` to open, or none if that is nil or empty; `originalPassword` is the original's.
    /// As in Project, the document properties, such as the title and the author, can be read without it.
    public static func data(_ project: Project, details: MPPDetails = MPPDetails(), over original: Data? = nil, readAs before: Project? = nil, originalPassword: String? = nil, password: String? = nil,
                            template: Data, savedAt date: Date = Date()) throws -> Data {
        let blank: MPPFile, now = WallTime(utcDate: date)
        do { blank = try MPPFile([UInt8](template)) } catch { throw MPPError.unusableTemplate }
        guard let original else {
            var writing = try Writing(project, details: details, blank: blank, now: now)
            return try Data(writing.bytes(protection(password)))
        }
        let file = try MPPFile([UInt8](original), password: originalPassword)
        var rehearsal = try Writing(before ?? MPPReader.read(file).project, details: MPPDetails(), blank: blank, original: file, now: now, isRehearsal: true)
        var writing = try Writing(project, details: details, blank: blank, original: file, before: rehearsal.rehearse(), now: now)
        // A table that couldn't be opened can only stay with the key it has.
        if !file.closed.isEmpty, password != originalPassword { throw MPPError.unknownLayout }
        return try Data(writing.bytes(file.closed.isEmpty ? protection(password) : file.protection))
    }

    private static func protection(_ password: String?) throws -> Protection? { try password.flatMap { $0.isEmpty ? nil : try Protection(password: $0) } }
}

/// The rows of the blank plan that new ones are copied from, as the file being written lays them out.
private struct Prototypes {
    let projectSummary, task, resource, assignment, link, baseCalendar, ownCalendar: RowBuilder

    init(_ blank: MPPFile, for file: MPPFile) throws {
        // Versions before 365 don't have all the fields.
        guard TaskField.alwaysOn.allSatisfy({ blank.tasks.map[$0] != nil }) else { throw MPPError.unusableTemplate }
        func first(_ table: RecordTable, _ key: Int, where matches: (RecordTable.Row) -> Bool) throws -> RowBuilder {
            let map = table.map, own = FieldMap(file.settings[key])
            guard map.isComplete, let row = table.rows.first(where: { $0.fixed.0.count == map.rowLengths.0 && matches($0) }) else { throw MPPError.unusableTemplate }
            guard own.isComplete else { throw MPPError.unknownLayout }
            return RowBuilder(row, laidOutBy: own)
        }
        let tasks = blank.tasks, calendars = blank.calendars
        projectSummary = try first(tasks, ProjectKey.taskMap) { $0.int(TaskField.uid) == 0 }
        task = try first(tasks, ProjectKey.taskMap) { $0.int(TaskField.uid) ?? 0 > 0 && $0.flag(TaskField.summary) != true }
        resource = try first(blank.resources, ProjectKey.resourceMap) { $0.int(ResourceField.uid) == 0 }
        assignment = try first(blank.assignments, ProjectKey.assignmentMap) { $0.int(AssignmentField.task) ?? 0 > 0 }
        link = try first(blank.links, ProjectKey.linkMap) { $0.int(LinkField.from) ?? 0 > 0 }
        baseCalendar = try first(calendars, ProjectKey.calendarMap) { $0.int(CalendarField.base) ?? 0 <= 0 }
        ownCalendar = try first(calendars, ProjectKey.calendarMap) { $0.int(CalendarField.base) ?? 0 > 0 }
    }
}

/// An amount as Project keeps it: in the currency's hundredths.
private func money(_ value: Double) -> Double { (value * 10_000).rounded() / 100 }

/// The plan as it was in the file being saved over, put as a new file would have it: what is the same now hasn't changed.
private struct Before {
    let rows: [RowKey: RowBuilder]
    let settings: PropertyStream
    let title: String
    /// What Project XML has of it that isn't in the plan's own fields.
    let passThrough: [PassThrough]
    let fields: FieldPlan
}

/// What a plan says of its custom fields.
private struct FieldPlan {
    let names: [Int: String]
    /// The formula and the roll-up of each field whose values aren't all typed.
    let calculations: [Int: FieldCalculation]
    /// The lookup lists of outline codes by field, how many levels each has, and its values' numbers in order.
    let lists: [Int: [UInt8]], levels: [[UInt8]: Int], values: [[UInt8]: [Int]]
    /// Every field that has a name, a formula, a list or a value.
    let used: Set<Int>

    init(_ project: Project, _ codes: OutlineCodeWriter) {
        var names: [Int: String] = [:], calculations: [Int: FieldCalculation] = [:]
        for field in project.customFields where CustomFieldID.field(field.fieldID) != nil {
            if !field.alias.isEmpty { names[field.fieldID] = field.alias }
            calculations[field.fieldID] = FieldCalculation(field, in: project)
        }
        names.merge(codes.aliases) { first, _ in first }
        self.names = names
        self.calculations = calculations
        lists = codes.lists
        levels = codes.levels
        values = Dictionary(grouping: codes.values, by: \.entry.list).mapValues { $0.map(\.uid) }
        var used = Set(names.keys).union(codes.lists.keys).union(calculations.keys)
        for task in project.tasks { used.formUnion(task.customValues.keys) }
        for resource in project.resources { used.formUnion(resource.customValues.keys) }
        self.used = used
    }

    /// Whether the file needs a definition of a field. Project makes none for a resource's field that only has a name.
    func defines(_ field: Int) -> Bool {
        calculations[field] != nil || lists[field] != nil || names[field] != nil && (field < CustomFieldID.resourceBase || CustomFieldID.field(field)?.kind == .outlineCode)
    }
}

private struct Writing {
    let project: Project
    let details: MPPDetails
    /// The blank plan, or the file being saved over and the rows of it that the plan still has.
    let file: MPPFile
    let isSavingOver: Bool
    let kept: KeptRows
    let prototypes: Prototypes
    /// What was in the file. While that is found out no tables are written, only their rows kept.
    private let before: Before?
    private let isRehearsing: Bool
    /// Whether the plan is the one the file has, changed or not, and not another one that takes its place.
    private let isSamePlan: Bool
    private var rows: [RowKey: RowBuilder] = [:]
    var container: CompoundFile
    var settings: PropertyStream
    let now: WallTime

    /// The GUID each row is given, or keeps.
    private var taskGUIDs: [Int: [UInt8]] = [:], resourceGUIDs: [Int: [UInt8]] = [:]
    /// The task each is under by the outline, in the plan's order, and how deep that makes it.
    private var places: [(parent: Int, level: Int)] = []
    /// Tasks whose assignments the outline hides: closed ones, and those under one.
    private var hidingTasks: Set<Int> = []
    /// The number of the series that a recurring task, or an occurrence of one, belongs to.
    private var series: [Int: Int] = [:]
    /// Tasks whose progress, and how their work is spread, are the plan's again though nothing in some of their rows has changed.
    private var restated: Set<Int> = []
    private var calendars = CalendarPlan()
    /// Whether the plan uses another resource pool than the file did.
    private var hasNewPool = false
    private let progress: (assignments: [Int: WorkProgress], unassigned: [Int: WorkProgress])
    private let resumingByDate: Set<Int>
    /// How far each task and summary that has begun has got, and where it goes on.
    private let reached: [Int: Reached]
    /// The assignments' UIDs by task, and their places in the plan by resource.
    private let finishes: [Int: WallTime]
    /// Where the subtasks of each manually scheduled summary task begin and end, by its UID.
    private let spans: [Int: (start: WallTime, finish: WallTime)]
    private let taskAssignments: [Int: [Int]], resourceRows: [Int: [Int]]
    /// Each resource's peak units, and whether it has more to do than it has time for.
    private let loads: [Int: (peak: Double, isOverallocated: Bool)]
    private let inactive: Set<Int>
    /// What the file has of custom fields, unless it can't be written again, and what the plan says of them.
    private let fileFields: CustomFieldSettings?, fields: FieldPlan
    private let outlineCodes: OutlineCodeWriter
    /// What a row has where a value was chosen from a field's list, by the field and the value.
    private let choices: [Int: [[UInt8]: [UInt8]]]
    /// The work of each task's assignments, and of those under it; 0 is the project's.
    private let totals: [Int: Amounts]

    init(_ project: Project, details: MPPDetails, blank: MPPFile, original: MPPFile? = nil, before: Before? = nil, now: WallTime, isRehearsal: Bool = false) throws {
        self.project = project
        self.details = details
        self.before = before
        self.now = now
        isRehearsing = isRehearsal
        file = original ?? blank
        isSavingOver = original != nil
        prototypes = try Prototypes(blank, for: file)
        // Of what is in the file only the program that read it knows what it left out.
        let known = before.map { Set($0.rows.keys.compactMap { key in if case let .resource(uid) = key { uid } else { nil } }) }
        kept = original.map { KeptRows($0, project, known: known) } ?? KeptRows()
        container = file.container
        settings = file.settings
        progress = WorkProgress.of(project)
        resumingByDate = WorkProgress.resumingByDate(project, progress)
        finishes = Dictionary(project.tasks.map { ($0.uid, $0.finish) }, uniquingKeysWith: { first, _ in first })
        spans = Writing.manualSummarySpans(project.tasks)
        taskAssignments = Dictionary(grouping: project.assignments, by: \.taskUID).mapValues { $0.map(\.uid) }
        reached = Writing.reached(project.tasks, taskAssignments, progress)
        resourceRows = Dictionary(grouping: project.assignments.indices) { project.assignments[$0].resourceUID }
        loads = project.resourceLoads()
        inactive = Set(project.tasks.filter { !$0.isActive }.map(\.uid))
        fileFields = original.flatMap { CustomFieldSettings($0) }
        outlineCodes = fileFields == nil ? OutlineCodeWriter(project.passThrough.elements("OutlineCodes"))
            : OutlineCodeWriter(project.passThrough.elements("OutlineCodes"), numbered: kept.numbers, under: kept.top?.uid ?? 0)
        fields = FieldPlan(project, outlineCodes)
        isSamePlan = isRehearsal || kept.isSamePlan
        choices = isSamePlan ? kept.choices(fileFields?.lists ?? [:]) : [:]
        totals = Amounts.byTask(project, progress.assignments)
    }

    /// Makes the rows and settings only.
    mutating func rehearse() -> Before {
        writeCalendars()
        placeTasks()
        writeResources()
        writeAssignments()
        writeTasks()
        writeLinks()
        writeLookupLists()
        writeSettings()
        return Before(rows: rows, settings: settings, title: title, passThrough: project.passThrough, fields: fields)
    }

    private var title: String { project.title.isEmpty ? project.name : project.title }

    mutating func bytes(_ protection: Protection?) throws -> [UInt8] {
        writeCalendars()
        placeTasks()
        writeResources()
        writeAssignments()
        writeTasks()
        writeLinks()
        writeLookupLists()
        writeCustomFields()
        writeSettings()
        writeDocumentProperties()
        writeViews()
        container.root.classID = MPPFile.classID
        container.set([MPPFile.project, "Props"], settings.bytes())
        do { try protection?.close(&container, except: file.closed) } catch { throw MPPError.unknownLayout }
        return container.bytes()
    }

    /// A table to fill, starting with the places Project keeps at its front.
    private func builder(_ table: PlanTable) -> TableBuilder {
        var out = TableBuilder(fieldClass: table.fieldClass)
        guard let node = container.root.child(MPPFile.project)?.child(table.name) else { return out }
        func stream(_ name: String) -> Bytes { Bytes(node.child(name)?.data ?? []) }
        let lengths = FieldMap(settings[table.map]).flagLengths
        let first = RecordTable.records(flags: stream("FixedMeta"), data: stream("FixedData"), length: lengths.0)
        let second = RecordTable.records(flags: stream("Fixed2Meta"), data: stream("Fixed2Data"), length: lengths.1)
        for (index, record) in first.enumerated() where index < second.count {
            guard RecordTable.isFront(record) else { break }
            out.add(front: (record.flags.array, second[index].flags.array), data: (record.data.array, second[index].data.array))
        }
        return out
    }

    private mutating func finish(_ table: TableBuilder, _ kind: PlanTable) {
        guard !isRehearsing else { return }
        let length = table.write(MPPFile.project, table: kind.name, into: &container)
        // Project reads only as many rows, and as much of their values, as it is told there are.
        settings.set(0x100_0000 + kind.number, .le32(table.count))
        settings.set(0x1_0000 + kind.number, .le32(length))
        // None of them deleted, and no room left by values that are gone.
        settings.set(0x80_0000 + kind.number, .le32(0))
        settings.set(0x200_0000 + kind.number, .le32(0))
    }

    private mutating func add(_ row: RowBuilder, _ key: RowKey, uid: Int, _ rules: RowRules, restating: Set<Int> = [], to table: inout TableBuilder) {
        if isRehearsing { rows[key] = row } else { table.add(updated(row, key, rules, restating: restating), uid: uid) }
    }

    /// A row the file had already keeps what the plan hasn't changed, but for the fields to be restated.
    private func updated(_ row: RowBuilder, _ key: RowKey, _ rules: RowRules, restating: Set<Int> = []) -> RowBuilder {
        // What is known of a project as a whole isn't about another one.
        guard let old = before?.rows[key], let own = kept[key], isSamePlan || key != .task(0) else { return row }
        return row.merged(into: own, since: old, rules, restating: restating) ?? row
    }

    // MARK: Calendars

    /// The calendars as the file has them: one of its own for every resource.
    private struct CalendarPlan {
        struct Row { var uid: Int, base: Int, resource: Int, owner: [UInt8], calendar: ProjectCalendar? }
        var rows: [Row] = []
        /// By the plan's UID for a base calendar, and by resource.
        var bases: [Int: Int] = [:], own: [Int: Int] = [:]
        var guids: [Int: [UInt8]] = [:]
        var defaultName = "Standard", defaultUID = 1
    }

    private mutating func writeCalendars() {
        var plan = CalendarPlan(), used: Set<Int> = [], next = 1, names: Set<String> = []
        let wanted = Set(project.calendars.map(\.uid)).union((Array(kept.ownCalendars.values) + kept.leftOut.compactMap(\.calendar)).compactMap { $0.int(CalendarField.uid) })
        func place(_ uid: Int?) -> Int {
            if let uid, uid > 0, used.insert(uid).inserted { return uid }
            while used.contains(next) || wanted.contains(next) { next += 1 }
            used.insert(next)
            return next
        }
        var guids = RowGUIDs(CalendarField.guid, kept: kept.baseCalendars.values), owners = RowGUIDs(ResourceField.guid, kept: kept.resources.values)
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
            let uid = place(calendar.uid), guid = guids.next(kept.baseCalendars[uid], calendar.passThrough.value("GUID"))
            if plan.bases[calendar.uid] == nil { plan.bases[calendar.uid] = uid }
            plan.guids[uid] = guid
            plan.rows.append(CalendarPlan.Row(uid: uid, base: 0, resource: -1, owner: .zeros(16), calendar: calendar))
        }
        let main = plan.rows.first { $0.uid == plan.bases[project.calendarUID] } ?? plan.rows[0]
        plan.defaultName = main.calendar?.name ?? "Standard"
        plan.defaultUID = main.uid
        // The calendar of the resource that stands for nobody.
        let nobody = place(kept.ownCalendars[0]?.int(CalendarField.uid)), nobodyGUID = kept.resources[0]?.bytes(ResourceField.calendarGUID) ?? prototypes.resource.bytes(ResourceField.calendarGUID) ?? GUIDText.own(nil)
        plan.guids[nobody] = nobodyGUID
        plan.rows.append(CalendarPlan.Row(uid: nobody, base: main.uid, resource: 0, owner: nobodyGUID, calendar: nil))
        plan.own[0] = nobody
        var taken: Set<Int> = []
        for resource in project.resources where resource.uid > 0 {
            let calendar = resource.calendarUID.flatMap { project.calendar(uid: $0) }
            let isOwn = calendar?.isBaseCalendar == false
            let uid = place(kept.ownCalendars[resource.uid]?.int(CalendarField.uid) ?? (isOwn && taken.insert(calendar!.uid).inserted ? calendar!.uid : nil))
            let base = isOwn ? calendar?.baseCalendarUID : calendar?.uid
            plan.own[resource.uid] = uid
            // A new resource and its calendar have the same GUID.
            let guid = owners.next(kept.resources[resource.uid], resource.passThrough.value("GUID"))
            plan.guids[uid] = kept.ownCalendars[resource.uid]?.guid(CalendarField.guid) ?? guid
            plan.rows.append(CalendarPlan.Row(uid: uid, base: base.flatMap { plan.bases[$0] } ?? main.uid, resource: resource.uid, owner: guid,
                                              calendar: isOwn ? calendar : nil))
            resourceGUIDs[resource.uid] = guid
        }
        let people = Dictionary(project.resources.map { ($0.uid, $0.name) }, uniquingKeysWith: { first, _ in first })
        let numbers = Set(plan.rows.lazy.filter { $0.base <= 0 }.map(\.uid))
        /// Whether the calendar that a row of the file goes by is still there.
        func hasBase(_ row: RecordTable.Row) -> Bool { row.int(CalendarField.base).map(numbers.contains) ?? false }
        var table = builder(.calendars)
        for row in plan.rows {
            let isBase = row.base <= 0
            var out = isBase ? prototypes.baseCalendar : prototypes.ownCalendar
            out.set(CalendarField.uid, row.uid)
            out.set(CalendarField.base, row.base)
            out.set(CalendarField.resource, row.resource)
            out.set(CalendarField.guid, bytes: plan.guids[row.uid])
            out.set(CalendarField.resourceGUID, bytes: row.owner)
            out.set(CalendarField.baseGUID, bytes: isBase ? .zeros(16) : plan.guids[row.base] ?? .zeros(16))
            out.set(CalendarField.isBase, isBase)
            if isBase {
                let name = row.calendar?.name ?? "Standard"
                out.set(CalendarField.name, name)
                out.set(CalendarField.isBuiltIn, ["Standard", "24 Hours", "Night Shift"].contains(name))
            } else if kept.ownCalendars[row.resource]?.own[CalendarField.name] != nil {
                // Versions before 365 call it what its resource is called.
                out.set(CalendarField.name, people[row.resource])
            }
            out.set(CalendarField.hours, bytes: row.calendar.flatMap { CalendarHours.bytes($0) })
            // A material's, for one, can still go by a calendar that the plan no longer has. Project would make a new one for it, and work out the whole plan again.
            let isLost = !isBase && kept.ownCalendars[row.resource].map { !hasBase($0) } ?? false
            add(out, isBase ? .calendar(row.uid) : .calendarOf(row.resource), uid: row.uid, .calendars, restating: isLost ? [CalendarField.base, CalendarField.baseGUID] : [], to: &table)
        }
        for own in kept.leftOut {
            guard let row = own.calendar, var whole = RowBuilder(whole: row) else { continue }
            let uid = place(row.int(CalendarField.uid))
            whole.set(CalendarField.uid, uid)
            whole.set(CalendarField.resource, own.uid)
            if !hasBase(row) {
                whole.set(CalendarField.base, main.uid)
                whole.set(CalendarField.baseGUID, bytes: plan.guids[main.uid])
            }
            plan.own[own.uid] = uid
            table.add(whole, uid: uid)
        }
        finish(table, .calendars)
        calendars = plan
    }

    // MARK: Tasks

    /// What other rows have to know of the tasks before theirs are written.
    private mutating func placeTasks() {
        var guids = RowGUIDs(TaskField.guid, kept: kept.tasks.values)
        for task in project.tasks { taskGUIDs[task.uid] = guids.next(kept.tasks[task.uid], task.passThrough.value("GUID")) }
        taskGUIDs[0] = guids.next(kept.tasks[0], nil)
        if isClosed(0, hasRows: !project.tasks.isEmpty) { hidingTasks.insert(0) }
        var lastSeries = kept.tasks.values.compactMap { $0.own[TaskField.series]?.u16(0) }.max() ?? 0
        var above: [Int] = [0]
        for task in project.tasks {
            let level = min(max(1, task.outlineLevel), above.count), parent = above[level - 1]
            above = Array(above.prefix(level)) + [task.uid]
            places.append((parent, level))
            if hidingTasks.contains(parent) || isClosed(task.uid, hasRows: task.isSummary || taskAssignments[task.uid] != nil) { hidingTasks.insert(task.uid) }
            guard task.isRecurring else { continue }
            if let own = kept.tasks[task.uid]?.own[TaskField.series]?.u16(0) {
                series[task.uid] = own
            } else if task.recurrence != nil {
                lastSeries += 1
                series[task.uid] = lastSeries
            } else {
                series[task.uid] = series[parent]
            }
        }
    }

    private mutating func writeTasks() {
        var table = builder(.tasks)
        let numbers = project.outlineNumbers(), clocks = CalendarClocks(project)
        for line in kept.lines(of: [0] + project.tasks.map(\.uid), .tasks) {
            guard case let .row(place) = line.content else {
                if case let .extra(.blank(blank)) = line.content { table.add(blank, id: line.id, position: line.position, prototypes.task.map) }
                continue
            }
            guard place > 0 else {
                // From here Project knows that the plan is scheduled from its finish. A file may lack that, and Project would clear its levelling delays.
                let isSaid = kept.tasks[0].map { $0.int(TaskField.constraintType) == ConstraintKind.asLateAsPossible.rawValue && ($0.int(TaskField.state) ?? 0) & 0x80 != 0 } ?? false
                add(projectSummary(clocks, position: line.position), .task(0), uid: 0, .tasks, restating: project.scheduleFromStart || isSaid ? [] : [TaskField.constraintType, TaskField.state], to: &table)
                continue
            }
            let index = place - 1, task = project.tasks[index], outline = places[index]
            let row = row(task, id: line.id, position: line.position, level: outline.level, parent: outline.parent, number: numbers[index], clock: clocks[task.calendarUID])
            add(row, .task(task.uid), uid: task.uid, .tasks, restating: restated.contains(task.uid) ? RowRules.taskProgress : [], to: &table)
        }
        finish(table, .tasks)
    }

    /// Whether the file has the outline closed at a task, if there is still anything under it.
    private func isClosed(_ uid: Int, hasRows: Bool) -> Bool { hasRows && kept.tasks[uid]?.flag(TaskField.isClosed) == true }

    /// When a row was made: as the plan says, or the file, which may not know, or now for a new one.
    private func created(_ text: String?, _ row: RecordTable.Row?, _ field: Int) -> WallTime? { text.flatMap { WallTime(iso8601: $0) } ?? (row == nil ? now : row?.date(field)) }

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
                let each = progress.unassigned[task.uid].map { [$0] } ?? rows[task.uid]?.compactMap { progress.assignments[$0] }.filter { !$0.isAside } ?? []
                own.reached = each.reduce(nil) { first($0, ($1.stop, $1.resume)) } ?? own.reached
            }
            for deeper in (level + 1)..<under.count { under[deeper] = (nil, false) }
            if own.hasBegun { out[task.uid] = own.reached }
            under[level] = (first(under[level].reached, own.reached), under[level].hasBegun || own.hasBegun)
        }
        return out
    }

    private func projectSummary(_ clocks: CalendarClocks, position: Double) -> RowBuilder {
        var out = prototypes.projectSummary
        let top = project.tasks.filter { $0.outlineLevel == 1 }
        let start = top.map(\.start).min() ?? project.startDate
        let finish = max(top.map(\.finish).max() ?? start, start)
        let minutes = clocks[nil].workingMinutes(from: start, to: finish)
        let percent = MSPDIWriter.overallPercent(project)
        var task = PlanTask(uid: 0, name: title, outlineLevel: 0,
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
        fill(&out, task, id: 0, position: position, level: 0, clock: clocks[nil])
        // The document's comments are its notes.
        let comments = project.passThrough.value("Comments") ?? ""
        if !comments.isEmpty { out.set(TaskField.notes, bytes: RichText.bytes(comments)) }
        out.set(TaskField.hasNotes, !comments.isEmpty)
        out.set(TaskField.guid, bytes: taskGUIDs[0])
        out.set(TaskField.earnedValueMethod, bytes: .le16(project.defaultEarnedValueMethod.rawValue))
        out.set(TaskField.type, 1)
        out.set(TaskField.parent, -1)
        out.set(TaskField.manualDuration, -1)
        out.set(TaskField.isShown, true)
        out.set(133, true)
        return out
    }

    private func row(_ task: PlanTask, id: Int, position: Double, level: Int, parent: Int, number: String, clock: WorkingTime) -> RowBuilder {
        var out = prototypes.task
        fill(&out, task, id: id, position: position, level: level, clock: clock)
        out.set(TaskField.parent, parent)
        out.set(TaskField.isShown, !hidingTasks.contains(parent))
        out.set(TaskField.guid, bytes: taskGUIDs[task.uid])
        out.set(TaskField.parentGUID, bytes: taskGUIDs[parent])
        if let calendar = task.calendarUID.flatMap({ calendars.bases[$0] }) { out.set(TaskField.calendarGUID, bytes: calendars.guids[calendar]) }
        // Some files have the outline number here where a task has no code of its own.
        let wbs = task.passThrough.value("WBS").flatMap { $0.isEmpty ? nil : $0 } ?? number
        if wbs != number || kept.tasks[task.uid]?.own[TaskField.wbs] != nil { out.set(TaskField.wbs, wbs) }
        out.set(TaskField.contact, task.passThrough.elements("Contact").first?.text)
        if !task.notes.isEmpty { out.set(TaskField.notes, bytes: RichText.bytes(task.notes)) }
        out.set(TaskField.hasNotes, !task.notes.isEmpty)
        out.set(TaskField.hyperlink, task.hyperlink, TaskField.hasHyperlink)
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
        choose(&out, task.passThrough, base: CustomFieldID.taskBase)
        if let number = series[task.uid] {
            out.set(TaskField.series, bytes: .le16(number))
            if let pattern = task.recurrence {
                out.set(TaskField.recurrence, bytes: RecurrenceBytes.bytes(pattern, series: number, days: pattern.days(on: clock), finishTime: project.defaultFinishTime))
                for field in TaskField.isSeries { out.set(field, true) }
            }
        }
        return out
    }

    /// What every row of the task table has, the project's own too.
    private func fill(_ out: inout RowBuilder, _ task: PlanTask, id: Int, position: Double, level: Int, clock: WorkingTime) {
        let isSummary = task.isSummary, minutes = task.duration.minutes, percent = task.percentComplete
        out.set(TaskField.uid, task.uid)
        out.set(TaskField.id, id)
        out.set(TaskField.name, bytes: .text(task.name))
        out.set(TaskField.outlineLevel, level)
        out.set(TaskField.parent, 0)
        out.set(TaskField.position, position)
        out.set(TaskField.created, created(task.passThrough.value("CreateDate"), kept.tasks[task.uid], TaskField.created))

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
        out.set(TaskField.startSlack, task.actualStart != nil || task.percentComplete > 0 ? 0 : task.totalSlack * 10)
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
        out.set(TaskField.estimated, task.duration.isEstimated)

        // Progress.
        out.set(TaskField.percentComplete, percent)
        let total = totals[task.uid] ?? Amounts(), share = total.work > 0 ? total.worked / total.work : Double(percent) / 100
        out.set(TaskField.percentWorkComplete, Int(rounding: share * 100))
        out.set(TaskField.actualStart, task.actualStart ?? (percent > 0 ? task.start : nil))
        out.set(TaskField.actualFinish, task.actualFinish ?? (percent >= 100 ? task.finish : nil))
        out.set(TaskField.stop, reached[task.uid]?.stop)
        out.set(TaskField.resume, reached[task.uid]?.resume)
        out.set(TaskField.resumesNoEarlierThan, reached[task.uid]?.resume)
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

        // The plan's own row has no progress of its own.
        out.set(TaskField.state, bytes: .le32(0x80 | (isSummary ? 0 : 0x2000) | (percent > 0 && task.uid != 0 ? 0x9000 : 0) | (task.fixedCost != 0 ? 0x20 : 0)))

        for field in TaskField.alwaysOn { out.set(field, kept.tasks[task.uid]?.flag(field) ?? true) }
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
        out.set(TaskField.isClosed, isClosed(task.uid, hasRows: isSummary || taskAssignments[task.uid] != nil))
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
        let resources = project.resources.filter { $0.uid > 0 }
        for line in kept.lines(of: [0] + resources.map(\.uid), .resources) {
            switch line.content {
            case let .extra(.blank(blank)): table.add(blank, id: line.id, position: line.position, prototypes.resource.map)
            case let .extra(.leftOut(own)):
                guard var whole = RowBuilder(whole: own.row) else { continue }
                whole.set(ResourceField.uid, own.uid)
                whole.set(ResourceField.id, line.id)
                whole.set(ResourceField.position, line.position)
                if let calendar = calendars.own[own.uid] { whole.set(ResourceField.calendar, calendar) }
                table.add(whole, uid: own.uid)
            case let .row(index):
                let resource = index > 0 ? resources[index - 1] : nil, uid = resource?.uid ?? 0
                add(self.resource(resource, id: line.id, position: line.position), .resource(uid), uid: uid, .resources, to: &table)
            }
        }
        finish(table, .resources)
    }

    /// A resource's row; the one Project keeps for nobody when there is no resource.
    private func resource(_ resource: Resource?, id: Int, position: Double) -> RowBuilder {
        var out = prototypes.resource
        let uid = resource?.uid ?? 0, type = resource?.type ?? .work, kept = kept.resources[uid]
        out.set(ResourceField.uid, uid)
        out.set(ResourceField.id, id)
        out.set(ResourceField.position, position)
        out.set(ResourceField.calendar, calendars.own[uid] ?? -1)
        for field in [ResourceField.isWork, ResourceField.canLevel] { out.set(field, type == .work) }
        for field in ResourceField.alwaysOn { out.set(field, kept?.flag(field) ?? true) }
        out.set(ResourceField.isClosed, isClosed(resource: uid))
        out.set(ResourceField.created, created(resource?.passThrough.value("CreationDate"), kept, ResourceField.created))
        out.set(739, bytes: .zeros(16))
        guard let resource else {
            for field in [ResourceField.guid, ResourceField.calendarGUID] { out.set(field, bytes: kept?.bytes(field)) }
            return out
        }
        let guid = resourceGUIDs[uid]
        out.set(ResourceField.guid, bytes: guid)
        out.set(ResourceField.calendarGUID, bytes: calendars.own[uid].flatMap { calendars.guids[$0] })
        out.set(ResourceField.name, bytes: .text(resource.name))
        out.set(ResourceField.initials, resource.initials)
        out.set(ResourceField.group, resource.group)
        out.set(ResourceField.code, resource.passThrough.value("Code"))
        out.set(ResourceField.email, resource.email)
        if !resource.notes.isEmpty { out.set(ResourceField.notes, bytes: RichText.bytes(resource.notes)) }
        out.set(ResourceField.hasNotes, !resource.notes.isEmpty)
        out.set(ResourceField.hyperlink, resource.hyperlink, ResourceField.hasHyperlink)
        if type == .material { out.set(ResourceField.materialLabel, resource.materialLabel) }
        out.set(85, bytes: .le32(2))
        out.set(ResourceField.isCost, type == .cost)
        out.set(ResourceField.canLevel, type == .work && resource.passThrough.value("CanLevel") != "0")
        // Worked out here, as Project does so only when it schedules, and so does the plan.
        out.set(ResourceField.isOverallocated, loads[uid]?.isOverallocated ?? false)
        out.set(ResourceField.maxUnits, resource.maxUnits * 10_000)
        out.set(ResourceField.peakUnits, type == .work ? (loads[uid]?.peak ?? 0) * 10_000 : 0)
        out.set(ResourceField.accrueAt, resource.accrual.rawValue)
        if resource.passThrough.value("BookingType") == "1" { out.set(ResourceField.bookingType, bytes: .le16(1)) }
        if type != .cost {
            // The rate that applies now, where it changes.
            let entries = resource.rateEntries(table: 0), current = entries.last { $0.from.map { $0 <= now } ?? true } ?? entries[0]
            out.set(ResourceField.standardRate, current.standardRate)
            out.set(ResourceField.overtimeRate, current.overtimeRate)
            out.set(ResourceField.costPerUse, current.costPerUse * 100)
            out.set(ResourceField.standardRateFormat, current.standardRateFormat)
            out.set(ResourceField.overtimeRateFormat, current.overtimeRateFormat)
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
            let assignment = project.assignments[index], amounts = Amounts(assignment, type, progress.assignments[assignment.uid])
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
        for (field, value) in resource.customValues { custom(&out, field, value.value) }
        choose(&out, resource.passThrough, base: CustomFieldID.resourceBase)
        return out
    }

    /// Whether the file has *Resource Usage* closed at a resource, or at the one for nobody, if anything is still under it.
    private func isClosed(resource uid: Int) -> Bool { kept.resources[uid]?.flag(ResourceField.isClosed) == true && (uid == 0 ? !progress.unassigned.isEmpty : resourceRows[uid] != nil) }

    /// The work of assignments in thousandths of a minute, and what their overtime costs in cents.
    private struct Amounts {
        var work = 0.0, worked = 0.0, overtime = 0.0, overtimeWorked = 0.0, overtimeCost = 0.0, overtimeSpent = 0.0
        var isAssigned = false

        init() {}

        init(_ assignment: Assignment, _ type: ResourceType, _ progress: WorkProgress?) {
            let spread = progress?.spread ?? WorkSpread()
            func sum(_ value: (WorkSpread.Step) -> Double) -> Double {
                let done = spread.done.reduce(0) { $0 + value($1) }, all = spread.left.reduce(done) { $0 + value($1) }
                return all > 0 ? done / all : -1
            }
            let byWork = sum(\.work), byTime = sum(\.minutes)
            let share = byWork >= 0 ? byWork : byTime >= 0 ? byTime : 0
            // Project gives money a little work of its own on a task that lasts.
            let minutes = type != .cost ? assignment.exactWork(of: type) : assignment.costAmount > 0 && progress?.span ?? 0 > 0 ? assignment.costAmount * 0.006
                : (spread.done + spread.left).reduce(0) { $0 + $1.work }
            work = (minutes * 1000).withoutNoise
            overtime = type == .cost ? 0 : Double(min(assignment.work, assignment.overtimeWork)) * 1000
            overtimeWorked = (overtime * share).withoutNoise
            worked = (work * share).withoutNoise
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
                var amounts = Amounts(assignment, resource.type, progress[assignment.uid])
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

    private typealias AssignmentRow = (key: RowKey, assignment: Assignment, row: RowBuilder, rules: RowRules)

    private mutating func writeAssignments() {
        var table = builder(.assignments)
        let tasks = Dictionary(project.tasks.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let resources = Dictionary(project.resources.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        var used: Set<Int> = [], next = (project.assignments.map(\.uid) + (Array(kept.unassigned.values) + kept.otherAssignments).compactMap { $0.int(AssignmentField.uid) }).reduce(0, max) + 1
        var guids = RowGUIDs(AssignmentField.guid, kept: Array(kept.assignments.values) + kept.unassigned.values)
        func place(_ uid: Int?) -> Int {
            if let uid, uid > 0, used.insert(uid).inserted { return uid }
            next = max(1, next)
            defer { next += 1 }
            return next
        }
        var rows: [AssignmentRow] = []
        for var assignment in project.assignments {
            guard let task = tasks[assignment.taskUID], let resource = resources[assignment.resourceUID], resource.uid > 0 else { continue }
            let uid = place(assignment.uid), kept = kept.assignments[uid], guid = guids.next(kept, assignment.passThrough.value("GUID"))
            let row = row(assignment, uid: uid, guid: guid, of: task, resource: resource, progress.assignments[assignment.uid], kept: kept)
            assignment.uid = uid
            rows.append((.assignment(uid), assignment, row, resource.type == .cost ? .money : .assignments))
        }
        // What the plan has no place for, so that it can't have been taken away: an amount for the whole project, or a summary's row for nobody.
        let others = kept.otherAssignments.filter { row in before.map { $0.rows[.assignment(row.int(AssignmentField.uid) ?? 0)] == nil } ?? false }
        let summaries = project.tasks.filter { progress.unassigned[$0.uid] == nil && taskAssignments[$0.uid] == nil }.compactMap { kept.unassigned[$0.uid] }
            .filter { row in before.map { $0.rows[.unassigned(row.int(AssignmentField.task) ?? 0)] == nil } ?? false }
        let assigned = Set(others.compactMap { $0.int(AssignmentField.task) })
        // Every task without assignments has one all the same, with nobody on it.
        for task in project.tasks where !assigned.contains(task.uid) {
            guard let progress = progress.unassigned[task.uid] else { continue }
            var assignment = Assignment(uid: 0, taskUID: task.uid, resourceUID: -65535, work: task.duration.minutes)
            assignment.start = task.start
            assignment.finish = task.finish
            let kept = kept.unassigned[task.uid], uid = place(kept?.int(AssignmentField.uid))
            let row = row(assignment, uid: uid, guid: guids.next(kept, nil), of: task, resource: nil, progress, kept: kept)
            assignment.uid = uid
            rows.append((.unassigned(task.uid), assignment, row, .assignments))
        }
        restated = contradictions(rows)
        for (key, assignment, row, rules) in rows {
            add(row, key, uid: assignment.uid, rules, restating: restated.contains(assignment.taskUID) ? RowRules.spread : [], to: &table)
        }
        for row in others + summaries { addAsItIs(row, .assignments, uid: place(row.int(AssignmentField.uid)), to: &table) }
        finish(table, .assignments)
    }

    /// The tasks that would stop at other times than in the plan if each of their assignments kept the spread it has in the file wherever
    /// its own hasn't changed: one of them may stop where another no longer works. Only all of them together tell.
    private func contradictions(_ rows: [AssignmentRow]) -> Set<Int> {
        guard let before else { return [] }
        let planned = Set(rows.map(\.key))
        var moved: Set<Int> = []
        for (key, old) in before.rows where !planned.contains(key) {
            switch key {
            case .assignment, .unassigned: if let task = old.bytes(AssignmentField.task) { moved.insert(Bytes(task).i32(0) ?? 0) }
            default: break
            }
        }
        for (key, assignment, row, _) in rows where !moved.contains(assignment.taskUID) {
            if before.rows[key].map({ !row.changes(since: $0).isDisjoint(with: RowRules.timing) }) ?? true { moved.insert(assignment.taskUID) }
        }
        func stopping(_ row: RowBuilder) -> WorkSpread? { WorkSpreadBytes.read(row).flatMap { $0.hasStops ? $0 : nil } }
        var new: [RowKey: WorkSpread] = [:], mixed: [RowKey: WorkSpread] = [:], doubtful: Set<Int> = []
        for (key, assignment, row, rules) in rows where moved.contains(assignment.taskUID) {
            new[key] = stopping(row)
            mixed[key] = stopping(updated(row, key, rules))
            if new[key] != mixed[key] { doubtful.insert(assignment.taskUID) }
        }
        guard !doubtful.isEmpty else { return [] }
        var plan = project
        plan.tasks = project.tasks.filter { doubtful.contains($0.uid) }
        plan.assignments = rows.filter { $0.assignment.resourceUID > 0 && doubtful.contains($0.assignment.taskUID) }.map(\.assignment)
        for index in plan.tasks.indices { plan.tasks[index].splits = [] }
        func stops(_ spreads: [RowKey: WorkSpread]) -> [[TaskSplit]] {
            var copy = plan, own: [Int: WorkSpread] = [:], unassigned: [Int: WorkSpread] = [:]
            for (key, spread) in spreads {
                if case let .assignment(uid) = key { own[uid] = spread }
                if case let .unassigned(task) = key { unassigned[task] = spread }
            }
            WorkSpread.apply(own, unassigned: unassigned, to: &copy)
            return copy.tasks.map(\.splits)
        }
        let wanted = stops(new), found = stops(mixed)
        return Set(plan.tasks.indices.filter { wanted[$0] != found[$0] }.map { plan.tasks[$0].uid })
    }

    /// Puts back a row that names only rows that stay, whose numbers and GUIDs are the same as before.
    private func addAsItIs(_ row: RecordTable.Row, _ kind: PlanTable, uid: Int, to table: inout TableBuilder) {
        guard var whole = RowBuilder(whole: row) else { return }
        whole.set(kind.uid, uid)
        table.add(whole, uid: uid)
    }

    /// Whether a task has begun and nothing on it is done yet, for one who starts then: only that they have begun says when the task did (docs/MPP.md 4.3).
    private func hasOnlyBegun(_ task: PlanTask, with start: WallTime) -> Bool {
        guard task.actualStart != nil || task.percentComplete > 0, task.duration.minutes > 0, !task.isSummary else { return false }
        let all = own(task)
        return all.allSatisfy(\.spread.done.isEmpty) && start <= max(task.start, all.map(\.stop).min() ?? task.start)
    }

    private func row(_ assignment: Assignment, uid: Int, guid: [UInt8], of task: PlanTask, resource: Resource?, _ progress: WorkProgress?, kept: RecordTable.Row?) -> RowBuilder {
        var out = prototypes.assignment
        let isCost = resource?.type == .cost, isAside = progress?.isAside == true, hasTime = progress?.span ?? 0 > 0
        let isStarted = progress?.spread.done.isEmpty == false || (task.duration.minutes == 0 && (isAside ? assignment.actualCost > 0 : task.percentComplete > 0))
            || (resource == nil ? task.actualStart != nil : hasOnlyBegun(task, with: progress?.stop ?? assignment.start))
        // Someone with nothing to do on a task that lasts is done when it is.
        let isFinished = isAside ? isStarted && progress?.spread.left.isEmpty == true && (hasTime || assignment.actualCost >= assignment.costAmount)
            : task.isFinished && (isStarted || (resource != nil && !isCost && assignment.work == 0))
        var amounts = Amounts(assignment, resource?.type ?? .work, progress)
        out.set(AssignmentField.uid, uid)
        out.set(AssignmentField.task, task.uid)
        out.set(AssignmentField.resource, resource?.uid ?? -65535)
        out.set(AssignmentField.guid, bytes: guid)
        out.set(AssignmentField.taskGUID, bytes: taskGUIDs[task.uid])
        out.set(AssignmentField.resourceGUID, bytes: resource.map { resourceGUIDs[$0.uid] ?? [] } ?? GUIDText.nobody)
        out.set(AssignmentField.start, progress?.dates?.start ?? assignment.start)
        out.set(AssignmentField.finish, progress?.dates?.finish ?? assignment.finish)
        out.set(AssignmentField.stop, progress?.stop ?? assignment.start)
        out.set(AssignmentField.resume, progress?.resume ?? assignment.start)
        // Material used by the day or the week instead of all told.
        let scale = assignment.passThrough.value("RateScale").flatMap { Int($0) } ?? 0
        out.set(AssignmentField.rateScale, scale)
        // Of a material the units are its work divided, to the last digit. Project works a row out again where they aren't.
        let units = isCost ? 6 : resource?.type == .material && scale == 0 && amounts.work > 0 ? amounts.work / 6 : (assignment.units * 10_000).withoutNoise
        out.set(AssignmentField.units, units)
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
        // What is spent beside others was typed, as far as Project knows: it leaves it at none.
        let isTyped = isAside && isStarted && assignment.actualCost > 0 && !task.isSummary
        out.set(AssignmentField.marks, bytes: .le32((amounts.overtime > 0 ? 0x04 : 0) | (isTyped ? 0x4000 : 0) | (assignment.levelingDelay > 0 ? 0x20000 : 0)))
        for field in AssignmentField.alwaysOn { out.set(field, kept?.flag(field) ?? true) }
        out.set(AssignmentField.hyperlink, assignment.hyperlink, AssignmentField.hasHyperlink)
        // One with nobody on it isn't in any view, and says so only by the way.
        out.set(AssignmentField.isShownByTask, resource == nil ? kept?.flag(AssignmentField.isShownByTask) ?? true : !hidingTasks.contains(task.uid))
        out.set(AssignmentField.isShownByResource, resource == nil ? kept?.flag(AssignmentField.isShownByResource) ?? true : !isClosed(resource: resource?.uid ?? 0))
        out.set(AssignmentField.isTimedCost, isCost && hasTime)
        out.set(AssignmentField.hasAmount, isCost && assignment.costAmount > 0)
        out.set(AssignmentField.isSomeone, resource != nil)
        out.set(AssignmentField.isStarted, isStarted || isFinished)
        out.set(AssignmentField.isFinished, isFinished)

        out.set(AssignmentField.created, created(assignment.passThrough.value("CreationDate"), kept, AssignmentField.created))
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
        // Its rate ends only where it is spent as the task goes on, not on a milestone.
        if isCost { out.set(AssignmentField.spending, bytes: RateTables.money(hasAmount: assignment.costAmount > 0, over: hasTime && resource?.accrual == .prorated ? progress?.span : nil)) }
        guard let progress else { return out }
        let spread = progress.spread
        out.set(AssignmentField.remainingSpread, bytes: WorkSpreadBytes.left(spread, units: assignment.work == 0 && task.duration.minutes > 0 ? 0 : units / 10_000))
        for field in AssignmentField.levelingStops { out.set(field, spread.left.contains(where: \.isLeveling)) }
        if isStarted, !isCost || hasTime {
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
        var table = builder(.links), guids = RowGUIDs(LinkField.guid, kept: kept.links.values)
        let known = Set(project.tasks.map(\.uid))
        // Links that stay keep their numbers, and new ones come after them.
        var next = kept.links.values.compactMap { $0.int(LinkField.uid) }.max() ?? 0, used: Set<Int> = [], written: Set<KeptRows.Link> = []
        func place(_ uid: Int?) -> Int {
            if let uid, uid > 0, used.insert(uid).inserted { return uid }
            next += 1
            return next
        }
        for task in project.tasks {
            for link in task.predecessors where known.contains(link.predecessorUID) && link.predecessorUID != task.uid {
                let key = KeptRows.Link(from: link.predecessorUID, to: task.uid), uid = place(written.contains(key) ? nil : kept.links[key]?.int(LinkField.uid))
                var out = prototypes.link
                out.set(LinkField.uid, uid)
                out.set(LinkField.from, link.predecessorUID)
                out.set(LinkField.to, task.uid)
                out.set(LinkField.type, link.type.rawValue)
                out.set(LinkField.lag, link.percentLag?.linkLag ?? link.lag.minutes * 10)
                out.set(LinkField.lagUnits, link.percentLag?.format ?? DurationFormatCode.of(link.lag).code)
                out.set(LinkField.guid, bytes: guids.next(written.contains(key) ? nil : kept.links[key], nil))
                out.set(LinkField.fromGUID, bytes: taskGUIDs[link.predecessorUID] ?? .zeros(16))
                out.set(LinkField.toGUID, bytes: taskGUIDs[task.uid] ?? .zeros(16))
                if written.insert(key).inserted { add(out, .link(key), uid: uid, .links, to: &table) } else { table.add(out, uid: uid) }
            }
        }
        // Links the plan has no place for.
        if let before {
            for (key, row) in kept.links.sorted(by: { $0.value.int(LinkField.uid) ?? 0 < $1.value.int(LinkField.uid) ?? 0 }) where before.rows[.link(key)] == nil && !written.contains(key) {
                addAsItIs(row, .links, uid: place(row.int(LinkField.uid)), to: &table)
            }
        }
        finish(table, .links)
    }

    // MARK: Custom fields

    /// Project has Flag1 in fields of Project Server's own as well.
    private static let flagCopies = [CustomFieldID.tasks(.flag)[0]: TaskField.copiesOfFlag1, CustomFieldID.resources(.flag)[0]: ResourceField.copiesOfFlag1]

    /// A custom field's value, as its kind of field holds it.
    private func custom(_ out: inout RowBuilder, _ fieldID: Int, _ value: String) {
        guard let kind = CustomFieldID.field(fieldID)?.kind else { return }
        let field = fieldID & 0xFFFF, text = value.trimmingCharacters(in: .whitespaces)
        // Where the file has a list to choose from, a value that is on it is a choice.
        func set(_ bytes: [UInt8]) { out.set(field, bytes: choices[fieldID]?[bytes] ?? bytes) }
        switch kind {
        case .text: if !value.isEmpty { set(.text(value)) }
        case .number, .cost: if let number = Double(text), number.isFinite { set(.le(number)) }
        case .date, .start, .finish: if let date = WallTime(iso8601: text) { set(MPPDate.bytes(date)) }
        case .flag:
            for field in [field] + (Writing.flagCopies[fieldID] ?? []) { out.set(field, text == "1" || text.lowercased() == "true") }
        case .duration: if let tenths = DurationText.tenths(of: text) { set(.le32(tenths)) }
        case .outlineCode: break
        }
    }

    /// A row's outline codes. Each has the value chosen for it in the field after its own.
    private func choose(_ out: inout RowBuilder, _ passThrough: [PassThrough], base: Int) {
        for code in OutlineCodeWriter.choices(passThrough.elements("OutlineCode"), base: base) {
            if let number = outlineCodes.number(code.guid) { out.set(code.field + 1, bytes: OutlineCodeWriter.choice(number, code.guid)) }
        }
    }

    /// The file's own lookup lists that go: those the plan had and has no more, or in a file that had another plan those of fields this one uses.
    private var goneLists: Set<[UInt8]> {
        if let before, isSamePlan { return Set(before.fields.lists.values).subtracting(fields.lists.values) }
        guard let lists = fileFields?.lists else { return [] }
        return Set(lists.filter { fields.used.contains($0.key) }.values).subtracting(lists.filter { !fields.used.contains($0.key) }.values)
    }

    /// The values of the lists that fields are chosen from.
    private mutating func writeLookupLists() {
        let map = FieldMap(settings[ProjectKey.outlineCodeMap])
        guard !isRehearsing else {
            for value in outlineCodes.values { rows[.value(value.uid)] = OutlineCodeWriter.row(value, map) }
            return
        }
        guard container.stream(MPPFile.project, PlanTable.outlineCodes.name, "FixedMeta") != nil else { return }
        // What the file has of its own, such as the lists of text fields, and the plan's lists.
        let planned = Set(outlineCodes.values.map(\.uid)), own = fileFields == nil ? [:] : kept.values
        let was = isSamePlan ? before : nil, gone = goneLists.union(was == nil ? Array(fields.lists.values) : [])
        var out: [(uid: Int, list: [UInt8], row: RowBuilder)] = [], isChanged = false
        for (uid, row) in own where !planned.contains(uid) {
            let list = row.guid(OutlineCodeField.list) ?? []
            if was?.rows[.value(uid)] == nil, !gone.contains(list), let whole = RowBuilder(whole: row) { out.append((uid, list, whole)) } else { isChanged = true }
        }
        for value in outlineCodes.values {
            let row = OutlineCodeWriter.row(value, map)
            out.append((value.uid, value.entry.list, own.isEmpty ? row : updated(row, .value(value.uid), .values)))
        }

        // Their places: in the list, and among all values, which has one list after the other.
        let reordered = fields.values.filter { was?.fields.values[$0.key] != $0.value }
        if isChanged || !reordered.isEmpty {
            var places: [Int: Int] = [:], firsts: [[UInt8]: Int] = [:]
            for (uid, row) in own { places[uid] = row.int(OutlineCodeField.row) }
            for (uid, list, _) in out { firsts[list] = min(firsts[list] ?? .max, places[uid] ?? own.count + uid) }
            for (index, uid) in reordered.values.flatMap({ $0.enumerated() }) { places[uid] = index }
            out.sort { (firsts[$0.list] ?? 0, places[$0.uid] ?? 0, $0.uid) < (firsts[$1.list] ?? 0, places[$1.uid] ?? 0, $1.uid) }
            for index in out.indices {
                out[index].row.set(OutlineCodeField.row, index + 1)
                if reordered[out[index].list] != nil { out[index].row.set(OutlineCodeField.position, bytes: .le(Double((places[out[index].uid] ?? 0) + 1))) }
            }
        }
        let top = fileFields == nil ? nil : kept.top.flatMap { top in RowBuilder(whole: top.row).map { (top.uid, $0) } }
        let rows = [top ?? (0, OutlineCodeWriter.top(map))] + out.map { ($0.uid, $0.row) }
        var table = builder(.outlineCodes)
        for (uid, row) in rows { table.add(row, uid: uid) }
        finish(table, .outlineCodes)
    }

    /// The names of custom fields, their lists and their formulas.
    private mutating func writeCustomFields() {
        var all = fileFields ?? CustomFieldSettings()
        let was = fileFields != nil && isSamePlan ? before?.fields : nil
        if let was {
            for field in fields.used.union(was.used).sorted() {
                let isRenamed = fields.names[field] != was.names[field], isMoved = fields.lists[field] != was.lists[field]
                let calculation = fields.calculations[field], isRecalculated = calculation != was.calculations[field]
                if isRenamed { all[field].name(field, fields.names[field]) }
                if isRecalculated { all.calculations.set(field, calculation) }
                if isMoved || (isRenamed || isRecalculated) && fields.defines(field) {
                    all.define(field, list: isMoved ? fields.lists[field] : calculation?.formula == nil ? all[field].lists[field] : nil)
                }
            }
        } else {
            // Another plan: nothing the file says of the fields it uses is about them.
            for field in fields.used.sorted() {
                all[field].name(field, fields.names[field])
                all.remove(field)
                if fields.defines(field) { all.define(field, list: fields.lists[field]) }
            }
            all.calculations.remove(fields.used)
            for (field, calculation) in fields.calculations { all.calculations.set(field, calculation) }
        }
        all.shapes.remove(goneLists)
        for (_, list) in fields.lists.sorted(by: { $0.key < $1.key }) where was?.levels[list] != fields.levels[list] { all.shapes.set(list, levels: fields.levels[list] ?? 1) }

        for (kind, block) in [(PlanTable.tasks, all.tasks), (.resources, all.resources), (.assignments, all.assignments)] {
            guard let stream = container.stream(MPPFile.project, kind.name, "Props") else { continue }
            var props = PropertyStream(stream)
            props.set(ProjectKey.customFields, block.bytes(), type: 0)
            container.set([MPPFile.project, kind.name, "Props"], props.bytes())
        }
        settings.set(CustomFieldSettings.companions, all.companions.bytes())
        settings.set(CustomFieldSettings.shapes, all.shapes.bytes())
        // The blank plan's formulas and indicators don't go into a new file.
        settings.set(CustomFieldSettings.calculations, all.calculations.bytes())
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

        func fileDate(_ key: Int) -> WallTime? { isSavingOver ? file.settings[key].flatMap { MPPDate.read($0) } : nil }

        text(ProjectKey.title, title)
        for (key, name) in [ProjectKey.subject: "Subject", ProjectKey.author: "Author", ProjectKey.keywords: "Keywords", ProjectKey.comments: "Comments",
                            ProjectKey.manager: "Manager", ProjectKey.company: "Company"] {
            if settings[key] != nil, let value = kept(name) { text(key, value) }
        }
        if !isSavingOver || settings[ProjectKey.guid] == nil { settings.set(ProjectKey.guid, GUIDText.own(kept("GUID"))) }
        date(ProjectKey.start, project.startDate)
        date(ProjectKey.finish, project.finishDate)
        flag(ProjectKey.scheduleFromStart, project.scheduleFromStart)
        date(ProjectKey.created, keptDate("CreationDate") ?? fileDate(ProjectKey.created) ?? now)
        date(ProjectKey.lastSaved, now)
        date(0x240_13B1, now)
        date(ProjectKey.statusDate, project.statusDate)
        text(ProjectKey.calendarName, calendars.defaultName)
        settings.set(ProjectKey.calendarGUID, calendars.guids[calendars.defaultUID] ?? .zeros(16))
        // The calendar Project made for the baselines: the blank plan's, or one the plan doesn't have any more.
        let baselineCalendar = isSavingOver ? settings[ProjectKey.baselineCalendar]?.text() : nil
        if !calendars.rows.contains(where: { $0.base <= 0 && $0.calendar?.name == baselineCalendar }) {
            settings.remove([ProjectKey.baselineCalendar])
            settings.set(ProjectKey.baselineCalendarGUID, .zeros(16))
        }
        // Not the blank plan's currency when the plan names none, but the file's own if its symbol is still the same.
        let isSameCurrency = isSavingOver && file.settings[ProjectKey.currencySymbol]?.text() == project.currencySymbol
        text(ProjectKey.currencySymbol, project.currencySymbol)
        text(ProjectKey.currencyCode, kept("CurrencyCode") ?? (isSameCurrency ? file.settings[ProjectKey.currencyCode]?.text() : nil) ?? "")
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
        number(ProjectKey.earnedValueBaseline, project.earnedValueBaseline > 0 ? project.earnedValueBaseline + 11 : 1)
        for number in 0...10 {
            let isSaved = project.tasks.contains { $0.baselines[number]?.start != nil }
            // Of a baseline in the file the date there will do, but not for another plan's.
            let known = details.baselineDates[number] ?? (isSamePlan ? fileDate(ProjectKey.baselineSaved + number) : nil)
            date(ProjectKey.baselineSaved + number, isSaved ? known ?? now : nil)
        }
        // Counters that Project 2010 left, which make later versions renumber the tasks.
        settings.remove([ProjectKey.oldCounters])
        if let pool = details.resourcePool { hasNewPool = ResourceSharing.use(pool, in: &settings) }
        // What the plan hasn't changed is as the file has it, but for when it was saved, what other settings and tables go by, and what is above.
        guard let before else { return }
        let new: Set = [ProjectKey.lastSaved, 0x240_13B1, ProjectKey.calendarName, ProjectKey.calendarGUID, ProjectKey.oldCounters,
                        CustomFieldSettings.calculations, CustomFieldSettings.companions, CustomFieldSettings.shapes]
        settings = settings.merged(into: file.settings, since: before.settings) { $0 >> 16 != ProjectKey.start >> 16 || new.contains($0) }
    }

    private mutating func writeDocumentProperties() {
        let summaryName = "\u{5}SummaryInformation", moreName = "\u{5}DocumentSummaryInformation"
        func set(_ properties: inout PropertySet, _ id: Int, _ name: String) {
            let value = project.passThrough.value(name)
            if let before, before.passThrough.value(name) == value { return }
            // What the plan says nothing about is the file's own, or the blank plan's, which goes.
            if let value = value ?? (isSavingOver ? nil : "") { properties.set(id, value) }
        }
        if var summary = PropertySet(container.stream(summaryName)) {
            if before?.title != title { summary.set(PropertySet.title, title) }
            set(&summary, PropertySet.subject, "Subject")
            set(&summary, PropertySet.author, "Author")
            set(&summary, PropertySet.keywords, "Keywords")
            set(&summary, PropertySet.comments, "Comments")
            // Who last saved the file, and its picture. How often it was saved and printed is the blank plan's own.
            summary.remove([PropertySet.lastAuthor, PropertySet.thumbnail])
            if !isSavingOver {
                summary.remove([PropertySet.revision, PropertySet.printed])
                summary.set(PropertySet.created, date: Date())
            }
            summary.set(PropertySet.saved, date: Date())
            container.set([summaryName], summary.bytes())
        }
        if var more = PropertySet(container.stream(moreName)) {
            set(&more, PropertySet.category, "Category")
            set(&more, PropertySet.manager, "Manager")
            set(&more, PropertySet.company, "Company")
            // The dates, duration, work and cost the plan had when Project saved it.
            more.remove(PropertySet.contents)
            more.setCustom(details.customProperties, keepsOthers: isSavingOver)
            container.set([moreName], more.bytes())
        }
        // The blank plan's own file name, and the pool again.
        if !isSavingOver || hasNewPool, let stream = container.stream(MPPFile.front) {
            var file = PropertyStream(stream)
            if !isSavingOver, file[ProjectKey.fileName] != nil { file.set(ProjectKey.fileName, .text("Project.mpp")) }
            if hasNewPool {
                for item in settings.items where ResourceSharing.repeated.contains(item.key) { file.set(item.key, item.data, type: item.type) }
            }
            container.set([MPPFile.front], file.bytes())
        }
    }

    // MARK: Views

    /// The views remember the tasks and dates of the blank plan, or of the file being saved over.
    private mutating func writeViews() {
        guard container.root.child(MPPFile.views) != nil else { return }
        let storage = ViewStorage(container), timelines = storage.timelines
        let first = project.startDate.dayIndex - MPPDate.epoch, last = project.finishDate.dayIndex - MPPDate.epoch
        let views = ViewWriter(kept: kept, isSavingOver: isSavingOver, tasks: project.tasks.map(\.uid),
                               timeline: project.tasks.filter { details.timelineTasks.contains($0.uid) }.map { ($0.uid, GUIDText.text(taskGUIDs[$0.uid] ?? [])) },
                               resources: project.resources.map(\.uid).filter { $0 > 0 },
                               mainTimeline: (timelines.first { $0.text.contains("dfltTLView=\"1\"") } ?? timelines.first)?.uid,
                               wasOnTimeline: storage.timelineTasks.intersection(kept.tasks.keys), days: first...max(first, last))
        Writing.change(ViewStorage.viewName, number: 1, in: &container) { uid, field, data in views.view(uid, field: field, data) }
        Writing.change(ViewStorage.sheetName, number: 7, in: &container) { _, field, data in field == ViewStorage.settingsField ? views.sheet(data) : nil }
    }

    /// Changes values in a table of the views, and says how long they are now.
    private static func change(_ table: String, number: Int, in container: inout CompoundFile, _ change: (_ uid: Int, _ field: Int, _ data: [UInt8]) -> [UInt8]?) {
        var values = TableBuilder.values(MPPFile.views, table, in: container), isChanged = false
        for index in values.indices {
            guard let data = change(values[index].uid, values[index].field, values[index].data) else { continue }
            values[index].data = data
            isChanged = true
        }
        guard isChanged else { return }
        let length = TableBuilder.write(values, MPPFile.views, table, into: &container)
        guard let stream = container.stream(MPPFile.views, "Props") else { return }
        var props = PropertyStream(stream)
        props.set(0x1_0000 + number, .le32(length))
        // No room is left by values that are gone.
        props.set(0x200_0000 + number, .le32(0))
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
