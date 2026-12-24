// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Tasks under way, as Microsoft Project calculated the T, G and H cases of run 3 (SPEC 6.5).
final class Run3ProgressTests: XCTestCase {
    /// Survey (5 days from Monday 2 March), then Build (4 days), half done.
    private func halfBuilt(_ type: TaskType = .fixedUnits) -> (plan: Project, survey: Int, build: Int) {
        var survey = 0, build = 0
        var p = plan { p in
            survey = p.add("Survey", 5)
            build = p.add("Build", 4, after: [survey])
            p.edit(build) { $0.type = type }
        }
        p.setPercentComplete(build, 50)
        return (p, survey, build)
    }

    private func setDays(_ days: Int, _ uid: Int, _ p: inout Project) {
        p.setDuration(uid, PlanDuration(minutes: days * 480, unit: .days))
    }

    /// T-001 and T-002: the wait grows and goes with the predecessor.
    func testAWaitGoesWhenThePredecessorNoLongerAsksForIt() {
        var (p, survey, build) = halfBuilt()
        setDays(8, survey, &p)
        XCTAssertEqual(p.t(build).splits, [TaskSplit(offset: 960, length: 480)])
        XCTAssertEqual(p.t(build).finish, at(13, 17))
        setDays(6, survey, &p)
        XCTAssertEqual(p.t(build).splits, [])
        XCTAssertEqual(p.t(build).finish, at(12, 17))
    }

    /// A stop that no link made is someone's own, and stays.
    func testASplitOfOnesOwnAtTheSamePointStays() {
        var (p, survey, build) = halfBuilt()
        p.edit(build) { $0.splits = [TaskSplit(offset: 960, length: 2 * 480)] }
        p.reschedule()
        XCTAssertEqual(p.t(build).finish, at(16, 17))
        setDays(8, survey, &p)
        XCTAssertEqual(p.t(build).finish, at(16, 17), "Survey asks for one day, less than the two there")
        setDays(10, survey, &p)
        XCTAssertEqual(p.t(build).finish, at(17, 17))
    }

    /// T-008: the link is on the summary above.
    func testATaskUnderWayWaitsForALinkOnItsSummary() {
        var survey = 0, stage = 0, build = 0, handover = 0
        var p = plan { p in
            survey = p.add("Survey", 5)
            stage = p.add("Stage", 1, after: [survey])
            build = p.add("Build", 4, level: 2)
            handover = p.add("Handover", 1, after: [build])
        }
        p.setPercentComplete(build, 50)
        setDays(8, survey, &p)
        XCTAssertEqual(p.t(build).finish, at(13, 17))
        XCTAssertEqual(p.t(stage).duration.minutes, 5 * 480)
        XCTAssertEqual(p.t(handover).start, at(16, 8))
        setDays(5, survey, &p)
        XCTAssertEqual(p.t(build).finish, at(12, 17))
    }

    /// X-023 Task 13 and H-006 Task 37: where dates win, the date also ends the wait.
    func testAWinningFinishDateEndsTheWait() {
        for kind in [ConstraintKind.finishNoLaterThan, .mustFinishOn] {
            var (p, survey, build) = halfBuilt()
            p.edit(build) { $0.constraint = Constraint(kind, date: at(12, 17)) }
            setDays(8, survey, &p)
            XCTAssertEqual(p.t(build).finish, at(12, 17), "\(kind)")
            p.honorConstraints = false
            p.reschedule()
            XCTAssertEqual(p.t(build).finish, at(13, 17), "\(kind), where links win")
        }
    }
}
