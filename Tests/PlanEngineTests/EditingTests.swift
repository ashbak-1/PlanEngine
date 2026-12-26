// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

final class EditingTests: XCTestCase {
    func testAddTaskAfterASummaryGoesAfterItsSubtasks() {
        var s = 0, c = 0
        var p = plan { p in
            s = p.add("S", 1)
            p.add("A", 1, level: 2)
            p.add("B", 1, level: 2)
            c = p.add("C", 1)
        }
        let new = p.addTask(name: "New", after: s)
        XCTAssertEqual(p.taskIndex(uid: new), 3)
        XCTAssertEqual(p.t(new).outlineLevel, 1)
        XCTAssertEqual(p.taskIndex(uid: c), 4)
        XCTAssertTrue(p.t(new).duration.isEstimated)
    }

    func testIndentAndOutdent() {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 1)
            b = p.add("B", 1)
        }
        XCTAssertFalse(p.canIndent(a))
        XCTAssertTrue(p.canIndent(b))
        p.indent(b)
        XCTAssertEqual(p.t(b).outlineLevel, 2)
        XCTAssertTrue(p.t(a).isSummary)
        p.outdent(b)
        XCTAssertEqual(p.t(b).outlineLevel, 1)
        XCTAssertFalse(p.t(a).isSummary)
        XCTAssertEqual(p.outlineNumbers(), ["1", "2"])
    }

    func testDeleteTakesSubtasksLinksAndAssignments() {
        var s = 0, a = 0, c = 0
        var p = plan { p in
            s = p.add("S", 1)
            a = p.add("A", 1, level: 2)
            let b = p.add("B", 1, level: 2)
            c = p.add("C", 1, after: [b])
        }
        let r = p.addResource(name: "Pat")
        XCTAssertNotNil(p.assign(resource: r, to: a))
        p.deleteTasks([s])
        XCTAssertEqual(p.tasks.map(\.uid), [c])
        XCTAssertTrue(p.t(c).predecessors.isEmpty)
        XCTAssertTrue(p.assignments.isEmpty)
    }

    func testLinksThatAreRefused() {
        var s = 0, a = 0, b = 0
        var p = plan { p in
            s = p.add("S", 1)
            a = p.add("A", 1, level: 2)
            b = p.add("B", 1)
        }
        XCTAssertFalse(p.addLink(from: a, to: a), "itself")
        XCTAssertFalse(p.addLink(from: s, to: a), "a summary and its subtask")
        XCTAssertTrue(p.addLink(from: a, to: b))
        XCTAssertFalse(p.addLink(from: a, to: b), "duplicate")
        XCTAssertFalse(p.addLink(from: b, to: a), "loop")
        XCTAssertFalse(p.addLink(from: b, to: s), "loop through the summary")
        XCTAssertEqual(p.t(b).start, at(3, 8))
    }

    /// P-002: Build and Test are both under the outer plan's summary, Test one level
    /// deeper; Project links them, and the inner summary moves with Test.
    func testLinkBetweenTasksUnderOneSummary() {
        var build = 0, inner = 0, test = 0
        var p = plan { p in
            _ = p.add("Outer", 1)
            build = p.add("Build", 2, level: 2)
            inner = p.add("Inner", 1, level: 2)
            test = p.add("Test", 1, level: 3)
        }
        XCTAssertTrue(p.addLink(from: build, to: test))
        XCTAssertEqual(p.t(test).start, at(4, 8))
        XCTAssertEqual(p.t(inner).start, at(4, 8))
        XCTAssertFalse(p.addLink(from: test, to: build), "loop")
    }

    func testLinkInSequence() {
        var a = 0, b = 0, c = 0
        var p = plan { p in
            a = p.add("A", 1)
            b = p.add("B", 1)
            c = p.add("C", 1)
        }
        p.linkInSequence([a, b, c])
        XCTAssertEqual(p.t(b).predecessors.map(\.predecessorUID), [a])
        XCTAssertEqual(p.t(c).predecessors.map(\.predecessorUID), [b])
        XCTAssertEqual(p.t(c).start, at(4, 8))
    }

    func testUpdateLink() {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 2)
            b = p.add("B", 1, after: [a])
        }
        p.updateLink(from: a, to: b, type: .startToStart, lag: .days(1))
        XCTAssertEqual(p.t(b).start, at(3, 8))
        p.removeLink(from: a, to: b)
        XCTAssertEqual(p.t(b).start, at(2, 8))
    }

    func testPercentCompleteSetsActualDates() {
        var a = 0
        var p = plan { p in a = p.add("A", 2) }
        p.setPercentComplete(a, 50)
        XCTAssertEqual(p.t(a).actualStart, at(2, 8))
        XCTAssertNil(p.t(a).actualFinish)
        p.setPercentComplete(a, 100)
        XCTAssertEqual(p.t(a).actualFinish, at(3, 17))
        XCTAssertTrue(p.t(a).isFinished)
        p.setPercentComplete(a, 0)
        XCTAssertNil(p.t(a).actualStart)
        XCTAssertNil(p.t(a).actualFinish)
    }

    /// Several tasks at once give what one after another does, and come back as those that took it.
    func testPercentCompleteOfSeveralTasks() {
        var summary = 0, a = 0, b = 0, c = 0, off = 0
        let before = plan { p in
            summary = p.add("S", 1)
            a = p.add("A", 2, level: 2)
            b = p.add("B", 2, level: 2)
            c = p.add("C", 3, after: [a])
            off = p.add("Off", 1)
            p.edit(off) { $0.isActive = false }
        }
        var together = before, apart = before
        XCTAssertEqual(together.setPercentComplete([a: 50, b: 100, c: 0, summary: 30, off: 30, 99: 10]), [a, b, c])
        for (task, percent) in [(a, 50), (b, 100), (c, 0)] { XCTAssertTrue(apart.setPercentComplete(task, percent)) }
        XCTAssertEqual(together, apart)
        XCTAssertEqual(together.t(a).actualStart, at(2, 8))
        XCTAssertEqual(together.t(b).actualFinish, at(3, 17))
        XCTAssertEqual(together.t(off).percentComplete, 0)
        // Nothing to do: nothing changes.
        XCTAssertEqual(together.setPercentComplete([summary: 30, off: 30]), [])
        XCTAssertEqual(together, apart)
    }

    /// Several durations and then one reschedule give what one after another does.
    func testDurationsWithoutReschedulingEachTime() {
        var a = 0, b = 0
        let before = plan { p in
            a = p.add("A", 2)
            b = p.add("B", 2, after: [a])
            let pat = p.addResource(name: "Pat")
            p.assign(resource: pat, to: a)
            p.assign(resource: pat, to: b, units: 0.5)
        }
        var together = before, apart = before
        for task in [a, b] {
            together.setDuration(task, .days(4), reschedules: false)
            apart.setDuration(task, .days(4))
        }
        XCTAssertEqual(together.t(b).start, at(4, 8), "Nothing moves before the plan is scheduled again.")
        together.reschedule()
        XCTAssertEqual(together, apart)
        XCTAssertEqual(together.t(b).start, at(6, 8))
        XCTAssertEqual(together.t(b).finish, at(11, 17))
        XCTAssertEqual(together.assignments.map(\.work), [4 * 480, 2 * 480])
    }

    func testBaseline() {
        var a = 0
        var p = plan { p in a = p.add("A", 2) }
        p.setBaseline(0)
        p.updateTask(a) { $0.constraint = Constraint(.startNoEarlierThan, date: at(9, 8)) }
        XCTAssertEqual(p.t(a).baselines[0]?.start, at(2, 8))
        XCTAssertEqual(p.t(a).baselines[0]?.finish, at(3, 17))
        XCTAssertEqual(p.t(a).start, at(9, 8))
        p.clearBaseline(0)
        XCTAssertNil(p.t(a).baselines[0])
    }

    func testDurationKeepsAssignmentsInStep() {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 4)
            b = p.add("B", 4)
            p.edit(b) { $0.type = .fixedWork }
        }
        let r = p.addResource(name: "Pat")
        let ra = p.assign(resource: r, to: a, units: 0.5)!
        let rb = p.assign(resource: r, to: b)!
        XCTAssertEqual(p.assignments.first { $0.uid == ra }?.work, 960)
        XCTAssertEqual(p.t(a).work, 960)
        p.setDuration(a, .days(2))
        XCTAssertEqual(p.assignments.first { $0.uid == ra }?.work, 480)
        p.setDuration(b, .days(2))
        XCTAssertEqual(p.assignments.first { $0.uid == rb }?.work, 1920)
        XCTAssertEqual(p.assignments.first { $0.uid == rb }?.units, 1, "the units stay (PP-18, H-045 Task 24)")
        XCTAssertEqual(p.resource(uid: r)?.peakUnits, 2.5, "but the load is twice that")
        p.setUnits(ra, 1)
        XCTAssertEqual(p.assignments.first { $0.uid == ra }?.work, 960)
        XCTAssertNil(p.assign(resource: r, to: a), "already assigned")
        p.removeResource(r)
        XCTAssertTrue(p.assignments.isEmpty)
    }

    func testZeroDurationMakesAMilestone() {
        var a = 0
        var p = plan { p in a = p.add("A", 2) }
        p.setDuration(a, .zero)
        XCTAssertTrue(p.t(a).isMilestone)
        p.setDuration(a, .days(1))
        XCTAssertFalse(p.t(a).isMilestone)
    }

    func testBlankPlanStartsNextMonday() {
        XCTAssertEqual(Project.blank(today: at(4, 10)).startDate, at(9, 8))
        XCTAssertEqual(Project.blank(today: at(2, 10)).startDate, at(9, 8))
        XCTAssertEqual(Project.blank(today: at(8, 10)).startDate, at(9, 8))
    }
}
