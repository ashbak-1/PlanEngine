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

    func testProjectTakesTheWorkOnlyFromAFileNobodyElseChanged() throws {
        var project = plan { $0.add("Dig", 4) }
        XCTAssertEqual(try root(project).string("ProjectExternallyEdited"), "0")
        project.setPercentComplete(1, 25)
        XCTAssertEqual(try root(project).string("ProjectExternallyEdited"), "0")
        // What a file says about itself isn't carried on.
        for value in ["0", "1"] {
            let read = try MSPDIReader.read(Data("""
            <Project><ProjectExternallyEdited>\(value)</ProjectExternallyEdited><StartDate>2026-03-02T08:00:00</StartDate><Tasks>\
            <Task><UID>1</UID><ID>1</ID><Name>Dig</Name><Duration>PT32H0M0S</Duration></Task></Tasks></Project>
            """.utf8)).project
            XCTAssertEqual(try root(read).children(named: "ProjectExternallyEdited").map(\.text), ["0"], value)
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
        // Once it is used up too. Before anything has begun its units say it all.
        XCTAssertEqual(try days(XCTUnwrap(assignments(underWay(.material, units: 10, percent: 100)).first)).count, 4)
        XCTAssertEqual(try days(XCTUnwrap(assignments(underWay(.material, units: 10, percent: 0)).first)), [])
    }

    func testWorkByTheDayAddsUp() throws {
        // A third of a cubic metre over seven days: each day is rounded by what the days before it were.
        var project = plan { $0.add("Pour", 7) }
        let resource = project.addResource(name: "Concrete", type: .material)
        _ = try XCTUnwrap(project.assign(resource: resource, to: 1, units: 1.0 / 3))
        for percent in [43, 100] {
            project.setPercentComplete(1, percent)
            let one = try XCTUnwrap(assignments(project).first)
            func seconds(_ text: String?) throws -> Double { try XCTUnwrap(text.flatMap(XSDDuration.exactMinutes)) * 60 }
            for (type, element) in [("2", "ActualWork"), ("1", "RemainingWork")] {
                let sum = try one.children(named: "TimephasedData").filter { $0.string("Type") == type }.reduce(0) { try $0 + seconds($1.string("Value")) }
                XCTAssertEqual(sum, try seconds(one.string(element)), accuracy: 0.0001, "\(element) at \(percent) %")
            }
            XCTAssertEqual(try seconds(one.string("ActualWork")) + seconds(one.string("RemainingWork")), try seconds(one.string("Work")), accuracy: 0.0001)
        }
    }

    /// Money on a task of four days, by itself or beside someone.
    private func money(_ amount: Double, percent: Int, beside others: Bool = false, days length: Double = 4, _ change: (inout Project) -> Void = { _ in }) throws -> XMLItem {
        var project = plan { $0.add("Dig", length) }
        let fees = project.addResource(name: "Fees", type: .cost), assignment = try XCTUnwrap(project.assign(resource: fees, to: 1, units: 1))
        project.setCostAmount(assignment, amount)
        if others { _ = project.assign(resource: project.addResource(name: "Someone", type: .work), to: 1, units: 1) }
        project.setPercentComplete(1, percent)
        change(&project)
        let one = try XCTUnwrap(assignments(project).first { $0.int("ResourceUID") == fees })
        XCTAssertNil(one.child("Units"))
        XCTAssertNil(one.child("Stop"))
        // Its work is only for Project: it doesn't come back.
        XCTAssertEqual(try MSPDIReader.read(MSPDIWriter.data(project)).project.assignments, project.assignments)
        return one
    }

    func testMoneyIsAnHourForEveryTenThousandOnTheFirstDay() throws {
        // Beside someone: what is spent, then the rest, and a cent on each of the other days.
        let beside = try money(500, percent: 50, beside: true)
        XCTAssertEqual(["Cost", "ActualCost", "PercentWorkComplete"].map(beside.string), ["50000", "25000", "50"])
        XCTAssertEqual(["Work", "ActualWork", "RemainingWork"].map(beside.string), ["PT0H3M0.0108S", "PT0H1M30S", "PT0H1M30.0108S"])
        XCTAssertEqual(days(beside), ["2 02T08:00:00 PT0H1M30S", "1 02T13:00:00 PT0H1M30S", "1 03T08:00:00 PT0H0M0.0036S", "1 04T08:00:00 PT0H0M0.0036S", "1 05T08:00:00 PT0H0M0.0036S"])
        // By itself it says how far the task is, too: until the first day is done with what is spent, later with all of it.
        XCTAssertEqual(days(try money(500, percent: 10)), ["2 02T08:00:00 PT0H0M18S", "1 02T11:12:00 PT0H2M42S", "1 03T08:00:00 PT0H0M0.0036S", "1 03T11:12:00 PT0H0M0.0036S", "1 04T11:12:00 PT0H0M0.0036S", "1 05T11:12:00 PT0H0M0.0036S"])
        let later = try money(500, percent: 50)
        XCTAssertEqual(["Cost", "ActualCost", "PercentWorkComplete"].map(later.string), ["50000", "25000", "50"])
        XCTAssertEqual(days(later), ["2 02T08:00:00 PT0H3M0S", "2 03T08:00:00 PT0H0M0.0036S", "1 04T08:00:00 PT0H0M0.0036S", "1 05T08:00:00 PT0H0M0.0036S"])
        for others in [false, true] {
            XCTAssertEqual(days(try money(500, percent: 100, beside: others)), ["2 02T08:00:00 PT0H3M0S", "2 03T08:00:00 PT0H0M0.0036S", "2 04T08:00:00 PT0H0M0.0036S", "2 05T08:00:00 PT0H0M0.0036S"])
            // Nothing has begun: the amount alone, which Project drops all the same.
            let waiting = try money(500, percent: 0, beside: others)
            XCTAssertEqual(["Work", "ActualWork", "RemainingWork", "PercentWorkComplete"].map(waiting.string), ["PT0H3M0S", "PT0H0M0S", "PT0H3M0S", "0"])
            XCTAssertEqual(days(waiting), [])
        }
        // Nothing is spent of it on a task that has begun: a cent is, or Project would drop the amount.
        let unspent = ["2 02T08:00:00 PT0H0M0.0036S", "1 02T08:01:00 PT0H2M59.9964S", "1 03T08:00:00 PT0H0M0.0036S", "1 04T08:00:00 PT0H0M0.0036S", "1 05T08:00:00 PT0H0M0.0036S"]
        let aside = try money(500, percent: 50, beside: true) { $0.assignments[0].actualCost = 0 }, begun = try money(500, percent: 0) { $0.tasks[0].actualStart = $0.tasks[0].start }
        for one in [aside, begun] {
            XCTAssertEqual(["Cost", "ActualCost", "PercentWorkComplete", "ActualStart"].map(one.string), ["50000", "0", "0", "2026-03-02T08:00:00"])
            XCTAssertEqual(days(one), unspent)
        }
        // Without an amount it still lasts as long as its task. A task shorter than a day has no other days.
        XCTAssertEqual(days(try money(0, percent: 100, days: 2)), ["2 02T08:00:00 PT0H0M0.0036S", "2 03T08:00:00 PT0H0M0.0036S"])
        XCTAssertEqual(days(try money(33.33, percent: 100, days: 0.5)), ["2 02T08:00:00 PT0H0M11.9988S"])
    }

    func testATaskNobodyIsOnHasARowOfItsOwn() throws {
        var project = plan { p in
            p.add("Phase", 1)
            p.add("Dig", 4, level: 2)
            p.add("Pour", 2, level: 2)
            p.add("Done", 0, level: 2)
        }
        project.setPercentComplete(2, 50)
        project.edit(3) { $0.isActive = false }
        project.reschedule()
        // Also a milestone and an inactive task, and never a summary.
        let rows = try assignments(project)
        XCTAssertEqual(rows.map { [$0.int("UID"), $0.int("TaskUID"), $0.int("ResourceUID")] }, [[1, 2, -65535], [2, 3, -65535], [3, 4, -65535]])
        XCTAssertEqual(["PercentWorkComplete", "Work", "ActualWork", "Stop", "Resume"].map(rows[0].string),
                       ["50", "PT32H0M0S", "PT16H0M0S", "2026-03-03T17:00:00", "2026-03-04T08:00:00"])
        XCTAssertEqual(days(rows[0]), ["2 02T08:00:00 PT8H0M0S", "2 03T08:00:00 PT8H0M0S", "1 04T08:00:00 PT8H0M0S", "1 05T08:00:00 PT8H0M0S"])
        XCTAssertEqual(rows.dropFirst().map { [$0.string("Units"), $0.string("Work"), $0.string("Stop")] }, [["1", "PT16H0M0S", nil], ["1", "PT0H0M0S", nil]])
        XCTAssertEqual(rows.dropFirst().map(days), [[], []])
        XCTAssertEqual(try MSPDIReader.read(MSPDIWriter.data(project)).project.assignments, [])
    }

    func testOnlyAPlanFromItsStartTakesAWaitForALinkFromTheDuration() throws {
        // Two elapsed days, of which 12 hours are done at 20:00 on Monday. What comes before ends at noon on Tuesday.
        var project = plan { p in
            p.add("Dig", 1.5)
            p.add("Cure", 2, after: [1])
        }
        project.edit(2) {
            $0.duration = PlanDuration(minutes: 2 * 1440, unit: .days, isElapsed: true)
            ($0.start, $0.finish) = (at(2, 8), at(4, 8))
            $0.percentComplete = 25
            $0.actualStart = at(2, 8)
        }
        func row(_ project: Project) throws -> [String?] {
            let one = try XCTUnwrap(assignments(project).first { $0.int("TaskUID") == 2 })
            return ["Work", "ActualWork", "RemainingWork", "Stop", "Resume"].map(one.string)
        }
        XCTAssertEqual(try row(project), ["PT32H0M0S", "PT12H0M0S", "PT20H0M0S", "2026-03-02T20:00:00", "2026-03-03T12:00:00"])
        project.scheduleFromStart = false
        XCTAssertEqual(try row(project), ["PT48H0M0S", "PT12H0M0S", "PT36H0M0S", "2026-03-02T20:00:00", "2026-03-02T20:00:00"])
    }

    func testOnlyARestThatWaitsForADateSaysSo() throws {
        var project = try underWay(percent: 50), again = project
        func valid(_ project: Project) throws -> String? { try root(project).child("Tasks")?.children(named: "Task").first { $0.int("UID") == 1 }?.string("ResumeValid") }
        XCTAssertNil(try valid(project))
        // Two days off after what is done, which nothing in the plan asks for.
        project.splitTask(1, from: at(4, 8), to: at(6, 8))
        XCTAssertEqual(try valid(project), "1")
        // A task that nobody has begun waits for its links.
        again.setPercentComplete(1, 0)
        XCTAssertNil(try valid(again))
        let read = try MSPDIReader.read(MSPDIWriter.data(project)).project
        XCTAssertEqual(read.tasks, project.tasks)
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
        XCTAssertEqual([0, 0.288, 0.6, 61.5, 480].map { XSDDuration.text(exactMinutes: $0) }, ["PT0H0M0S", "PT0H0M17.28S", "PT0H0M36S", "PT1H1M30S", "PT8H0M0S"])
    }
}
