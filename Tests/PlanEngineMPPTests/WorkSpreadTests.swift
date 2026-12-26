// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine
@testable import PlanEngineMPP

/// What a file says each one on a task has done and has left, and when. Project works the plan out again from it when it opens the file, so
/// a wrong one moves tasks (docs/MPP.md, 4.3). The plans named are those that show each rule.
final class WorkSpreadTests: XCTestCase {
    private var plan = Project(name: "Work", startDate: WallTime(year: 2026, month: 3, day: 2, hour: 8))

    /// In March 2026: the 2nd is a Monday.
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> WallTime { WallTime(year: 2026, month: 3, day: day, hour: hour, minute: minute) }

    /// Someone who works on these days, a material, or something money is spent on.
    private func add(_ name: String, on days: [Weekday]? = nil, type: ResourceType = .work) {
        var resource = Resource(uid: plan.resources.count + 1, name: name, type: type)
        if let days {
            let week = Dictionary(uniqueKeysWithValues: Weekday.allCases.map { ($0, days.contains($0) ? DaySchedule.standard : .nonWorking) })
            resource.calendarUID = 50 + resource.uid
            plan.calendars.append(ProjectCalendar(uid: 50 + resource.uid, name: name, week: week))
        }
        plan.resources.append(resource)
    }

    /// A task of this many days with these on it, each for this many days of work; so many of a material, and this much money.
    @discardableResult
    private func add(_ days: Int, _ people: [(String, days: Int)] = [], _ change: (inout PlanTask) -> Void = { _ in }) -> Int {
        var task = PlanTask(uid: plan.tasks.count + 1, name: "Task \(plan.tasks.count + 1)", duration: PlanDuration(minutes: days * 480))
        change(&task)
        plan.tasks.append(task)
        for (name, days) in people {
            let resource = plan.resources.first { $0.name == name }!
            let minutes = [.work: 480, .material: 60][resource.type] ?? 0
            plan.assignments.append(Assignment(uid: plan.assignments.count + 1, taskUID: task.uid, resourceUID: resource.uid, units: 1, work: days * minutes))
            if resource.type == .cost { plan.assignments[plan.assignments.count - 1].costAmount = Double(days) }
        }
        return task.uid
    }

    /// The rows of a task, by the name of the resource.
    private func byName(_ uid: Int, of project: Project, in file: MPPFile) -> [String: RecordTable.Row] {
        var out: [String: RecordTable.Row] = [:]
        for row in file.assignments.rows where row.int(AssignmentField.task) == uid {
            guard let own = row.int(AssignmentField.uid) else { continue }
            out[project.resources.first { $0.uid == row.int(AssignmentField.resource) }?.name ?? "nobody"] = file.assignments.row(row, uid: own)
        }
        return out
    }

    /// What the rows of a task say, by the name of the resource: hours of work done in hours of time, the same of what is left, how far it has
    /// got and when it goes on.
    private func said(_ uid: Int, of project: Project? = nil) throws -> [String: String] {
        let project = project ?? plan
        let file = try MPPFile(Array(MPPWriter.data(project, template: RoundTripTests.blank)))
        func hours(_ value: Bytes?) -> String {
            guard let value, let work = value.double(16), let time = value.u32(24) else { return "-" }
            func text(_ hours: Double) -> String { hours == hours.rounded() ? "\(Int(hours))" : "\(hours)" }
            return "\(text(work / 60_000)) in \(text(Double(time) / 4800))"
        }
        func date(_ row: RecordTable.Row, _ field: Int) -> String {
            row.date(field).map { let m = $0.minuteOfDay % 60; return "\($0.dayIndex - at(1, 0).dayIndex + 1)/\($0.minuteOfDay / 60)" + (m > 0 ? ":\(m)" : "") } ?? "-"
        }
        var out: [String: String] = [:]
        for (name, row) in byName(uid, of: project, in: file) {
            out[name] = "\(hours(row.own[AssignmentField.actualSpread])), \(hours(row.own[AssignmentField.remainingSpread])), \(date(row, AssignmentField.stop)), \(date(row, AssignmentField.resume))"
        }
        return out
    }

    /// Material is used while any of the people on the task has time, the one who is done with it too, and not while the project works
    /// (H-119 Task 6, H-201 Task 17, H-1500 Task 18). On its own it goes by the task.
    func testMaterialGoesByItsPeoplesTime() throws {
        add("Ann", on: [.monday, .tuesday, .wednesday])
        add("Lee", on: [.thursday])
        add("Paint", type: .material)
        let one = add(4, [("Ann", 4), ("Paint", 3)]), both = add(5, [("Ann", 3), ("Lee", 2), ("Paint", 3)]), alone = add(4, [("Paint", 3)])
        plan.reschedule()
        XCTAssertEqual(plan.task(uid: one)?.finish, at(9, 17))
        XCTAssertEqual(try said(one), ["Ann": "-, 32 in 32, 2/8, 2/8", "Paint": "-, 3 in 32, 2/8, 2/8"])
        // Ann is done on the 4th and Lee on the 12th.
        XCTAssertEqual(plan.task(uid: both)?.finish, at(12, 17))
        XCTAssertEqual(try said(both), ["Ann": "-, 24 in 24, 2/8, 2/8", "Lee": "-, 16 in 16, 5/8, 5/8", "Paint": "-, 3 in 64, 2/8, 2/8"])
        XCTAssertEqual(try said(alone), ["Paint": "-, 3 in 32, 2/8, 2/8"])
    }

    /// Of a material the file has as much as is used, not what whole minutes of work make of it, and one that isn't used has no time.
    func testMaterialHasItsExactAmount() throws {
        add("Ann")
        add("Paint", type: .material)
        let some = add(4, [("Ann", 4), ("Paint", 1)]), none = add(4, [("Ann", 4), ("Paint", 0)])
        plan.assignments[1].units = 0.33
        plan.assignments[1].work = 20
        plan.assignments[3].units = 0
        plan.reschedule()
        plan.setPercentComplete(some, 50)
        let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank))), row = try XCTUnwrap(byName(some, of: plan, in: file)["Paint"])
        XCTAssertEqual([AssignmentField.work, AssignmentField.actualWork, AssignmentField.remainingWork].map { row.double($0) }, [19_800, 9_900, 9_900])
        XCTAssertEqual(row.own[AssignmentField.remainingSpread]?.double(16), 9_900)
        XCTAssertEqual(file.resources.rows.first { $0.int(ResourceField.uid) == 2 }?.double(ResourceField.work), 19_800)
        XCTAssertEqual(try said(none), ["Ann": "-, 32 in 32, 2/8, 2/8", "Paint": "-, 0 in 0, 2/8, 2/8"])
        let read = try RoundTripTests.roundTrip(plan).project
        XCTAssertEqual(read.assignments.map(\.units), [1, 0.33, 1, 0])
        XCTAssertEqual(read.assignments.map(\.work), plan.assignments.map(\.work))
    }

    /// What everyone has done goes by one moment, when the task's time done was over: Ann has then done all of hers and Lee none
    /// (H-642 Task 13, H-405 Task 8).
    func testEachHasDoneWhatTheirTimeAllowed() throws {
        add("Ann", on: [.monday, .tuesday, .wednesday])
        add("Lee", on: [.thursday, .friday])
        add("Paint", type: .material)
        let job = add(6, [("Ann", 3), ("Lee", 3), ("Paint", 3)])
        plan.reschedule()
        plan.setPercentComplete(job, 50)
        XCTAssertEqual(try said(job), ["Ann": "24 in 24, 0 in 0, 4/17, 4/17", "Lee": "-, 24 in 24, 5/8, 5/8", "Paint": "1 in 24, 2 in 48, 4/17, 5/8"])
        plan.setPercentComplete(job, 100)
        XCTAssertEqual(try said(job), ["Ann": "24 in 24, 0 in 0, 4/17, 4/17", "Lee": "24 in 24, 0 in 0, 12/17, 12/17", "Paint": "3 in 72, 0 in 0, 12/17, 12/17"])
    }

    /// A fixed duration under way takes a wait for its links into its duration (SPEC 6.5). What is left then goes on after the wait, for the
    /// people and the material on it and where nobody is on it (H-604 Task 10, H-1500 Task 17, H-1560 Task 9).
    func testWhatIsLeftOfALongerDurationWaits() throws {
        add("Ann")
        add("Paint", type: .material)
        let first = add(1)
        let jobs = [[], [("Ann", 2), ("Paint", 2)], [("Paint", 2)]].map { people in
            add(2, people) { $0.type = .fixedDuration; $0.predecessors = [Dependency(predecessorUID: first)]; $0.actualStart = self.at(2, 8) }
        }
        plan.reschedule()
        for job in jobs { plan.setPercentComplete(job, 50) }
        plan.setDuration(first, PlanDuration(minutes: 3 * 480))
        for job in jobs { XCTAssertEqual(plan.task(uid: job)?.finish, at(5, 17)) }
        XCTAssertEqual(try jobs.map { try said($0) }, [
            ["nobody": "8 in 8, 8 in 8, 2/17, 5/8"], ["Ann": "8 in 8, 8 in 8, 2/17, 5/8", "Paint": "1 in 8, 1 in 8, 2/17, 5/8"], ["Paint": "1 in 8, 1 in 8, 2/17, 5/8"],
        ])
    }

    /// On a manually scheduled task everyone has as long as their work takes, whatever its dates, and what is on it as long as the longest of them
    /// (H-303 Task 30, H-305 Task 20, H-026 Task 25).
    func testManualTasksTakeTheirPeoplesOwnTime() throws {
        add("Ann")
        add("Lee")
        add("Paint", type: .material)
        let job = add(4, [("Ann", 2), ("Lee", 6), ("Paint", 3)]) { $0.isManual = true; $0.manualStart = self.at(2, 8); $0.manualFinish = self.at(5, 17) }
        plan.reschedule()
        XCTAssertEqual(try said(job), ["Ann": "-, 16 in 16, 2/8, 2/8", "Lee": "-, 48 in 48, 2/8, 2/8", "Paint": "-, 3 in 48, 2/8, 2/8"])
    }

    /// The day off a manually scheduled task starts on counts for the people on it too, and their work is even when it is read back
    /// (H-143 Task 33, H-762 Task 15).
    func testAManualTaskStartsOnADayOff() throws {
        add("Ann")
        let job = add(3, [("Ann", 3)]) { $0.isManual = true; $0.manualStart = self.at(7, 8) }
        plan.reschedule()
        plan.setPercentComplete(job, 50)
        XCTAssertEqual(plan.task(uid: job)?.finish, at(10, 17))
        XCTAssertEqual(try said(job), ["Ann": "12 in 12, 12 in 12, 9/12, 9/13"])
        let read = try RoundTripTests.roundTrip(plan).project
        XCTAssertNil(read.assignments[0].customShape)
        XCTAssertEqual(read.task(uid: job)?.finish, at(10, 17))
        XCTAssertEqual(read.task(uid: job)?.splits, [])
    }

    /// Someone who has nothing to do on a task has no time on it either, and a task nobody is on that was put on a day off begins on the next
    /// working day (H-301 Task 24, H-309 Task 4).
    func testNothingToDo() throws {
        add("Ann")
        let job = add(2, [("Ann", 0)]) { $0.type = .fixedDuration }
        let late = add(2) { $0.constraint = Constraint(.mustStartOn, date: self.at(7, 8)) }
        plan.reschedule()
        plan.assignments[0].work = 0
        plan.assignments[0].finish = plan.assignments[0].start
        plan.reschedule()
        XCTAssertEqual(plan.task(uid: job)?.finish, at(3, 17))
        XCTAssertEqual(try said(job), ["Ann": "-, 0 in 0, 2/8, 2/8"])
        XCTAssertEqual(plan.task(uid: late)?.start, at(7, 8))
        XCTAssertEqual(try said(late), ["nobody": "-, 16 in 16, 9/8, 9/8"])
    }

    /// Money by itself goes by its task: it has done as much of its little work as the task has, stops with it, and waits with what is left.
    func testMoneyByItselfGoesByItsTask() throws {
        add("Fees", type: .cost)
        add("Travel", type: .cost)
        let job = add(5, [("Fees", 500), ("Travel", 0)])
        plan.reschedule()
        XCTAssertEqual(try said(job), ["Fees": "-, 0.05 in 40, 2/8, 2/8", "Travel": "-, 0.024 in 40, 2/8, 2/8"])
        plan.setPercentComplete(job, 40)
        XCTAssertEqual(try said(job), ["Fees": "0.02 in 16, 0.03 in 24, 3/17, 4/8", "Travel": "0.0096 in 16, 0.0144 in 24, 3/17, 4/8"])
        // Some of what is left, and then a day with nothing.
        plan.setSplits([job: [TaskSplit(offset: 1440, length: 480)]])
        XCTAssertEqual(try said(job), ["Fees": "0.02 in 16, 0.03 in 32, 3/17, 4/8", "Travel": "0.0096 in 16, 0.0144 in 32, 3/17, 4/8"])
        // Nothing for a day, and then all that is left.
        plan.setSplits([job: [TaskSplit(offset: 960, length: 480)]])
        XCTAssertEqual(try said(job), ["Fees": "0.02 in 16, 0.03 in 24, 3/17, 5/8", "Travel": "0.0096 in 16, 0.0144 in 24, 3/17, 5/8"])
        let read = try RoundTripTests.roundTrip(plan).project
        XCTAssertEqual(read.tasks[0].splits, plan.tasks[0].splits)
        XCTAssertEqual(read.assignments.map(\.costAmount), [500, 0])
        plan.setPercentComplete(job, 100)
        XCTAssertEqual(try said(job), ["Fees": "0.05 in 48, 0 in 0, 9/17, 9/17", "Travel": "0.024 in 48, 0 in 0, 9/17, 9/17"])
    }

    /// Beside people or material money has done as much as is spent of it, however far the task is, and the task doesn't go by it.
    func testMoneyBesideOthersGoesByWhatIsSpent() throws {
        add("Ann")
        add("Fees", type: .cost)
        add("Travel", type: .cost)
        let job = add(5, [("Ann", 5), ("Fees", 500), ("Travel", 0)])
        plan.reschedule()
        func check(_ expected: [String: String], _ message: String) throws {
            XCTAssertEqual(try said(job), expected, message)
            let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank)))
            let task = try XCTUnwrap(file.tasks.rows.first { $0.int(TaskField.uid) == job }), rows = byName(job, of: plan, in: file), ann = try XCTUnwrap(rows["Ann"])
            XCTAssertEqual([task.date(TaskField.stop), task.date(TaskField.resume)], [ann.date(AssignmentField.stop), ann.date(AssignmentField.resume)], message)
        }
        plan.setPercentComplete(job, 40)
        plan.assignments[1].actualCost = 0
        try check(["Ann": "16 in 16, 24 in 24, 3/17, 4/8", "Fees": "-, 0.05 in 40, 2/8, 2/8", "Travel": "-, 0.024 in 40, 2/8, 2/8"], "none spent")
        plan.assignments[1].actualCost = 300
        try check(["Ann": "16 in 16, 24 in 24, 3/17, 4/8", "Fees": "0.03 in 24, 0.02 in 16, 4/17, 5/8", "Travel": "-, 0.024 in 40, 2/8, 2/8"], "some spent")
        // Money stops with the task, but doesn't wait with what is left of it.
        plan.setSplits([job: [TaskSplit(offset: 1440, length: 2400)]])
        plan.assignments[1].actualCost = 0
        try check(["Ann": "16 in 16, 24 in 64, 3/17, 4/8", "Fees": "-, 0.05 in 80, 2/8, 2/8", "Travel": "-, 0.024 in 80, 2/8, 2/8"], "stops")
        plan.setSplits([job: [TaskSplit(offset: 960, length: 2400)]])
        plan.assignments[1].actualCost = 0
        XCTAssertEqual(plan.assignments[1].finish, at(13, 17))
        try check(["Ann": "16 in 16, 24 in 24, 3/17, 11/8", "Fees": "-, 0.05 in 40, 2/8, 2/8", "Travel": "-, 0.024 in 40, 2/8, 2/8"], "goes on later")
        plan.setSplits([job: []])
        plan.setPercentComplete(job, 100)
        plan.assignments[1].actualCost = 0
        try check(["Ann": "40 in 40, 0 in 0, 6/17, 6/17", "Fees": "-, 0.05 in 40, 2/8, 2/8", "Travel": "-, 0.024 in 40, 2/8, 2/8"], "the task is finished")
        plan.assignments[1].actualCost = 500
        try check(["Ann": "40 in 40, 0 in 0, 6/17, 6/17", "Fees": "0.05 in 40, 0 in 0, 6/17, 6/17", "Travel": "-, 0.024 in 40, 2/8, 2/8"], "all spent")
    }

    /// Money beside others lasts as long as the task does by the task's own calendar, whenever the others work. Its rate holds until a day after
    /// the task's finish: Project drops what is left to spend after that.
    func testMoneyTakesItsTasksOwnTime() throws {
        plan.calendars.append(.twentyFourHours(uid: 50))
        plan.calendarUID = 50
        add("Ann", on: [.monday, .tuesday, .wednesday, .thursday, .friday])
        add("Fees", type: .cost)
        let job = add(5, [("Ann", 5), ("Fees", 500)])
        plan.reschedule()
        plan.setPercentComplete(job, 40)
        plan.assignments[1].actualCost = 200
        XCTAssertEqual(plan.task(uid: job)?.finish, at(6, 17))
        XCTAssertEqual(try said(job), ["Ann": "16 in 16, 24 in 24, 3/17, 4/8", "Fees": "0.02 in 16, 0.03 in 24, 3/0, 3/0"])
        let fees = try XCTUnwrap(byName(job, of: plan, in: MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank))))["Fees"])
        XCTAssertEqual([fees.date(AssignmentField.start), fees.date(AssignmentField.finish)], [at(2, 8), at(4, 0)])
        XCTAssertEqual(fees.own[652]?.u32(56), (1440 + 4 * 1440 + 540) * 10)
    }

    /// The flags and the rate that go with money, exactly as Project has them, and that someone or a material without any work is done when
    /// the task is.
    func testFlagsOfMoneyAndOfNoWork() throws {
        for name in ["Ann", "Lee"] { add(name) }
        add("Paint", type: .material)
        add("Fees", type: .cost)
        add("Travel", type: .cost)
        let job = add(5, [("Ann", 5), ("Lee", 0), ("Paint", 0), ("Fees", 500), ("Travel", 0)]) { $0.type = .fixedDuration }, alone = add(1)
        plan.reschedule()
        for index in [1, 2] {
            plan.assignments[index].work = 0
            plan.assignments[index].finish = plan.assignments[index].start
        }
        plan.assignments[2].units = 0
        plan.reschedule()
        func flags(_ field: Int) throws -> [String] {
            let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank)))
            return [job, alone].flatMap { byName($0, of: plan, in: file) }.filter { $0.value.flag(field) == true }.map(\.key).sorted()
        }
        XCTAssertEqual(try flags(AssignmentField.isTimedCost), ["Fees", "Travel"])
        XCTAssertEqual(try flags(AssignmentField.hasAmount), ["Fees"])
        XCTAssertEqual(try flags(AssignmentField.isSomeone), ["Ann", "Fees", "Lee", "Paint", "Travel"])
        XCTAssertEqual(try [41, 42].map(flags), [[], []])
        plan.setPercentComplete(job, 100)
        for index in plan.assignments.indices { plan.assignments[index].actualCost = 0 }
        XCTAssertEqual(try [41, 42].map(flags), [["Ann", "Lee", "Paint"], ["Ann", "Lee", "Paint"]])
        let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank))), rows = byName(job, of: plan, in: file)
        for name in ["Lee", "Paint"] { XCTAssertTrue(rows[name]?.own[AssignmentField.actualSpread] == nil, name) }
        // Units at work, without the noise of dividing.
        XCTAssertEqual(rows["Fees"]?.own[AssignmentField.remainingSpread]?.double(8), 200)
        XCTAssertEqual(rows["Travel"]?.own[AssignmentField.remainingSpread]?.double(8), 96)
        // The rate of an amount holds until a day after the time it lasts.
        XCTAssertEqual(rows["Fees"]?.own[652]?.u16(0), 2)
        XCTAssertEqual(rows["Fees"]?.own[652]?.double(16), 1)
        XCTAssertEqual(rows["Fees"]?.own[652]?.u32(56), 38_400)
        XCTAssertEqual(rows["Travel"]?.own[652]?.u16(0), 1)
        XCTAssertEqual(rows["Travel"]?.own[652]?.double(16), 0)
        // That of one which falls due at the start or the end never ends.
        for accrual in [CostAccrual.start, .end] {
            plan.resources[3].accrual = accrual
            let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank))), rate = byName(job, of: plan, in: file)["Fees"]?.own[652]
            XCTAssertEqual(rate?.u16(0), 1)
            XCTAssertEqual(rate?.double(16), 1)
        }
        plan.resources[3].accrual = .prorated
        // Project has a mark for what somebody typed as spent, as it never is by itself beside others.
        XCTAssertEqual(try ["Ann", "Fees"].map { rows[$0]?.int(AssignmentField.marks) }, [0, 0])
        plan.assignments[3].actualCost = 200
        let spent = try byName(job, of: plan, in: MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank))))
        XCTAssertEqual(["Ann", "Fees", "Travel"].map { spent[$0]?.int(AssignmentField.marks) }, [0, 0x4000, 0])
    }

    /// On a milestone an amount is all there is: Project gives it no work, and a rate that never ends. By itself it is spent when the milestone
    /// is reached.
    func testMoneyOnAMilestone() throws {
        add("Ann")
        add("Fees", type: .cost)
        let alone = add(0, [("Fees", 500)]), beside = add(0, [("Fees", 500), ("Ann", 0)])
        plan.reschedule()
        func check(_ uid: Int, _ values: [Double?], isDone: Bool, _ message: String) throws {
            let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank))), row = try XCTUnwrap(byName(uid, of: plan, in: file)["Fees"])
            XCTAssertEqual([AssignmentField.work, AssignmentField.cost, AssignmentField.actualCost, AssignmentField.remainingCost].map { row.double($0) }, values, message)
            XCTAssertEqual([41, 42, AssignmentField.hasAmount, AssignmentField.isTimedCost].map { row.flag($0) }, [isDone, isDone, true, false], message)
            XCTAssertEqual([row.own[652]?.u16(0), row.own[652]?.double(16).map { Int($0) }], [1, 1], message)
            XCTAssertEqual(row.own[AssignmentField.remainingSpread]?.double(16), 0, message)
            XCTAssertTrue(row.own[AssignmentField.actualSpread] == nil, message)
        }
        for uid in [alone, beside] { try check(uid, [0, 50_000, 0, 50_000], isDone: false, "not reached") }
        for uid in [alone, beside] { plan.setPercentComplete(uid, 100) }
        plan.assignments[1].actualCost = 0
        try check(alone, [0, 50_000, 50_000, 0], isDone: true, "reached")
        try check(beside, [0, 50_000, 0, 50_000], isDone: false, "reached, nothing spent")
        plan.assignments[1].actualCost = 500
        try check(beside, [0, 50_000, 50_000, 0], isDone: true, "reached, and spent")
        XCTAssertEqual(try RoundTripTests.roundTrip(plan).project.assignments.map(\.actualCost), [500, 500, 0])
    }

    /// A material on a milestone keeps its units and its cost, and when the milestone is reached it is finished with none of its work done.
    /// The units are the work divided, to the last digit: one digit off, and Project works the row out again and leaves its cost out.
    func testMaterialOnAMilestone() throws {
        add("Paint", type: .material)
        plan.resources[0].standardRate = 200
        let sizes = [3, 2.33, 7.0 / 3]
        for size in sizes {
            add(0, [("Paint", 1)])
            plan.assignments[plan.assignments.count - 1].units = size
            plan.assignments[plan.assignments.count - 1].work = Int((size * 60).rounded())
        }
        plan.reschedule()
        for percent in [0, 100] {
            for uid in 1...3 { plan.setPercentComplete(uid, percent) }
            let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank)))
            for (uid, size) in zip(1..., sizes) {
                let row = try XCTUnwrap(byName(uid, of: plan, in: file)["Paint"]), work = (size * 60_000).rounded(), cost = (size * 2_000_000).rounded() / 100, message = "\(size) at \(percent) %"
                XCTAssertEqual([AssignmentField.work, AssignmentField.actualWork, AssignmentField.remainingWork].map { row.double($0) }, [work, 0, work], message)
                XCTAssertEqual(row.double(AssignmentField.units), work / 6, message)
                XCTAssertEqual([AssignmentField.cost, AssignmentField.actualCost].map { row.double($0) }, [cost, percent == 100 ? cost : 0], message)
                XCTAssertEqual([AssignmentField.isStarted, AssignmentField.isFinished].map { row.flag($0) }, [percent == 100, percent == 100], message)
                XCTAssertEqual(row.own[AssignmentField.actualSpread]?.u16(0), percent == 100 ? 0 : nil, message)
                XCTAssertEqual(row.own[AssignmentField.remainingSpread]?.double(16), 0, message)
            }
        }
    }

    /// An amount on a phase goes by what is spent of it, with others there or not: the phase's progress is that of its tasks.
    func testMoneyOnAPhaseGoesByWhatIsSpent() throws {
        add("Ann")
        add("Fees", type: .cost)
        let phase = add(0, [("Fees", 500)])
        for _ in 0..<2 { add(5, [("Ann", 5)]) { $0.outlineLevel = 2 } }
        plan.tasks[2].predecessors = [Dependency(predecessorUID: 2)]
        plan.reschedule()
        plan.setPercentComplete(2, 80)
        XCTAssertEqual(plan.task(uid: phase)?.percentComplete, 40)
        for (spent, expected) in [(0.0, "-, 0.05 in 80, 2/8, 2/8"), (125, "0.0125 in 20, 0.0375 in 60, 4/12, 4/13"), (500, "0.05 in 80, 0 in 0, 13/17, 13/17")] {
            plan.assignments[0].actualCost = spent
            XCTAssertEqual(try said(phase), ["Fees": expected])
            let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank)))
            XCTAssertEqual(byName(phase, of: plan, in: file)["Fees"]?.int(AssignmentField.marks), 0)
        }
    }

    /// A task that has begun and done nothing has begun for everyone who starts with it, whatever they do on it, and for nobody who comes later.
    /// Project looks nowhere else for its actual start.
    func testATaskThatHasOnlyBegun() throws {
        for name in ["Ann", "Ben", "Lee"] { add(name) }
        add("Paint", type: .material)
        add("Fees", type: .cost)
        let all = add(5, [("Ann", 5), ("Ben", 3), ("Lee", 0), ("Paint", 2), ("Fees", 500)])
        let alone = [add(5, [("Paint", 2)]), add(5, [("Fees", 500)]), add(5)], later = add(5, [("Ann", 5)]), last = add(10)
        plan.assignments[1].delay = 960
        for uid in [all] + alone { plan.edit(uid) { $0.actualStart = self.at(2, 8) } }
        plan.reschedule()
        XCTAssertEqual(plan.assignments[1].start, at(4, 8))
        XCTAssertEqual(plan.task(uid: last)?.totalSlack, 0)
        func rows(_ uid: Int) throws -> [String: RecordTable.Row] { try byName(uid, of: plan, in: MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank)))) }
        func check(_ uid: Int, _ begun: [String], _ others: [String], _ message: String) throws {
            let rows = try rows(uid)
            XCTAssertEqual(rows.filter { $0.value.flag(AssignmentField.isStarted) == true }.map(\.key).sorted(), begun, message)
            XCTAssertEqual(rows.keys.sorted(), (begun + others).sorted(), message)
            for (name, row) in rows {
                XCTAssertEqual(row.flag(AssignmentField.isFinished), false, "\(message), \(name)")
                XCTAssertEqual(row.own[AssignmentField.actualSpread]?.u16(0), begun.contains(name) ? 0 : nil, "\(message), \(name)")
                XCTAssertTrue(row.own[AssignmentField.workingWindows] == nil, "\(message), \(name)")
                XCTAssertEqual(row.int(AssignmentField.marks), 0, "\(message), \(name)")
            }
        }
        try check(all, ["Ann", "Fees", "Lee", "Paint"], ["Ben"], "all of them")
        try check(alone[0], ["Paint"], [], "a material")
        try check(alone[1], ["Fees"], [], "money")
        try check(alone[2], ["nobody"], [], "nobody")
        try check(later, [], ["Ann"], "one that hasn't begun")
        let read = try RoundTripTests.roundTrip(plan).project
        XCTAssertEqual(read.tasks.map(\.actualStart), [at(2, 8), at(2, 8), at(2, 8), at(2, 8), nil, nil])
        // Project has no slack at the start of what has begun.
        XCTAssertEqual(read.tasks.map(\.totalSlack), plan.tasks.map(\.totalSlack))
        let tasks = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank))).tasks.rows
        XCTAssertEqual([all, later].map { uid in tasks.first { $0.int(TaskField.uid) == uid }?.int(TaskField.startSlack) }, [0, 24_000])

        // Once something is done, the others haven't begun.
        plan.assignments[4].actualCost = 200
        let spent = try rows(all)
        XCTAssertEqual(spent.filter { $0.value.flag(AssignmentField.isStarted) == true }.map(\.key), ["Fees"])
        XCTAssertTrue(spent["Ann"]?.own[AssignmentField.actualSpread] == nil)

        // Someone with nothing to do has done nothing, however far the task is.
        let idle = add(5, [("Lee", 0)])
        plan.edit(idle) { $0.percentComplete = 40 }
        plan.reschedule()
        try check(idle, ["Lee"], [], "nothing to do")
    }

    /// So much of a material by the day or the week has the unit of time beside it.
    func testMaterialByTheDay() throws {
        add("Ann")
        add("Paint", type: .material)
        let job = add(5, [("Ann", 5), ("Paint", 10)])
        plan.assignments[1].units = 0.25
        plan.assignments[1].passThrough.set("RateScale", "3", in: .assignment)
        plan.reschedule()
        let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank))), rows = byName(job, of: plan, in: file), paint = try XCTUnwrap(rows["Paint"])
        XCTAssertEqual(["Ann", "Paint"].map { rows[$0]?.int(AssignmentField.rateScale) }, [0, 3])
        XCTAssertEqual([AssignmentField.units, AssignmentField.work].map { paint.double($0) }, [2_500, 600_000])
        XCTAssertEqual(paint.int(AssignmentField.marks), 0)
        let read = try RoundTripTests.roundTrip(plan).project
        XCTAssertEqual(read.assignments.map { $0.passThrough.value("RateScale") }, [nil, "3"])
        XCTAssertEqual(read.assignments.map(\.work), [2400, 600])
    }

    /// Where levelling stopped a task while someone on it had nothing to do anyway, theirs is one stop and all of it levelling's
    /// (twice H-086 Task 14, H-359 Task 5).
    func testSomeonesLongerStopIsLevellingsToo() throws {
        add("Ann")
        add("Lee")
        let job = add(3, [("Ann", 2), ("Lee", 3)])
        plan.assignments[0].customShape = WorkShape(shares: [(480, 1), (480, 0), (480, 1)])
        plan.reschedule()
        plan.setSplits([job: [TaskSplit(offset: 960, length: 480, levelingLength: 480)]])
        let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank)))
        let steps = try file.assignments.rows.map { row in try XCTUnwrap(WorkSpreadBytes.read(file.assignments.row(row, uid: row.int(AssignmentField.uid)!))).left }
        XCTAssertEqual(steps, [
            [.init(minutes: 480, work: 480), .init(minutes: 960, work: 0, isLeveling: true), .init(minutes: 480, work: 480)],
            [.init(minutes: 960, work: 960), .init(minutes: 480, work: 0, isLeveling: true), .init(minutes: 480, work: 480)],
        ])
        let read = try RoundTripTests.roundTrip(plan).project
        XCTAssertEqual(read.tasks[0].splits, plan.tasks[0].splits)
        XCTAssertEqual(read.assignments.map(\.customShape), plan.assignments.map(\.customShape))
    }

    /// A summary of milestones is one too, as Project has it.
    func testASummaryOfNoLengthIsAMilestone() throws {
        for days in [0, 1] {
            plan.tasks = []
            let phase = add(0), sign = add(days) { $0.outlineLevel = 2 }
            plan.reschedule()
            let file = try MPPFile(Array(MPPWriter.data(plan, template: RoundTripTests.blank)))
            for uid in [phase, sign] {
                let row = try XCTUnwrap(file.tasks.rows.first { $0.int(TaskField.uid) == uid })
                XCTAssertEqual(row.flag(TaskField.milestone), days == 0, "\(uid)")
            }
            XCTAssertEqual(String(decoding: MSPDIWriter.data(plan), as: UTF8.self).components(separatedBy: "<Milestone>1</Milestone>").count - 1, days == 0 ? 2 : 0)
        }
    }

    /// A milestone under way that waits for its links and became longer has done nothing: it waits from its start (H-264 Task 6, H-359 Task 29).
    func testAMilestoneUnderWayWaits() throws {
        let first = add(1), done = add(0) { $0.predecessors = [Dependency(predecessorUID: first)] }
        plan.reschedule()
        plan.edit(done) { $0.actualStart = $0.start; $0.percentComplete = 50 }
        plan.setDuration(first, PlanDuration(minutes: 3 * 480))
        let task = try XCTUnwrap(plan.task(uid: done))
        XCTAssertEqual([task.start, task.finish], [at(2, 17), at(6, 17)])
        XCTAssertEqual(task.percentComplete, 0)
        XCTAssertEqual(task.splits, [TaskSplit(offset: 0, length: 960)])
        XCTAssertEqual(try said(done), ["nobody": "0 in 0, 16 in 16, 2/17, 5/8"])
        let xml = String(decoding: MSPDIWriter.data(plan), as: UTF8.self)
        for element in ["<Stop>2026-03-02T17:00:00</Stop>", "<Resume>2026-03-05T08:00:00</Resume>"] { XCTAssertTrue(xml.contains(element), element) }
        for read in [try RoundTripTests.roundTrip(plan).project, try MSPDIReader.read(MSPDIWriter.data(plan)).project] {
            var read = read
            for what in ["read", "scheduled"] {
                let after = try XCTUnwrap(read.task(uid: done))
                XCTAssertEqual([after.start, after.finish], [task.start, task.finish], what)
                XCTAssertEqual(after.splits, task.splits, what)
                read.reschedule()
            }
            // It goes on as early as its links let it.
            read.setDuration(first, PlanDuration(minutes: 2 * 480))
            XCTAssertEqual(read.task(uid: done)?.finish, at(5, 17))
        }
    }

    /// What is left at one pace is in the opening values, and some files have nothing after them.
    func testWhatIsLeftMayEndAfterItsOpeningValues() throws {
        add("Ann", on: [.monday, .tuesday, .wednesday, .thursday, .friday])
        let uid = add(4, [("Ann", 4)]) {
            $0.actualStart = self.at(2, 8)
            $0.percentComplete = 50
            $0.splits = [TaskSplit(offset: 960, length: 480)]
        }
        plan.reschedule()
        XCTAssertEqual(plan.task(uid: uid)?.finish, at(6, 17))
        var file = try MadeUpFile(plan)
        let row = try XCTUnwrap(MadeUpFile.rows(file.data, .assignments).first { $0.value.int(AssignmentField.task) == uid })
        try file.setOwn(.assignments, row.key, AssignmentField.remainingSpread, Array(try XCTUnwrap(row.value.own[AssignmentField.remainingSpread]).array.prefix(44)))
        var read = try MPPReader.read(file.data).project
        XCTAssertEqual(read.task(uid: uid)?.splits, plan.task(uid: uid)?.splits)
        read.reschedule()
        XCTAssertEqual(read.task(uid: uid)?.finish, at(6, 17))
    }
}

private extension Project {
    mutating func edit(_ uid: Int, _ change: (inout PlanTask) -> Void) { change(&tasks[taskIndex(uid: uid)!]) }
}
