// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine

/// What a row stands for. Its number alone doesn't say: links and resources' calendars get new ones.
enum RowKey: Hashable {
    case task(Int), resource(Int), assignment(Int), link(KeptRows.Link)
    /// The assignment of a task that nobody is assigned to.
    case unassigned(Int)
    case calendar(Int)
    /// A resource's own calendar.
    case calendarOf(Int)
    /// A value of a lookup list, by the number the file gives it.
    case value(Int)
}

/// The rows of a file being saved over that the plan still has. What the plan doesn't say about
/// them, or hasn't changed, stays as the file has it (docs/MPP.md, 5). What the views remember of
/// them stays too.
struct KeptRows {
    struct Link: Hashable { var from: Int, to: Int }

    private(set) var tasks: [Int: RecordTable.Row] = [:], resources: [Int: RecordTable.Row] = [:]
    private(set) var assignments: [Int: RecordTable.Row] = [:], links: [Link: RecordTable.Row] = [:]
    private(set) var baseCalendars: [Int: RecordTable.Row] = [:]
    /// The calendars of resources, by resource; 0 is nobody.
    private(set) var ownCalendars: [Int: RecordTable.Row] = [:]
    /// The assignments with nobody on them, by task.
    private(set) var unassigned: [Int: RecordTable.Row] = [:]
    /// Other assignments of tasks and resources the plan has, such as a budget for the whole project.
    private(set) var otherAssignments: [RecordTable.Row] = []
    /// The values of its lookup lists.
    private(set) var values: [Int: RecordTable.Row] = [:]
    /// The row at the top of every list, and its number.
    private(set) var top: (uid: Int, row: RecordTable.Row)?
    /// A resource the plan's program left out when it read the file, so nobody can have taken it out of the plan.
    struct LeftOut {
        var row: RecordTable.Row, calendar: RecordTable.Row?
        /// Its own number, or another if the plan has given that to a new resource.
        var uid: Int
    }

    /// A line of a sheet that isn't one of the plan's: an empty one, or a resource that was left out.
    enum Extra {
        case blank(RecordTable.BlankLine), leftOut(LeftOut)
    }

    /// The extra lines right above a row. Of some empty ones the file has nothing but a gap in the ID numbers.
    struct Gap {
        var count = 0
        /// The others, by their place among them, from 1.
        var lines: [(place: Int, line: Extra)] = []
    }

    /// Those above each task and resource, and under nil those after the last.
    private(set) var aboveTasks: [Int?: Gap] = [:], aboveResources: [Int?: Gap] = [:]
    /// The unique numbers in the file of those that have one.
    private(set) var extraTasks: Set<Int> = [], extraResources: Set<Int> = []
    private(set) var leftOut: [LeftOut] = []

    init() {}

    /// `known` are the resources the plan's program read from the file.
    init(_ file: MPPFile, _ project: Project, known: Set<Int>? = nil) {
        // Numbers are used again in other plans, so a row is the same one only if its GUID or its name is too. Saving under a new name gives every row a new GUID.
        func rows(_ table: RecordTable, uid field: Int, guid: Int, name: Int, _ plan: [Int: (guid: String?, name: String)]) -> [Int: RecordTable.Row] {
            var out: [Int: RecordTable.Row] = [:]
            // Shorter ones are blank lines, and places Project keeps at the front.
            for short in table.rows where short.fixed.0.count >= table.map.rowLengths.0 {
                guard let uid = short.int(field), out[uid] == nil else { continue }
                let row = table.row(short, uid: uid)
                if let own = plan[uid], row.text(name) ?? "" == own.name || (row.guid(guid) != nil && row.guid(guid) == own.guid.flatMap(GUIDText.bytes)) { out[uid] = row }
                // The project itself, and the resource that stands for nobody.
                if uid == 0 { out[uid] = row }
            }
            return out
        }
        tasks = rows(file.tasks, uid: TaskField.uid, guid: TaskField.guid, name: TaskField.name,
                     Dictionary(project.tasks.map { ($0.uid, ($0.passThrough.value("GUID"), $0.name)) }, uniquingKeysWith: { first, _ in first }))
        resources = rows(file.resources, uid: ResourceField.uid, guid: ResourceField.guid, name: ResourceField.name,
                         Dictionary(project.resources.map { ($0.uid, ($0.passThrough.value("GUID"), $0.name)) }, uniquingKeysWith: { first, _ in first }))
        isSamePlan = tasks.keys.contains { $0 > 0 } || project.tasks.isEmpty && !file.tasks.rows.contains { $0.int(TaskField.uid) ?? 0 > 0 && $0.isWhole }
        let calendars = file.calendars
        if let known, isSamePlan { leftOut = KeptRows.leftOut(file.resources, calendars, file.assignments, known: known.union(resources.keys), used: Set(project.resources.map(\.uid))) }
        aboveTasks = KeptRows.gaps(file.tasks, .tasks, id: TaskField.id, above: tasks, used: Set(project.tasks.map(\.uid)))
        aboveResources = KeptRows.gaps(file.resources, .resources, id: ResourceField.id, above: resources, used: Set(project.resources.map(\.uid)), leftOut)
        func numbers(_ gaps: [Int?: Gap]) -> Set<Int> {
            Set(gaps.values.flatMap(\.lines).compactMap { _, line in
                switch line {
                // Under a number of the file's that is a new row's now, the views remember another.
                case let .blank(blank): return blank.hasOwnNumber ? blank.uid : nil
                case let .leftOut(own): return own.row.int(ResourceField.uid) == own.uid ? own.uid : nil
                }
            })
        }
        extraTasks = numbers(aboveTasks)
        extraResources = numbers(aboveResources)

        baseCalendars = rows(calendars, uid: CalendarField.uid, guid: CalendarField.guid, name: CalendarField.name,
                             Dictionary(project.calendars.filter(\.isBaseCalendar).map { ($0.uid, (nil, $0.name)) }, uniquingKeysWith: { first, _ in first }))
            .filter { $0.value.int(CalendarField.base) ?? 0 <= 0 }
        for short in calendars.rows where short.int(CalendarField.base) ?? 0 > 0 {
            guard let uid = short.int(CalendarField.uid), let owner = short.int(CalendarField.resource), resources[owner] != nil, ownCalendars[owner] == nil else { continue }
            ownCalendars[owner] = calendars.row(short, uid: uid)
        }

        let table = file.assignments, planned = Dictionary(project.assignments.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        for short in table.rows where short.fixed.0.count >= table.map.rowLengths.0 {
            guard let uid = short.int(AssignmentField.uid), let task = short.int(AssignmentField.task), tasks[task] != nil else { continue }
            let resource = short.int(AssignmentField.resource) ?? 0, row = table.row(short, uid: uid)
            if resource <= 0 {
                if unassigned[task] == nil { unassigned[task] = row }
            } else if let own = planned[uid], own.taskUID == task, own.resourceUID == resource, resources[resource] != nil {
                assignments[uid] = row
            } else if planned[uid] == nil, resources[resource] != nil {
                otherAssignments.append(row)
            }
        }
        for row in file.links.rows {
            guard let from = row.int(LinkField.from), let to = row.int(LinkField.to), tasks[from] != nil, tasks[to] != nil else { continue }
            links[Link(from: from, to: to)] = row
        }

        let codes = file.outlineCodes
        for short in codes.rows {
            guard let uid = short.int(OutlineCodeField.uid), values[uid] == nil else { continue }
            let row = codes.row(short, uid: uid)
            if top == nil, row.guid(OutlineCodeField.list) == GUIDText.top { top = (uid, row) } else { values[uid] = row }
        }
    }

    /// The number of each value of a lookup list.
    var numbers: [OutlineCodeWriter.Entry: Int] {
        Dictionary(values.compactMap { uid, row in
            guard let list = row.guid(OutlineCodeField.list), let guid = row.guid(OutlineCodeField.guid) else { return nil }
            return (OutlineCodeWriter.Entry(list: list, guid: guid), uid)
        }, uniquingKeysWith: min)
    }

    /// What a row has where one of a list's values was chosen for a field, by the field and by what it would have if the value had been typed in.
    func choices(_ lists: [Int: [UInt8]]) -> [Int: [[UInt8]: [UInt8]]] {
        guard !values.isEmpty, !lists.isEmpty else { return [:] }
        var out: [[UInt8]: [[UInt8]: [UInt8]]] = [:]
        for (uid, row) in values.sorted(by: { $0.key < $1.key }) {
            guard let list = row.guid(OutlineCodeField.list), let guid = row.guid(OutlineCodeField.guid), let value = row.own[OutlineCodeField.name]?.array else { continue }
            if out[list]?[value] == nil { out[list, default: [:]][value] = OutlineCodeWriter.choice(uid, guid) }
        }
        return lists.compactMapValues { out[$0] }
    }

    subscript(_ key: RowKey) -> RecordTable.Row? {
        switch key {
        case let .task(uid): return tasks[uid]
        case let .resource(uid): return resources[uid]
        case let .assignment(uid): return assignments[uid]
        case let .link(link): return links[link]
        case let .unassigned(task): return unassigned[task]
        case let .calendar(uid): return baseCalendars[uid]
        case let .calendarOf(resource): return ownCalendars[resource]
        case let .value(uid): return values[uid]
        }
    }

    /// Whether the plan is still the one that is in the file: it has some of its tasks, or neither has any.
    private(set) var isSamePlan = false

    /// A line of the sheet of tasks or of resources: a row, by its place in the plan, or one the plan knows nothing of.
    struct Line {
        enum Content { case row(Int), extra(Extra) }
        var content: Content, id: Int, position: Double
    }

    /// The lines of a sheet, with the extra ones back above the rows they were above. They count in the ID numbers.
    ///
    /// Beside its ID each line has a number that puts it in order. The file's own stay as long as
    /// they do, and new rows come in between; else all are numbered again, as in a new file.
    func lines(of uids: [Int], _ table: PlanTable) -> [Line] {
        let isTasks = table == .tasks, kept = isTasks ? tasks : resources, above = isTasks ? aboveTasks : aboveResources
        let idField = isTasks ? TaskField.id : ResourceField.id, positionField = isTasks ? TaskField.position : ResourceField.position
        var out: [Line] = [], known: [(id: Int, position: Double)?] = [], id = 0
        func add(_ gap: Gap?) {
            guard let gap else { return }
            for (place, line) in gap.lines {
                out.append(Line(content: .extra(line), id: id + place, position: Double(id + place + 1)))
                switch line {
                case let .blank(blank): known.append((blank.id, blank.position))
                case let .leftOut(own): known.append(KeptRows.place(of: own.row, idField, positionField))
                }
            }
            id += gap.count
        }
        let end = uids.lastIndex { kept[$0] != nil }
        for (index, uid) in uids.enumerated() {
            add(above[uid])
            // The first is the project, or the resource that stands for nobody.
            if index > 0 { id += 1 }
            out.append(Line(content: .row(index), id: id, position: Double(id + 1)))
            known.append(kept[uid].flatMap { KeptRows.place(of: $0, idField, positionField) })
            // New rows come after the file's last line.
            if index == end { add(above[nil]) }
        }
        let own = known.compactMap { $0 }
        guard !own.isEmpty, zip(own, own.dropFirst()).allSatisfy({ $0.id < $1.id }) else { return out }
        guard own.count < out.count else {
            for (index, own) in own.enumerated() { out[index].position = own.position }
            return out
        }
        // Rows were put in.
        guard own[0].position.isFinite, own.allSatisfy({ abs($0.position) < 1e9 }), zip(own, own.dropFirst()).allSatisfy({ $1.position - $0.position > 1e-6 }) else { return out }
        var places = known.map { $0?.position }, from = 0
        while let first = places[from...].firstIndex(where: { $0 == nil }) {
            let end = places[first...].firstIndex { $0 != nil } ?? places.count
            let before = first > 0 ? places[first - 1] ?? 0 : (places[end] ?? 1) - 1, after = end < places.count ? places[end] ?? 0 : before + Double(end - first + 1)
            for index in first..<end { places[index] = before + (after - before) * Double(index - first + 1) / Double(end - first + 1) }
            from = end
        }
        for index in out.indices { out[index].position = places[index] ?? 0 }
        return out
    }

    private static func place(of row: RecordTable.Row, _ id: Int, _ position: Int) -> (id: Int, position: Double)? {
        guard let id = row.int(id), let position = row.double(position) else { return nil }
        return (id, position)
    }

    /// The resources of a file that aren't among those `known` to have been read from it. One that somebody works with isn't left out by itself.
    private static func leftOut(_ resources: RecordTable, _ calendars: RecordTable, _ assignments: RecordTable, known: Set<Int>, used: Set<Int>) -> [LeftOut] {
        var out: [LeftOut] = [], highest = KeptRows.highest(resources, .resources, used)
        for short in resources.rows where short.isWhole {
            guard let uid = short.int(ResourceField.uid), uid > 0, !known.contains(uid), !out.contains(where: { $0.row.int(ResourceField.uid) == uid }),
                  !assignments.rows.contains(where: { $0.int(AssignmentField.resource) == uid }) else { continue }
            var own = LeftOut(row: resources.row(short, uid: uid), calendar: nil, uid: uid)
            if used.contains(uid) {
                highest += 1
                own.uid = highest
            }
            own.calendar = calendars.rows.first { $0.int(CalendarField.base) ?? 0 > 0 && $0.int(CalendarField.resource) == uid }.flatMap { row in
                row.int(CalendarField.uid).map { calendars.row(row, uid: $0) }
            }
            out.append(own)
        }
        return out
    }

    /// The highest unique number in a table or in the plan.
    private static func highest(_ table: RecordTable, _ kind: PlanTable, _ used: Set<Int>) -> Int {
        max(used.max() ?? 0, table.blankLines.map(\.uid).max() ?? 0, table.rows.compactMap { $0.int(kind.uid) }.max() ?? 0)
    }

    /// The extra lines above each row that stays; those above one that is gone go to the next.
    private static func gaps(_ table: RecordTable, _ kind: PlanTable, id: Int, above kept: [Int: RecordTable.Row], used: Set<Int>, _ leftOut: [LeftOut] = []) -> [Int?: Gap] {
        var extras: [Int: Extra] = [:], rows: [(uid: Int, id: Int)] = []
        let used = used.union(leftOut.map(\.uid))
        var highest = highest(table, kind, used)
        for var line in table.blankLines {
            if used.contains(line.uid) {
                highest += 1
                line.uid = highest
            }
            extras[line.id] = .blank(line)
        }
        for own in leftOut { if let place = own.row.int(id) { extras[place] = .leftOut(own) } }
        let others = Set(leftOut.compactMap { $0.row.int(kind.uid) })
        for row in table.rows where row.fixed.0.count >= table.map.rowLengths.0 {
            if let own = row.int(kind.uid), let place = row.int(id), !others.contains(own) { rows.append((own, place)) }
        }
        rows.sort { $0.id < $1.id }
        let isSound = zip(rows, rows.dropFirst()).allSatisfy { $0.id < $1.id }
        var out: [Int?: Gap] = [:], waiting = Gap(), last = 0
        for row in rows {
            // Numbers that jump further than that say nothing about lines.
            if row.id > last + 1, row.id - last <= 1000 {
                for id in (last + 1)..<row.id {
                    // Where one number is used twice, another is missing without being an empty line.
                    guard isSound || extras[id] != nil else { continue }
                    waiting.count += 1
                    if let extra = extras[id] { waiting.lines.append((waiting.count, extra)) }
                }
            }
            last = max(last, row.id)
            if row.uid > 0, kept[row.uid] != nil, waiting.count > 0 {
                out[row.uid] = waiting
                waiting = Gap()
            }
        }
        // Project has no empty lines at the end of a sheet, but a resource can be there.
        for (_, extra) in extras.filter({ $0.key > last }).sorted(by: { $0.key < $1.key }) {
            waiting.count += 1
            waiting.lines.append((waiting.count, extra))
        }
        if let end = waiting.lines.last(where: { if case .leftOut = $0.line { true } else { false } })?.place {
            out[nil] = Gap(count: end, lines: waiting.lines.filter { $0.place <= end })
        }
        return out
    }
}

extension RowRules {
    static let tasks = RowRules(
        places: [TaskField.uid, TaskField.id, TaskField.position],
        // The predecessors and the subtasks that decide its dates, and another such list.
        references: [1251, 1252, 1253],
        // How much of it was done when, and another that goes by its dates.
        derived: [350, 344],
        groups: taskBaselines + otherTaskGroups)

    static let taskProgress: Set = [TaskField.percentComplete, TaskField.actualDuration]

    private static let otherTaskGroups: [Group] = [
        // The text shown instead of a manually scheduled task's date or duration.
        ([TaskField.start, TaskField.manualStart], [1285]), ([TaskField.finish, TaskField.manualFinish], [1286]), ([TaskField.duration, TaskField.manualDuration], [1287]),
        // A manually scheduled task has the dates it was given beside those it was scheduled on, which can be others.
        ([TaskField.manual], [TaskField.start, TaskField.finish, TaskField.duration]),
        // How far it has got.
        (taskProgress, [TaskField.stop, TaskField.resume, TaskField.resumesNoEarlierThan, TaskField.actualWork, TaskField.remainingWork, TaskField.percentWorkComplete]),
        // Whether levelling made what is left of it wait. The mark can be there without any wait.
        ([TaskField.stop, TaskField.resume], [TaskField.isLeveled, TaskField.isRestLeveled]),
        // Once it has started, only the slack at its finish counts.
        ([TaskField.actualStart], [TaskField.startSlack, TaskField.finishSlack]),
        // A recurring task's series and its pattern.
        ([TaskField.recurring], Set([TaskField.series, TaskField.recurrence] + TaskField.isSeries)),
        ([TaskField.hyperlink], [TaskField.hasHyperlink]),
        // An older way to say that its duration is fixed.
        ([TaskField.type], [34]),
        // Whether it was levelled, where it was before that, and in which parts.
        ([TaskField.levelingDelay], [TaskField.isLeveled, TaskField.preleveledStart, TaskField.preleveledFinish, 371]),
    ]

    private static let taskBaselines: [Group] = TaskField.baselines.enumerated().map { number, fields in
        let own: Set = [fields.start, fields.finish, fields.duration, fields.units, fields.work, fields.cost]
        // Its work and its cost over time, its stops and its fixed cost.
        let spread: Set = number == 0 ? [173, 174, 175, 480, 481] : [fields.start + 9, fields.start + 10, fields.start + 8, fields.start + 7]
        // How that is accrued, its deliverable and its budget, and what was typed where a date or a duration should be.
        return (own, own.union(spread).union((1173...1179).map { $0 + 7 * number }).union([1299, 1300, 1301].map { $0 + 3 * number }))
    }

    static let resources = RowRules(
        places: [ResourceField.uid, ResourceField.id, ResourceField.position],
        groups: resourceBaselines + resourceRates + [([ResourceField.hyperlink], [ResourceField.hasHyperlink])])

    private static let resourceRates: [Group] = [
        (ownRates, ownRates),
        // Another kind of resource has none of these.
        ([ResourceField.isWork, ResourceField.isCost], ownRates.union([1, 2, 3, 4].map { ResourceField.rateTables + $0 }).union([ResourceField.availability, ResourceField.maxUnits])),
    ]

    private static let resourceBaselines: [Group] = ResourceField.baselines.enumerated().map { number, fields in
        let own: Set = [fields.work, fields.cost]
        // Its work and its cost over time, and its budget.
        return (own, own.union(number == 0 ? [68, 69] : [fields.work + 8, fields.work + 9]).union((756...759).map { $0 + 4 * number }))
    }

    /// A resource's rates and rate table A, which has them as well in some files.
    private static let ownRates: Set = [ResourceField.standardRate, ResourceField.overtimeRate, ResourceField.costPerUse, ResourceField.standardRateFormat, ResourceField.overtimeRateFormat, ResourceField.rateTables]

    static let assignments = RowRules(
        places: [AssignmentField.uid],
        derived: [144],
        groups: assignmentBaselines + [
            (spread, spread.union(amounts)),
            // So much by the day or the week, or all told.
            ([AssignmentField.units], [AssignmentField.rateScale]),
            link,
        ])

    /// Those of a cost resource. Project leaves money at the time its task took when it was assigned, whatever becomes of the task,
    /// and a plan gives it the time its task takes now: all that goes by it is the one or the other.
    static let money = RowRules(places: assignments.places, derived: assignments.derived, groups: assignmentBaselines + [(spending, spending), link])

    private static let spending = timing.union([
        AssignmentField.cost, AssignmentField.actualCost, AssignmentField.remainingCost, AssignmentField.spending, AssignmentField.isTimedCost, AssignmentField.hasAmount,
        AssignmentField.isStarted, AssignmentField.isFinished, AssignmentField.marks,
    ])

    private static let link: Group = ([AssignmentField.hyperlink], [AssignmentField.hasHyperlink])

    private static let assignmentBaselines: [Group] = AssignmentField.baselines.enumerated().map { number, fields in
        let own: Set = [fields.start, fields.finish, fields.work, fields.cost]
        return (own, own.union(number == 0 ? [52, 53] : [fields.work + 2, fields.work + 3]).union((673...676).map { $0 + 4 * number }))
    }

    /// How its work and its overtime are spread, and when it was first worked on.
    static let spread: Set = [AssignmentField.remainingSpread, AssignmentField.actualSpread, AssignmentField.actualOvertimeSpread, AssignmentField.workingWindows]
    /// How much work that is, and how far it has got.
    private static let amounts: Set = [AssignmentField.work, AssignmentField.regularWork, AssignmentField.actualWork, AssignmentField.remainingWork, AssignmentField.stop, AssignmentField.resume]
    /// All that says when somebody works on a task.
    static let timing = spread.union(amounts).union([AssignmentField.start, AssignmentField.finish, AssignmentField.delay, AssignmentField.levelingDelay, AssignmentField.units])

    static let links = RowRules(places: [LinkField.uid])
    static let calendars = RowRules(places: [CalendarField.uid])
    static let values = RowRules(places: [OutlineCodeField.uid])
}

/// Gives every row of a table a GUID that no other has: its own in the file being saved
/// over, else the plan's, else a new one.
struct RowGUIDs {
    private let field: Int
    private var used: Set<[UInt8]>

    init(_ field: Int, kept: some Sequence<RecordTable.Row>) {
        self.field = field
        used = Set(kept.compactMap { $0.guid(field) })
    }

    mutating func next(_ kept: RecordTable.Row?, _ text: String?) -> [UInt8] {
        if let own = kept?.guid(field) { return own }
        let guid = GUIDText.own(text)
        return used.insert(guid).inserted ? guid : next(nil, nil)
    }
}
