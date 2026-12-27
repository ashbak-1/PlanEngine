// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Rules Microsoft Project showed in conformance run 2 (docs/CONFORMANCE.md, 3.7).
final class RunTwoTests: XCTestCase {
    func testProgressOnAnInactiveTaskIsRefused() {
        var a = 0
        var p = plan { p in a = p.add("A", 3) }
        p.edit(a) { $0.isActive = false }
        XCTAssertFalse(p.setPercentComplete(a, 50), "Project: \"The argument value is not valid\" (K-005, K-011, K-013)")
        XCTAssertEqual(p.t(a).percentComplete, 0)
        XCTAssertNil(p.t(a).actualStart)
        p.edit(a) { $0.isActive = true }
        XCTAssertTrue(p.setPercentComplete(a, 50))
        XCTAssertEqual(p.t(a).percentComplete, 50)
    }

    func testProgressOnASummaryIsRefused() {
        var phase = 0
        var p = plan { p in
            phase = p.add("Phase", 1)
            p.add("Step", 2, level: 2)
        }
        XCTAssertFalse(p.setPercentComplete(phase, 50))
    }

    /// K-008: none before its successor. Conformance/formulas, plan 2: with nothing after it, as much as it has in all.
    func testFreeSlackOfAnInactiveTask() {
        var off = 0
        var alone = plan { p in
            p.add("Long", 10)
            off = p.add("Off", 3)
        }
        alone.edit(off) { $0.isActive = false }
        XCTAssertEqual(alone.t(off).totalSlack, 7 * 480)
        XCTAssertEqual(alone.t(off).freeSlack, 7 * 480)
        XCTAssertFalse(alone.t(off).isCritical)

        var followed = plan { p in
            p.add("Long", 10)
            off = p.add("Off", 3)
            p.add("Next", 2, after: [off])
        }
        followed.edit(off) { $0.isActive = false }
        XCTAssertEqual(followed.t(off).totalSlack, 5 * 480)
        XCTAssertEqual(followed.t(off).freeSlack, 0)
    }

    func testInactiveRoundTrips() throws {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 3)
            b = p.add("B", 2)
        }
        p.edit(a) { $0.isActive = false }
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.contains("<Active>0</Active>"))
        XCTAssertEqual(xml.components(separatedBy: "<Active>").count - 1, 1, "only the inactive task says so")
        let name = try XCTUnwrap(xml.range(of: "<Name>A</Name>")), active = try XCTUnwrap(xml.range(of: "<Active>0</Active>"))
        XCTAssertLessThan(name.lowerBound, active.lowerBound, "Project writes Name, then Active")
        let back = try MSPDIReader.read(Data(xml.utf8)).project
        XCTAssertFalse(back.t(a).isActive)
        XCTAssertTrue(back.t(b).isActive)
    }

    func testPercentLagIsStoredAsThePercentage() {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 3)
            b = p.add("B", 4, after: [a])
        }
        p.setPercentLag(from: a, to: b, percent: 50)
        XCTAssertEqual(p.t(b).predecessors.first?.percentLag, PercentLag(linkLag: 50, format: 19),
                       "Project wrote LinkLag 50, LagFormat 19 for FS+50% (K-009, K-016)")
        p.setPercentLag(from: a, to: b, percent: -25)
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.contains("<LinkLag>-25</LinkLag>"))
        XCTAssertTrue(xml.contains("<LagFormat>19</LagFormat>"))
    }

    /// Found by run 2: the reader never read FinishDate, so every plan scheduled from
    /// its finish was scheduled back from its start date (S-002: 2 March, not 24 April).
    func testPlanScheduledFromItsFinishKeepsTheFinishDate() throws {
        var a = 0
        var p = plan { p in a = p.add("A", 3) }
        p.scheduleFromStart = false
        p.finishDate = at(24, 17, month: 4)
        p.reschedule()
        let back = try MSPDIReader.read(Data(MSPDIWriter.xml(p).utf8))
        var q = back.project
        XCTAssertFalse(q.scheduleFromStart)
        XCTAssertEqual(q.finishDate, at(24, 17, month: 4))
        q.reschedule()
        XCTAssertEqual(q.finishDate, at(24, 17, month: 4), "the finish stays as entered")
        XCTAssertEqual(q.t(a).finish, at(24, 17, month: 4), "the only task ends at the plan's finish")
        XCTAssertEqual(q.startDate, at(22, 8, month: 4), "and the start is calculated back from it")
    }

    // MARK: Effort-driven assignments (SPEC 5.5), as Project did in run 2

    func work(_ p: Project, _ assignment: Int) -> Int { p.assignments.first { $0.uid == assignment }!.work }
    func units(_ p: Project, _ assignment: Int) -> Double { p.assignments.first { $0.uid == assignment }!.units }

    /// R-008: fixed units, effort-driven, Pat at 200% for 2 weeks (160 h); add Extra at 100%.
    func testAddingAPersonSharesTheWorkOfAnEffortDrivenTask() {
        var job = 0
        var p = plan { p in job = p.add("Job", 10) }
        p.edit(job) { $0.isEffortDriven = true }
        let pat = p.addResource(name: "Pat"), extra = p.addResource(name: "Extra")
        let first = p.assign(resource: pat, to: job, units: 2)!
        XCTAssertEqual(work(p, first), 9600, "the first person: units × duration")
        let second = p.assign(resource: extra, to: job)!
        XCTAssertEqual(work(p, first), 6400, "106 h 40")
        XCTAssertEqual(work(p, second), 3200, "53 h 20")
        XCTAssertEqual(p.t(job).duration.minutes, 3200, "53 h 20")
        XCTAssertEqual(p.t(job).work, 9600, "the task's work stays the same")
        XCTAssertEqual(units(p, first), 2)

        p.unassign(second)
        XCTAssertEqual(work(p, first), 9600, "Pat takes the work back")
        XCTAssertEqual(p.t(job).duration.minutes, 4800)
    }

    /// R-009: fixed work (always effort-driven in Project), two people with 8 h each; add a third.
    func testFixedWorkIsAlwaysEffortDriven() {
        var job = 0
        var p = plan { p in job = p.add("Job", 1) }
        let people = ["Pat", "Sam", "Extra"].map { p.addResource(name: $0) }
        // The starting point, as the R-009 file holds it: two people with 8 h each.
        let a = p.assign(resource: people[0], to: job)!
        _ = p.assign(resource: people[1], to: job)
        p.edit(job) { $0.type = .fixedWork }
        XCTAssertEqual(p.t(job).work, 960)
        XCTAssertEqual(p.t(job).duration.minutes, 480)
        let c = p.assign(resource: people[2], to: job)!
        XCTAssertEqual(work(p, a), 320, "5 h 20")
        XCTAssertEqual(work(p, c), 320)
        XCTAssertEqual(p.t(job).work, 960)
        XCTAssertEqual(p.t(job).duration.minutes, 320, "5 h 20")
    }

    func testFixedDurationEffortDrivenKeepsTheDurationAndLowersUnits() {
        var job = 0
        var p = plan { p in job = p.add("Job", 3) }
        p.edit(job) {
            $0.type = .fixedDuration
            $0.isEffortDriven = true
        }
        let pat = p.addResource(name: "Pat"), sam = p.addResource(name: "Sam")
        let a = p.assign(resource: pat, to: job)!
        let b = p.assign(resource: sam, to: job)!
        XCTAssertEqual(p.t(job).duration.minutes, 1440)
        XCTAssertEqual(work(p, a), 720)
        XCTAssertEqual(work(p, b), 720)
        XCTAssertEqual(units(p, a), 0.5, accuracy: 0.000_1)
        XCTAssertEqual(units(p, b), 0.5, accuracy: 0.000_1)
    }

    func testNotEffortDrivenAddsWork() {
        var job = 0
        var p = plan { p in job = p.add("Job", 2) }
        let pat = p.addResource(name: "Pat"), sam = p.addResource(name: "Sam")
        _ = p.assign(resource: pat, to: job)
        _ = p.assign(resource: sam, to: job)
        XCTAssertEqual(p.t(job).work, 1920, "each person works the whole duration")
        XCTAssertEqual(p.t(job).duration.minutes, 960)
    }
}
