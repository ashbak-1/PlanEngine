// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Dates, late dates, progress and work rules from Project run 3 (docs/CONFORMANCE.md, 3.17), on small made-up plans.
final class Run3DatesTests: XCTestCase {
    /// PM-30, PM-41, PM-42: what follows a manual summary follows the dates it was given, and its
    /// subtasks start with it, not after what it follows.
    func testLinksOfAManualSummaryCountFromTheDatesItWasGiven() {
        var stage = 0, draft = 0, after = 0
        let p = plan { p in
            let before = p.add("Before", 3)
            stage = p.add("Stage", 1, after: [before])
            p.edit(stage) { $0.isManual = true; $0.manualStart = at(3, 8); $0.manualFinish = at(13, 17) }
            draft = p.add("Draft", 2, level: 2)
            after = p.add("After", 1, after: [stage])
            p.add("Outside", 15)
        }
        XCTAssertEqual(p.t(draft).start, at(3, 8))
        XCTAssertEqual(p.t(stage).start, at(3, 8))
        XCTAssertEqual(p.t(after).start, at(16, 8))
    }

    /// PM-05, PM-06: a summary switched to manual keeps its dates; its duration sets its finish.
    func testASummarySwitchedToManualKeepsItsDates() {
        var stage = 0, draft = 0
        var p = plan { p in
            stage = p.add("Stage", 1)
            draft = p.add("Draft", 4, level: 2)
            p.add("Outside", 15)
        }
        p.setManual(stage, true)
        p.setDuration(draft, .days(6, sizes: p.unitSizes))
        XCTAssertEqual(p.t(stage).finish, at(5, 17))
        p.setDuration(stage, .days(10, sizes: p.unitSizes))
        XCTAssertEqual(p.t(stage).finish, at(13, 17))
        XCTAssertEqual(p.t(stage).duration.minutes, 6 * 480, "its subtasks' length")
        p.setManual(stage, false)
        XCTAssertEqual(p.t(stage).finish, at(9, 17))
    }
}
