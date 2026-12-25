// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Ordinary dates of conformance run 7, most of them in plans scheduled from their finish (docs/SPEC.md, 6.5 and 6.11;
/// docs/CONFORMANCE.md, 3.26). A plan from its finish ends on Friday 27 March 2026.
final class Run7DatesTests: XCTestCase {
    private func finishPlan(linksWin: Bool = true, _ build: (inout Project) -> Void) -> Project {
        plan { p in
            p.scheduleFromStart = false
            p.honorConstraints = !linksWin
            p.finishDate = at(27, 17)
            build(&p)
        }
    }

    private func set(_ uid: Int, _ kind: ConstraintKind, _ date: WallTime? = nil, in p: inout Project) {
        p.edit(uid) { $0.constraint = Constraint(kind, date: date) }
    }

    private func start(_ uid: Int, at start: WallTime, percent: Int, in p: inout Project) {
        p.edit(uid) { $0.actualStart = start; $0.percentComplete = percent }
    }

    /// H-122 Task 13, H-697 Task 23: where dates win, a Finish No Later Than date keeps a started task from waiting for its
    /// links, but not one with a fixed duration.
    func testFinishNoLaterThanDoesNotHoldAStartedFixedDuration() {
        var fixed = 0, units = 0, long = 0
        var p = plan { p in
            p.honorConstraints = true
            long = p.add("Long", 3)
            func job(_ type: TaskType) -> Int {
                let job = p.add("Job", 4, after: [long], type: .finishToFinish)
                p.edit(job) { $0.type = type }
                set(job, .finishNoLaterThan, at(6, 17), in: &p)
                start(job, at: at(2, 8), percent: 50, in: &p)
                return job
            }
            fixed = job(.fixedDuration)
            units = job(.fixedUnits)
        }
        // A fixed duration takes in only what a move of what comes before adds (SPEC 6.5).
        p.setDuration(long, .days(9))
        XCTAssertEqual(p.t(units).finish, at(5, 17))
        XCTAssertEqual(p.t(fixed).finish, at(12, 17))
    }

    /// H-687 Task 40: nor one that only start-to-finish links ask to finish later.
    func testFinishNoLaterThanDoesNotHoldAStartedTaskWithOnlyStartToFinishLinks() {
        var job = 0
        let p = plan { p in
            p.honorConstraints = true
            let long = p.add("Long", 1)
            set(long, .startNoEarlierThan, at(12, 8), in: &p)
            job = p.add("Job", 4, after: [long], type: .startToFinish)
            set(job, .finishNoLaterThan, at(6, 17), in: &p)
            start(job, at: at(2, 8), percent: 50, in: &p)
        }
        XCTAssertGreaterThan(p.t(job).finish, at(11, 16))
    }

    /// H-744 Task 5: a started task that must finish on a Saturday does where dates win, not on the Friday.
    func testAStartedMustFinishOnTaskFinishesOnItsDayOff() {
        var job = 0
        let p = plan { p in
            p.honorConstraints = true
            job = p.add("Job", 5)
            set(job, .mustFinishOn, at(7, 12), in: &p)
            start(job, at: at(2, 8), percent: 50, in: &p)
        }
        XCTAssertEqual(p.t(job).finish, at(7, 12))
    }

    /// H-203 Task 11, H-492 Task 20: from the finish, a Finish No Earlier Than task without links may start before the plan.
    func testAnUnlinkedFinishNoEarlierThanTaskMayStartBeforeThePlan() {
        var job = 0, first = 0
        let p = finishPlan(linksWin: false) { p in
            first = p.add("First", 3)
            job = p.add("Job", 5)
            set(job, .finishNoEarlierThan, at(20, 17), in: &p)
        }
        XCTAssertEqual(p.t(first).start, at(25, 8))
        XCTAssertEqual(p.t(job).earlyStart, at(16, 8))
        XCTAssertEqual(p.t(job).start, at(23, 8))
    }

    /// H-632 Task 8, H-1077 Task 3: from the finish too, a summary whose subtasks are all done holds nothing before it.
    func testAFinishedSummaryHoldsNothingFromTheFinish() {
        var before = 0
        let p = finishPlan { p in
            before = p.add("Before", 2)
            p.add("Phase", 1, after: [before])
            let done = p.add("Done", 2, level: 2)
            p.edit(done) { $0.actualStart = at(4, 8); $0.actualFinish = at(5, 17); $0.percentComplete = 100 }
        }
        XCTAssertEqual(p.t(before).lateFinish, at(27, 17))
    }

    /// H-049 Task 5, H-589 Task 8: from the finish, a task that a started one began with has until what is left of that one starts.
    func testATaskHasUntilWhatIsLeftOfItsStartedFollowerStarts() {
        var first = 0
        let p = finishPlan { p in
            first = p.add("First", 2)
            let next = p.add("Next", 4, after: [first], type: .startToStart)
            start(next, at: at(16, 8), percent: 50, in: &p)
        }
        XCTAssertEqual(p.t(first).lateStart, at(18, 8))
    }

    /// H-164 Task 20, H-189 Task 9: from the finish, what is left of a started task starts after its deadline, with a stop before it.
    func testWhatIsLeftOfAStartedTaskStartsAfterItsDeadline() {
        var job = 0
        let p = finishPlan { p in
            job = p.add("Job", 4)
            p.edit(job) { $0.deadline = at(19, 17) }
            p.add("Next", 1, after: [job])
            start(job, at: at(9, 8), percent: 50, in: &p)
        }
        XCTAssertEqual(p.t(job).start, at(9, 8))
        XCTAssertEqual(p.t(job).finish, at(23, 17))
    }

    /// H-542 Task 20, H-920 Task 11: where links win, its deadline moves a task off its Must Start On date.
    func testADeadlineMovesAMustStartOnTaskWhereLinksWin() {
        var job = 0
        let p = finishPlan { p in
            job = p.add("Job", 3)
            set(job, .mustStartOn, at(18, 8), in: &p)
            p.edit(job) { $0.deadline = at(18, 17) }
        }
        XCTAssertEqual(p.t(job).lateStart, at(16, 8))
    }

    /// H-628 Task 31, H-1049 Task 17: someone with no work on a task gets none by another duration, unless they were away for
    /// all of it before (DF-19).
    func testAnotherDurationGivesWorkOnlyToSomeoneWhoWasAway() {
        func work(away: Bool) -> [Int] {
            var job = 0
            var p = plan { p in
                job = p.add("Job", 2)
                p.edit(job) { $0.type = .fixedDuration }
                let ann = p.addResource(name: "Ann"), bob = p.addResource(name: "Bob")
                if away {
                    let uid = p.calendars.map(\.uid).max()! + 1
                    var calendar = ProjectCalendar(uid: uid, name: "Bob", baseCalendarUID: p.calendarUID)
                    calendar.exceptions.append(CalendarException(name: "Leave", firstDay: at(2, 8).dayIndex, lastDay: at(3, 8).dayIndex, schedule: DaySchedule([])))
                    p.calendars.append(calendar)
                    p.resources[p.resources.firstIndex { $0.uid == bob }!].calendarUID = uid
                }
                p.assign(resource: ann, to: job)
                p.assign(resource: bob, to: job)
            }
            if !away { p.assignments[1].work = 0; p.assignments[1].start = at(2, 8); p.assignments[1].finish = at(2, 8); p.reschedule() }
            p.setDuration(job, .days(4))
            return p.assignments.map(\.work)
        }
        XCTAssertEqual(work(away: false), [32 * 60, 0])
        XCTAssertEqual(work(away: true), [32 * 60, 16 * 60])
    }
}
