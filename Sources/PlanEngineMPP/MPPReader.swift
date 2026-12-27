// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation
import PlanEngine

public enum MPPError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case notAProjectFile
    /// Saved by Project 2007 or earlier, whose files are laid out differently.
    case olderVersion
    /// It takes a password to open, and none was given.
    case passwordProtected
    case wrongPassword
    /// A new password has more characters than Project takes (`MPPWriter.longestPassword`).
    case passwordTooLong
    /// Protected in a way PlanEngine doesn't know.
    case unknownProtection
    case damaged
    /// The blank plan a new file is built from isn't one.
    case unusableTemplate
    /// A file to save over has values of a kind PlanEngine doesn't know in its rows, as a later version of Project may write.
    case unknownLayout

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .notAProjectFile: return "This is not a Microsoft Project file."
        case .olderVersion: return "This file was saved by Microsoft Project 2007 or earlier. Save it with Project 2010 or later, then open it again."
        case .passwordProtected: return "This file takes a password to open."
        case .wrongPassword: return "The password isn't the one this file was saved with. Upper and lower case matter."
        case .passwordTooLong: return "The password is too long. Microsoft Project takes up to \(MPPWriter.longestPassword) characters."
        case .unknownProtection: return "This file is protected in a way PlanEngine doesn't know. Remove the protection in Microsoft Project, then open it again."
        case .damaged: return "This Microsoft Project file is damaged and can't be read."
        case .unusableTemplate: return "The blank plan that new Microsoft Project files are made from can't be used."
        case .unknownLayout: return "This file was saved by a version of Microsoft Project that PlanEngine doesn't know, so it can't be saved over."
        }
    }
}

/// What an `.mpp` file holds that Project XML has no place for.
public struct MPPDetails: Hashable, Sendable {
    /// A column of a table, as Project's Table dialog shows it.
    public struct Column: Hashable, Sendable {
        /// The field, numbered as `FieldID` is in Project XML.
        public var fieldID: Int
        /// In characters.
        public var width: Int
        public var title: String
        /// 0 left, 1 centre, 2 right.
        public var alignment: Int

        public init(fieldID: Int, width: Int, title: String = "", alignment: Int = 0) {
            self.fieldID = fieldID
            self.width = width
            self.title = title
            self.alignment = alignment
        }
    }

    public struct Table: Hashable, Sendable {
        public var name: String
        public var isResourceTable: Bool
        public var columns: [Column]

        public init(name: String, isResourceTable: Bool = false, columns: [Column]) {
            self.name = name
            self.isResourceTable = isResourceTable
            self.columns = columns
        }
    }

    public var tables: [Table] = []
    /// The tasks shown on the Timeline, by UID.
    public var timelineTasks: Set<Int> = []
    /// Whether the file has a Timeline among its views. Saving over one that has none leaves out which tasks are on it.
    public var hasTimeline = true
    /// The user's own document properties.
    public var customProperties: [String: String] = [:]
    /// When each baseline (0 to 10) was last saved.
    public var baselineDates: [Int: WallTime] = [:]
    /// The resource pool the plan uses, by where it is; its resources aren't read. Saving over a file keeps that file's when this is nil.
    public var resourcePool: LinkedPlan?
    /// The plans that use this one as their resource pool. New files don't have them.
    public var poolSharers: [LinkedPlan] = []
    /// Whether the file takes a password to open, and another one before Project saves over it. The writer goes by the password it is given, not by these.
    public var hasPassword = false, hasPasswordToChange = false
    /// Whether the file is marked as Microsoft Project's own.
    public var hasProjectIdentity = true

    public init() {}
}

/// Reads Microsoft Project files, 2010 and later (docs/MPP.md). The file's values are put
/// in the same elements Project's own XML has, and read from there, so a plan is the same
/// whichever way it was saved.
public enum MPPReader {
    public struct Result: Sendable {
        public var project: Project
        public var details: MPPDetails
        public var warnings: [PlanWarning]
    }

    /// Reads a file. One that takes a password to open needs it: without it this throws `passwordProtected`.
    public static func read(_ data: Data, password: String? = nil) throws -> Result { try read(MPPFile([UInt8](data), password: password)) }

    static func read(_ file: MPPFile) -> Result {
        var building = Building(file)
        let root = building.root()
        // The dates in an .mpp file's formulas have their month first everywhere.
        var result = MSPDIReader.read(root, region: .monthFirst)
        if !building.spreads.isEmpty || !building.unassigned.isEmpty {
            WorkSpread.apply(building.spreads, unassigned: building.unassigned, to: &result.project)
        }
        // Project's XML says which tasks are recurring, and not how.
        for index in result.project.tasks.indices where result.project.tasks[index].isRecurring {
            result.project.tasks[index].recurrence = building.recurrences[result.project.tasks[index].uid]
        }
        building.screenTips.add(to: &result.project)
        // Project seldom keeps what a resource costs; it is what its assignments do.
        let inactive = Set(result.project.tasks.filter { !$0.isActive }.map(\.uid))
        let costs = Dictionary(result.project.assignments.filter { !inactive.contains($0.taskUID) }.map { ($0.resourceUID, $0.cost) }, uniquingKeysWith: +)
        for index in result.project.resources.indices where result.project.resources[index].cost == 0 {
            result.project.resources[index].cost = costs[result.project.resources[index].uid] ?? 0
        }
        return Result(project: result.project, details: building.details(), warnings: result.warnings)
    }

    /// Whether the bytes could be a Microsoft Project file.
    public static func canRead(_ data: Data) -> Bool { CompoundFile.isCompoundFile([UInt8](data.prefix(8))) }
}

/// The parts of a file, found and split into rows.
struct MPPFile {
    static let project = "   114", views = "   214"
    static let classID: [UInt8] = [0x3A, 0x8F, 0xB7, 0x74, 0xC8, 0xC8, 0xD1, 0x11, 0xBE, 0x11, 0x00, 0xC0, 0x4F, 0xB6, 0xFA, 0xF1]

    static let front = "Props14"

    /// All of the file, no longer protected if it was, but for the tables that stay `closed`.
    var container: CompoundFile
    var settings: PropertyStream
    /// What the file is protected with, and its tables that can only stay as they are, with the same key.
    private(set) var protection: Protection?, closed: Set<String> = []

    init(_ bytes: [UInt8], password: String? = nil) throws {
        do { container = try CompoundFile(bytes) } catch CompoundFile.Failure.notCompoundFile { throw MPPError.notAProjectFile } catch { throw MPPError.damaged }
        if container.root.child("EncryptedPackage") != nil || container.root.child("EncryptionInfo") != nil { throw MPPError.unknownProtection }
        if let information = Protection.information(container) {
            guard let password else { throw MPPError.passwordProtected }
            do {
                protection = try Protection(information, password: password)
                closed = try protection?.open(&container) ?? []
            } catch Protection.Failure.wrongPassword { throw MPPError.wrongPassword } catch Protection.Failure.damaged { throw MPPError.damaged } catch { throw MPPError.unknownProtection }
        }
        guard let props = container.stream(MPPFile.project, "Props") else {
            let names = container.root.children.map { $0.name.trimmingCharacters(in: .whitespaces) }
            if names.contains("19") || names.contains("112") || names.contains("19") || names.contains("Props9") || names.contains("Props12") { throw MPPError.olderVersion }
            throw MPPError.notAProjectFile
        }
        settings = PropertyStream(props)
        guard settings[ProjectKey.taskMap] != nil, container.root.child(MPPFile.project)?.child(PlanTable.tasks.name) != nil else { throw MPPError.damaged }
    }

    func table(_ table: PlanTable) -> RecordTable {
        RecordTable(map: settings[table.map], node: container.root.child(MPPFile.project)?.child(table.name), fieldClass: table.fieldClass)
    }

    var tasks: RecordTable { table(.tasks) }
    var resources: RecordTable { table(.resources) }
    var assignments: RecordTable { table(.assignments) }
    var links: RecordTable { table(.links) }
    var calendars: RecordTable { table(.calendars) }
    var outlineCodes: RecordTable { table(.outlineCodes) }
}

/// Puts a file's values into Project XML's elements.
private struct Building {
    let file: MPPFile
    let settings: PropertyStream
    let tasks: RecordTable, resources: RecordTable, assignments: RecordTable
    /// How the work of assignments is spread, where the file says more than their contour does.
    var spreads: [Int: WorkSpread] = [:]
    /// The same for tasks nobody is assigned to, by task.
    var unassigned: [Int: WorkSpread] = [:]
    /// What the recurring tasks were made from, by task.
    var recurrences: [Int: RecurringPattern] = [:]
    var screenTips = ScreenTips()
    private var taskUIDs: Set<Int> = []
    /// Tasks under way of which levelling moved what is left.
    private var leveledRests: Set<Int> = []
    private var codes = OutlineCodeTables()
    /// Each resource's calendar. The calendars say whose they are; some files have resources
    /// naming a calendar that is another's.
    private var ownCalendars: [Int: Int] = [:]

    init(_ file: MPPFile) {
        self.file = file
        settings = file.settings
        tasks = file.tasks
        resources = file.resources
        assignments = file.assignments
    }

    // MARK: Project

    mutating func root() -> XMLItem {
        let calendars = self.calendars()
        codes = OutlineCodeTables(file)
        let names = CustomFieldBlock(file, .tasks).names + CustomFieldBlock(file, .resources).names
        var items = projectSettings(calendars: calendars)
        let aliases = Dictionary(names.map { ($0.fieldID, $0.alias) }, uniquingKeysWith: { first, _ in first })
        items += codes.definitions(names: aliases)
        let calculations = FieldCalculations(settings[CustomFieldSettings.calculations])?.calculations ?? [:]
        let defined = Set(aliases.keys).union(calculations.keys).subtracting(codes.fields).sorted()
        if !defined.isEmpty {
            items.append(XMLItem("ExtendedAttributes", children: defined.map { MSPDIWriter.definition($0, alias: aliases[$0] ?? "", formula: calculations[$0]?.formula, calculations[$0]?.summaries ?? .none) }))
        }
        items.append(XMLItem("Calendars", children: calendars.map(\.element)))
        items.append(XMLItem("Tasks", children: taskElements()))
        items.append(XMLItem("Resources", children: resourceElements()))
        items.append(XMLItem("Assignments", children: assignmentElements()))
        return XMLItem("Project", children: items)
    }

    private func projectSettings(calendars: [CalendarRow]) -> [XMLItem] {
        var out: [XMLItem] = []
        func number(_ key: Int) -> Int? {
            guard let bytes = settings[key] else { return nil }
            return bytes.count >= 4 ? bytes.i32(0) : bytes.count >= 2 ? bytes.u16(0) : bytes[0].map(Int.init)
        }
        func flag(_ key: Int) -> Bool? { settings[key]?.u16(0).map { $0 != 0 } }
        func text(_ key: Int) -> String? { settings[key].map { $0.text() }.flatMap { $0.isEmpty ? nil : $0 } }
        func add(_ name: String, _ value: String?) { if let value { out.append(.leaf(name, value)) } }
        func add(_ name: String, _ value: Int?) { if let value { out.append(.leaf(name, value)) } }
        func add(_ name: String, _ value: Bool?) { if let value { out.append(.leaf(name, value)) } }
        func add(_ name: String, _ value: WallTime?) { if let value { out.append(.leaf(name, value)) } }

        let summary = PropertySet(file.container.stream("\u{5}SummaryInformation"))
        let more = PropertySet(file.container.stream("\u{5}DocumentSummaryInformation"))
        let title = text(ProjectKey.title) ?? summary?.text(PropertySet.title)
        add("Name", title ?? "Untitled")
        add("Title", title)
        add("Subject", summary?.text(PropertySet.subject))
        add("Category", more?.text(PropertySet.category))
        add("Company", more?.text(PropertySet.company))
        add("Manager", more?.text(PropertySet.manager))
        add("Author", summary?.text(PropertySet.author))
        add("Keywords", summary?.text(PropertySet.keywords))
        add("Comments", summary?.text(PropertySet.comments))
        add("CreationDate", settings[ProjectKey.created].flatMap { MPPDate.read($0) })
        add("LastSaved", settings[ProjectKey.lastSaved].flatMap { MPPDate.read($0) })
        add("ScheduleFromStart", flag(ProjectKey.scheduleFromStart))
        add("StartDate", settings[ProjectKey.start].flatMap { MPPDate.read($0) })
        add("FinishDate", settings[ProjectKey.finish].flatMap { MPPDate.read($0) })
        add("CriticalSlackLimit", number(ProjectKey.criticalSlack))
        add("CurrencyDigits", number(ProjectKey.currencyDigits))
        add("CurrencySymbol", text(ProjectKey.currencySymbol) ?? "")
        add("CurrencyCode", text(ProjectKey.currencyCode).flatMap { $0.isEmpty ? nil : $0 })
        add("CurrencySymbolPosition", number(ProjectKey.currencyPosition))
        let named = text(ProjectKey.calendarName)
        add("CalendarUID", calendars.first { $0.isBase && $0.name == named }?.uid ?? calendars.first { $0.isBase }?.uid)
        add("DefaultStartTime", number(ProjectKey.startTime).map { WallTime.timeOfDayText($0 / 10) })
        add("DefaultFinishTime", number(ProjectKey.finishTime).map { WallTime.timeOfDayText($0 / 10) })
        add("MinutesPerDay", number(ProjectKey.minutesPerDay))
        add("MinutesPerWeek", number(ProjectKey.minutesPerWeek))
        add("DaysPerMonth", number(ProjectKey.daysPerMonth))
        add("DefaultTaskType", number(ProjectKey.taskType))
        add("DurationFormat", number(ProjectKey.durationUnit))
        add("WorkFormat", number(ProjectKey.workUnit))
        add("EditableActualCosts", flag(ProjectKey.entersActualCosts))
        // Project XML's element holds "links win", as the file does (SPEC 4.2).
        add("HonorConstraints", flag(ProjectKey.linksWin))
        add("MultipleCriticalPaths", flag(ProjectKey.multipleCriticalPaths))
        add("NewTasksEffortDriven", flag(ProjectKey.effortDriven))
        add("NewTasksEstimated", flag(ProjectKey.estimated))
        add("SplitsInProgressTasks", flag(ProjectKey.splitsInProgress))
        add("SpreadActualCost", flag(ProjectKey.spreadsActualCost))
        add("FiscalYearStart", flag(ProjectKey.fiscalYearByStart))
        add("FYStartDate", number(ProjectKey.fiscalStartMonth))
        add("WeekStartDay", number(ProjectKey.firstWeekday))
        add("BaselineForEarnedValue", number(ProjectKey.earnedValueBaseline).map { $0 >= 11 ? $0 - 11 : 0 })
        add("StatusDate", settings[ProjectKey.statusDate].flatMap { MPPDate.read($0) })
        add("Autolink", flag(ProjectKey.autolink))
        add("DefaultTaskEVMethod", number(ProjectKey.earnedValueMethod))
        add("NewTasksAreManual", flag(ProjectKey.newTasksManual))
        add("LevelingFrom", settings[ProjectKey.levelFrom].flatMap { MPPDate.read($0) })
        add("LevelingTo", settings[ProjectKey.levelTo].flatMap { MPPDate.read($0) })
        return out
    }

    // MARK: Calendars

    struct CalendarRow {
        var uid: Int, name: String, isBase: Bool, element: XMLItem
    }

    private mutating func calendars() -> [CalendarRow] {
        let table = file.calendars
        var people: [Int: String] = [:]
        for row in resources.rows {
            guard let uid = row.int(ResourceField.uid) else { continue }
            people[uid] = resources.row(row, uid: uid).text(ResourceField.name)
        }
        var out: [CalendarRow] = []
        var seen = Set<Int>()
        for row in table.rows {
            guard let uid = row.int(CalendarField.uid), uid > 0, seen.insert(uid).inserted else { continue }
            let own = table.values(of: uid)
            let base = row.int(CalendarField.base) ?? 0, resource = row.int(CalendarField.resource) ?? 0
            let isBase = base <= 0
            // The calendar Project keeps for work nobody is assigned to.
            if !isBase && resource <= 0 { continue }
            if !isBase, ownCalendars[resource] == nil { ownCalendars[resource] = uid }
            var name = own[CalendarField.name]?.text() ?? ""
            if name.isEmpty { name = people[resource] ?? "" }
            if isBase && name.isEmpty && own[CalendarField.hours] == nil { continue }
            let hours = CalendarHours(own[CalendarField.hours], isBase: isBase)
            out.append(CalendarRow(uid: uid, name: name, isBase: isBase, element: XMLItem("Calendar", children: [
                .leaf("UID", uid), .leaf("Name", name), .leaf("IsBaseCalendar", isBase), .leaf("BaseCalendarUID", isBase ? -1 : base),
            ] + hours.elements)))
        }
        return out
    }

    // MARK: Tasks

    private mutating func taskElements() -> [XMLItem] {
        let links = linkElements()
        var out: [XMLItem] = []
        out.reserveCapacity(tasks.rows.count)
        var place: [Int] = []
        for (short, uid, id) in outline() {
            let row = tasks.row(short, uid: uid)
            taskUIDs.insert(uid)
            if row.flag(TaskField.isRestLeveled) == true { leveledRests.insert(uid) }
            if row.flag(TaskField.recurring) == true { recurrences[uid] = row.own[TaskField.recurrence].flatMap(RecurrenceBytes.read) }
            let level = max(uid == 0 ? 0 : 1, row.u16(TaskField.outlineLevel) ?? 1)
            place = Array(place.prefix(level)) + [Int](repeating: 0, count: max(0, level - place.count))
            if level > 0 { place[level - 1] += 1 }
            let number = level == 0 ? "0" : place.map(String.init).joined(separator: ".")
            out.append(task(row, uid: uid, id: id, number: number, isManual: row.flag(TaskField.manual) == true, links: links[uid] ?? []))
        }
        return out
    }

    /// The task rows as the outline lists them. The file keeps them in any order, and each names
    /// the task it is under; a plan can hold ID numbers its outline doesn't agree with.
    private func outline() -> [(row: RecordTable.Row, uid: Int, id: Int)] {
        var rows: [(row: RecordTable.Row, uid: Int, id: Int)] = []
        rows.reserveCapacity(tasks.rows.count)
        var seen = Set<Int>()
        for row in tasks.rows where row.fixed.0.count > 16 {
            guard let uid = row.int(TaskField.uid), uid >= 0, let id = row.int(TaskField.id), seen.insert(uid).inserted else { continue }
            rows.append((row, uid, id))
        }
        rows.sort { ($0.id, $0.uid) < ($1.id, $1.uid) }
        var under: [Int: [Int]] = [:], tops: [Int] = []
        for (index, row) in rows.enumerated() {
            if let parent = row.row.int(TaskField.parent), parent != row.uid, seen.contains(parent) { under[parent, default: []].append(index) } else { tops.append(index) }
        }
        var out: [(row: RecordTable.Row, uid: Int, id: Int)] = []
        out.reserveCapacity(rows.count)
        var waiting = Array(tops.reversed())
        while let index = waiting.popLast() {
            out.append(rows[index])
            if let children = under.removeValue(forKey: rows[index].uid) { waiting += children.reversed() }
        }
        // Tasks under each other in a ring have no place in an outline.
        guard out.count == rows.count else { return rows }
        if zip(out, out.dropFirst()).contains(where: { $0.id >= $1.id }) {
            let first = out[0].uid == 0 ? 0 : 1
            for index in out.indices { out[index].id = index + first }
        }
        return out
    }

    private mutating func task(_ row: RecordTable.Row, uid: Int, id: Int, number: String, isManual: Bool, links: [XMLItem]) -> XMLItem {
        var out = ElementList()
        out.add("UID", uid)
        out.add("GUID", row.guid(TaskField.guid).map(GUIDText.text))
        out.add("ID", id)
        out.add("Name", row.text(TaskField.name) ?? "")
        out.add("Active", row.flag(TaskField.active) ?? true)
        out.add("Manual", isManual)
        out.add("Type", row.u16(TaskField.type))
        out.add("CreateDate", row.date(TaskField.created))
        out.add("Contact", row.text(TaskField.contact))
        out.add("WBS", row.text(TaskField.wbs))
        out.add("OutlineNumber", number)
        out.add("OutlineLevel", row.u16(TaskField.outlineLevel))
        out.add("Priority", row.u16(TaskField.priority))
        // The file has a manually scheduled summary task where its subtasks are. Project shows the dates it was given.
        let isGiven = isManual && row.flag(TaskField.summary) == true
        out.add("Start", (isGiven ? row.date(TaskField.manualStart) : nil) ?? row.date(TaskField.start))
        out.add("Finish", (isGiven ? row.date(TaskField.manualFinish) : nil) ?? row.date(TaskField.finish))
        let units = row.u16(TaskField.durationUnits) ?? 7
        out.add("Duration", DurationText.tenths(row.int(TaskField.duration)))
        out.add("DurationFormat", units & 0x3F)
        out.add("Work", DurationText.work(row.double(TaskField.work)))
        out.add("Stop", row.date(TaskField.stop))
        out.add("Resume", row.date(TaskField.resume))
        out.add("EffortDriven", row.flag(TaskField.effortDriven))
        if row.flag(TaskField.recurring) == true { out.add("Recurring", true) }
        out.add("Estimated", units & 0x20 != 0)
        out.add("Milestone", row.flag(TaskField.milestone))
        out.add("Summary", row.flag(TaskField.summary))
        if let subproject = row.text(TaskField.subproject), !subproject.isEmpty {
            out.add("IsSubproject", true)
            out.add("IsSubprojectReadOnly", row.flag(TaskField.subprojectReadOnly) ?? false)
            out.add("SubprojectName", subproject)
        }
        out.add("Critical", row.flag(TaskField.critical))
        out.add("EarlyStart", row.date(TaskField.earlyStart))
        out.add("EarlyFinish", row.date(TaskField.earlyFinish))
        out.add("LateStart", row.date(TaskField.lateStart))
        out.add("LateFinish", row.date(TaskField.lateFinish))
        out.add("FreeSlack", row.int(TaskField.freeSlack))
        if let start = row.int(TaskField.startSlack), let finish = row.int(TaskField.finishSlack) {
            // Only its finish can still move once a task has started.
            out.add("TotalSlack", row.date(TaskField.actualStart) != nil ? finish : min(start, finish))
        }
        if isManual {
            // What the user gave, which can differ from where Project has the task.
            out.add("ManualStart", row.date(TaskField.manualStart))
            out.add("ManualFinish", row.date(TaskField.manualFinish))
            out.add("ManualDuration", DurationText.tenths(row.int(TaskField.manualDuration)))
        }
        out.add("FixedCost", row.double(TaskField.fixedCost))
        out.add("FixedCostAccrual", row.u16(TaskField.fixedCostAccrual))
        out.add("PercentComplete", row.u16(TaskField.percentComplete))
        out.add("Cost", row.double(TaskField.cost))
        out.add("ActualStart", row.date(TaskField.actualStart))
        out.add("ActualFinish", row.date(TaskField.actualFinish))
        out.add("ActualDuration", DurationText.tenths(row.int(TaskField.actualDuration)))
        out.add("ActualCost", row.double(TaskField.actualCost))
        out.add("RemainingDuration", DurationText.tenths(row.int(TaskField.remainingDuration)))
        out.add("ConstraintType", row.u16(TaskField.constraintType))
        out.add("CalendarUID", row.int(TaskField.calendar).map { $0 > 0 ? $0 : -1 })
        out.add("ConstraintDate", row.date(TaskField.constraintDate))
        out.add("Deadline", row.date(TaskField.deadline))
        out.add("LevelAssignments", row.flag(TaskField.levelAssignments))
        out.add("LevelingCanSplit", row.flag(TaskField.levelingCanSplit))
        if let delay = row.int(TaskField.levelingDelay), delay != 0 {
            out.add("LevelingDelay", delay)
            out.add("LevelingDelayFormat", 8)
        }
        if row.flag(TaskField.ignoresResourceCalendar) == true { out.add("IgnoreResourceCalendar", true) }
        out.add("Notes", row.own[TaskField.notes].map { RichText.plain($0) })
        out.items += hyperlink(row, TaskField.hyperlink, \.tasks, uid: uid)
        if row.flag(TaskField.hideBar) == true { out.add("HideBar", true) }
        if row.flag(TaskField.rollup) == true { out.add("Rollup", true) }
        out.add("PhysicalPercentComplete", row.u16(TaskField.physicalPercentComplete))
        out.add("EarnedValueMethod", row.u16(TaskField.earnedValueMethod))
        out.items += links
        out.items += customValues(row, base: CustomFieldID.taskBase, texts: TaskField.texts, numbers: TaskField.numbers, dates: TaskField.dates,
                                  flags: TaskField.flags, costs: TaskField.costs, durations: TaskField.durations, units: TaskField.customUnits,
                                  moments: TaskField.starts + TaskField.finishes)
        for (number, fields) in TaskField.baselines.enumerated() {
            var baseline = ElementList()
            baseline.add("Start", row.date(fields.start))
            baseline.add("Finish", row.date(fields.finish))
            let duration = row.int(fields.duration)
            baseline.add("Duration", DurationText.tenths(duration.flatMap { $0 >= 0 ? $0 : nil }))
            if duration ?? -1 >= 0 { baseline.add("DurationFormat", (row.u16(fields.units) ?? 7) & 0x3F) }
            baseline.add("Work", DurationText.work(row.double(fields.work)))
            baseline.add("Cost", row.double(fields.cost).flatMap { $0 >= 0 ? $0 : nil })
            // The fields are there but empty in a task with no baseline.
            guard row.date(fields.start) != nil || row.date(fields.finish) != nil else { continue }
            out.items.append(XMLItem("Baseline", children: [.leaf("Number", number)] + baseline.items))
        }
        out.items += codes.values(row, fields: TaskField.outlineCodes, base: CustomFieldID.taskBase)
        return XMLItem("Task", children: out.items)
    }

    /// The link of a task, a resource or an assignment.
    private mutating func hyperlink(_ row: RecordTable.Row, _ field: Int, _ tips: WritableKeyPath<ScreenTips, [Int: String]>, uid: Int) -> [XMLItem] {
        guard let link = row.own[field].flatMap(HyperlinkBytes.read) else { return [] }
        if !link.screenTip.isEmpty { screenTips[keyPath: tips][uid] = link.screenTip }
        return link.elements
    }

    private func customValues(_ row: RecordTable.Row, base: Int, texts: [Int], numbers: [Int], dates: [Int], flags: [Int], costs: [Int],
                              durations: [Int], units: [Int], moments: [Int]) -> [XMLItem] {
        var out: [XMLItem] = []
        func add(_ id: Int, _ value: String, format: Int? = nil) {
            out.append(XMLItem("ExtendedAttribute", children: [.leaf("FieldID", base + id), .leaf("Value", value)]
                + (format.map { [.leaf("DurationFormat", $0)] } ?? [])))
        }
        // A field with a lookup list holds which of its values was chosen, even one deleted since.
        func value<Value>(_ id: Int, _ choice: (Bytes) -> Value?, _ typed: (Int) -> Value?) -> Value? {
            guard let own = row.own[id], OutlineCodeTables.isChoice(own) else { return typed(id) }
            return codes.chosen(own).flatMap { choice($0.own) }
        }
        for id in texts { if let text = value(id, { $0.text() }, row.text), !text.isEmpty { add(id, text) } }
        for id in numbers { if let number = value(id, { $0.double(0) }, row.double) { add(id, XMLItem.numberText(number)) } }
        for id in costs { if let cost = value(id, { $0.double(0) }, row.double), cost != 0 { add(id, XMLItem.numberText(cost)) } }
        for id in dates + moments { if let date = value(id, { MPPDate.read($0) }, row.date) { add(id, date.iso8601) } }
        for id in flags where row.flag(id) == true { add(id, "1") }
        for (id, unit) in zip(durations, units) {
            // A list has the unit behind each duration.
            let found: (tenths: Int, unit: Int?)? = value(id, { own in own.i32(0).map { ($0, own.u16(4)) } }, { id in row.int(id).map { ($0, row.u16(unit)) } })
            guard let found, found.tenths != 0 else { continue }
            // All ones is -1 in XML: the unit durations have in the plan.
            add(id, DurationText.signed(found.tenths), format: found.unit.map { $0 == 0xFFFF ? -1 : $0 } ?? 7)
        }
        return out
    }

    /// The links into each task.
    private func linkElements() -> [Int: [XMLItem]] {
        var out: [Int: [XMLItem]] = [:]
        for row in file.links.rows {
            guard let from = row.int(LinkField.from), let to = row.int(LinkField.to), from > 0, to > 0, let type = row.u16(LinkField.type),
                  let lag = row.int(LinkField.lag), let units = row.u16(LinkField.lagUnits) else { continue }
            out[to, default: []].append(XMLItem("PredecessorLink", children: [
                .leaf("PredecessorUID", from), .leaf("Type", type), .leaf("LinkLag", lag), .leaf("LagFormat", units),
            ]))
        }
        return out
    }

    // MARK: Resources

    private mutating func resourceElements() -> [XMLItem] {
        // The file has them in the order they were made; the Resource Sheet goes by their ID numbers.
        let rows = resources.rows.filter { $0.fixed.0.count > 16 && $0.int(ResourceField.uid) ?? 0 > 0 }.map { (row: $0, uid: $0.int(ResourceField.uid) ?? 0, id: $0.int(ResourceField.id) ?? 0) }
        return rows.sorted { ($0.id, $0.uid) < ($1.id, $1.uid) }.map { resource(resources.row($0.row, uid: $0.uid), uid: $0.uid) }
    }

    private mutating func resource(_ row: RecordTable.Row, uid: Int) -> XMLItem {
        let isWork = row.flag(ResourceField.isWork) ?? true
        let isCost = !isWork && row.flag(ResourceField.isCost) == true
        // Rate table A when its rates never change: what the resource's own rate is.
        let rate = isCost ? [] : row.own[ResourceField.rateTables].map { RateTables.rates($0, table: 0) } ?? []
        func own(_ name: String) -> Double? { rate.count == 1 ? rate[0].children.first { $0.name == name }.flatMap { Double($0.text) } : nil }
        var out = ElementList()
        out.add("UID", uid)
        out.add("GUID", row.guid(ResourceField.guid).map(GUIDText.text))
        out.add("ID", row.int(ResourceField.id))
        out.add("Name", row.text(ResourceField.name) ?? "")
        out.add("Type", isWork ? 1 : 0)
        out.add("Initials", row.text(ResourceField.initials))
        out.add("MaterialLabel", row.text(ResourceField.materialLabel))
        out.add("Code", row.text(ResourceField.code))
        out.add("Group", row.text(ResourceField.group))
        out.add("EmailAddress", row.text(ResourceField.email))
        out.add("CreationDate", row.date(ResourceField.created))
        out.add("MaxUnits", row.double(ResourceField.maxUnits).map { $0 / 10_000 })
        out.add("CanLevel", row.flag(ResourceField.canLevel))
        out.add("AccrueAt", row.u16(ResourceField.accrueAt))
        out.add("Work", DurationText.work(row.double(ResourceField.work)))
        out.add("StandardRate", own("StandardRate") ?? row.double(ResourceField.standardRate))
        out.add("Cost", row.double(ResourceField.cost))
        out.add("OvertimeRate", own("OvertimeRate") ?? row.double(ResourceField.overtimeRate))
        out.add("CostPerUse", own("CostPerUse") ?? row.double(ResourceField.costPerUse))
        if !isCost {
            func format(_ field: Int) -> Int? { row.u16(field).flatMap { $0 == 0xFFFF ? nil : $0 } }
            out.add("StandardRateFormat", format(ResourceField.standardRateFormat))
            out.add("OvertimeRateFormat", format(ResourceField.overtimeRateFormat))
        }
        out.add("ActualCost", row.double(ResourceField.actualCost))
        if isWork { out.add("CalendarUID", ownCalendars[uid] ?? row.int(ResourceField.calendar).flatMap { $0 > 0 ? $0 : nil }) }
        out.add("Notes", row.own[ResourceField.notes].map { RichText.plain($0) })
        out.items += hyperlink(row, ResourceField.hyperlink, \.resources, uid: uid)
        out.add("BookingType", row.u16(ResourceField.bookingType) ?? row.own[ResourceField.bookingType]?.u16(0))
        out.items += customValues(row, base: CustomFieldID.resourceBase, texts: ResourceField.texts, numbers: ResourceField.numbers,
                                  dates: ResourceField.dates, flags: ResourceField.flags, costs: ResourceField.costs,
                                  durations: ResourceField.durations, units: ResourceField.customUnits,
                                  moments: ResourceField.starts + ResourceField.finishes)
        for (number, fields) in ResourceField.baselines.enumerated() {
            let work = row.double(fields.work).flatMap { $0 >= 0 ? $0 : nil }, cost = row.double(fields.cost).flatMap { $0 >= 0 ? $0 : nil }
            guard work ?? 0 > 0 || cost ?? 0 > 0 else { continue }
            var baseline = ElementList()
            baseline.add("Number", number)
            baseline.add("Work", DurationText.work(work))
            baseline.add("Cost", cost.map(\.withoutNoise))
            out.items.append(XMLItem("Baseline", children: baseline.items))
        }
        out.items += codes.values(row, fields: ResourceField.outlineCodes, base: CustomFieldID.resourceBase)
        if isCost { out.add("IsCostResource", true) }
        if !isCost {
            let availability = row.own[ResourceField.availability].map(RateTables.availability) ?? []
            if !availability.isEmpty { out.items.append(XMLItem("AvailabilityPeriods", children: availability)) }
            var rates: [XMLItem] = []
            for table in 0...4 { rates += row.own[ResourceField.rateTables + table].map { RateTables.rates($0, table: table) } ?? [] }
            if !rates.isEmpty { out.items.append(XMLItem("Rates", children: rates)) }
        }
        return XMLItem("Resource", children: out.items)
    }

    // MARK: Assignments

    private mutating func assignmentElements() -> [XMLItem] {
        var out: [XMLItem] = []
        for short in assignments.rows where short.fixed.0.count > 16 {
            guard let uid = short.int(AssignmentField.uid), let task = short.int(AssignmentField.task), taskUIDs.contains(task) else { continue }
            let row = assignments.row(short, uid: uid)
            let resource = row.int(AssignmentField.resource) ?? -65535
            let contour = row.u16(AssignmentField.contour) ?? 0
            if var spread = WorkSpreadBytes.read(row), contour > 7 || spread.hasStops || (contour == 0 && resource > 0 && spread.isUneven) {
                spread.isRestLeveled = leveledRests.contains(task)
                if resource > 0 { spreads[uid] = spread } else { unassigned[task] = spread }
            }
            guard resource > 0 else { continue }
            var item = ElementList()
            item.add("UID", uid)
            item.add("GUID", row.guid(AssignmentField.guid).map(GUIDText.text))
            item.add("TaskUID", task)
            item.add("ResourceUID", resource)
            item.add("ActualCost", row.double(AssignmentField.actualCost))
            item.add("Cost", row.double(AssignmentField.cost))
            item.add("CreationDate", row.date(AssignmentField.created))
            // Files from older versions hold numbers past E; those are table A.
            item.add("CostRateTable", row.u16(AssignmentField.rateTable).map { $0 > 4 ? 0 : $0 })
            item.add("Delay", row.int(AssignmentField.delay).flatMap { $0 > 0 ? $0 : nil })
            item.add("Finish", row.date(AssignmentField.finish))
            if let delay = row.int(AssignmentField.levelingDelay), delay > 0 { item.add("LevelingDelay", delay) }
            item.add("OvertimeWork", row.double(AssignmentField.overtimeWork).flatMap { $0 > 0 ? DurationText.work($0) : nil })
            item.add("Start", row.date(AssignmentField.start))
            if let scale = row.u16(AssignmentField.rateScale), scale > 0 {
                item.add("HasFixedRateUnits", false)
                item.add("RateScale", scale)
            }
            item.add("Units", row.double(AssignmentField.units).map { $0 / 10_000 })
            item.add("Work", DurationText.work(row.double(AssignmentField.work)))
            item.add("WorkContour", contour)
            item.items += hyperlink(row, AssignmentField.hyperlink, \.assignments, uid: uid)
            for (number, fields) in AssignmentField.baselines.enumerated() {
                let work = row.double(fields.work).flatMap { $0 >= 0 ? $0 : nil }, cost = row.double(fields.cost).flatMap { $0 >= 0 ? $0 : nil }
                guard row.date(fields.start) != nil || work ?? 0 > 0 || cost ?? 0 > 0 else { continue }
                var baseline = ElementList()
                baseline.add("Number", number)
                baseline.add("Start", row.date(fields.start))
                baseline.add("Finish", row.date(fields.finish))
                baseline.add("Work", DurationText.work(work))
                baseline.add("Cost", cost)
                item.items.append(XMLItem("Baseline", children: baseline.items))
            }
            out.append(XMLItem("Assignment", children: item.items))
        }
        return out
    }

    // MARK: Details

    func details() -> MPPDetails {
        var details = MPPDetails()
        details.hasProjectIdentity = file.container.root.classID == MPPFile.classID
        details.customProperties = PropertySet(file.container.stream("\u{5}DocumentSummaryInformation"))?.custom ?? [:]
        for number in 0...10 {
            if let date = settings[ProjectKey.baselineSaved + number].flatMap({ MPPDate.read($0) }) { details.baselineDates[number] = date }
        }
        let views = ViewStorage(file.container)
        details.tables = views.tables
        details.timelineTasks = views.timelineTasks.intersection(taskUIDs)
        details.hasTimeline = !views.timelines.isEmpty
        (details.resourcePool, details.poolSharers) = ResourceSharing.read(settings)
        details.hasPassword = file.protection != nil
        details.hasPasswordToChange = PropertyStream(file.container.stream(MPPFile.front) ?? [])[ProjectKey.protection]?.bit(1) ?? false
        return details
    }
}

/// Elements added only where the file has a value.
struct ElementList {
    var items: [XMLItem] = []

    mutating func add(_ name: String, _ value: String?) { if let value { items.append(.leaf(name, value)) } }
    mutating func add(_ name: String, _ value: Int?) { if let value { items.append(.leaf(name, value)) } }
    mutating func add(_ name: String, _ value: Bool?) { if let value { items.append(.leaf(name, value)) } }
    mutating func add(_ name: String, _ value: Double?) { if let value { items.append(.leaf(name, value)) } }
    mutating func add(_ name: String, _ value: WallTime?) { if let value { items.append(.leaf(name, value)) } }
}

enum DurationText {
    /// Tenths of a minute, as durations are held.
    static func tenths(_ value: Int?) -> String? { value.map { signed(max(0, $0)) } }

    /// The same for less than nothing, which a formula can give a custom field.
    static func signed(_ tenths: Int) -> String {
        let seconds = tenths * 6
        return "PT\(seconds / 3600)H\(seconds / 60 % 60)M\(seconds % 60)S"
    }

    /// Thousandths of a minute, as work is held.
    static func work(_ value: Double?) -> String? {
        guard let value, abs(value) < 1e15 else { return nil }
        return tenths(Int(rounding: value / 100))
    }

    static func tenths(of text: String) -> Int? { XSDDuration.exactMinutes(text).map { Int(rounding: $0 * 10) } }
}

/// GUIDs as Project XML writes them; the first three parts are little-endian in the file.
enum GUIDText {
    private static let order = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15]

    static func text(_ bytes: [UInt8]) -> String {
        guard bytes.count == 16 else { return "" }
        var out = ""
        for (index, place) in order.enumerated() {
            if [4, 6, 8, 10].contains(index) { out += "-" }
            out += String(bytes[place] >> 4, radix: 16, uppercase: true) + String(bytes[place] & 15, radix: 16, uppercase: true)
        }
        return out
    }

    /// What an assignment with nobody on it has for its resource.
    static let nobody: [UInt8] = [0x78, 0x8B, 0xCB, 0xA0, 0x8C, 0x2A, 0x6D, 0x43, 0, 0, 0, 0, 0, 0, 0, 0xFF]

    /// What the resource with no name has, and the list of lists.
    static let top: [UInt8] = [0x7E] + nobody.dropFirst()

    /// The GUID a row had, or a new one.
    static func own(_ text: String?) -> [UInt8] {
        if let own = text.flatMap(bytes), own.contains(where: { $0 != 0 }) { return own }
        return withUnsafeBytes(of: UUID().uuid) { Array($0) }
    }

    static func bytes(_ text: String) -> [UInt8]? {
        let digits = text.compactMap { $0.hexDigitValue }
        guard digits.count == 32 else { return nil }
        var out = [UInt8](repeating: 0, count: 16)
        for (index, place) in order.enumerated() { out[place] = UInt8(digits[index * 2] << 4 | digits[index * 2 + 1]) }
        return out
    }
}
