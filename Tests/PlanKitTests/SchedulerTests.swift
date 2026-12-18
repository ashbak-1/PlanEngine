// PlanKit: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanKit

final class SchedulerTests: XCTestCase {
    let day = 480

    func testChain() {
        var a = 0, b = 0
        let p = plan { p in
            a = p.add("A", 5)
            b = p.add("B", 3, after: [a])
        }
        XCTAssertEqual(p.t(a).start, at(2, 8))
        XCTAssertEqual(p.t(a).finish, at(6, 17))
        XCTAssertEqual(p.t(b).start, at(9, 8))
        XCTAssertEqual(p.t(b).finish, at(11, 17))
        XCTAssertEqual(p.finishDate, at(11, 17))
        XCTAssertTrue(p.t(a).isCritical)
        XCTAssertTrue(p.t(b).isCritical)
        XCTAssertEqual(p.t(a).totalSlack, 0)
        XCTAssertTrue(p.scheduleWarnings.isEmpty)
    }

    func testSlackOnAParallelPath() {
        var a = 0, b = 0, c = 0
        let p = plan { p in
            a = p.add("A", 5)
            b = p.add("B", 2)
            c = p.add("C", 1, after: [a, b])
        }
        XCTAssertEqual(p.t(b).finish, at(3, 17))
        XCTAssertEqual(p.t(c).start, at(9, 8))
        XCTAssertEqual(p.t(b).totalSlack, 3 * day)
        XCTAssertEqual(p.t(b).freeSlack, 3 * day)
        XCTAssertEqual(p.t(b).lateStart, at(5, 8))
        XCTAssertFalse(p.t(b).isCritical)
        XCTAssertTrue(p.t(a).isCritical)
        XCTAssertTrue(p.t(c).isCritical)
    }

    func testFinishToStartWithLagAndLead() {
        var a = 0, b = 0, c = 0, d = 0
        let p = plan { p in
            a = p.add("A", 2)
            b = p.add("B", 1, after: [a], lag: .days(1))
            c = p.add("C", 3)
            d = p.add("D", 2, after: [c], lag: .days(-1))
        }
        XCTAssertEqual(p.t(b).start, at(5, 8), "one working day after Tuesday 17:00")
        XCTAssertEqual(p.t(b).finish, at(5, 17))
        XCTAssertEqual(p.t(d).start, at(4, 8), "one day before C finishes on Wednesday")
        XCTAssertEqual(p.t(d).finish, at(5, 17))
    }

    func testOtherLinkTypes() {
        var a = 0, ss = 0, ff = 0, sf = 0
        let p = plan { p in
            a = p.add("A", 3)
            ss = p.add("SS", 2, after: [a], type: .startToStart, lag: .days(1))
            ff = p.add("FF", 1, after: [a], type: .finishToFinish)
            sf = p.add("SF", 1, after: [a], type: .startToFinish, lag: .days(2))
        }
        XCTAssertEqual(p.t(ss).start, at(3, 8))
        XCTAssertEqual(p.t(ss).finish, at(4, 17))
        XCTAssertEqual(p.t(ff).start, at(4, 8))
        XCTAssertEqual(p.t(ff).finish, at(4, 17))
        XCTAssertEqual(p.t(sf).start, at(3, 8))
        XCTAssertEqual(p.t(sf).finish, at(3, 17))
    }

    func testMilestone() {
        var a = 0, m = 0, c = 0
        let p = plan { p in
            a = p.add("A", 2)
            m = p.add("M", 0, after: [a])
            c = p.add("C", 1, after: [m])
        }
        XCTAssertEqual(p.t(m).start, at(3, 17))
        XCTAssertEqual(p.t(m).finish, at(3, 17))
        XCTAssertTrue(p.t(m).isShownAsMilestone)
        XCTAssertEqual(p.t(c).start, at(4, 8))
    }

    func testStartAndFinishConstraints() {
        var snet = 0, fnet = 0, mfo = 0
        let p = plan { p in
            snet = p.add("SNET", 1)
            p.edit(snet) { $0.constraint = Constraint(.startNoEarlierThan, date: at(4, 8)) }
            fnet = p.add("FNET", 1)
            p.edit(fnet) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(6, 17)) }
            mfo = p.add("MFO", 1)
            p.edit(mfo) { $0.constraint = Constraint(.mustFinishOn, date: at(5, 17)) }
        }
        XCTAssertEqual(p.t(snet).start, at(4, 8))
        XCTAssertEqual(p.t(fnet).start, at(6, 8))
        XCTAssertEqual(p.t(mfo).start, at(5, 8))
        XCTAssertEqual(p.t(mfo).finish, at(5, 17))
    }

    func testMustStartOnHoldsAgainstALinkAndMakesNegativeSlack() {
        var a = 0, b = 0
        let p = plan { p in
            a = p.add("A", 3)
            b = p.add("B", 1, after: [a])
            p.edit(b) { $0.constraint = Constraint(.mustStartOn, date: at(3, 8)) }
        }
        XCTAssertEqual(p.t(b).start, at(3, 8))
        XCTAssertEqual(p.t(a).totalSlack, -2 * day)
        XCTAssertTrue(p.t(a).isCritical)
    }

    func testConstraintsGiveWayWhenNotHonoured() {
        var b = 0
        let p = plan { p in
            p.honorConstraints = false
            let a = p.add("A", 3)
            b = p.add("B", 1, after: [a])
            p.edit(b) { $0.constraint = Constraint(.mustStartOn, date: at(3, 8)) }
        }
        XCTAssertEqual(p.t(b).start, at(5, 8))
    }

    func testNoLaterThanConstraints() {
        var fnlt = 0, snlt = 0
        let p = plan { p in
            let a = p.add("A", 2)
            fnlt = p.add("FNLT", 2, after: [a])
            p.edit(fnlt) { $0.constraint = Constraint(.finishNoLaterThan, date: at(4, 17)) }
            snlt = p.add("SNLT", 1, after: [a])
            p.edit(snlt) { $0.constraint = Constraint(.startNoLaterThan, date: at(3, 8)) }
        }
        XCTAssertEqual(p.t(fnlt).start, at(3, 8))
        XCTAssertEqual(p.t(fnlt).finish, at(4, 17))
        XCTAssertEqual(p.t(snlt).start, at(3, 8))
    }

    func testAsLateAsPossible() {
        var b = 0, c = 0
        let p = plan { p in
            let a = p.add("A", 5)
            b = p.add("B", 1)
            p.edit(b) { $0.constraint = Constraint(.asLateAsPossible) }
            c = p.add("C", 1, after: [a, b])
        }
        XCTAssertEqual(p.t(b).start, at(6, 8))
        XCTAssertEqual(p.t(b).finish, at(6, 17))
        XCTAssertEqual(p.t(c).start, at(9, 8))
    }

    func testDeadlineMakesNegativeSlackWithoutMovingTheTask() {
        var a = 0
        let p = plan { p in
            a = p.add("A", 5)
            p.edit(a) { $0.deadline = at(4, 17) }
        }
        XCTAssertEqual(p.t(a).finish, at(6, 17))
        XCTAssertEqual(p.t(a).totalSlack, -2 * day)
        XCTAssertTrue(p.t(a).isCritical)
    }

    func testSummaryLinksAndRollUp() {
        var x = 0, s = 0, a = 0, b = 0, y = 0
        let p = plan { p in
            x = p.add("X", 1)
            s = p.add("S", 1)
            a = p.add("A", 2, level: 2)
            b = p.add("B", 3, level: 2, after: [a])
            y = p.add("Y", 1, after: [s])
            p.edit(s) { $0.predecessors = [Dependency(predecessorUID: x)] }
        }
        XCTAssertTrue(p.t(s).isSummary)
        XCTAssertEqual(p.t(a).start, at(3, 8), "the summary's link holds its subtasks back")
        XCTAssertEqual(p.t(b).start, at(5, 8))
        XCTAssertEqual(p.t(b).finish, at(9, 17))
        XCTAssertEqual(p.t(s).start, at(3, 8))
        XCTAssertEqual(p.t(s).finish, at(9, 17))
        XCTAssertEqual(p.t(s).duration.minutes, 5 * day)
        XCTAssertEqual(p.t(y).start, at(10, 8), "a link from a summary waits for all its subtasks")
        for uid in [x, s, a, b, y] { XCTAssertTrue(p.t(uid).isCritical, p.t(uid).name) }
    }

    func testSummaryPercentCompleteIsWeightedByDuration() {
        var s = 0
        var p = plan { p in
            s = p.add("S", 1)
            p.add("A", 1, level: 2)
            p.add("B", 3, level: 2)
        }
        p.setPercentComplete(p.tasks[1].uid, 100)
        XCTAssertEqual(p.t(s).percentComplete, 25)
    }

    func testProgress() {
        var a = 0, b = 0, done = 0, after = 0
        let p = plan { p in
            a = p.add("A", 4)
            p.edit(a) {
                $0.actualStart = at(3, 8)
                $0.percentComplete = 50
            }
            b = p.add("B", 2, after: [a])
            done = p.add("Done", 2)
            p.edit(done) {
                $0.actualStart = at(2, 8)
                $0.actualFinish = at(4, 17)
                $0.percentComplete = 100
            }
            after = p.add("After", 1, after: [done])
        }
        XCTAssertEqual(p.t(a).start, at(3, 8))
        XCTAssertEqual(p.t(a).finish, at(6, 17))
        XCTAssertEqual(p.t(b).start, at(9, 8))
        XCTAssertEqual(p.t(done).finish, at(4, 17))
        XCTAssertFalse(p.t(done).isCritical)
        XCTAssertEqual(p.t(after).start, at(5, 8))
    }

    func testLoopIsReportedAndScheduled() {
        var a = 0, b = 0
        let p = plan { p in
            a = p.add("A", 1)
            b = p.add("B", 1, after: [a])
            p.edit(a) { $0.predecessors = [Dependency(predecessorUID: b)] }
        }
        XCTAssertFalse(p.scheduleWarnings.isEmpty)
        XCTAssertTrue(p.scheduleWarnings.contains { $0.message.contains("loop") })
        XCTAssertEqual(p.t(a).start, at(2, 8))
        XCTAssertEqual(p.t(b).start, at(2, 8))
    }

    func testTaskCalendarAndElapsedDuration() {
        var six = 0, elapsed = 0
        let p = plan { p in
            var sixDay = ProjectCalendar.standard(uid: 2)
            sixDay.name = "Six-day"
            sixDay.week[.saturday] = .standard
            p.calendars.append(sixDay)
            six = p.add("Six", 6)
            p.edit(six) { $0.calendarUID = 2 }
            elapsed = p.add("Cure", 0)
            p.edit(elapsed) {
                $0.duration = PlanDuration(minutes: 2880, unit: .days, isElapsed: true)
                $0.isMilestone = false
            }
        }
        XCTAssertEqual(p.t(six).finish, at(7, 17))
        XCTAssertEqual(p.t(elapsed).finish, at(4, 8))
    }

    func testHolidayOnTheProjectCalendar() {
        var a = 0
        let p = plan { p in
            p.calendars[0].exceptions = [.holiday("Show day", on: at(4, 0))]
            a = p.add("A", 3)
        }
        XCTAssertEqual(p.t(a).finish, at(5, 17))
    }

    func testFinishScheduledPlanIsLeftAlone() {
        var a = 0
        let p = plan { p in
            p.scheduleFromStart = false
            a = p.add("A", 3)
            p.edit(a) { $0.start = at(10, 8); $0.finish = at(12, 17) }
        }
        XCTAssertTrue(p.isReadOnly)
        XCTAssertEqual(p.t(a).start, at(10, 8))
        XCTAssertFalse(p.scheduleWarnings.isEmpty)
    }
}
