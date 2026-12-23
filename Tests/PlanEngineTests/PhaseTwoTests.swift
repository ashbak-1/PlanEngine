// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Phase 2 scheduling rules, as Microsoft Project calculated them in conformance
/// run 2 (family K; docs/SPEC.md 5.4, 6.8, 6.12).
final class PhaseTwoTests: XCTestCase {
    private func linked(_ type: LinkType, percent: Double) -> (Project, Int, Int) {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 3)
            b = p.add("B", 4, after: [a], type: type)
        }
        p.setPercentLag(from: a, to: b, percent: percent)
        return (p, a, b)
    }

    func testPercentageLagIsAShareOfThePredecessorsDuration() {
        let (ss, _, b1) = linked(.startToStart, percent: 25)
        XCTAssertEqual(ss.t(b1).start, at(2, 15), "K-004: SS+25% of 3 days is 6 hours")
        let (fs, _, b2) = linked(.finishToStart, percent: 50)
        XCTAssertEqual(fs.t(b2).start, at(6, 13), "K-015: FS+50% is 12 hours")
        let (lead, _, b3) = linked(.finishToStart, percent: -25)
        XCTAssertEqual(lead.t(b3).start, at(4, 10), "K-003: FS-25% is a 6-hour lead")
        let (ff, _, b4) = linked(.finishToFinish, percent: 100)
        XCTAssertEqual(ff.t(b4).finish, at(9, 17), "K-014: FF+100% is 3 days")
    }

    func testPercentageLagReadFromProjectXML() throws {
        let (p, _, b) = linked(.finishToStart, percent: 50)
        var back = try MSPDIReader.read(Data(MSPDIWriter.xml(p).utf8)).project
        back.reschedule()
        XCTAssertEqual(back.t(b).start, at(6, 13))
    }

    /// K-016: the inactive task keeps its own dates, but its successor sees it as
    /// zero-length where its link puts it, and it is never critical.
    func testSuccessorsSeeAnInactiveTaskAsZeroLength() {
        var a = 0, b = 0, done = 0
        var p = plan { p in
            a = p.add("A", 3)
            b = p.add("B", 4, after: [a])
            done = p.add("Done", 0, after: [b])
        }
        p.setPercentLag(from: a, to: b, percent: 50)
        p.updateTask(b) { $0.isActive = false }
        XCTAssertEqual(p.t(b).start, at(6, 13))
        XCTAssertEqual(p.t(b).finish, at(12, 12))
        XCTAssertEqual(p.t(done).start, at(6, 12), "Done follows B as a zero-length task at 12:00")
        XCTAssertEqual(p.finishDate, at(6, 12), "the plan's finish leaves B out")
        XCTAssertFalse(p.t(b).isCritical)
        XCTAssertEqual(p.t(b).totalSlack, -4 * 480, "B's late finish is Done's late start")
        XCTAssertEqual(p.t(b).freeSlack, 0)
        XCTAssertEqual(p.t(a).totalSlack, 12 * 60, "A's late finish is B's late finish, with no lag")
        XCTAssertTrue(p.t(done).isCritical)
    }

    /// K-002, K-005: after an inactive predecessor a percentage lag is none.
    func testNoPercentageLagAfterAnInactiveTask() {
        var (p, a, b) = linked(.finishToStart, percent: 50)
        p.updateTask(a) { $0.isActive = false }
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(a).lateFinish, at(26, 12, month: 2), "the inactive task's own late finish keeps the lag")
        XCTAssertEqual(p.t(a).totalSlack, -36 * 60)
    }

    /// K-016: a summary's dates leave its inactive subtasks out.
    func testSummaryLeavesInactiveSubtasksOut() {
        var work = 0, b = 0, c = 0
        var p = plan { p in
            work = p.add("Work", 1)
            b = p.add("B", 4, level: 2)
            c = p.add("C", 2, level: 2)
        }
        p.updateTask(b) { $0.isActive = false }
        XCTAssertEqual(p.t(work).start, p.t(c).start)
        XCTAssertEqual(p.t(work).finish, at(3, 17))
        XCTAssertEqual(p.t(work).duration.minutes, 2 * 480)
        XCTAssertEqual(p.finishDate, at(3, 17))
    }

    /// K-004: with multiple critical paths a task that ends a chain is critical.
    func testMultipleCriticalPaths() {
        var a = 0, b = 0, c = 0
        var p = plan { p in
            a = p.add("A", 3)
            b = p.add("B", 4, after: [a], type: .startToStart)
            c = p.add("C", 2)
            p.add("Done", 0, after: [b])
        }
        p.setPercentLag(from: a, to: b, percent: 25)
        XCTAssertEqual(p.finishDate, at(6, 15))
        XCTAssertGreaterThan(p.t(c).totalSlack, 0)
        XCTAssertFalse(p.t(c).isCritical)
        p.multipleCriticalPaths = true
        p.reschedule()
        XCTAssertEqual(p.t(c).lateFinish, at(3, 17))
        XCTAssertEqual(p.t(c).totalSlack, 0)
        XCTAssertTrue(p.t(c).isCritical)
    }

    /// K-012, K-014: where links win over dates, a summary's Finish No Later Than is its
    /// subtasks' late finish, even after the plan's finish.
    func testSummaryFinishLimitAfterThePlansFinish() {
        var work = 0, c = 0
        var p = plan { p in
            let a = p.add("A", 3)
            work = p.add("Work", 1)
            p.add("B", 4, level: 2, after: [a])
            c = p.add("C", 2, level: 2)
        }
        p.honorConstraints = false
        p.updateTask(work) { $0.constraint = Constraint(.finishNoLaterThan, date: at(13, 17)) }
        XCTAssertEqual(p.finishDate, at(10, 17))
        XCTAssertEqual(p.t(c).lateFinish, at(13, 17))
        XCTAssertEqual(p.t(work).lateFinish, at(13, 17))
        XCTAssertEqual(p.t(work).totalSlack, 3 * 480, "a summary's slack is on its own dates (K-014)")
        XCTAssertEqual(p.t(work).freeSlack, 3 * 480)
    }

    /// S-010, S-018: not honouring constraints, a Must Start On task has no slack and
    /// its deadline does not count.
    func testMustStartOnWithoutHonouringConstraintsHasNoSlack() {
        var b = 0
        var p = plan { p in
            p.add("A", 1)
            b = p.add("B", 3)
            p.add("C", 10)
        }
        p.honorConstraints = false
        p.updateTask(b) {
            $0.constraint = Constraint(.mustStartOn, date: at(4, 8))
            $0.deadline = at(3, 17)
        }
        XCTAssertEqual(p.t(b).start, at(4, 8))
        XCTAssertEqual(p.t(b).lateStart, p.t(b).earlyStart)
        XCTAssertEqual(p.t(b).lateFinish, p.t(b).earlyFinish)
        XCTAssertEqual(p.t(b).totalSlack, 0)
    }

    /// K-019 and 112 started tasks in the answer key: the late start is the actual
    /// start and the slack is measured at the finish.
    func testStartedTaskSlackIsAtItsFinish() {
        var a = 0
        var p = plan { p in
            a = p.add("A", 3)
            let b = p.add("B", 6)
            p.add("Done", 0, after: [a, b])
        }
        p.setPercentComplete(a, 50)
        XCTAssertEqual(p.t(a).lateStart, at(2, 8))
        XCTAssertEqual(p.t(a).lateFinish, at(9, 17))
        XCTAssertEqual(p.t(a).totalSlack, 3 * 480)
        XCTAssertFalse(p.t(a).isCritical)
    }
}
