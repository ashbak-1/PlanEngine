// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// What is done, in Project XML (SPEC 4.7, CONFORMANCE 3.33).
final class ProgressInXMLTests: XCTestCase {
    private func root(_ project: Project) throws -> XMLItem { try XMLItem.parse(MSPDIWriter.data(project)) }

    private func assignments(_ project: Project) throws -> [XMLItem] { try root(project).child("Assignments")?.children(named: "Assignment") ?? [] }

    /// An assignment's work by the day: type, first day and time, and how much.
    private func days(_ assignment: XMLItem) -> [String] {
        assignment.children(named: "TimephasedData").map { "\($0.string("Type") ?? "") \($0.string("Start")?.dropFirst(8) ?? "") \($0.string("Value") ?? "")" }
    }

    /// A task of four days with one resource on it.
    private func underWay(_ type: ResourceType = .work, units: Double = 1, percent: Int, _ change: (inout Project, _ task: Int, _ assignment: Int) -> Void = { _, _, _ in }) throws -> Project {
        var project = plan { $0.add("Dig", 4) }
        let task = project.tasks[0].uid, resource = project.addResource(name: "Someone", type: type)
        let assignment = try XCTUnwrap(project.assign(resource: resource, to: task, units: units))
        change(&project, task, assignment)
        project.setPercentComplete(task, percent)
        return project
    }

    func testProjectTakesWhatIsDoneOnlyFromAFileNobodyElseChanged() throws {
        var project = plan { $0.add("Dig", 4) }
        XCTAssertNil(try root(project).child("ProjectExternallyEdited"))
        project.setPercentComplete(1, 25)
        XCTAssertEqual(try root(project).string("ProjectExternallyEdited"), "0")
        project.setPercentComplete(1, 0)
        XCTAssertNil(try root(project).child("ProjectExternallyEdited"))
        // What a file says about itself isn't carried on.
        for (value, percent, wanted) in [("1", 0, nil), ("0", 0, nil), ("1", 50, "0")] as [(String, Int, String?)] {
            var read = try MSPDIReader.read(Data("""
            <Project><ProjectExternallyEdited>\(value)</ProjectExternallyEdited><StartDate>2026-03-02T08:00:00</StartDate><Tasks>\
            <Task><UID>1</UID><ID>1</ID><Name>Dig</Name><Duration>PT32H0M0S</Duration><PercentComplete>\(percent)</PercentComplete></Task>\
            </Tasks></Project>
            """.utf8)).project
            read.reschedule()
            XCTAssertEqual(try root(read).children(named: "ProjectExternallyEdited").map(\.text), wanted.map { [$0] } ?? [], "\(value) at \(percent) %")
        }
    }

    func testAnAssignmentSaysHowFarItIs() throws {
        let project = try underWay(percent: 50), task = try XCTUnwrap(root(project).child("Tasks")?.children(named: "Task").first { $0.int("UID") == 1 })
        let one = try XCTUnwrap(assignments(project).first)
        XCTAssertEqual(["PercentWorkComplete", "Work", "ActualWork", "RemainingWork"].map(one.string), ["50", "PT32H0M0S", "PT16H0M0S", "PT16H0M0S"])
        XCTAssertEqual(["ActualStart", "Stop", "Resume", "ActualFinish"].map(one.string), ["2026-03-02T08:00:00", "2026-03-03T17:00:00", "2026-03-04T08:00:00", nil])
        XCTAssertEqual(["Stop", "Resume"].map(task.string), ["2026-03-03T17:00:00", "2026-03-04T08:00:00"])
        // Level work that goes on at once needs no more.
        XCTAssertEqual(days(one), [])
        XCTAssertNil(one.child("WorkContour"))

        let done = try XCTUnwrap(assignments(underWay(percent: 100)).first)
        XCTAssertEqual(["PercentWorkComplete", "ActualWork", "RemainingWork", "ActualFinish"].map(done.string), ["100", "PT32H0M0S", "PT0H0M0S", "2026-03-05T17:00:00"])
    }

    func testAMaterialIsWrittenByTheDay() throws {
        let one = try XCTUnwrap(assignments(underWay(.material, units: 10, percent: 50)).first)
        XCTAssertEqual(["Units", "Work", "ActualWork", "RemainingWork"].map(one.string), ["10", "PT10H0M0S", "PT5H0M0S", "PT5H0M0S"])
        XCTAssertEqual(days(one), ["2 02T08:00:00 PT2H30M0S", "2 03T08:00:00 PT2H30M0S", "1 04T08:00:00 PT2H30M0S", "1 05T08:00:00 PT2H30M0S"])
        XCTAssertNil(one.child("WorkContour"))
        // Before anything has begun its units say it all.
        XCTAssertEqual(try days(XCTUnwrap(assignments(underWay(.material, units: 10, percent: 0)).first)), [])
    }

    func testMoneyIsAnHourForEveryTwoThousand() throws {
        let project = try underWay(.cost, percent: 50) { $0.setCostAmount($2, 500) }, one = try XCTUnwrap(assignments(project).first)
        XCTAssertEqual(["Cost", "ActualCost", "PercentWorkComplete"].map(one.string), ["50000", "25000", "50"])
        XCTAssertEqual(["Work", "ActualWork", "RemainingWork"].map(one.string), ["PT0H15M0S", "PT0H7M30S", "PT0H7M30S"])
        XCTAssertEqual(days(one), ["2 02T08:00:00 PT0H3M45S", "2 03T08:00:00 PT0H3M45S", "1 04T08:00:00 PT0H3M45S", "1 05T08:00:00 PT0H3M45S"])
        XCTAssertNil(one.child("Units"))
        XCTAssertNil(one.child("Stop"))
        // Once, also when it was read from a file that has it.
        let again = try MSPDIReader.read(MSPDIWriter.data(project)).project
        XCTAssertEqual(try assignments(again).first?.children(named: "HasFixedRateUnits").map(\.text), ["1"])
        XCTAssertEqual(again.assignments, project.assignments.map { var one = $0; one.passThrough = again.assignments[0].passThrough; return one })
        // Nothing has begun: the amount says it all.
        let waiting = try XCTUnwrap(assignments(underWay(.cost, percent: 0) { $0.setCostAmount($2, 500) }).first)
        XCTAssertNil(waiting.child("Work"))
        XCTAssertNil(waiting.child("HasFixedRateUnits"))
        XCTAssertEqual(waiting.string("PercentWorkComplete"), "0")
    }

    func testATaskNobodyIsOnHasARowOfItsOwn() throws {
        var project = plan { p in
            p.add("Dig", 4)
            p.add("Pour", 2)
        }
        project.setPercentComplete(1, 50)
        let rows = try assignments(project)
        XCTAssertEqual(rows.map { [$0.int("UID"), $0.int("TaskUID"), $0.int("ResourceUID")] }, [[1, 1, -65535]])
        XCTAssertEqual(["PercentWorkComplete", "Work", "ActualWork", "Stop", "Resume"].map(rows[0].string),
                       ["50", "PT32H0M0S", "PT16H0M0S", "2026-03-03T17:00:00", "2026-03-04T08:00:00"])
        XCTAssertEqual(days(rows[0]), ["2 02T08:00:00 PT8H0M0S", "2 03T08:00:00 PT8H0M0S", "1 04T08:00:00 PT8H0M0S", "1 05T08:00:00 PT8H0M0S"])
        XCTAssertEqual(try MSPDIReader.read(MSPDIWriter.data(project)).project.assignments, [])
    }

    func testASplitTaskUnderWayKeepsItsStop() throws {
        // Two days, two days off, two days; one is done.
        var project = try underWay(percent: 25) { project, task, _ in project.splitTask(task, from: at(4, 8), to: at(6, 8)) }
        let one = try XCTUnwrap(assignments(project).first)
        XCTAssertEqual(days(one), ["2 02T08:00:00 PT8H0M0S", "1 03T08:00:00 PT8H0M0S", "1 04T08:00:00 PT0H0M0S", "1 05T08:00:00 PT0H0M0S", "1 06T08:00:00 PT8H0M0S", "1 09T08:00:00 PT8H0M0S"])
        XCTAssertEqual(one.string("WorkContour"), "8")
        let again = try MSPDIReader.read(MSPDIWriter.data(project)).project
        XCTAssertEqual(again.tasks[0].splits, project.tasks[0].splits)
        XCTAssertEqual(again.assignments[0].contour, .flat)

        // A stop between what is done and what is left is a wait, and nothing is hand-shaped.
        project.setPercentComplete(1, 50)
        let waiting = try XCTUnwrap(assignments(project).first)
        XCTAssertEqual(["Stop", "Resume", "WorkContour"].map(waiting.string), ["2026-03-03T17:00:00", "2026-03-06T08:00:00", nil])
        XCTAssertEqual(days(waiting), ["2 02T08:00:00 PT8H0M0S", "2 03T08:00:00 PT8H0M0S", "1 06T08:00:00 PT8H0M0S", "1 09T08:00:00 PT8H0M0S"])
    }

    func testOvertimeIsInWhatIsDoneAndNotInWhatIsLeft() throws {
        // 32 hours in four days, 8 of them overtime: three days.
        let project = try underWay(percent: 50) { project, _, assignment in
            project.setOvertimeWork(assignment, minutes: 480)
            project.setWorkContour(assignment, .backLoaded)
        }
        let one = try XCTUnwrap(assignments(project).first), pieces = one.children(named: "TimephasedData")
        func hours(_ type: String) -> Double {
            pieces.filter { $0.string("Type") == type }.reduce(0) { $0 + Double(XSDDuration.minutes($1.string("Value") ?? "") ?? 0) } / 60
        }
        let done = Double(XSDDuration.minutes(try XCTUnwrap(one.string("ActualWork"))) ?? 0) / 60
        XCTAssertEqual(hours("2"), done, accuracy: 0.05)
        XCTAssertEqual(hours("3"), done / 4, accuracy: 0.05)
        XCTAssertEqual(hours("1"), (32 - done) * 0.75, accuracy: 0.05)
        XCTAssertEqual(pieces.map { $0.string("Type") }, pieces.map { $0.string("Type") }.sorted { ["2", "3", "1"].firstIndex(of: $0)! < ["2", "3", "1"].firstIndex(of: $1)! })
    }

    func testTimeIsWrittenToAHundredthOfASecond() {
        XCTAssertEqual([0, 0.288, 0.6, 61.5, 480].map(XSDDuration.text(exactMinutes:)), ["PT0H0M0S", "PT0H0M17.28S", "PT0H0M36S", "PT1H1M30S", "PT8H0M0S"])
    }
}
