// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Run 6: dates that go out of step with a plan after an edit.
final class Run6DatesTests: XCTestCase {
    /// Fixed work spread over the whole task keeps the task's length when a day off falls inside it.
    func testADayOffDoesNotShortenSharedFixedWork() {
        var task = 0
        var p = plan { p in
            task = p.add("Shared", 5)
            let ann = p.addResource(name: "Ann"), bob = p.addResource(name: "Bob")
            _ = p.assign(resource: ann, to: task)
            _ = p.assign(resource: bob, to: task)
            p.edit(task) { $0.type = .fixedWork }
        }
        // Bob's 20 hours at 100% are spread over the five days, as Project saves them after a longer duration.
        for row in p.assignments.indices {
            p.assignments[row].work = row == 0 ? 2400 : 1200
            p.assignments[row].start = at(2, 8)
            p.assignments[row].finish = at(6, 17)
        }
        p.reschedule()
        XCTAssertEqual(p.t(task).finish, at(6, 17))
        p.calendars[0].exceptions.append(CalendarException(name: "Closed", firstDay: at(4, 8).dayIndex, lastDay: at(4, 8).dayIndex, schedule: DaySchedule([])))
        p.reschedule()
        XCTAssertEqual(p.t(task).duration.minutes, 2400)
        XCTAssertEqual(p.t(task).finish, at(9, 17))
    }

    /// Project's answers (16.0.20625): a manual task keeps its mode, dates and length when it gets a subtask, and
    /// still has them when the subtask moves out again.
    func testAManualTaskKeepsItsDatesAsASummary() {
        var first = 0, second = 0
        var p = plan { p in
            first = p.add("First", 5)
            second = p.add("Second", 2)
            for (uid, day) in [(first, 2), (second, 9)] {
                p.setManual(uid, true)
                p.setManualStart(uid, at(day, 8))
            }
        }
        p.indent(second)
        p.setDuration(second, .days(10))
        XCTAssertTrue(p.t(first).isSummary && p.t(first).isManual)
        XCTAssertEqual(p.t(first).start, at(2, 8))
        XCTAssertEqual(p.t(first).finish, at(6, 17))
        XCTAssertEqual(p.t(first).duration.minutes, 4800)
        p.outdent(second)
        XCTAssertTrue(!p.t(first).isSummary && p.t(first).isManual)
        XCTAssertEqual(p.t(first).start, at(2, 8))
        XCTAssertEqual(p.t(first).finish, at(6, 17))
        XCTAssertEqual(p.t(first).duration.minutes, 2400)
    }
}
