// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PlanEngine
import ResultFiles
import XCTest
@testable import PlanEngineMPP

/// A plan written over a file that is already there: what the file has of its own stays
/// (docs/MPP.md, 5).
final class SavingOverTests: XCTestCase {
    private func moment(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 3) -> WallTime {
        WallTime(year: 2026, month: month, day: day, hour: hour, minute: minute)
    }

    /// A phase of three tasks, two people on the first two, and a task by itself.
    private func plan() -> Project {
        var project = Project(name: "Brochure", startDate: moment(2, 8))
        for (uid, name, level, days) in [(1, "Phase", 1, 0), (2, "Draft", 2, 2), (3, "Check", 2, 3), (4, "Print", 2, 1), (5, "Post", 1, 1)] {
            project.tasks.append(PlanTask(uid: uid, name: name, outlineLevel: level, duration: PlanDuration(minutes: days * 480)))
        }
        project.tasks[2].predecessors = [Dependency(predecessorUID: 2)]
        project.tasks[4].predecessors = [Dependency(predecessorUID: 3)]
        project.resources = [Resource(uid: 1, name: "Ann"), Resource(uid: 2, name: "Ben")]
        project.assignments = [Assignment(uid: 1, taskUID: 2, resourceUID: 1, units: 1, work: 960), Assignment(uid: 2, taskUID: 3, resourceUID: 2, units: 1, work: 1440)]
        project.reschedule()
        return project
    }

    private func over(_ file: MadeUpFile, _ project: Project, details: MPPDetails = MPPDetails()) throws -> Data {
        try MPPWriter.data(project, details: details, over: file.data, template: RoundTripTests.blank)
    }

    /// Days as the file counts them, and tenths of a minute.
    private func day(_ time: WallTime) -> Int { time.dayIndex - MPPDate.epoch }
    private let tenths = 14_400

    // MARK: What stays as it is

    func testEverythingElseInTheFileStays() throws {
        var file = try MadeUpFile(plan())
        let own = MadeUpFile.settings([MadeUpFile.kind(0x0B40, scroll: day(moment(3, 0)) * tenths + 77), (0x2240_0099, [7, 7, 7]), (0x2240_000C, MadeUpFile.entries([2, 4], 44))])
        file.setViews([1: [6: own, 20: [1]]], sheets: [1: MadeUpFile.settings([(0x2640_0018, .text("Own view"))])])
        let before = file.container, after = try CompoundFile([UInt8](over(file, plan())))
        for table in MadeUpFile.tables { for name in ["FixedMeta", "FixedData", "VarMeta", "Var2Data"] { XCTAssertEqual(after.stream(MPPFile.views, table, name), before.stream(MPPFile.views, table, name), "\(table) \(name)") } }
        for table in [ViewStorage.viewName, ViewStorage.sheetName] { for name in ["VarMeta", "Var2Data"] { XCTAssertEqual(after.stream(MPPFile.views, table, name), before.stream(MPPFile.views, table, name), "\(table) \(name)") } }
        XCTAssertEqual(after.stream(MPPFile.views, "Props"), before.stream(MPPFile.views, "Props"))
        XCTAssertEqual(after.stream("MsoDataStore", "Item"), [1, 2, 3])
    }

    /// The plan comes back as from a new file, whichever version laid out the one it was written over.
    func testThePlanIsTheSameAsInANewFile() throws {
        let files = try FileManager.default.contentsOfDirectory(at: ResultFiles.root.appendingPathComponent("project"), includingPropertiesForKeys: nil).filter { $0.pathExtension == "xml" }.sorted { $0.path < $1.path }
        for (index, url) in files.enumerated() where index % 12 == 0 {
            let project = try MSPDIReader.read(contentsOf: url).project
            let new = try Flat(MSPDIWriter.data(renumbered(RoundTripTests.roundTrip(project).project)))
            for isOlder in [false, true] {
                let file = try MadeUpFile(plan(), isOlder: isOlder)
                let after = try MPPReader.read(over(file, project)).project
                let differences = try Flat(MSPDIWriter.data(renumbered(after))).differences(from: new)
                XCTAssertTrue(differences.isEmpty, "\(url.lastPathComponent), older \(isOlder): \(differences.prefix(5))")
            }
        }
    }

    /// The calendar of a resource that stays keeps the number the file has for it, and the others get what is free. Here they are numbered alike.
    private func renumbered(_ project: Project) -> Project {
        var out = project
        for (index, resource) in project.resources.enumerated() {
            guard let place = project.calendars.firstIndex(where: { $0.uid == resource.calendarUID && !$0.isBaseCalendar }) else { continue }
            out.resources[index].calendarUID = 100_000 + resource.uid
            out.calendars[place].uid = 100_000 + resource.uid
        }
        out.calendars.sort { $0.uid < $1.uid }
        return out
    }

    // MARK: What the views remember of rows

    func testLooksOfRowsThatAreGoneGoWithThem() throws {
        var file = try MadeUpFile(plan())
        let assignment = 0x10_0000
        file.setViews([
            1: [6: MadeUpFile.settings([MadeUpFile.kind(0x0B40), (0x2240_000C, MadeUpFile.entries([0, 2, 3, 4], 44)), (0x2240_000D, MadeUpFile.entries([3], 71)), (0x2240_0031, MadeUpFile.entries([3, 5], 44))])],
            2: [6: MadeUpFile.settings([MadeUpFile.kind(0x0B40), (0x2240_000C, MadeUpFile.entries([2, assignment | 1, assignment | 2], 44))])],
            // People, one of whom has the number of the task that goes.
            3: [6: MadeUpFile.settings([MadeUpFile.kind(0x0C40), (0x2240_000C, MadeUpFile.entries([1, 2, 3], 44))])],
        ])
        var project = plan()
        project.resources.append(Resource(uid: 3, name: "New"))
        project.deleteTasks([3])
        let data = try over(file, project)
        let gantt = try MadeUpFile.settings(of: 1, in: data), usage = try MadeUpFile.settings(of: 2, in: data), people = try MadeUpFile.settings(of: 3, in: data)
        XCTAssertEqual(gantt[0x2240_000C]?.array, MadeUpFile.entries([0, 2, 4], 44))
        // Project has no list without entries either.
        XCTAssertNil(gantt[0x2240_000D])
        XCTAssertEqual(gantt[0x2240_0031]?.array, MadeUpFile.entries([5], 44))
        XCTAssertEqual(usage[0x2240_000C]?.array, MadeUpFile.entries([2, assignment | 1], 44))
        XCTAssertEqual(people[0x2240_000C]?.array, MadeUpFile.entries([1, 2], 44))
    }

    func testTheNetworkDiagramAndTheCalendarKeepTheirPlaces() throws {
        var file = try MadeUpFile(plan())
        func box(_ row: Int, _ rank: Int) -> [UInt8] { .joined(.le32(row), .le32(row * 100), .le32(row * 10), .le32(rank), .le32(0xFFFF_FFFF)) }
        file.setViews([
            1: [6: MadeUpFile.settings([MadeUpFile.kind(0x0B40), (0x2240_001B, .joined(box(1, 2), box(2, 0), box(3, 1), box(4, 4), box(5, 3)))])],
            2: [6: MadeUpFile.settings([MadeUpFile.kind(0x0B40), (0x2240_0010, .joined(.le32(0), .le32(2), .le32(3), .le32(5))), (0x2240_000F, (0..<24).map { UInt8($0) })])],
        ])
        var project = plan()
        project.deleteTasks([3])
        let data = try over(file, project)
        XCTAssertEqual(try MadeUpFile.settings(of: 1, in: data)[0x2240_001B]?.array, .joined(box(1, 1), box(2, 0), box(4, 3), box(5, 2)))
        let calendar = try MadeUpFile.settings(of: 2, in: data)
        XCTAssertEqual(calendar[0x2240_0010]?.array, .joined(.le32(0), .le32(2), .le32(5)))
        XCTAssertEqual(calendar[0x2240_000F]?.array, (Array(0..<12) + Array(18..<24)).map { UInt8($0) })
    }

    // MARK: The Timeline

    /// One with a bar and a callout, the pattern for new ones, a task of an inserted project, and one that isn't on it now.
    private func timeline(isMain: Bool, _ guids: [Int: String], bars: [Int], callouts: [Int] = [], hidden: [Int] = []) -> String {
        func item(_ tag: String, _ uid: Int, _ on: Int, _ more: String = "") -> String { "<\(tag) id=\"{\(guids[uid] ?? "")}\" uid=\"\(uid)\" onTL=\"\(on)\"\(more) barid=\"0\"/>" }
        let pattern = "id=\"{00000000-0000-0000-0000-000000000000}\" uid=\"4294967295\" onTL=\"0\"", inserted = "id=\"{12345678-0000-0000-0000-000000000000}\" uid=\"3\" uidSrc=\"5\" onTL=\"1\""
        let callout = "<ft \(pattern) fmt=\"1\"/>" + callouts.map { item("ft", $0, 1, " y=\"40\"") }.joined()
        let places = "<m \(pattern) clr=\"FF0000\"/><m \(inserted)/>" + bars.map { item("m", $0, 1, " clr=\"00FF0\($0)\"") }.joined() + hidden.map { item("m", $0, 0) }.joined()
        let tasks = "<t \(pattern)/><t \(inserted)/>" + bars.map { item("t", $0, 1) }.joined() + callouts.map { item("t", $0, 0) }.joined() + hidden.map { item("t", $0, 0) }.joined()
        return "<TLViewData\(isMain ? " dfltTLView=\"1\"" : "")><fltSet>\(callout)</fltSet><fmtSet><fmt id=\"0\" clr=\"FF456287\"/></fmtSet><mlSet>\(places)</mlSet><tskSet>\(tasks)</tskSet></TLViewData>"
    }

    private func guids(_ data: Data) throws -> [Int: String] { try MadeUpFile.rows(data, .tasks).compactMapValues { $0.guid(TaskField.guid).map(GUIDText.text) } }

    func testTheTimelineKeepsWhatWasDoneToItsTasks() throws {
        for isOlder in [false, true] {
            var file = try MadeUpFile(plan(), isOlder: isOlder)
            let own = try guids(file.data), main = timeline(isMain: !isOlder, own, bars: [2, 3], callouts: [4], hidden: [5]), other = timeline(isMain: false, own, bars: [3, 4])
            // Project 2010 has a timeline only among the view's settings, and doesn't call any its main one.
            func view(_ text: String) -> [Int: [UInt8]] {
                let settings = MadeUpFile.settings([MadeUpFile.kind(0x0B40), (0x2240_002F, .text(text))])
                return isOlder ? [6: settings] : [6: settings, 47: .text(text)]
            }
            file.setViews(isOlder ? [3: view(main)] : [3: view(other), 7: view(main)])
            let read = try MPPReader.read(file.data)
            XCTAssertEqual(read.details.timelineTasks, isOlder ? [2, 3, 4] : [2, 3, 4])

            // Untouched, it stays as it is.
            let isMain = isOlder ? 3 : 7
            func texts(_ data: Data, _ uid: Int) throws -> [String] {
                let setting = try MadeUpFile.settings(of: uid, in: data)[0x2240_002F]?.text() ?? "", value = try MadeUpFile.timeline(of: uid, in: data)
                XCTAssertEqual(value, isOlder ? "" : setting)
                return [setting]
            }
            var data = try over(file, plan(), details: read.details)
            XCTAssertEqual(try texts(data, isMain), [main])
            if !isOlder { XCTAssertEqual(try texts(data, 3), [other]) }

            // Task 3 is deleted, Task 4 taken off, and a new one put on.
            var project = plan(), details = read.details
            project.deleteTasks([3])
            let new = project.addTask(name: "Fold", after: 2, duration: PlanDuration(minutes: 480))
            project.reschedule()
            details.timelineTasks = [2, new]
            data = try over(file, project, details: details)
            let all = try guids(data)
            XCTAssertEqual(all[2], own[2])
            var wanted = timeline(isMain: !isOlder, own, bars: [2], hidden: [5])
            let added = "id=\"{\(all[new] ?? "")}\" uid=\"\(new)\" onTL=\"1\" barid=\"0\"/>"
            wanted = wanted.replacingOccurrences(of: "</mlSet>", with: "<m \(added)</mlSet>").replacingOccurrences(of: "</tskSet>", with: "<t \(added)</tskSet>")
            XCTAssertEqual(try texts(data, isMain), [wanted])
            if !isOlder { XCTAssertEqual(try texts(data, 3), [timeline(isMain: false, own, bars: [])]) }
            XCTAssertEqual(try MPPReader.read(data).details.timelineTasks, [2, new])
        }
    }

    func testAFileWithoutATimelineGetsNone() throws {
        var file = try MadeUpFile(plan())
        file.setViews([1: [6: MadeUpFile.settings([MadeUpFile.kind(0x0B40)])]])
        var details = try MPPReader.read(file.data).details
        XCTAssertFalse(details.hasTimeline)
        details.timelineTasks = [2]
        let read = try MPPReader.read(over(file, plan(), details: details)).details
        XCTAssertEqual(read.timelineTasks, [])
        XCTAssertFalse(read.hasTimeline)
        file.setViews([1: [47: .text(timeline(isMain: true, [:], bars: []))]])
        XCTAssertTrue(try MPPReader.read(file.data).details.hasTimeline)
    }

    // MARK: Where charts open, and how sheets were left

    func testAChartOpensWhereThePlanIs() throws {
        func opened(_ scroll: Int, _ project: Project, isCalendar: Bool = false) throws -> Int {
            var file = try MadeUpFile(plan())
            file.setViews([1: [6: MadeUpFile.settings([MadeUpFile.kind(0x0B40, scroll: scroll)] + (isCalendar ? [(0x2240_0010, .le32(2)), (0x2240_000F, .zeros(6))] : []))]])
            return try MadeUpFile.settings(of: 1, in: over(file, project))[0x2240_0007]?.u32(31) ?? -1
        }
        var later = plan()
        later.startDate = moment(5, 8, month: 10)
        later.reschedule()
        // A plan of a week: Project opens it where it was left, a while before or in the middle of it.
        for scroll in [day(moment(4, 0)) * tenths + 5, (day(moment(2, 0)) - 60) * tenths] { XCTAssertEqual(try opened(scroll, plan()), scroll) }
        // Moved to October, it would open at a page without any bars.
        XCTAssertEqual(try opened(day(moment(4, 0)) * tenths + 5, later), day(moment(2, 0, month: 10)) * tenths)
        XCTAssertEqual(try opened((day(moment(2, 0)) - 61) * tenths, plan()), (day(moment(2, 0)) - 3) * tenths)
        // Never shown yet.
        XCTAssertEqual(try opened(0, later), 0)
        // The Calendar's weeks start on Sundays: 1 March and 4 October.
        XCTAssertEqual(try opened(day(moment(1, 0)) << 16, plan(), isCalendar: true), day(moment(1, 0)) << 16)
        XCTAssertEqual(try opened(day(moment(1, 0)) << 16, later, isCalendar: true), day(moment(4, 0, month: 10)) << 16)
    }

    func testASheetIsDrawnAgainAndKeepsItsPlace() throws {
        let start = day(moment(2, 0)) * tenths, path = [UInt8].text("C:\\Plans\\Brochure.mpp!Gantt Chart")
        func sheet(first: Int, isResources: Bool = false) -> [UInt8] {
            MadeUpFile.settings([(0x2640_0017, .le32((isResources ? 0x0C40 : 0x0B40) << 16 | 14)), (0x2640_0024, .le32(2)), (0x2640_002A, .le32(start - tenths)), (0x2640_002B, .le32(start + 9 * tenths)),
                                 (0x2640_002D, .le32(start + 100)), (0x2640_0031, path), (0x2640_0035, .le32(2)), (0x2640_0036, .le32(first)), (0x2640_003D, .le32(1))])
        }
        var file = try MadeUpFile(plan())
        file.setViews([:], sheets: [1: sheet(first: 4), 2: sheet(first: 3), 3: sheet(first: 2, isResources: true), 4: sheet(first: 0x10_0002), 5: sheet(first: 0xFA40_0001), 6: sheet(first: 0)])
        var project = plan()
        project.deleteTasks([3])
        project.startDate = moment(5, 8, month: 10)
        project.reschedule()
        let data = try over(file, project), move = (day(moment(2, 0, month: 10)) - day(moment(2, 0))) * tenths
        for uid in 1...6 {
            let state = try MadeUpFile.settings(of: uid, in: data, ViewStorage.sheetName)
            // What it drew last is Project's to work out again.
            for key in [0x2640_0024, 0x2640_0035, 0x2640_003D] { XCTAssertNil(state[key], "sheet \(uid)") }
            // Its first row if the plan still has it, else the plan's first.
            XCTAssertEqual(state[0x2640_0036]?.u32(0), [4, 1, 2, 1, 1, 0][uid - 1], "sheet \(uid)")
            // The chart beside it moves as one.
            XCTAssertEqual([0x2640_002A, 0x2640_002B, 0x2640_002D].map { state[$0]?.u32(0) }, [start - tenths + move, start + 9 * tenths + move, start + 100 + move].map { $0 / tenths * tenths + ($0 - move) % tenths })
            XCTAssertEqual(state[0x2640_0031]?.array, path)
        }
    }

    /// A new file is no place for what the blank plan's rows looked like, or for where it was on somebody's disk.
    func testANewFileHasNothingOfTheBlankPlansRows() throws {
        var blank = try MadeUpFile(plan())
        let path = "C:\\Users\\Someone\\Plans\\Blank.mpp"
        blank.setViews([1: [6: MadeUpFile.settings([MadeUpFile.kind(0x0B40, scroll: day(moment(4, 0)) * tenths), (0x2240_000C, MadeUpFile.entries([1, 2, 5], 44)), (0x2240_0099, [1])])]],
                       sheets: [1: MadeUpFile.settings([(0x2640_0031, .text(path + "!Gantt Chart")), (0x2640_0035, .joined(.le32(1), .le32(2), .le32(9))),
                                                        (0x2640_003D, .joined(.le32(2), .le32(0), .le32(42), .le32(84), .le32(30)))])])
        var project = Project(name: "Other", startDate: moment(5, 8, month: 10))
        project.tasks = [PlanTask(uid: 5, name: "One"), PlanTask(uid: 2, name: "Two"), PlanTask(uid: 9, name: "Three")]
        project.reschedule()
        let data = try MPPWriter.data(project, template: blank.data)
        let view = try MadeUpFile.settings(of: 1, in: data), sheet = try MadeUpFile.settings(of: 1, in: data, ViewStorage.sheetName)
        XCTAssertNil(view[0x2240_000C])
        XCTAssertEqual(view[0x2240_0099]?.array, [1])
        XCTAssertEqual(view[0x2240_0007]?.u32(31), day(moment(2, 0, month: 10)) * tenths)
        let text = sheet[0x2640_0031]?.text() ?? ""
        XCTAssertFalse(text.contains("Someone") || text.contains("Blank"))
        XCTAssertTrue(text.hasSuffix(".mpp!Gantt Chart"))
        XCTAssertEqual(text.count, (path + "!Gantt Chart").count)
        // The sheet's rows are the plan's own, each as high as the blank plan has them.
        XCTAssertEqual(sheet[0x2640_0035]?.array, .joined(.le32(5), .le32(2), .le32(9), .le32(9)))
        XCTAssertEqual(sheet[0x2640_003D]?.array, .joined(.le32(3), .le32(0), .le32(30), .le32(60), .le32(90), .le32(30)))
    }

    // MARK: Rows

    func testRowsKeepTheirGUIDsAndWhenTheyWereMade() throws {
        var file = try MadeUpFile(plan())
        // Project can leave out when a task was made.
        try file.setValue(.tasks, 2, TaskField.created, [255, 255, 255, 255])
        try file.setValue(.tasks, 3, TaskField.created, MPPDate.bytes(moment(7, 9)))
        var project = plan()
        project.deleteTasks([4])
        // The number of a deleted task can be given to another one.
        project.tasks.append(PlanTask(uid: 4, name: "Frame", duration: PlanDuration(minutes: 480)))
        project.renameTask(5, to: "Send")
        project.reschedule()
        let old = file.data, new = try over(file, project)
        let tasks = (try MadeUpFile.rows(old, .tasks), try MadeUpFile.rows(new, .tasks))
        for uid in 0...3 { XCTAssertEqual(tasks.1[uid]?.guid(TaskField.guid), tasks.0[uid]?.guid(TaskField.guid), "task \(uid)") }
        // Without a GUID in the plan, another name makes it another task.
        for uid in [4, 5] { XCTAssertNotEqual(tasks.1[uid]?.guid(TaskField.guid), tasks.0[uid]?.guid(TaskField.guid), "task \(uid)") }
        XCTAssertEqual(tasks.1[2]?.guid(TaskField.parentGUID), tasks.0[1]?.guid(TaskField.guid))
        XCTAssertNil(tasks.1[2]?.date(TaskField.created))
        XCTAssertEqual(tasks.1[3]?.date(TaskField.created), moment(7, 9))
        XCTAssertNotNil(tasks.1[4]?.date(TaskField.created))

        let people = (try MadeUpFile.rows(old, .resources), try MadeUpFile.rows(new, .resources))
        for uid in 0...2 { for field in [ResourceField.guid, ResourceField.calendarGUID] { XCTAssertEqual(people.1[uid]?.bytes(field), people.0[uid]?.bytes(field), "resource \(uid)") } }
        let rows = (try MadeUpFile.rows(old, .assignments), try MadeUpFile.rows(new, .assignments))
        func ofTask(_ uid: Int, _ rows: [Int: RecordTable.Row]) -> RecordTable.Row? { rows.values.first { $0.int(AssignmentField.task) == uid } }
        for uid in [1, 2] { XCTAssertEqual(rows.1[uid]?.guid(AssignmentField.guid), rows.0[uid]?.guid(AssignmentField.guid), "assignment \(uid)") }
        // Tasks without assignments have a row with nobody on it, which keeps its number too, unless the task is another one.
        XCTAssertNotEqual(ofTask(4, rows.1)?.guid(AssignmentField.guid), ofTask(4, rows.0)?.guid(AssignmentField.guid))
        let links = (try MPPFile([UInt8](old)).links.rows, try MPPFile([UInt8](new)).links.rows)
        func link(_ from: Int, _ to: Int, _ rows: [RecordTable.Row]) -> [UInt8]? { rows.first { $0.int(LinkField.from) == from && $0.int(LinkField.to) == to }?.guid(LinkField.guid) }
        XCTAssertEqual(link(2, 3, links.1), link(2, 3, links.0))
        let calendars = (try MadeUpFile.rows(old, .calendars), try MadeUpFile.rows(new, .calendars))
        XCTAssertEqual(calendars.1[1]?.guid(CalendarField.guid), calendars.0[1]?.guid(CalendarField.guid))
        let settings = (try MPPFile([UInt8](old)).settings, try MPPFile([UInt8](new)).settings)
        for key in [ProjectKey.guid, ProjectKey.created] { XCTAssertEqual(settings.1[key]?.array, settings.0[key]?.array) }

        // With its GUID a task stays the same under any name.
        project.tasks[project.taskIndex(uid: 5)!].passThrough.set("GUID", GUIDText.text(tasks.0[5]?.guid(TaskField.guid) ?? []), in: .task)
        XCTAssertEqual(try MadeUpFile.rows(over(file, project), .tasks)[5]?.guid(TaskField.guid), tasks.0[5]?.guid(TaskField.guid))
    }

    func testTheOutlineStaysClosedWhereItWas() throws {
        var file = try MadeUpFile(plan())
        for (uid, field, on) in [(1, TaskField.isClosed, true), (2, TaskField.isShown, false), (3, TaskField.isShown, false), (4, TaskField.isShown, false), (5, TaskField.isClosed, true)] {
            try file.setFlag(.tasks, uid, field, on)
        }
        try file.setFlag(.resources, 2, ResourceField.isClosed, true)
        for uid in [1, 2] { try file.setFlag(.assignments, uid, AssignmentField.isShownByTask, false) }
        try file.setFlag(.assignments, 2, AssignmentField.isShownByResource, false)
        func state(_ project: Project) throws -> (closed: Set<Int>, shown: Set<Int>, byTask: Set<Int>, byResource: Set<Int>, closedPeople: Set<Int>) {
            let data = try over(file, project)
            let tasks = try MadeUpFile.rows(data, .tasks), rows = try MadeUpFile.rows(data, .assignments), people = try MadeUpFile.rows(data, .resources)
            func on(_ rows: [Int: RecordTable.Row], _ field: Int) -> Set<Int> { Set(rows.filter { $0.value.flag(field) == true }.keys) }
            let own = rows.filter { $0.value.int(AssignmentField.resource) ?? 0 > 0 }
            return (on(tasks, TaskField.isClosed), on(tasks, TaskField.isShown), on(own, AssignmentField.isShownByTask), on(own, AssignmentField.isShownByResource), on(people, ResourceField.isClosed))
        }
        var project = plan()
        var now = try state(project)
        // Task 5 has nobody on it, so there is nothing under it to hide.
        XCTAssertEqual(now.closed, [1, 5])
        XCTAssertEqual(now.shown, [0, 1, 5])
        XCTAssertEqual(now.byTask, [])
        XCTAssertEqual(now.byResource, [1])
        XCTAssertEqual(now.closedPeople, [2])
        // A new task in the closed phase, and somebody on the closed task.
        let new = project.addTask(name: "Fold", after: 4)
        let added = try XCTUnwrap(project.assign(resource: 1, to: 5))
        project.reschedule()
        now = try state(project)
        XCTAssertEqual(now.closed, [1, 5])
        XCTAssertFalse(now.shown.contains(new))
        XCTAssertFalse(now.byTask.contains(added))
        XCTAssertTrue(now.byResource.contains(added))
        // Without its tasks a phase is a task like any other.
        project.deleteTasks([2, 3, 4, new])
        now = try state(project)
        XCTAssertEqual(now.closed, [5])
        XCTAssertEqual(now.shown, [0, 1, 5])
        XCTAssertEqual(now.closedPeople, [])
    }

    // MARK: Settings and document properties

    func testSettingsThePlanSaysNothingAboutStay() throws {
        var saved = plan(), details = MPPDetails()
        saved.currencySymbol = "kr"
        saved.passThrough.set("CurrencyCode", "DKK", in: .project)
        saved.tasks[1].baselines[2] = Baseline(start: moment(2, 8), finish: moment(3, 17), duration: PlanDuration(minutes: 960), work: 960, cost: 0)
        details.baselineDates = [2: moment(1, 9)]
        var file = try MadeUpFile(saved, details: details)
        var project = saved
        project.passThrough = []
        func settings(_ project: Project) throws -> PropertyStream { try MPPFile([UInt8](over(file, project))).settings }
        XCTAssertEqual(try settings(project)[ProjectKey.currencyCode]?.text(), "DKK")
        XCTAssertEqual(try settings(project)[ProjectKey.baselineSaved + 2].flatMap { MPPDate.read($0) }, moment(1, 9))
        project.currencySymbol = "€"
        XCTAssertEqual(try settings(project)[ProjectKey.currencyCode]?.text(), "")
        project.tasks[1].baselines = [:]
        XCTAssertNil(try settings(project)[ProjectKey.baselineSaved + 2].flatMap { MPPDate.read($0) })
        // Another plan's baseline wasn't saved when that was.
        var another = saved
        for index in another.tasks.indices { another.tasks[index].name += " 2" }
        XCTAssertNotNil(try settings(another)[ProjectKey.baselineSaved + 2].flatMap { MPPDate.read($0) })
        XCTAssertNotEqual(try settings(another)[ProjectKey.baselineSaved + 2].flatMap { MPPDate.read($0) }, moment(1, 9))
        // One that was there, though the file doesn't say since when, wasn't saved just now.
        file.setSetting(ProjectKey.baselineSaved + 2, MPPDate.bytes(nil))
        XCTAssertNil(try settings(saved)[ProjectKey.baselineSaved + 2].flatMap { MPPDate.read($0) })
        saved.tasks[1].baselines[3] = saved.tasks[1].baselines[2]
        XCTAssertNotNil(try settings(saved)[ProjectKey.baselineSaved + 3].flatMap { MPPDate.read($0) })
    }

    func testTheCalendarOfTheBaselinesStaysWhileThePlanHasIt() throws {
        var project = plan(), other = ProjectCalendar.standard(uid: 7)
        other.name = "Used for baselines"
        project.calendars = [.standard(uid: project.calendarUID), other]
        var file = try MadeUpFile(project)
        file.setSetting(ProjectKey.baselineCalendar, .text("Used for baselines") + [0, 0])
        file.setSetting(ProjectKey.baselineCalendarGUID, Array(1...16))
        var settings = try MPPFile([UInt8](over(file, project))).settings
        XCTAssertEqual(settings[ProjectKey.baselineCalendar]?.text(), "Used for baselines")
        XCTAssertEqual(settings[ProjectKey.baselineCalendarGUID]?.array, Array(1...16))
        project.calendars.removeLast()
        settings = try MPPFile([UInt8](over(file, project))).settings
        XCTAssertNil(settings[ProjectKey.baselineCalendar])
        XCTAssertEqual(settings[ProjectKey.baselineCalendarGUID]?.array, .zeros(16))
    }

    func testDocumentPropertiesStay() throws {
        var file = try MadeUpFile(plan())
        func text(_ value: String) -> [UInt8] { [UInt8].le32s(0x1E, value.utf8.count + 1) + Array(value.utf8) + .zeros(1) }
        let date: [UInt8] = .le32s(0x40, 0x1234_5678, 0x01DD_0000), number: [UInt8] = .le32s(0x03, 12)
        var summary = try XCTUnwrap(PropertySet(file.container.stream("\u{5}SummaryInformation"))), more = try XCTUnwrap(PropertySet(file.container.stream("\u{5}DocumentSummaryInformation")))
        summary.sections[0].values = [(PropertySet.title, text("Old")), (PropertySet.subject, text("Printing")), (PropertySet.author, text("Ann")), (PropertySet.comments, text("Draft")),
                                      (PropertySet.lastAuthor, text("Ben")), (PropertySet.revision, text("7")), (PropertySet.created, date), (PropertySet.saved, date), (PropertySet.thumbnail, [1, 2, 3, 4])]
        more.sections[0].values = [(PropertySet.manager, text("Cat")), (12, [1, 2, 3, 4]), (13, [5, 6, 7, 8])]
        // As Project has them: one of each kind of the user's own, one linked to a cell, and one of those it makes at every save.
        let names = [(2, "Client"), (3, "Copies"), (4, "Approved on"), (5, "Budget cell"), (6, "Cost"), (7, "Gone")]
        let dictionary = names.reduce([UInt8].le32(names.count)) { $0 + .le32s($1.0, $1.1.utf8.count + 1) + Array($1.1.utf8) + .zeros(1) }
        var own = more.sections[0]
        own.values = [(0, dictionary), (1, .le32(2) + .le32(1252)), (2, text("Acme")), (3, number), (4, date), (5, text("500")), (0x100_0005, text("Budget")), (6, text("9")), (0x100_0006, text("Cost")), (7, text("Old"))]
        more.sections.append(own)
        file.container.set(["\u{5}SummaryInformation"], summary.bytes())
        file.container.set(["\u{5}DocumentSummaryInformation"], more.bytes())
        let read = try MPPReader.read(file.data)
        XCTAssertEqual(read.details.customProperties, ["Client": "Acme", "Copies": "12", "Gone": "Old"])

        var project = plan(), details = read.details
        project.title = "New"
        project.passThrough.set("Author", "Dan", in: .project)
        project.passThrough.set("Comments", "", in: .project)
        details.customProperties = ["Client": "Best", "Copies": "12", "Added": "Yes"]
        let container = try CompoundFile([UInt8](over(file, project, details: details)))
        let after = try XCTUnwrap(PropertySet(container.stream("\u{5}SummaryInformation"))), others = try XCTUnwrap(PropertySet(container.stream("\u{5}DocumentSummaryInformation")))
        XCTAssertEqual([PropertySet.title, PropertySet.subject, PropertySet.author, PropertySet.comments, PropertySet.lastAuthor, PropertySet.revision].map { after.text($0) }, ["New", "Printing", "Dan", nil, nil, "7"])
        func value(_ set: PropertySet, _ id: Int, section: Int = 0) -> [UInt8]? { set.sections[section].values.first { $0.id == id }?.data }
        XCTAssertEqual(value(after, PropertySet.created), date)
        XCTAssertNotEqual(value(after, PropertySet.saved), date)
        XCTAssertNil(value(after, PropertySet.thumbnail))
        // The plan's dates and cost as Project last saw them.
        XCTAssertEqual(others.sections[0].values.map(\.id), [PropertySet.manager])
        XCTAssertEqual(others.custom, ["Client": "Best", "Copies": "12", "Added": "Yes"])
        XCTAssertEqual(others.sections[1].codePage, 1200)
        // The number is still a number, the date a date and the link a link; Project's own is gone, as are those the plan has no more.
        XCTAssertEqual(others.sections[1].values.filter { $0.data == number || $0.data == date }.count, 2)
        XCTAssertEqual(others.sections[1].values.filter { $0.id > 0x100_0000 }.count, 1)
        XCTAssertEqual(others.sections[1].values.count, 2 + 5 + 1)
    }

    // MARK: Files that can't be saved over, or are odd

    func testFilesOfAnUnknownLayoutAreRefused() throws {
        let file = try MadeUpFile(plan())
        for key in [ProjectKey.taskMap, ProjectKey.linkMap] {
            var odd = file, settings = PropertyStream(odd.container.stream(MPPFile.project, "Props")!)
            var map = try XCTUnwrap(settings[key]?.array)
            // A kind of value nobody has seen, where the map has one of fixed length.
            let entry = try XCTUnwrap((0..<map.count / 28).first { Bytes(map).u16($0 * 28 + 4) == 8 })
            map.put(.le16(44), at: entry * 28 + 20)
            settings.set(key, map)
            odd.container.set([MPPFile.project, "Props"], settings.bytes())
            XCTAssertThrowsError(try over(odd, plan())) { XCTAssertEqual($0 as? MPPError, .unknownLayout) }
        }
        for (bytes, error) in [([UInt8](), MPPError.notAProjectFile), (CompoundFile.empty.bytes(), .notAProjectFile)] {
            XCTAssertThrowsError(try MPPWriter.data(plan(), over: Data(bytes), template: RoundTripTests.blank)) { XCTAssertEqual($0 as? MPPError, error) }
        }
        var sealed = file
        sealed.container.set(["EncryptedPackage"], [1])
        XCTAssertThrowsError(try over(sealed, plan())) { XCTAssertEqual($0 as? MPPError, .passwordProtected) }
    }

    /// A plan that takes its people from another one can say it has more rows than it has. The data of those that are gone comes first.
    func testRowsOfAPlanThatSharesItsResources() {
        let size = 10, places = [48, 32, 64]
        let flags: [UInt8] = .joined(.zeros(8), .le32(7), .le32(80)) + places.enumerated().flatMap { [UInt8].joined(.le32(0), .le32($0.element), [UInt8($0.offset), 0]) }
        let records = RecordTable.records(flags: Bytes(flags), data: Bytes((0..<80).map { UInt8($0) }), length: size)
        XCTAssertEqual(records.map { $0.flags[8] }, [0, 1, 2])
        XCTAssertEqual(records.map { $0.data.array }, places.map { from in (from..<from + 16).map { UInt8($0) } })
    }

    func testDamagedOriginalsNeverTrap() throws {
        var file = try MadeUpFile(plan())
        let own = try guids(file.data), text = timeline(isMain: true, own, bars: [2, 3], callouts: [4], hidden: [5])
        file.setViews([1: [6: MadeUpFile.settings([MadeUpFile.kind(0x0B40, scroll: 9), (0x2240_000C, MadeUpFile.entries([2, 3, 4], 44)), (0x2240_001B, MadeUpFile.entries([1, 2, 3], 20)),
                                                    (0x2240_0010, .joined(.le32(2), .le32(3))), (0x2240_000F, .zeros(12)), (0x2240_002F, .text(text))]), 47: .text(text)]],
                      sheets: [1: MadeUpFile.settings([(0x2640_0035, .le32(1)), (0x2640_003D, .le32(1)), (0x2640_0036, .le32(3)), (0x2640_002D, .le32(9))])])
        let good = [UInt8](file.data), project = plan()
        var state: UInt64 = 5
        func random(_ below: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(below))
        }
        var written = 0
        for round in 0..<400 {
            var bytes = good
            if round % 10 == 0 { bytes.removeLast(random(bytes.count)) }
            for _ in 0..<[1, 5, 40, 200][round % 4] where bytes.count > 1000 {
                let at = (random(12) == 0 ? 0 : 512) + random(bytes.count - 600)
                switch random(4) {
                case 0: bytes[at] = UInt8(random(256))
                case 1: bytes.put([255, 255, 255, 255], at: at & ~3)
                case 2: bytes.put([255, 255, 255, 127], at: at & ~3)
                default: bytes.put(.zeros(4), at: at & ~3)
                }
            }
            guard let data = try? MPPWriter.data(project, over: Data(bytes), template: RoundTripTests.blank) else { continue }
            written += 1
            _ = try? MPPReader.read(data)
        }
        XCTAssertGreaterThan(written, 100)
    }
}
