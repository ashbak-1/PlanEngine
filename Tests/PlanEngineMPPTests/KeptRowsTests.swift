// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PlanEngine
import XCTest
@testable import PlanEngineMPP

/// A plan written over a file it came from: what the plan hasn't changed is as the file has it, to
/// the last bit, and nothing the plan can't hold is lost (docs/MPP.md, 5).
final class KeptRowsTests: XCTestCase {
    private func moment(_ day: Int, _ hour: Int) -> WallTime { WallTime(year: 2026, month: 3, day: day, hour: hour) }

    private static let tables: [PlanTable] = [.tasks, .resources, .calendars, .assignments, .links, .outlineCodes]

    private func person(_ uid: Int, _ name: String, rate: Double) -> Resource {
        var out = Resource(uid: uid, name: name)
        out.standardRate = rate
        return out
    }

    /// A phase of three tasks and a task by itself, with people, costs, baselines, notes and custom fields.
    private func plan() -> Project {
        var project = Project(name: "Brochure", startDate: moment(2, 8))
        for (uid, name, level, days) in [(1, "Phase", 1, 0), (2, "Draft", 2, 2), (3, "Check", 2, 3), (4, "Print", 2, 1), (5, "Post", 1, 1)] {
            project.tasks.append(PlanTask(uid: uid, name: name, outlineLevel: level, duration: PlanDuration(minutes: days * 480)))
        }
        project.tasks[2].predecessors = [Dependency(predecessorUID: 2)]
        project.tasks[4].predecessors = [Dependency(predecessorUID: 3)]
        project.tasks[1].notes = "Ask Ann"
        project.tasks[1].customValues = [CustomFieldID.tasks(.text)[0]: CustomValue("North"), CustomFieldID.tasks(.number)[0]: CustomValue("12")]
        project.customFields = [CustomField(fieldID: CustomFieldID.tasks(.text)[0], name: "Text1", alias: "Region")]
        project.resources = [person(1, "Ann", rate: 50), person(2, "Ben", rate: 40)]
        project.assignments = [Assignment(uid: 1, taskUID: 2, resourceUID: 1, units: 1, work: 960), Assignment(uid: 2, taskUID: 3, resourceUID: 2, units: 1, work: 1440)]
        project.reschedule()
        for number in [0, 2] { project.setBaseline(number) }
        return project
    }

    private func read(_ file: MadeUpFile) throws -> Project { try MPPReader.read(file.data).project }

    private func over(_ file: MadeUpFile, _ project: Project, readAs before: Project? = nil) throws -> Data {
        try MPPWriter.data(project, over: file.data, readAs: before, template: RoundTripTests.blank)
    }

    /// What isn't the same in the rows of two files, as "tasks 2: 14".
    private func differences(_ before: Data, _ after: Data) throws -> [String] {
        try KeptRowsTests.tables.flatMap { kind -> [String] in
            let one = try MadeUpFile.rows(before, kind), two = try MadeUpFile.rows(after, kind)
            return Set(one.keys).union(two.keys).sorted().flatMap { uid -> [String] in
                guard let a = one[uid], let b = two[uid] else { return ["\(kind) \(uid): \(one[uid] == nil ? "new" : "gone")"] }
                return a.map.places.indices.filter { a.map[$0] != nil }.filter { a.flag($0) != b.flag($0) || a.bytes($0) != b.bytes($0) || a.own[$0]?.array != b.own[$0]?.array }.map { "\(kind) \(uid): \($0)" }
            }
        }
    }

    /// Project's own files have them that way. With others it opens some closed parts of the outline.
    func testRowsAreInTheOrderOfTheirNumbers() throws {
        let file = try MadeUpFile(plan())
        var project = plan()
        // A task, a person and an assignment with higher numbers than those after them.
        project.tasks.insert(PlanTask(uid: 30, name: "Plan", outlineLevel: 1, duration: PlanDuration(minutes: 480)), at: 0)
        project.resources.insert(person(20, "Cleo", rate: 45), at: 0)
        project.assignments.insert(Assignment(uid: 9, taskUID: 30, resourceUID: 20, units: 1, work: 480), at: 0)
        project.reschedule()
        for data in [try MPPWriter.data(project, template: RoundTripTests.blank), try over(file, project), try over(file, project, readAs: read(file))] {
            let saved = try MPPFile([UInt8](data))
            for (kind, table) in [(PlanTable.tasks, saved.tasks), (.resources, saved.resources), (.calendars, saved.calendars), (.assignments, saved.assignments), (.links, saved.links), (.outlineCodes, saved.outlineCodes)] {
                let numbers = table.rows.compactMap { $0.int(kind.uid) }
                XCTAssertEqual(numbers, numbers.sorted(), "\(kind)")
            }
            let back = try MPPReader.read(data).project
            XCTAssertEqual(back.tasks.map(\.name), project.tasks.map(\.name))
            XCTAssertEqual(back.resources.map(\.name), project.resources.map(\.name))
        }
    }

    // MARK: What stays

    func testAnUnchangedPlanLeavesEveryRowAsItWas() throws {
        for isOlder in [false, true] {
            var file = try MadeUpFile(plan(), isOlder: isOlder)
            // What only Project knows of, notes with a look of their own, a cost it has a little more exactly, and references that went out of date when somebody saved the plan under another name.
            try file.setFlag(.tasks, 2, 223, true)
            try file.setFlag(.tasks, 3, 453, false)
            try file.setValue(.tasks, 3, 201, [1, 2, 3, 4])
            try file.setValue(.tasks, 2, TaskField.fixedCost, .le(0.0004))
            try file.setValue(.tasks, 3, TaskField.parentGUID, Array(1...16))
            try file.setOwn(.tasks, 2, TaskField.notes, Array("{\\rtf1\\b Ask Ann}".utf8) + [0])
            try file.setOwn(.tasks, 2, 215, .text("https://example.com"))
            try file.setOwn(.tasks, 3, 350, [9, 8, 7])
            try file.setFlag(.resources, 1, 158, true)
            try file.setOwn(.resources, 1, 136, [5, 5])
            try file.setValue(.resources, 1, ResourceField.calendarGUID, Array(2...17))
            try file.setFlag(.assignments, 2, 40, true)
            try file.setOwn(.assignments, 2, 71, Array("{\\rtf1 Half days}".utf8))
            try file.setValue(.links, 1, LinkField.fromGUID, Array(3...18))
            let old = file.data
            XCTAssertEqual(try differences(old, over(file, read(file))), [], "older \(isOlder)")

            // Lists of other rows' numbers are Project's to make again.
            try file.setOwn(.tasks, 3, 1251, .le32s(1, 2))
            XCTAssertEqual(try differences(file.data, over(file, read(file))), ["tasks 3: 1251"])
        }
    }

    func testAChangedValueTakesAlongWhatGoesByIt() throws {
        var file = try MadeUpFile(plan())
        let second = TaskField.baselines[2]
        for field in [350, 344, 173, 174, 175, 481, 1174, 1179, 1299, 1285, second.start + 8, second.start + 9, 1190] { try file.setOwn(.tasks, 2, field, [1, 2, 3, 4]) }
        try file.setValue(.tasks, 2, 480, .le(500.0))
        for field in [TaskField.preleveledStart, TaskField.preleveledFinish, 371] { try file.setOwn(.tasks, 3, field, [1, 2, 3, 4]) }
        try file.setFlag(.tasks, 3, 34, true)
        for field in [52, 144, 673] { try file.setOwn(.assignments, 1, field, [6, 6]) }
        func changes(_ change: (inout Project) -> Void) throws -> [String] {
            var project = try read(file)
            change(&project)
            return try differences(file.data, over(file, project))
        }
        // Work over time isn't right any more whatever has changed. Everything else is.
        let derived = [344, 350].map { "tasks 2: \($0)" }
        XCTAssertEqual(Set(try changes { $0.renameTask(2, to: "Sketch") }), Set(derived + ["tasks 2: \(TaskField.name)"]))
        // A baseline goes with its own work by time, budget and typed texts, and no other does.
        XCTAssertEqual(Set(try changes { $0.tasks[1].baselines[0]?.cost = 77 }), Set(derived + [TaskField.baselines[0].cost, 173, 174, 175, 480, 481, 1174, 1179, 1299].map { "tasks 2: \($0)" }))
        XCTAssertEqual(Set(try changes { $0.tasks[1].baselines[2] = nil }),
                       Set(derived + [second.start, second.finish, second.duration, second.units, second.work, second.cost, second.start + 8, second.start + 9, 1190].map { "tasks 2: \($0)" }))
        XCTAssertEqual(try changes { $0.assignments[0].baselines[0]?.cost = 77 }, [52, 144, 673, AssignmentField.baselines[0].cost].sorted().map { "assignments 1: \($0)" })
        // What levelling left behind goes with its delay, and an old mark with the task type.
        XCTAssertEqual(Set(try changes { $0.tasks[2].levelingDelay = PlanDuration(minutes: 480) }), Set([TaskField.levelingDelay, TaskField.isLeveled, 1250, 387, 1255, TaskField.preleveledStart, TaskField.preleveledFinish, 371].map { "tasks 3: \($0)" }))
        XCTAssertEqual(try changes { $0.tasks[2].type = .fixedWork }, [34, TaskField.type].map { "tasks 3: \($0)" })
        XCTAssertEqual(try changes { $0.tasks[2].notes = "Twice" }, [TaskField.notes, TaskField.hasNotes].sorted().map { "tasks 3: \($0)" })
        XCTAssertEqual(try changes { $0.tasks[1].customValues = [:] }.filter { !derived.contains($0) }, [CustomFieldID.tasks(.text)[0], CustomFieldID.tasks(.number)[0]].map { $0 - CustomFieldID.taskBase }.sorted().map { "tasks 2: \($0)" })
        // A delay typed in by hand isn't levelling's, until levelling changes it.
        var delayed = plan()
        delayed.tasks[2].levelingDelay = PlanDuration(minutes: 480)
        file = try MadeUpFile(delayed)
        try file.setFlag(.tasks, 3, TaskField.isLeveled, false)
        XCTAssertFalse(try changes { $0.tasks[2].notes = "Twice" }.contains("tasks 3: \(TaskField.isLeveled)"))
        XCTAssertTrue(try changes { $0.tasks[2].levelingDelay = PlanDuration(minutes: 960) }.contains("tasks 3: \(TaskField.isLeveled)"))
    }

    /// How far a task has got is said in several places, more exactly in some than a program may keep it.
    func testProgressIsChangedAsAWhole() throws {
        var file = try MadeUpFile(plan())
        let task = [TaskField.stop, TaskField.resume, TaskField.resumesNoEarlierThan], assignment = [AssignmentField.stop, AssignmentField.resume]
        for field in task { try file.set(.tasks, 2, field, MPPDate.bytes(moment(2, 9))) }
        for field in assignment { try file.set(.assignments, 1, field, MPPDate.bytes(moment(2, 9))) }
        var project = try read(file)
        project.renameTask(2, to: "Sketch")
        var data = try over(file, project)
        var tasks = try MadeUpFile.rows(data, .tasks), assignments = try MadeUpFile.rows(data, .assignments)
        XCTAssertEqual(task.map { tasks[2]?.date($0) }, [moment(2, 9), moment(2, 9), moment(2, 9)])
        XCTAssertEqual(assignment.map { assignments[1]?.date($0) }, [moment(2, 9), moment(2, 9)])
        project.tasks[1].percentComplete = 50
        project.reschedule()
        data = try over(file, project)
        tasks = try MadeUpFile.rows(data, .tasks)
        assignments = try MadeUpFile.rows(data, .assignments)
        XCTAssertEqual(task.map { tasks[2]?.date($0) }, [moment(2, 17), moment(3, 8), moment(3, 8)])
        XCTAssertEqual(assignment.map { assignments[1]?.date($0) }, [moment(2, 17), moment(3, 8)])
    }

    /// One may stop on a day when another works, and the task goes on. That is no longer so when the other comes later.
    func testTheSpreadsOfATaskGoTogether() throws {
        var project = plan()
        project.assignments.append(Assignment(uid: 3, taskUID: 3, resourceUID: 1, units: 1, work: 1440))
        project.reschedule()
        var file = try MadeUpFile(project)
        let spread = WorkSpreadBytes.left(WorkSpread(left: [.init(minutes: 480, work: 480), .init(minutes: 480, work: 0), .init(minutes: 480, work: 960)]), units: 1)
        try file.setOwn(.assignments, 3, AssignmentField.remainingSpread, spread)
        // A program that doesn't keep how work is spread, but whether tasks stop.
        var before = try read(file)
        XCTAssertNotNil(before.assignments.first { $0.uid == 3 }?.customShape)
        XCTAssertEqual(before.tasks[2].splits, [])
        for index in before.assignments.indices { before.assignments[index].customShape = nil }
        func saved(_ change: (inout Project) -> Void) throws -> (spread: [UInt8]?, splits: [TaskSplit]?) {
            var project = before
            change(&project)
            project.reschedule()
            let data = try over(file, project, readAs: before)
            return (try MadeUpFile.rows(data, .assignments)[3]?.own[AssignmentField.remainingSpread]?.array, try MPPReader.read(data).project.tasks.first { $0.uid == 3 }?.splits)
        }
        // It stays when the task moves,
        XCTAssertEqual(try saved { $0.tasks[2].constraint = Constraint(.startNoEarlierThan, date: moment(11, 8)) }.spread, spread)
        // and gives way to the plan's when the other comes a week later.
        let now = try saved { $0.assignments[1].delay = 2400 }
        XCTAssertNotEqual(now.spread, spread)
        XCTAssertEqual(now.splits, [])
    }

    /// That levelling stopped a task may be said by only one of those on it.
    func testAStopStaysLevellingsWhenSomebodyIsTakenOff() throws {
        var project = plan()
        project.assignments.append(Assignment(uid: 3, taskUID: 3, resourceUID: 1, units: 1, work: 1440))
        project.tasks[2].splits = [TaskSplit(offset: 480, length: 480, levelingLength: 480)]
        project.reschedule()
        var file = try MadeUpFile(project)
        for (uid, isLeveling) in [(2, false), (3, true)] {
            let spread = WorkSpread(left: [.init(minutes: 480, work: 480), .init(minutes: 480, work: 0, isLeveling: isLeveling), .init(minutes: 960, work: 960)])
            try file.setOwn(.assignments, uid, AssignmentField.remainingSpread, WorkSpreadBytes.left(spread, units: 1))
        }
        project = try read(file)
        XCTAssertEqual(project.tasks[2].splits.map(\.levelingLength), [480])
        project.assignments.removeAll { $0.uid == 3 }
        project.reschedule()
        XCTAssertEqual(try MPPReader.read(over(file, project)).project.tasks[2].splits, [TaskSplit(offset: 480, length: 480, levelingLength: 480)])
    }

    /// Project marks what is left of a task it levelled, and the mark can stay when nothing waits any more.
    func testALaterWaitIsNotLevellings() throws {
        var project = plan()
        project.setPercentComplete(3, 50)
        var file = try MadeUpFile(project)
        for flag in [TaskField.isLeveled, TaskField.isRestLeveled] { try file.setFlag(.tasks, 3, flag, true) }
        project = try read(file)
        XCTAssertEqual(project.tasks[2].splits, [])
        func isMarked() throws -> Bool? { try MadeUpFile.rows(over(file, project), .tasks)[3]?.flag(TaskField.isRestLeveled) }
        project.renameTask(3, to: "Proof")
        XCTAssertEqual(try isMarked(), true)
        project.setSplits([3: [TaskSplit(offset: 720, length: 480)]])
        XCTAssertEqual(try isMarked(), false)
        XCTAssertEqual(try MPPReader.read(over(file, project)).project.tasks[2].splits, [TaskSplit(offset: 720, length: 480)])
    }

    /// A task nobody is assigned to has a row for nobody, which can say more exactly than its % complete how much is done.
    func testTheRowForNobodyGoesWithItsTask() throws {
        var project = plan()
        project.tasks[4].duration = PlanDuration(minutes: 2400)
        project.reschedule()
        project.setPercentComplete(5, 40)
        var file = try MadeUpFile(project)
        let uid = try XCTUnwrap(MadeUpFile.rows(file.data, .assignments).first { $0.value.int(AssignmentField.task) == 5 }?.key)
        let reached = WorkingTime(calendarUID: project.calendarUID, calendars: project.calendars).addWorking(project.tasks[4].start, 965)
        for (field, value) in [(AssignmentField.actualWork, [UInt8].le(965_000.0)), (AssignmentField.remainingWork, .le(1_435_000.0)), (AssignmentField.stop, MPPDate.bytes(reached)), (AssignmentField.resume, MPPDate.bytes(reached)),
                               (AssignmentField.actualSpread, WorkSpreadBytes.done([.init(minutes: 965, work: 965)])), (AssignmentField.remainingSpread, WorkSpreadBytes.left(WorkSpread(left: [.init(minutes: 1435, work: 1435)]), units: 1))] {
            try file.set(.assignments, uid, field, value)
        }
        try file.setValue(.tasks, 5, TaskField.actualDuration, .le32(9650))
        var before = try read(file)
        XCTAssertEqual(before.tasks[4].actualDuration, 965)
        before.tasks[4].actualDuration = nil
        project = before
        project.renameTask(5, to: "Send")
        XCTAssertEqual(try MadeUpFile.rows(over(file, project, readAs: before), .assignments)[uid]?.double(AssignmentField.actualWork), 965_000)
        project.setSplits([5: [TaskSplit(offset: 960, length: 960)]])
        let data = try over(file, project, readAs: before)
        XCTAssertEqual(try MPPReader.read(data).project.tasks[4].splits, [TaskSplit(offset: 960, length: 960)])
        XCTAssertEqual(try MadeUpFile.rows(data, .assignments)[uid]?.double(AssignmentField.actualWork), 960_000)
    }

    /// A manually scheduled task has the dates it was given beside those Project scheduled it on. Once Project schedules it, only the latter count.
    func testATaskNoLongerScheduledByHandStaysWhereItIs() throws {
        var project = plan()
        project.setManual(5, true)
        var file = try MadeUpFile(project)
        for (field, day, hour) in [(TaskField.start, 2, 8), (TaskField.finish, 2, 17)] { try file.setValue(.tasks, 5, field, MPPDate.bytes(moment(day, hour))) }
        let before = try read(file), given = project.tasks[4].start
        project = before
        XCTAssertEqual(project.tasks[4].start, given)
        project.renameTask(5, to: "Send")
        XCTAssertEqual(try MadeUpFile.rows(over(file, project), .tasks)[5]?.date(TaskField.start), moment(2, 8))
        project.setManual(5, false)
        XCTAssertEqual(project.tasks[4].start, given)
        XCTAssertEqual(try MPPReader.read(over(file, project)).project.tasks[4].start, given)
    }

    /// Project has the slack at a task's start beside that at its finish. Once it has started, only the second counts.
    func testSlackGoesWithTheStart() throws {
        var file = try MadeUpFile(plan())
        try file.setValue(.tasks, 2, TaskField.finishSlack, .le32(1200))
        var project = try read(file)
        XCTAssertEqual(project.tasks[1].totalSlack, 0)
        func slack() throws -> [Int?] { try MadeUpFile.rows(over(file, project), .tasks)[2].map { [$0.int(TaskField.startSlack), $0.int(TaskField.finishSlack)] } ?? [] }
        project.renameTask(2, to: "Sketch")
        XCTAssertEqual(try slack(), [0, 1200])
        project.setPercentComplete(2, 50)
        XCTAssertEqual(project.tasks[1].totalSlack, 0)
        XCTAssertEqual(try slack(), [0, 0])
    }

    /// Some files say the outline number and the name of a resource twice.
    func testWhatTheFileRepeatsGoesWithThePlan() throws {
        var file = try MadeUpFile(plan())
        for (uid, number) in [(0, "0"), (1, "1"), (2, "1.1"), (3, "1.2"), (4, "1.3"), (5, "P-5")] { try file.setOwn(.tasks, uid, TaskField.wbs, .text(number)) }
        let calendars = Dictionary(uniqueKeysWithValues: try MadeUpFile.rows(file.data, .calendars).values.map { ($0.int(CalendarField.resource) ?? 0, $0.int(CalendarField.uid) ?? 0) })
        for (resource, name) in [(1, "Ann"), (2, "Ben")] { try file.setOwn(.calendars, calendars[resource]!, CalendarField.name, .text(name)) }
        var project = try read(file)
        XCTAssertEqual(try differences(file.data, over(file, project)), [])
        project.deleteTasks([2])
        project.resources[0].name = "Anna"
        project.addTask(name: "Fold", after: 3)
        project.reschedule()
        let data = try over(file, project), tasks = try MadeUpFile.rows(data, .tasks), people = try MadeUpFile.rows(data, .calendars)
        XCTAssertEqual(project.tasks.map { tasks[$0.uid]?.text(TaskField.wbs) }, ["1", "1.1", nil, "1.3", "P-5"])
        XCTAssertEqual([1, 2].map { people[calendars[$0]!]?.text(CalendarField.name) }, ["Anna", "Ben"])
    }

    /// The plan's own row says which way the plan is scheduled. A file that lacks that would lose its levelling delays in Project.
    func testThePlansOwnRowSaysThatItIsScheduledFromItsFinish() throws {
        func own(_ data: Data) throws -> [Int?] {
            let row = try XCTUnwrap(MadeUpFile.rows(data, .tasks)[0])
            return [row.int(TaskField.constraintType), row.int(TaskField.state)]
        }
        var project = plan()
        var file = try MadeUpFile(project)
        try file.setValue(.tasks, 0, TaskField.state, .le32(0))
        XCTAssertEqual(try own(over(file, project)), [0, 0])
        // Turned round.
        project.scheduleFromStart = false
        project.finishDate = moment(27, 17)
        XCTAssertEqual(try own(over(file, project)), [1, 0x80])
        // From its finish before, as PlanEngine 0.12 and some other programs leave it.
        file = try MadeUpFile(project)
        try file.setValue(.tasks, 0, TaskField.constraintType, .le16(0))
        try file.setValue(.tasks, 0, TaskField.state, .le32(0))
        XCTAssertEqual(try own(over(file, project)), [1, 0x80])
        // Whatever else Project says there stays.
        file = try MadeUpFile(project)
        try file.setValue(.tasks, 0, TaskField.state, .le32(0x9080))
        XCTAssertEqual(try own(over(file, project)), [1, 0x9080])
        // And back again.
        file = try MadeUpFile(project)
        project.scheduleFromStart = true
        XCTAssertEqual(try own(over(file, project)), [0, 0x80])
    }

    /// A rate is an amount and a unit: a program that reads one by the week as one by the hour changes both or neither.
    func testARateIsChangedWithItsUnit() throws {
        var file = try MadeUpFile(plan())
        try file.setValue(.resources, 1, ResourceField.standardRateFormat, .le16(4))
        var before = try read(file)
        XCTAssertEqual(before.resources[0].rateEntries(table: 0)[0].standardRateFormat, 4)
        before.resources[0] = person(1, "Ann", rate: 50)
        XCTAssertEqual(try differences(file.data, over(file, before, readAs: before)), [])
        var project = before
        project.resources[0].standardRate = 60
        let row = try XCTUnwrap(MadeUpFile.rows(over(file, project, readAs: before), .resources)[1])
        XCTAssertEqual([row.double(ResourceField.standardRate).map { Int($0) }, row.u16(ResourceField.standardRateFormat)], [60, 2])
    }

    /// The same goes for a material used by the day: a program that takes it all told doesn't make its new amount one for each hour.
    func testAnAmountIsChangedWithItsTime() throws {
        var project = plan()
        project.resources.append(Resource(uid: 3, name: "Paint", type: .material))
        project.assignments.append(Assignment(uid: 3, taskUID: 2, resourceUID: 3, units: 0.25, work: 240))
        project.assignments[2].passThrough.set("RateScale", "3", in: .assignment)
        project.reschedule()
        let file = try MadeUpFile(project)
        var before = try read(file)
        XCTAssertEqual(before.assignments[2].passThrough.value("RateScale"), "3")
        before.assignments[2].passThrough = []
        before.assignments[2].units = 4
        XCTAssertEqual(try differences(file.data, over(file, before, readAs: before)), [])
        project = before
        project.assignments[2].units = 6
        project.assignments[2].work = 360
        let row = try XCTUnwrap(MadeUpFile.rows(over(file, project, readAs: before), .assignments)[3])
        XCTAssertEqual([row.double(AssignmentField.units), row.double(AssignmentField.work)], [60_000, 360_000])
        XCTAssertEqual(row.int(AssignmentField.rateScale), 0)
    }

    /// Project leaves money at the time its task took when it was assigned, and a plan gives it the time the task takes now. Its row has the
    /// one or the other: what is left of a longer time isn't spent once its rate has ended.
    func testMoneyIsChangedAsAWhole() throws {
        var project = plan()
        project.resources.append(Resource(uid: 3, name: "Fees", type: .cost))
        project.assignments.append(Assignment(uid: 3, taskUID: 2, resourceUID: 3))
        project.assignments[2].costAmount = 500
        project.reschedule()
        var file = try MadeUpFile(project)
        // Somebody made the task a day longer afterwards.
        try file.setValue(.assignments, 3, AssignmentField.finish, MPPDate.bytes(moment(2, 17)))
        try file.setOwn(.assignments, 3, AssignmentField.remainingSpread, WorkSpreadBytes.left(WorkSpread(left: [WorkSpread.Step(minutes: 480, work: 3)]), units: 0.0006))
        try file.setOwn(.assignments, 3, AssignmentField.spending, RateTables.money(hasAmount: true, over: 480))
        func money(_ change: (inout Project) -> Void) throws -> [String] {
            var project = try read(file)
            change(&project)
            project.reschedule()
            let row = try XCTUnwrap(MadeUpFile.rows(over(file, project), .assignments)[3])
            let dates = [AssignmentField.start, AssignmentField.finish].map { row.date($0).map { "\($0.dayIndex - moment(1, 0).dayIndex + 1)/\($0.minuteOfDay / 60)" } ?? "-" }
            return dates + [row.own[AssignmentField.remainingSpread]?.u32(24), row.own[AssignmentField.spending]?.u32(56)].map { "\(Int($0 ?? 0))" }
        }
        XCTAssertEqual(try money { $0.renameTask(2, to: "Sketch") }, ["2/8", "2/17", "38400", "19200"])
        XCTAssertEqual(try money { $0.assignments[2].costAmount = 650 }, ["2/8", "3/17", "76800", "24000"])
        XCTAssertEqual(try money { $0.tasks[1].constraint = Constraint(.startNoEarlierThan, date: moment(3, 8)) }, ["3/8", "4/17", "76800", "24000"])
        XCTAssertEqual(try money { $0.tasks[1].percentComplete = 50 }, ["2/8", "3/17", "38400", "24000"])
    }

    /// What a program doesn't keep of a file isn't gone from the plan.
    func testAProgramThatKeepsLessTakesNothingAway() throws {
        var project = plan()
        project.tasks[1].passThrough.set("HideBar", "1", in: .task)
        project.tasks[1].passThrough.set("Contact", "Cat", in: .task)
        let file = try MadeUpFile(project), whole = try read(file)
        var before = whole
        for index in before.tasks.indices { before.tasks[index].passThrough = [] }
        before.assignments = []
        XCTAssertEqual(try differences(file.data, over(file, before, readAs: before)), [])
        // Without knowing that, it would take them away.
        XCTAssertTrue(try differences(file.data, over(file, before)).contains("tasks 2: \(TaskField.contact)"))
        // And what it does change is changed.
        before.tasks[1].priority = 700
        project = before
        project.tasks[1].priority = 900
        let row = try XCTUnwrap(MadeUpFile.rows(over(file, project, readAs: before), .tasks)[2])
        XCTAssertEqual(row.u16(TaskField.priority), 900)
        XCTAssertEqual(row.text(TaskField.contact), "Cat")
        XCTAssertEqual(row.flag(TaskField.hideBar), true)
    }

    // MARK: Lines of a sheet

    /// The tasks and empty lines of a file by ID, those with a minus, and the numbers that put them in order.
    private func sheet(_ data: Data, _ kind: PlanTable = .tasks) throws -> (ids: [Int: Int], positions: [Double]) {
        let table = try MPPFile([UInt8](data)).table(kind), isTasks = kind == .tasks
        let rows = table.rows.map { (id: $0.int(isTasks ? TaskField.id : ResourceField.id) ?? -1, uid: $0.int(kind.uid) ?? -1, position: $0.double(isTasks ? TaskField.position : ResourceField.position) ?? -1) }
            + table.blankLines.map { (id: $0.id, uid: -$0.uid, position: $0.position) }
        return (Dictionary(rows.map { ($0.id, $0.uid) }, uniquingKeysWith: { _, _ in 999 }), rows.sorted { $0.id < $1.id }.map(\.position))
    }

    func testEmptyLinesStayWhereTheyWere() throws {
        var file = try MadeUpFile(plan())
        // An empty line above Task 3, and a gap above Task 5 that the file says nothing more about.
        for (uid, id, position) in [(0, 0, 1.0), (1, 1, 2), (2, 2, 3), (3, 4, 4), (4, 5, 5), (5, 7, 6.25)] {
            try file.setValue(.tasks, uid, TaskField.id, .le32(id))
            try file.setValue(.tasks, uid, TaskField.position, .le(position))
        }
        try file.addBlankLine(.tasks, uid: 20, id: 3, position: 3.5)
        let project = try read(file)
        XCTAssertEqual(project.tasks.map(\.uid), [1, 2, 3, 4, 5])
        func sheet(_ change: (inout Project) -> Void) throws -> (ids: [Int: Int], positions: [Double]) {
            var changed = project
            change(&changed)
            changed.reschedule()
            return try self.sheet(over(file, changed))
        }
        var now = try sheet { _ in }
        XCTAssertEqual(now.ids, [0: 0, 1: 1, 2: 2, 3: -20, 4: 3, 5: 4, 7: 5])
        XCTAssertEqual(now.positions, [1, 2, 3, 3.5, 4, 5, 6.25])
        // New tasks come between the others, or after them.
        now = try sheet { for name in ["Fold", "Cut"] { $0.addTask(name: name, after: 3) } }
        XCTAssertEqual(now.ids, [0: 0, 1: 1, 2: 2, 3: -20, 4: 3, 5: 7, 6: 6, 7: 4, 9: 5])
        XCTAssertEqual(now.positions, [1, 2, 3, 3.5, 4, 4 + 1.0 / 3, 4 + 2.0 / 3, 5, 6.25])
        now = try sheet { $0.tasks.append(PlanTask(uid: 6, name: "Pay")) }
        XCTAssertEqual(now.ids[8], 6)
        XCTAssertEqual(now.positions.last, 7.25)
        // Above the next task when the one below it is gone.
        now = try sheet { $0.deleteTasks([3]) }
        XCTAssertEqual(now.ids, [0: 0, 1: 1, 2: 2, 3: -20, 4: 4, 6: 5])
        XCTAssertEqual(now.positions, [1, 2, 3, 3.5, 5, 6.25])
        // In another order all are numbered again.
        now = try sheet { $0.tasks.insert($0.tasks.removeLast(), at: 0) }
        XCTAssertEqual(now.ids, [0: 0, 2: 5, 3: 1, 4: 2, 5: -20, 6: 3, 7: 4])
        XCTAssertEqual(now.positions, [1, 3, 4, 5, 6, 7, 8])
        // Its number can be a new task's now, and then it gets another.
        now = try sheet { $0.tasks.append(PlanTask(uid: 20, name: "Pay")) }
        XCTAssertEqual(now.ids, [0: 0, 1: 1, 2: 2, 3: -21, 4: 3, 5: 4, 7: 5, 8: 20])
    }

    func testEmptyLinesOfTheResourceSheet() throws {
        var file = try MadeUpFile(plan())
        try file.setValue(.resources, 2, ResourceField.id, .le32(3))
        try file.setValue(.resources, 2, ResourceField.position, .le(4))
        try file.addBlankLine(.resources, uid: 9, id: 2, position: 3)
        var project = try read(file)
        XCTAssertEqual(project.resources.map(\.uid), [1, 2])
        XCTAssertEqual(try sheet(over(file, project), .resources).ids, [0: 0, 1: 1, 2: -9, 3: 2])
        project.resources.append(Resource(uid: 3, name: "Cat"))
        let now = try sheet(over(file, project), .resources)
        XCTAssertEqual(now.ids, [0: 0, 1: 1, 2: -9, 3: 2, 4: 3])
        XCTAssertEqual(now.positions, [1, 2, 3, 4, 5])
        project.resources.append(Resource(uid: 9, name: "Dan"))
        XCTAssertEqual(try sheet(over(file, project), .resources).ids, [0: 0, 1: 1, 2: -10, 3: 2, 4: 3, 5: 9])
    }

    /// A row of the Resource Sheet can have a group, say, and no name. A program that doesn't show it can't have deleted it.
    func testResourcesAProgramLeftOutStay() throws {
        let saturday = DaySchedule([WorkInterval(8, 0, 12, 0)])
        func made(headingAt place: Int) throws -> (file: MadeUpFile, before: Project) {
            var project = plan(), heading = person(3, "", rate: 0)
            project.calendars.append(ProjectCalendar(uid: 9, name: "", baseCalendarUID: project.calendarUID, week: [.saturday: saturday]))
            heading.group = "Suppliers"
            heading.calendarUID = 9
            project.resources.insert(heading, at: place)
            let file = try MadeUpFile(project)
            var before = try read(file)
            XCTAssertEqual(before.resources[place].group, "Suppliers")
            before.resources.remove(at: place)
            return (file, before)
        }
        let (file, before) = try made(headingAt: 1), old = try MadeUpFile.rows(file.data, .resources), calendar = try XCTUnwrap(old[3]?.int(ResourceField.calendar))
        XCTAssertEqual(try differences(file.data, over(file, before, readAs: before)), [])
        XCTAssertEqual(try sheet(over(file, before, readAs: before), .resources).ids, [0: 0, 1: 1, 2: 3, 3: 2])
        // It moves along with the others, and gives its number to a new resource.
        var project = before
        project.resources.removeAll { $0.uid == 1 }
        project.assignments.removeAll { $0.resourceUID == 1 }
        project.resources.append(person(3, "Cat", rate: 30))
        let data = try over(file, project, readAs: before), rows = try MadeUpFile.rows(data, .resources), calendars = try MadeUpFile.rows(data, .calendars)
        XCTAssertEqual(try sheet(data, .resources).ids, [0: 0, 1: 4, 2: 2, 3: 3])
        XCTAssertEqual(rows[4]?.text(ResourceField.group), "Suppliers")
        XCTAssertEqual(rows[4]?.guid(ResourceField.guid), old[3]?.guid(ResourceField.guid))
        XCTAssertEqual(rows[3]?.text(ResourceField.name), "Cat")
        XCTAssertEqual(rows[4]?.int(ResourceField.calendar), calendar)
        XCTAssertEqual(calendars[calendar]?.int(CalendarField.resource), 4)
        XCTAssertEqual(calendars[calendar]?.own[CalendarField.hours]?.array, try MadeUpFile.rows(file.data, .calendars)[calendar]?.own[CalendarField.hours]?.array)
        XCTAssertEqual(Set(calendars.values.compactMap { $0.int(CalendarField.resource) }), [-1, 0, 2, 3, 4])
        let again = try MPPReader.read(data).project
        XCTAssertEqual(again.resources.map(\.group), ["Suppliers", "", ""])
        XCTAssertEqual(again.resources[0].calendarUID.flatMap { again.calendar(uid: $0) }?.week[.saturday], saturday)
        // A program that did have it took it out.
        XCTAssertEqual(try sheet(over(file, before, readAs: read(file)), .resources).ids, [0: 0, 1: 1, 2: 2])
        // Another plan has nothing to do with it.
        project = before
        for index in project.tasks.indices { project.tasks[index].name += " again"; project.tasks[index].passThrough.set("GUID", GUIDText.text(GUIDText.own(nil)), in: .task) }
        XCTAssertEqual(try sheet(over(file, project, readAs: before), .resources).ids, [0: 0, 1: 1, 2: 2])

        // One at the end of the sheet comes before new ones.
        let (other, last) = try made(headingAt: 2)
        project = last
        project.resources.append(person(7, "Cat", rate: 30))
        XCTAssertEqual(try sheet(over(other, project, readAs: last), .resources).ids, [0: 0, 1: 1, 2: 2, 3: 3, 4: 7])
    }

    /// Some files have an ID twice. That number is missing somewhere else, and there is no empty line there.
    func testNumbersUsedTwiceLeaveNoGaps() throws {
        var file = try MadeUpFile(plan())
        try file.setValue(.tasks, 3, TaskField.id, .le32(4))
        XCTAssertEqual(try sheet(over(file, read(file))).ids, [0: 0, 1: 1, 2: 2, 3: 3, 4: 4, 5: 5])
        // Nor one of thousands where a number is out of all reason.
        try file.setValue(.tasks, 3, TaskField.id, .le32(3))
        try file.setValue(.tasks, 5, TaskField.id, .le32(2_000_000_000))
        XCTAssertEqual(try sheet(over(file, read(file))).ids[5], 5)
    }

    // MARK: Links, calendars and assignments

    func testLinksAndCalendarsKeepTheirNumbers() throws {
        var file = try MadeUpFile(plan())
        let old = try MadeUpFile.rows(file.data, .links)
        for (uid, number) in [(1, 7), (2, 40)] { try file.setValue(.links, uid, LinkField.uid, .le32(number)) }
        var project = try read(file)
        project.tasks[3].predecessors = [Dependency(predecessorUID: 2)]
        project.reschedule()
        func numbers(_ data: Data) throws -> [Int: [Int?]] { try MadeUpFile.rows(data, .links).mapValues { [$0.int(LinkField.from), $0.int(LinkField.to)] } }
        XCTAssertEqual(try numbers(over(file, project)), [7: [2, 3], 41: [2, 4], 40: [3, 5]])
        project.tasks[2].predecessors = []
        XCTAssertEqual(try numbers(over(file, project)), [41: [2, 4], 40: [3, 5]])
        XCTAssertEqual(try MadeUpFile.rows(over(file, project), .links)[40]?.guid(LinkField.guid), old[2]?.guid(LinkField.guid))

        // A person's calendar is theirs, whatever number the plan has for it.
        let calendars = try MadeUpFile.rows(file.data, .calendars).mapValues { $0.int(CalendarField.resource) }
        project.resources.insert(Resource(uid: 3, name: "Cat"), at: 0)
        let after = try MadeUpFile.rows(over(file, project), .calendars).mapValues { $0.int(CalendarField.resource) }
        XCTAssertEqual(after.filter { calendars[$0.key] != nil }, calendars)
        XCTAssertEqual(after.count, calendars.count + 1)
    }

    /// The calendar of a material, and of nobody, goes by the one the project had when it was made, whatever becomes of that one. Where it is
    /// gone, Project makes it anew and works out the whole plan again.
    func testNobodysCalendarGoesByOneThatIsThere() throws {
        var plan = plan()
        plan.calendars = [.standard(uid: 1), .twentyFourHours(uid: 2)]
        plan.calendarUID = 2
        plan.resources.append(Resource(uid: 3, name: "Paint", type: .material))
        plan.reschedule()
        var file = try MadeUpFile(plan)
        let rows = try MadeUpFile.rows(file.data, .calendars), own = rows.filter { [0, 3].contains($0.value.int(CalendarField.resource)) }.map(\.key).sorted()
        let guids = rows.mapValues { $0.guid(CalendarField.guid) }
        XCTAssertEqual(own.map { rows[$0]?.int(CalendarField.base) }, [2, 2])
        for uid in own {
            try file.setValue(.calendars, uid, CalendarField.base, .le32(1))
            try file.setValue(.calendars, uid, CalendarField.baseGUID, XCTUnwrap(guids[1] ?? nil))
        }
        var project = try read(file)
        func bases() throws -> [[AnyHashable?]] { try MadeUpFile.rows(over(file, project), .calendars).filter { own.contains($0.key) }.sorted { $0.key < $1.key }.map { [$0.value.int(CalendarField.base), $0.value.guid(CalendarField.baseGUID)] } }
        XCTAssertEqual(try bases(), [[1, guids[1]!], [1, guids[1]!]])
        project.calendars[0].name = "Office"
        XCTAssertEqual(try bases().map { $0[0] }, [1, 1])
        project.calendars.removeFirst()
        project.reschedule()
        XCTAssertEqual(try bases(), [[2, guids[2]!], [2, guids[2]!]])
    }

    func testRowsThePlanHasNoPlaceForStay() throws {
        var file = try MadeUpFile(plan())
        // Project has rows for nobody on some summaries, and an amount for the whole project on its own task.
        let own = try MadeUpFile.rows(file.data, .assignments), nobody = try XCTUnwrap(own.first { $0.value.int(AssignmentField.task) == 5 }?.key)
        try file.setValue(.assignments, nobody, AssignmentField.task, .le32(1))
        try file.setValue(.assignments, 2, AssignmentField.task, .le32(0))
        var before = try read(file)
        before.assignments.removeAll { $0.uid == 2 }
        func rows(_ project: Project) throws -> [Int: [Int?]] { try MadeUpFile.rows(over(file, project, readAs: before), .assignments).mapValues { [$0.int(AssignmentField.task), $0.int(AssignmentField.resource)] } }
        let now = try rows(before)
        XCTAssertEqual(now[nobody], [1, -65535])
        XCTAssertEqual(now[2], [0, 2])
        XCTAssertEqual(Set(now.values.compactMap { $0[0] }), [0, 1, 2, 3, 4, 5])
        // They go with what they were for.
        var project = before
        project.resources.removeAll { $0.uid == 2 }
        project.deleteTasks([1])
        project.reschedule()
        XCTAssertEqual(try rows(project).values.compactMap { $0[0] }, [5])
    }

    // MARK: Settings

    func testSettingsThePlanHasntChangedStay() throws {
        var file = try MadeUpFile(plan())
        // One only Project knows, one it writes in another way, and one the plan can't have.
        let odd: [Int: [UInt8]] = [0x240_0FF0: [1, 2, 3], ProjectKey.currencySymbol: [36, 0, 0, 0, 0, 0, 0, 0], ProjectKey.criticalSlack: [0, 0, 255, 255]]
        for (key, value) in odd { file.setSetting(key, value) }
        var project = try read(file)
        func settings() throws -> PropertyStream { try MPPFile([UInt8](over(file, project))).settings }
        for (key, value) in odd { XCTAssertEqual(try settings()[key]?.array, value, String(key, radix: 16)) }
        project.currencySymbol = "€"
        project.minutesPerDay = 420
        project.title = "Leaflet"
        let now = try settings()
        XCTAssertEqual(now[ProjectKey.currencySymbol]?.text(), "€")
        XCTAssertEqual(now[ProjectKey.minutesPerDay]?.u16(0), 420)
        XCTAssertEqual(now[ProjectKey.title]?.text(), "Leaflet")
        XCTAssertEqual(now[0x240_0FF0]?.array, [1, 2, 3])
    }
}
