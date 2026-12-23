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
}
