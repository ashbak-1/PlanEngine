// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Summary rules from Project run 3 (docs/CONFORMANCE.md, 3.17), on small made-up plans.
final class Run3SummaryTests: XCTestCase {
    /// H-011 Task 10, H-014 Task 6: the summary takes a started subtask's late finish as shown.
    func testASummaryIsNotLaterThanItsStartedSubtask() {
        var phase = 0, build = 0
        var p = plan { p in
            phase = p.add("Phase", 1)
            build = p.add("Build", 10, level: 2)
            p.edit(build) { $0.deadline = at(4, 17) }
            p.add("Outside", 15)
        }
        XCTAssertEqual(p.t(phase).totalSlack, -7 * 480)
        p.setPercentComplete(build, 50)
        XCTAssertEqual(p.t(build).totalSlack, -7 * 480)
        XCTAssertEqual(p.t(build).lateFinish, at(13, 17))
        XCTAssertEqual(p.t(phase).lateFinish, at(13, 17))
        XCTAssertEqual(p.t(phase).totalSlack, 0)
    }

    /// G-001 to G-004: a manual summary shows the dates it was given, with its subtasks' length,
    /// and the summary above it counts it with those dates, late ones included.
    func testAManualSummaryShowsTheDatesItWasGiven() {
        var programme = 0, stage = 0
        var p = plan { p in
            programme = p.add("Programme", 1)
            stage = p.add("Stage", 8, level: 2)
            p.edit(stage) { $0.isManual = true; $0.manualStart = at(2, 8); $0.manualFinish = at(11, 17) }
            p.add("Draft", 3, level: 3)
            p.add("Outside", 15)
        }
        for _ in 0..<2 {
            XCTAssertEqual(p.t(stage).start, at(2, 8))
            XCTAssertEqual(p.t(stage).finish, at(11, 17))
            XCTAssertEqual(p.t(stage).earlyFinish, at(11, 17))
            XCTAssertEqual(p.t(stage).duration.minutes, 3 * 480)
            XCTAssertEqual(p.t(programme).finish, at(11, 17))
            XCTAssertEqual(p.t(programme).lateStart, at(2, 8))
            XCTAssertEqual(p.t(programme).totalSlack, 0)
            p.reschedule() // It still has the finish it was given.
        }
        let saved = String(decoding: MSPDIWriter.data(p), as: UTF8.self)
        XCTAssertTrue(saved.contains("<ManualDuration>PT64H0M0S</ManualDuration>"), "8 days, as given")
    }

    /// PM-21, H-021 Tasks 8 and 13, H-022 Tasks 4, 8 and 16, DF-33 and DF-34 Phase 1: a summary goes by its
    /// subtask's late dates. Links win, so Visit, which something late follows, may move too.
    func testFromTheFinishASummaryIsWhereItsSubtasksWerePut() {
        var phase = 0, build = 0
        let p = plan { p in
            p.scheduleFromStart = false
            p.honorConstraints = false
            p.finishDate = at(27, 17)
            let visit = p.add("Visit", 2)
            p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(16, 8)) }
            phase = p.add("Phase", 1)
            build = p.add("Build", 2, level: 2, after: [visit])
            p.edit(build) { $0.deadline = at(12, 17) }
        }
        // DF-33 and DF-34 Phase 1, DF-14 and DF-23: with a deadline, a link of its own and nothing after it, Build
        // stays at its early dates, and only its summary goes by its late ones.
        XCTAssertEqual(p.t(build).start, at(18, 8))
        XCTAssertEqual(p.t(build).lateStart, at(11, 8))
        XCTAssertEqual(p.t(phase).start, at(11, 8))
        XCTAssertEqual(p.t(phase).finish, at(12, 17))
        XCTAssertEqual(p.t(phase).earlyStart, at(18, 8))
        XCTAssertEqual(p.t(phase).lateStart, at(11, 8))
        XCTAssertEqual(p.t(phase).totalSlack, -5 * 480)
        XCTAssertTrue(p.t(phase).isCritical)
    }
}
