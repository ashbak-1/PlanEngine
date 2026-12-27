// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

final class ResourceCalendarTests: XCTestCase {
    func testLeavePushesTheFinish() {
        var a = 0
        var p = plan { p in a = p.add("A", 3) }
        let pat = p.addResource(name: "Pat")
        p.assign(resource: pat, to: a)
        XCTAssertEqual(p.t(a).finish, at(4, 17))
        p.addResourceException(pat, .holiday("Leave", on: at(3, 0)))
        XCTAssertEqual(p.t(a).start, at(2, 8))
        XCTAssertEqual(p.t(a).finish, at(5, 17), "Pat is off on Tuesday")
        XCTAssertEqual(p.resourceExceptions(pat).count, 1)
        XCTAssertNotEqual(p.resource(uid: pat)?.calendarUID, p.calendarUID, "Pat now has an own calendar")

        p.updateTask(a) { $0.ignoresResourceCalendars = true }
        XCTAssertEqual(p.t(a).finish, at(5, 17), "without a task calendar the setting does nothing (run 2b, R-004)")
    }

    func testIgnoringResourceCalendarsNeedsATaskCalendar() {
        var a = 0
        var p = plan { p in
            var sixDay = ProjectCalendar.standard(uid: 2)
            sixDay.name = "Six-day"
            sixDay.week[.saturday] = .standard
            p.calendars.append(sixDay)
            a = p.add("A", 3)
        }
        let pat = p.addResource(name: "Pat")
        p.assign(resource: pat, to: a)
        p.addResourceException(pat, .holiday("Leave", on: at(3, 0)))
        p.updateTask(a) { $0.ignoresResourceCalendars = true }
        XCTAssertEqual(p.t(a).finish, at(5, 17), "no task calendar: Pat's leave still counts")
        p.updateTask(a) { $0.calendarUID = 2 }
        XCTAssertEqual(p.t(a).finish, at(4, 17), "with a task calendar only that calendar counts")
    }

    func testTwoPeopleFinishWithTheLaterOne() {
        var a = 0
        var p = plan { p in a = p.add("A", 3) }
        let pat = p.addResource(name: "Pat")
        let sam = p.addResource(name: "Sam")
        let patWork = p.assign(resource: pat, to: a)!
        let samWork = p.assign(resource: sam, to: a)!
        p.addResourceException(pat, .holiday("Leave", on: at(3, 0)))
        XCTAssertEqual(p.t(a).finish, at(5, 17))
        XCTAssertEqual(p.assignments.first { $0.uid == patWork }?.finish, at(5, 17))
        XCTAssertEqual(p.assignments.first { $0.uid == samWork }?.finish, at(4, 17))
        p.removeResourceException(pat, at: 0)
        XCTAssertEqual(p.t(a).finish, at(4, 17))
    }

    func testTaskCalendarIsIntersectedWithTheResource() {
        var a = 0
        var p = plan { p in
            var sixDay = ProjectCalendar.standard(uid: 2)
            sixDay.name = "Six-day"
            sixDay.week[.saturday] = .standard
            p.calendars.append(sixDay)
            a = p.add("A", 6)
            p.edit(a) { $0.calendarUID = 2 }
        }
        XCTAssertEqual(p.t(a).finish, at(7, 17))
        let pat = p.addResource(name: "Pat")
        p.assign(resource: pat, to: a)
        XCTAssertEqual(p.t(a).finish, at(9, 17), "Pat does not work Saturdays")
    }
}

final class ManualTaskTests: XCTestCase {
    func testManualTaskKeepsItsStart() {
        var a = 0, b = 0, c = 0
        var p = plan { p in
            a = p.add("A", 2)
            b = p.add("B", 2, after: [a])
            c = p.add("C", 1, after: [b])
        }
        p.setManual(b, true)
        XCTAssertEqual(p.t(b).manualStart, at(4, 8))
        p.setManualStart(b, at(2, 8))
        XCTAssertEqual(p.t(b).start, at(2, 8), "the link no longer moves it")
        XCTAssertEqual(p.t(b).finish, at(3, 17))
        XCTAssertEqual(p.t(c).start, at(4, 8), "its successor follows it")
        p.setDuration(a, .days(4))
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertLessThan(p.t(a).totalSlack, 0, "A now runs into the manual task's start")
        p.setManual(b, false)
        XCTAssertEqual(p.t(b).start, at(6, 8), "back after A, which now finishes on Thursday")
        XCTAssertNil(p.t(b).manualStart)
    }
}

final class CostTests: XCTestCase {
    /// R-005: a 1-day task with $1,200 of Travel made 3 days long keeps $1,200 of Travel.
    func testDurationEditKeepsACostResourceAmount() {
        var a = 0
        var p = plan { p in a = p.add("Job", 1) }
        let travel = p.addResource(name: "Travel", type: .cost)
        let trip = p.assign(resource: travel, to: a)!
        p.setCostAmount(trip, 1200)
        p.setDuration(a, .days(3))
        XCTAssertEqual(p.assignments.first { $0.uid == trip }?.costAmount ?? 0, 1200, accuracy: 0.001)
        XCTAssertEqual(p.t(a).cost, 1200, accuracy: 0.001)
    }

    /// Run 2f, R-001: a cost resource peaks at 1, and its actual cost is not in ACWP.
    func testCostResourcePeakAndActualCostOfWorkPerformed() {
        var a = 0
        var p = plan { p in a = p.add("Job", 1) }
        let travel = p.addResource(name: "Travel", type: .cost)
        let trip = p.assign(resource: travel, to: a)!
        p.setCostAmount(trip, 100)
        p.setPercentComplete(a, 40)
        p.setStatusDate(at(31, 17))
        XCTAssertEqual(p.t(a).actualCost, 40, accuracy: 0.001)
        XCTAssertEqual(p.t(a).earnedValue.acwp, 0, accuracy: 0.001)
        XCTAssertEqual(p.assignments.first { $0.uid == trip }?.earnedValue.acwp ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(p.resource(uid: travel)!.peakUnits, 1, accuracy: 1e-9)
    }

    /// Project's files hold a material's quantity as work, an hour for each unit; without it Project starts the task when the one before it ends.
    func testAMaterialsWorkIsItsQuantity() {
        var a = 0
        var p = plan { p in a = p.add("A", 2) }
        let boxes = p.addResource(name: "Boxes", type: .material)
        let row = p.assign(resource: boxes, to: a, units: 40)!
        for (units, work) in [(40.0, 2400), (2.5, 150), (0, 0), (3, 180)] {
            p.setUnits(row, units)
            XCTAssertEqual(p.assignments[0].work, work)
            XCTAssertEqual(p.resource(uid: boxes)?.work, work)
            XCTAssertEqual(p.t(a).work, 0)
        }
    }

    func testCostsForEachKindOfResource() {
        var a = 0
        var p = plan { p in
            a = p.add("A", 2)
            p.edit(a) { $0.fixedCost = 100 }
        }
        let pat = p.addResource(name: "Pat")
        let boxes = p.addResource(name: "Boxes", type: .material)
        let travel = p.addResource(name: "Travel", type: .cost)
        var patDetails = p.resource(uid: pat)!
        patDetails.standardRate = 50
        patDetails.costPerUse = 10
        p.updateResource(patDetails)
        var boxDetails = p.resource(uid: boxes)!
        boxDetails.standardRate = 2.5
        p.updateResource(boxDetails)
        p.assign(resource: pat, to: a)
        p.assign(resource: boxes, to: a, units: 40)
        let trip = p.assign(resource: travel, to: a)!
        p.setCostAmount(trip, 250)

        XCTAssertEqual(p.resource(uid: pat)?.cost ?? 0, 810, accuracy: 0.001, "16 h × 50 + 10")
        XCTAssertEqual(p.resource(uid: pat)?.work, 960)
        XCTAssertEqual(p.resource(uid: boxes)?.cost ?? 0, 100, accuracy: 0.001, "40 × 2.50")
        XCTAssertEqual(p.t(a).cost, 1260, accuracy: 0.001)
        XCTAssertEqual(p.cost, 1260, accuracy: 0.001)
        XCTAssertEqual(p.t(a).actualCost, 0, accuracy: 0.001)

        p.setPercentComplete(a, 50)
        // Per-use cost is charged in full once the task starts (Project run 1, SPEC 5.6):
        // 10 + 50% of the other 1250.
        XCTAssertEqual(p.t(a).actualCost, 635, accuracy: 0.001)
        p.updateTask(a) { $0.fixedCostAccrual = .end }
        XCTAssertEqual(p.t(a).actualCost, 585, accuracy: 0.001, "the fixed cost of 100 comes at the end")
        p.updateTask(a) { $0.fixedCostAccrual = .start }
        XCTAssertEqual(p.t(a).actualCost, 685, accuracy: 0.001, "the fixed cost of 100 comes at the start")

        p.setBaseline(0)
        XCTAssertEqual(p.t(a).baselines[0]?.cost ?? 0, 1260, accuracy: 0.001)
    }

    func testSummaryCostAddsUp() {
        var s = 0
        var p = plan { p in
            s = p.add("S", 1)
            let a = p.add("A", 1, level: 2)
            let b = p.add("B", 1, level: 2)
            p.edit(a) { $0.fixedCost = 30 }
            p.edit(b) { $0.fixedCost = 20 }
            p.edit(s) { $0.fixedCost = 5 }
        }
        p.reschedule()
        XCTAssertEqual(p.t(s).cost, 55, accuracy: 0.001)
        XCTAssertEqual(p.cost, 55, accuracy: 0.001)
    }

    func testCostsAndRatesRoundTrip() throws {
        var a = 0
        var p = plan { p in
            a = p.add("A", 2)
            p.edit(a) {
                $0.fixedCost = 1234.56
                $0.fixedCostAccrual = .end
            }
        }
        let pat = p.addResource(name: "Pat")
        var details = p.resource(uid: pat)!
        details.standardRate = 62.5
        details.overtimeRate = 90
        details.costPerUse = 15
        p.updateResource(details)
        let travel = p.addResource(name: "Travel", type: .cost)
        p.assign(resource: pat, to: a)
        let trip = p.assign(resource: travel, to: a)!
        p.setCostAmount(trip, 400)
        let xml = MSPDIWriter.xml(p)
        let travelXML = xml.components(separatedBy: "<Name>Travel</Name>")[1].components(separatedBy: "</Resource>")[0]
        XCTAssertTrue(travelXML.contains("<Type>0</Type>"), "Project writes a cost resource as Type 0 (run 2e probe)")
        XCTAssertFalse(travelXML.contains("<MaxUnits>"), "a cost resource has no units in Project's files")
        let tripXML = xml.components(separatedBy: "<Assignment>").last { $0.contains("<ResourceUID>\(travel)</ResourceUID>") } ?? ""
        XCTAssertFalse(tripXML.contains("<Units>"), "a cost assignment has no units")
        XCTAssertTrue(tripXML.contains("<Cost>40000"), "the amount in cents")
        XCTAssertTrue(travelXML.contains("<IsCostResource>1</IsCostResource>"), "a cost resource is marked as one")
        var back = try MSPDIReader.read(Data(xml.utf8)).project
        back.reschedule()
        XCTAssertEqual(back.resources, p.resources)
        XCTAssertEqual(back.assignments, p.assignments)
        XCTAssertEqual(back.t(a).fixedCost, 1234.56, accuracy: 0.001)
        XCTAssertEqual(back.t(a).fixedCostAccrual, .end)
        XCTAssertEqual(back.t(a).cost, p.t(a).cost, accuracy: 0.001)
    }
}

final class LevellingTests: XCTestCase {
    func twoParallelTasks() -> (Project, a: Int, b: Int, pat: Int) {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 2)
            b = p.add("B", 2)
        }
        let pat = p.addResource(name: "Pat")
        p.assign(resource: pat, to: a)
        p.assign(resource: pat, to: b)
        return (p, a, b, pat)
    }

    func testOverAllocationIsFoundAndLevelled() {
        var (p, a, b, pat) = twoParallelTasks()
        XCTAssertTrue(p.resource(uid: pat)!.isOverallocated)
        XCTAssertEqual(p.resource(uid: pat)!.peakUnits, 2, accuracy: 0.001)

        let report = p.levelResources()
        XCTAssertEqual(report.delayedTasks, [b])
        XCTAssertEqual(p.t(a).start, at(2, 8))
        XCTAssertEqual(p.t(b).start, at(4, 8))
        XCTAssertEqual(p.t(b).levelingDelay, PlanDuration(minutes: 2880, unit: .days, isElapsed: true))
        XCTAssertFalse(p.resource(uid: pat)!.isOverallocated)

        p.clearLeveling()
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertTrue(p.resource(uid: pat)!.isOverallocated)
    }

    func testLoadsOfAPlanAsItStands() {
        // As in a file without them: they are worked out from the assignments, and no date moves.
        var (p, a, b, pat) = twoParallelTasks()
        let dates = [p.t(a).start, p.t(b).start]
        (p.resources[0].peakUnits, p.resources[0].isOverallocated) = (0, false)
        p.calculateResourceLoads()
        XCTAssertEqual(p.resource(uid: pat)!.peakUnits, 2, accuracy: 0.001)
        XCTAssertTrue(p.resource(uid: pat)!.isOverallocated)
        XCTAssertEqual([p.t(a).start, p.t(b).start], dates)
    }

    func testHigherPriorityGoesFirst() {
        var (p, a, b, _) = twoParallelTasks()
        p.updateTask(b) { $0.priority = 800 }
        let report = p.levelResources()
        XCTAssertEqual(report.delayedTasks, [a])
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(a).start, at(4, 8))
    }

    func testAnAssignmentAboveMaxUnitsIsReported() {
        var a = 0
        var p = plan { p in a = p.add("A", 2) }
        let pat = p.addResource(name: "Pat")
        p.assign(resource: pat, to: a, units: 1.5)
        let report = p.levelResources()
        XCTAssertTrue(report.delayedTasks.isEmpty)
        XCTAssertEqual(report.unresolved.count, 1)
        XCTAssertFalse(report.summary.isEmpty)
    }

    func testLevelingDelayRoundTrips() throws {
        var (p, _, b, _) = twoParallelTasks()
        p.levelResources()
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.contains("<LevelingDelay>28800</LevelingDelay>"), "2 elapsed days in tenths of a minute")
        XCTAssertTrue(xml.contains("<LevelingDelayFormat>8</LevelingDelayFormat>"))
        var back = try MSPDIReader.read(Data(xml.utf8)).project
        back.reschedule()
        XCTAssertEqual(back.t(b).levelingDelay, p.t(b).levelingDelay)
        XCTAssertEqual(back.t(b).start, at(4, 8))
    }
}

final class FinishSchedulingTests: XCTestCase {
    func testScheduledBackFromTheFinish() {
        var a = 0, b = 0, c = 0
        let p = plan { p in
            p.scheduleFromStart = false
            p.finishDate = at(13, 17)
            a = p.add("A", 2)
            b = p.add("B", 3, after: [a])
            c = p.add("C", 1)
            p.edit(a) { $0.constraint = Constraint(.asLateAsPossible) }
            p.edit(b) { $0.constraint = Constraint(.asLateAsPossible) }
        }
        XCTAssertEqual(p.t(b).finish, at(13, 17))
        XCTAssertEqual(p.t(b).start, at(11, 8))
        XCTAssertEqual(p.t(a).start, at(9, 8))
        XCTAssertEqual(p.startDate, at(9, 8), "the start is calculated")
        XCTAssertEqual(p.finishDate, at(13, 17), "the finish stays as entered")
        XCTAssertEqual(p.t(c).start, at(9, 8), "an As Soon As Possible task starts with the plan")
        XCTAssertTrue(p.t(a).isCritical)
    }

    func testNewTasksAreAsLateAsPossibleAndOverrunShowsNegativeSlack() {
        var p = plan { p in
            p.scheduleFromStart = false
            p.finishDate = at(13, 17)
        }
        let a = p.addTask(name: "A", duration: .days(2))
        XCTAssertEqual(p.t(a).constraint.kind, .asLateAsPossible)
        XCTAssertEqual(p.t(a).finish, at(13, 17))
        p.updateTask(a) { $0.constraint = Constraint(.startNoEarlierThan, date: at(13, 8)) }
        XCTAssertLessThan(p.t(a).totalSlack, 0)
        p.setScheduleFromStart(true)
        XCTAssertEqual(p.finishDate, p.t(a).finish)
    }
}

final class V11XMLTests: XCTestCase {
    func testManualTaskAndIgnoredResourceCalendarsRoundTrip() throws {
        var a = 0
        var p = plan { p in a = p.add("A", 2) }
        p.setManual(a, true)
        p.setManualStart(a, at(5, 8))
        p.updateTask(a) { $0.ignoresResourceCalendars = true }
        let xml = MSPDIWriter.xml(p)
        let tasks = xml[xml.range(of: "<Tasks>")!.upperBound...]
        let task = String(tasks[tasks.range(of: "<UID>\(a)</UID>")!.lowerBound...])
        let name = task.range(of: "<Name>")!.lowerBound
        let manual = task.range(of: "<Manual>1</Manual>")!.lowerBound
        let type = task.range(of: "<Type>")!.lowerBound
        XCTAssertTrue(name < manual && manual < type, "Manual sits right after Name")
        var back = try MSPDIReader.read(Data(xml.utf8)).project
        back.reschedule()
        XCTAssertTrue(back.t(a).isManual)
        XCTAssertEqual(back.t(a).start, at(5, 8))
        XCTAssertTrue(back.t(a).ignoresResourceCalendars)
    }

    /// Project 16 writes LevelingDelay in tenths of a minute whatever the format (Project
    /// run 1: 3 elapsed days is 43200 with format 8), not as Microsoft's example page shows.
    func testLevelingDelayInTenthsOfAMinute() throws {
        let result = try MSPDIReader.read(Data("""
        <Project><StartDate>2026-03-02T08:00:00</StartDate><Tasks>\
        <Task><UID>1</UID><ID>1</ID><Name>A</Name><Duration>PT8H0M0S</Duration>\
        <LevelingDelay>14400</LevelingDelay><LevelingDelayFormat>7</LevelingDelayFormat></Task>\
        <Task><UID>2</UID><ID>2</ID><Name>B</Name><Duration>PT8H0M0S</Duration>\
        <LevelingDelay>43200</LevelingDelay><LevelingDelayFormat>8</LevelingDelayFormat></Task>\
        </Tasks><Resources><Resource><UID>1</UID><ID>1</ID><Name>Fees</Name><Type>2</Type></Resource></Resources></Project>
        """.utf8))
        var p = result.project
        XCTAssertEqual(p.t(1).levelingDelay, PlanDuration(minutes: 1440, unit: .days), "3 working days")
        XCTAssertEqual(p.t(2).levelingDelay, PlanDuration(minutes: 4320, unit: .days, isElapsed: true), "3 elapsed days")
        XCTAssertEqual(p.resources.first?.type, .cost)
        p.reschedule()
        XCTAssertEqual(p.t(1).start, at(5, 8), "three working days later")
        XCTAssertEqual(p.t(2).start, at(5, 8), "three calendar days later, Thursday morning")
    }
}

final class ManualFinishTests: XCTestCase {
    func testManualTaskKeepsTheFinishItWasGivenUntilItsDurationChanges() {
        var plan = Project(startDate: WallTime(year: 2026, month: 3, day: 2, hour: 8))
        var task = PlanTask(uid: 1, name: "A", duration: .days(1))
        task.isManual = true
        task.manualStart = WallTime(year: 2026, month: 3, day: 3, hour: 8)
        task.manualFinish = WallTime(year: 2026, month: 3, day: 7, hour: 12) // a Saturday
        plan.tasks = [task]
        plan.reschedule()
        XCTAssertEqual(plan.tasks[0].finish, WallTime(year: 2026, month: 3, day: 7, hour: 12))
        plan.setDuration(1, .days(2))
        XCTAssertEqual(plan.tasks[0].finish, WallTime(year: 2026, month: 3, day: 4, hour: 17))
    }

    func testLoopsAndUnknownLinksAreNamedInTheWarnings() {
        var plan = Project(startDate: WallTime(year: 2026, month: 3, day: 2, hour: 8))
        var a = PlanTask(uid: 1, name: "A"), b = PlanTask(uid: 2, name: "B")
        a.predecessors = [Dependency(predecessorUID: 2), Dependency(predecessorUID: 9)]
        b.predecessors = [Dependency(predecessorUID: 1)]
        plan.tasks = [a, b]
        Scheduler.schedule(&plan)
        let kinds = Set(plan.scheduleWarnings.map(\.kind))
        XCTAssertTrue(kinds.contains(.unknownPredecessor(9, successor: 1)))
        XCTAssertTrue(kinds.contains(.loop(predecessor: 1, successor: 2)))
        XCTAssertTrue(kinds.contains(.loop(predecessor: 2, successor: 1)))
    }
}

/// SPEC 6.5: what is left of a started task waits for its predecessors.
final class ProgressAheadTests: XCTestCase {
    private func at(_ day: Int, _ hour: Int) -> WallTime { WallTime(year: 2026, month: 3, day: day, hour: hour) }

    /// A: Monday 2 March, 5 days. B: 4 days, started on the 3rd, after A.
    private func plan(_ percent: Int, _ type: LinkType = .finishToStart) -> Project {
        var plan = Project(startDate: at(2, 8))
        let a = PlanTask(uid: 1, name: "A", duration: .days(5))
        var b = PlanTask(uid: 2, name: "B", duration: .days(4))
        b.actualStart = at(3, 8)
        b.percentComplete = percent
        b.predecessors = [Dependency(predecessorUID: 1, type: type)]
        plan.tasks = [a, b]
        return plan
    }

    func testWhatIsLeftWaitsForThePredecessor() {
        var plan = plan(50)
        plan.reschedule()
        XCTAssertEqual(plan.tasks[1].start, at(3, 8))
        XCTAssertEqual(plan.tasks[1].finish, at(10, 17))
        XCTAssertEqual(plan.tasks[1].splits, [TaskSplit(offset: 960, length: 960)])
        XCTAssertEqual(plan.tasks[1].duration.minutes, 1920)
        XCTAssertEqual(plan.tasks[0].lateFinish, at(6, 17))
        XCTAssertTrue(plan.tasks[0].isCritical)
        // Scheduling again changes nothing, and it follows the predecessor both ways.
        let once = plan
        plan.reschedule()
        XCTAssertEqual(plan, once)
        plan.setDuration(1, .days(4))
        XCTAssertEqual(plan.tasks[1].finish, at(9, 17))
        plan.setDuration(1, .days(7))
        XCTAssertEqual(plan.tasks[1].finish, at(12, 17))
    }

    func testAnActualStartAloneOrTheOptionOffIgnoresThePredecessor() {
        var started = plan(0)
        started.reschedule()
        XCTAssertEqual(started.tasks[1].finish, at(6, 17))
        var off = plan(50)
        off.splitsInProgressTasks = false
        off.reschedule()
        XCTAssertEqual(off.tasks[1].finish, at(6, 17))
        var other = plan(50, .finishToFinish)
        other.reschedule()
        XCTAssertEqual(other.tasks[1].finish, at(6, 17))
    }
}

/// SPEC 6.12: what follows an inactive task or phase sees a zero-length task where its own links put it. The dates are
/// Microsoft Project's for the same plans.
final class InactivePassThroughTests: XCTestCase {
    /// First takes five days from Monday 2 March; Long, eight weeks, sets the plan's finish: Friday 24 April. From that finish everything is as late as possible.
    private func plan(_ rows: [(name: String, days: Double, level: Int, isActive: Bool)], _ links: [(String, String, Double)], fromFinish: Bool = false,
                      constraints: [String: Constraint] = [:]) -> Project {
        var plan = Project(startDate: WallTime(year: 2026, month: 3, day: 2, hour: 8))
        if fromFinish {
            plan.scheduleFromStart = false
            plan.finishDate = at(24, 17, month: 4)
        }
        plan.tasks = ([("First", 5, 1, true), ("Long", 40, 1, true)] + rows).enumerated().map {
            var task = PlanTask(uid: $0 + 1, name: $1.0, outlineLevel: $1.2, duration: .days($1.1))
            task.isActive = $1.3
            task.constraint = constraints[$1.0] ?? Constraint(fromFinish ? .asLateAsPossible : .asSoonAsPossible)
            return task
        }
        func index(_ name: String) -> Int { plan.tasks.firstIndex { $0.name == name }! }
        for (from, to, lag) in links { plan.tasks[index(to)].predecessors.append(Dependency(predecessorUID: index(from) + 1, lag: PlanDuration(minutes: Int(lag * 480)))) }
        plan.reschedule()
        return plan
    }

    private func check(_ plan: Project, _ name: String, _ start: WallTime, _ finish: WallTime, lateFinish: WallTime? = nil, line: UInt = #line) {
        let task = plan.tasks.first { $0.name == name }!
        XCTAssertEqual(task.start, start, name, line: line)
        XCTAssertEqual(task.finish, finish, name, line: line)
        if let lateFinish { XCTAssertEqual(task.lateFinish, lateFinish, "\(name) late", line: line) }
    }

    func testALagIntoAnInactiveTaskCountsAndOneOutOfItDoesnt() {
        for (first, second, day) in [(1.0, 0.0, 10), (0, 3, 9), (-1, -1, 6)] {
            let plan = plan([("off", 2, 1, false), ("on", 4, 1, true)], [("First", "off", first), ("off", "on", second)])
            XCTAssertEqual(plan.tasks[3].start, at(day, 8), "lags \(first), \(second)")
        }
    }

    func testBetweenTwoInactiveTasks() {
        let plan = plan([("off 1", 2, 1, false), ("off 2", 3, 1, false), ("on", 4, 1, true)], [("First", "off 1", 0), ("off 1", "off 2", 1), ("off 2", "on", 2)])
        check(plan, "on", at(9, 8), at(12, 17))
        // Their own dates go by each other's, lags included.
        check(plan, "off 1", at(9, 8), at(10, 17), lateFinish: at(10, 17, month: 4))
        check(plan, "off 2", at(12, 8), at(16, 17), lateFinish: at(16, 17, month: 4))
        // Backwards the lag out of the last one counts, the one between them doesn't.
        check(plan, "First", at(2, 8), at(6, 17), lateFinish: at(16, 17, month: 4))
    }

    func testAnInactivePhaseIsPlacedByItsOwnLinks() {
        let plan = plan([("Phase", 1, 1, false), ("a", 2, 2, true), ("Inner", 1, 2, true), ("b", 3, 3, true),
                         ("After", 2, 1, true), ("After, later", 2, 1, true), ("After Inner", 2, 1, true)],
                        [("First", "Phase", 0), ("a", "b", 0), ("Phase", "After", 0), ("Phase", "After, later", 1), ("Inner", "After Inner", 0)])
        check(plan, "Phase", at(9, 8), at(13, 17))
        check(plan, "After", at(9, 8), at(10, 17))
        check(plan, "After, later", at(9, 8), at(10, 17))
        // The links of the phase around it are not its own.
        check(plan, "After Inner", at(2, 8), at(3, 17))
    }

    func testAnActivePhasesLinksArentItsInactiveSubtasks() {
        let plan = plan([("Phase", 1, 1, true), ("off", 2, 2, false), ("on", 2, 2, true), ("After off", 2, 1, true)],
                        [("First", "Phase", 0), ("off", "After off", 0)])
        check(plan, "off", at(9, 8), at(10, 17))
        check(plan, "After off", at(2, 8), at(3, 17))
        check(plan, "First", at(2, 8), at(6, 17), lateFinish: at(22, 17, month: 4))
    }

    func testBackwardsOnlyWhatFollowsTheInactivePhaseItselfCounts() {
        var plan = plan([("Before", 3, 1, true), ("Phase", 1, 1, false), ("a", 4, 2, true), ("After a", 2, 1, true)],
                        [("Before", "Phase", 0), ("a", "After a", 0)])
        check(plan, "Before", at(2, 8), at(4, 17), lateFinish: at(24, 17, month: 4))
        plan.tasks[5].predecessors = [Dependency(predecessorUID: 4)]
        plan.reschedule()
        check(plan, "Before", at(2, 8), at(4, 17), lateFinish: at(22, 17, month: 4))
    }

    func testAPhaseLeavesOutAnInactiveOneInIt() {
        let plan = plan([("Phase", 1, 1, true), ("Inner", 1, 2, false), ("a", 9, 3, true), ("on", 2, 2, true)], [("First", "Inner", 0)])
        check(plan, "Phase", at(2, 8), at(3, 17))
        check(plan, "Inner", at(9, 8), at(19, 17))
    }

    /// Active phases with nothing active in them: "P1" with "p1 off", and so on.
    private let empty: [(name: String, days: Double, level: Int, isActive: Bool)] = [
        ("P1", 1, 1, true), ("p1 off", 4, 2, false), ("After 1", 2, 1, true), ("P2", 1, 1, true), ("p2 off", 4, 2, false), ("After 2", 2, 1, true),
        ("P3", 1, 1, true), ("p3 off", 4, 2, false), ("After 3", 2, 1, true), ("Outer", 1, 1, true), ("P4", 1, 2, true), ("p4 off", 4, 3, false), ("on", 3, 2, true),
    ]
    private let emptyLinks: [(String, String, Double)] = [("First", "P1", 0), ("P1", "After 1", 0), ("P2", "After 2", 0), ("P3", "After 3", 0), ("First", "Outer", 0)]

    func testAnActivePhaseWithNothingActiveInItIsAZeroLengthTask() {
        let plan = plan(empty, emptyLinks, constraints: ["P2": Constraint(.startNoEarlierThan, date: at(11, 8)), "P3": Constraint(.finishNoLaterThan, date: at(4, 17))])
        // At the very time its link asks for, and as late as what follows it allows.
        check(plan, "P1", at(6, 17), at(6, 17), lateFinish: at(23, 8, month: 4))
        check(plan, "p1 off", at(9, 8), at(12, 17))
        check(plan, "After 1", at(9, 8), at(10, 17), lateFinish: at(24, 17, month: 4))
        // Its own dates hold it, also one it may finish no later than.
        check(plan, "P2", at(11, 8), at(11, 8), lateFinish: at(23, 8, month: 4))
        check(plan, "P3", at(4, 17), at(4, 17), lateFinish: at(4, 17))
        check(plan, "After 3", at(5, 8), at(6, 17))
        // It counts in the phase around it.
        check(plan, "P4", at(6, 17), at(6, 17))
        check(plan, "Outer", at(6, 17), at(11, 17))
        XCTAssertEqual(plan.tasks.first { $0.name == "P1" }.map { [$0.duration.minutes, $0.work] }, [0, 0])

        // From the finish it stands where what follows it is scheduled.
        let late = self.plan(empty, emptyLinks, fromFinish: true, constraints: ["P2": Constraint(.startNoEarlierThan, date: at(1, 8, month: 4)), "P3": Constraint(.finishNoLaterThan, date: at(8, 17, month: 4))])
        check(late, "P1", at(23, 8, month: 4), at(23, 8, month: 4))
        check(late, "First", at(15, 8, month: 4), at(21, 17, month: 4))
        check(late, "P2", at(23, 8, month: 4), at(23, 8, month: 4))
        check(late, "P3", at(8, 17, month: 4), at(8, 17, month: 4))
        check(late, "After 3", at(23, 8, month: 4), at(24, 17, month: 4))
    }

    func testThePlansFinishDoesntHoldInactiveTasks() {
        let rows: [(name: String, days: Double, level: Int, isActive: Bool)] = [
            ("long off", 60, 1, false), ("Phase off", 1, 1, false), ("a", 45, 2, true), ("b", 35, 2, true), ("held off", 60, 1, false), ("After", 2, 1, true)]
        let plan = plan(rows, [("held off", "After", 0)])
        XCTAssertEqual(plan.finishDate, at(24, 17, month: 4))
        check(plan, "long off", at(2, 8), at(22, 17, month: 5), lateFinish: at(22, 17, month: 5))
        // What is in an inactive phase has until that finishes, and one that something follows until that starts.
        check(plan, "Phase off", at(2, 8), at(1, 17, month: 5), lateFinish: at(1, 17, month: 5))
        check(plan, "b", at(2, 8), at(17, 17, month: 4), lateFinish: at(1, 17, month: 5))
        check(plan, "held off", at(2, 8), at(22, 17, month: 5), lateFinish: at(22, 17, month: 4))
        // From the finish they start before the plan does.
        let late = self.plan(rows, [("held off", "After", 0)], fromFinish: true)
        XCTAssertEqual(late.startDate, at(2, 8))
        check(late, "long off", at(2, 8, month: 2), at(24, 17, month: 4))
        check(late, "Phase off", at(23, 8, month: 2), at(24, 17, month: 4))
        check(late, "b", at(9, 8), at(24, 17, month: 4))
        check(late, "held off", WallTime(year: 2026, month: 1, day: 29, hour: 8), at(22, 17, month: 4))
        XCTAssertEqual(late.tasks.filter { ["long off", "held off"].contains($0.name) }.map(\.totalSlack), [0, 0])
    }

    func testInactiveTasksFromThePlansFinish() {
        let plan = plan([("late off", 3, 1, false), ("soon off", 3, 1, false)], [("First", "late off", 0), ("First", "soon off", 0)], fromFinish: true, constraints: ["soon off": Constraint(.asSoonAsPossible)])
        check(plan, "First", at(20, 8, month: 4), at(24, 17, month: 4))
        check(plan, "late off", at(22, 8, month: 4), at(24, 17, month: 4))
        check(plan, "soon off", at(9, 8), at(11, 17), lateFinish: at(24, 17, month: 4))
    }

    /// Such a phase had stood a hundred years after the plan.
    func testAPhaseBeforeAnInactiveTaskStaysInAPlanFromItsFinish() {
        let rows: [(name: String, days: Double, level: Int, isActive: Bool)] = [("Phase", 1, 1, true), ("a", 3, 2, true), ("off", 2, 1, false), ("After", 2, 1, true)]
        let alone = plan(rows, [("Phase", "off", 0)], fromFinish: true)
        check(alone, "Phase", at(22, 8, month: 4), at(24, 17, month: 4))
        check(alone, "a", at(22, 8, month: 4), at(24, 17, month: 4))
        let followed = plan(rows, [("Phase", "off", 0), ("off", "After", 0)], fromFinish: true)
        check(followed, "Phase", at(20, 8, month: 4), at(22, 17, month: 4), lateFinish: at(22, 17, month: 4))
        check(followed, "off", at(21, 8, month: 4), at(22, 17, month: 4))
        check(followed, "After", at(23, 8, month: 4), at(24, 17, month: 4))
    }
}

/// Costs worked out by hand, from the rules in SPEC 5.6.
final class CostRuleTests: XCTestCase {
    /// Two days at 50%, with a summary above it.
    private func plan() -> Project {
        var project = Project(startDate: WallTime(year: 2026, month: 3, day: 2, hour: 8))
        project.tasks = [PlanTask(uid: 1, name: "Phase"), PlanTask(uid: 2, name: "Work", outlineLevel: 2, duration: PlanDuration(minutes: 960)),
                         PlanTask(uid: 3, name: "More", outlineLevel: 2, duration: PlanDuration(minutes: 480))]
        project.tasks[1].percentComplete = 50
        var ann = Resource(uid: 1, name: "Ann")
        ann.standardRate = 100
        ann.costPerUse = 20
        project.resources = [ann]
        project.assignments = [Assignment(uid: 1, taskUID: 2, resourceUID: 1, work: 960)]
        return project
    }

    func testAccrualDecidesWhenACostIsSpent() {
        for (accrual, half, done) in [(CostAccrual.start, 1620.0, 1620.0), (.end, 0, 1620), (.prorated, 820, 1620)] {
            var project = plan()
            project.resources[0].accrual = accrual
            Scheduler.schedule(&project)
            XCTAssertEqual(project.tasks[1].cost, 1620)
            XCTAssertEqual(project.tasks[1].actualCost, half, "\(accrual) at 50%")
            project.tasks[1].percentComplete = 100
            Scheduler.schedule(&project)
            XCTAssertEqual(project.tasks[1].actualCost, done, "\(accrual) at 100%")
        }
    }

    func testAccrualIsKeptInXML() throws {
        var project = plan()
        project.resources[0].accrual = .end
        Scheduler.schedule(&project)
        XCTAssertEqual(try MSPDIReader.read(MSPDIWriter.data(project)).project.resources[0].accrual, .end)
    }

    func testAResourceOnASummaryAddsItsWorkAndCost() throws {
        var project = plan()
        project.assignments.append(Assignment(uid: 2, taskUID: 1, resourceUID: 1, work: 120))
        Scheduler.schedule(&project)
        XCTAssertEqual(project.assignments[1].start, project.tasks[0].start)
        XCTAssertEqual(project.assignments[1].finish, project.tasks[0].finish)
        XCTAssertEqual(project.assignments[1].cost, 220)
        XCTAssertEqual(project.tasks[0].cost, 1840)
        XCTAssertEqual(project.tasks[0].work, 1080)
        let read = try MSPDIReader.read(MSPDIWriter.data(project)).project
        XCTAssertEqual(read.assignments.count, 2)
    }

    /// Recalculating costs alone gives what scheduling gives.
    func testCostsAloneMatchTheSchedule() throws {
        var project = plan()
        project.assignments.append(Assignment(uid: 2, taskUID: 1, resourceUID: 1, work: 120))
        project.tasks[1].fixedCost = 75
        project.tasks[0].fixedCost = 10
        project.tasks[2].isActive = false
        project.tasks[2].fixedCost = 500
        Scheduler.schedule(&project)
        var again = project
        for row in again.tasks.indices { again.tasks[row].cost = 0; again.tasks[row].actualCost = 0 }
        for row in again.assignments.indices { again.assignments[row].cost = 0; again.assignments[row].actualCost = 0 }
        again.resources[0].cost = 0
        again.recalculateCosts()
        XCTAssertEqual(again, project)
    }
}
