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

    /// Someone who works on these days, or a material.
    private func add(_ name: String, on days: [Weekday]? = nil, type: ResourceType = .work) {
        var resource = Resource(uid: plan.resources.count + 1, name: name, type: type)
        if let days {
            let week = Dictionary(uniqueKeysWithValues: Weekday.allCases.map { ($0, days.contains($0) ? DaySchedule.standard : .nonWorking) })
            resource.calendarUID = 50 + resource.uid
            plan.calendars.append(ProjectCalendar(uid: 50 + resource.uid, name: name, week: week))
        }
        plan.resources.append(resource)
    }

    /// A task of this many days with these on it, each for this many days of work; so many of a material.
    @discardableResult
    private func add(_ days: Int, _ people: [(String, days: Int)] = [], _ change: (inout PlanTask) -> Void = { _ in }) -> Int {
        var task = PlanTask(uid: plan.tasks.count + 1, name: "Task \(plan.tasks.count + 1)", duration: PlanDuration(minutes: days * 480))
        change(&task)
        plan.tasks.append(task)
        for (name, days) in people {
            let resource = plan.resources.first { $0.name == name }!
            plan.assignments.append(Assignment(uid: plan.assignments.count + 1, taskUID: task.uid, resourceUID: resource.uid, units: 1,
                                               work: days * (resource.type == .work ? 480 : 60)))
        }
        return task.uid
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
        for row in file.assignments.rows where row.int(AssignmentField.task) == uid {
            guard let own = row.int(AssignmentField.uid) else { continue }
            let row = file.assignments.row(row, uid: own), name = project.resources.first { $0.uid == row.int(AssignmentField.resource) }?.name ?? "nobody"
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
}

private extension Project {
    mutating func edit(_ uid: Int, _ change: (inout PlanTask) -> Void) { change(&tasks[taskIndex(uid: uid)!]) }
}
