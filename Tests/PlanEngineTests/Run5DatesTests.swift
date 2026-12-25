// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Dates Microsoft Project gave the random plans of conformance run 5 (docs/SPEC.md, 6.3 to 6.11 and 6.13):
/// small plans that each show one rule. The March 2026 dates are worked out by hand from the rule.
final class Run5DatesTests: XCTestCase {
    /// Someone who works on `days` only, 8 to 5.
    private func person(_ name: String, _ days: [Weekday], in p: inout Project) -> Int {
        let uid = p.calendars.map(\.uid).max()! + 1
        var calendar = ProjectCalendar(uid: uid, name: name, baseCalendarUID: p.calendarUID)
        for day in Weekday.allCases where !days.contains(day) { calendar.week[day] = .nonWorking }
        p.calendars.append(calendar)
        let resource = p.addResource(name: name)
        p.resources[p.resources.firstIndex { $0.uid == resource }!].calendarUID = uid
        return resource
    }

    private func set(_ uid: Int, _ kind: ConstraintKind, _ date: WallTime? = nil, in p: inout Project) {
        p.edit(uid) { $0.constraint = Constraint(kind, date: date) }
    }

    /// A plan scheduled from its finish on Friday 27 March.
    private func finishPlan(linksWin: Bool, _ build: (inout Project) -> Void) -> Project {
        plan { p in
            p.scheduleFromStart = false
            p.honorConstraints = !linksWin
            p.finishDate = at(27, 17)
            build(&p)
        }
    }

    // MARK: Tasks under way

    /// H-108 Task 17, H-176: a task that gets under way takes in all of the wait its links ask for.
    func testATaskThatGetsUnderWayWaitsForAllItsLinksAsk() {
        var first = 0, job = 0
        var p = plan { p in
            p.honorConstraints = true
            first = p.add("First", 3)
            job = p.add("Job", 2, after: [first])
            set(job, .mustStartOn, at(2, 8), in: &p)
            p.edit(job) { $0.type = .fixedDuration }
        }
        XCTAssertEqual(p.t(job).start, at(2, 8))
        XCTAssertTrue(p.setPercentComplete(job, 50))
        // One day is done; the other waits until Wednesday evening. 8 of 32 hours.
        XCTAssertEqual(p.t(job).finish, at(5, 17))
        XCTAssertEqual(p.t(job).duration.minutes, 4 * 480)
        XCTAssertEqual(p.t(job).percentComplete, 25)
        XCTAssertEqual(p.t(first).finish, at(4, 17))
    }

    /// H-176 Task 2, H-269 Task 6: an elapsed task takes a wait into its duration, whatever its type.
    func testAnElapsedTaskUnderWayLastsLonger() {
        var first = 0, job = 0
        var p = plan { p in
            first = p.add("First", 1)
            job = p.add("Job", 1, after: [first])
            p.edit(job) { $0.duration = PlanDuration(minutes: 2 * 1440, unit: .days, isElapsed: true) }
        }
        XCTAssertTrue(p.setPercentComplete(job, 50))
        XCTAssertEqual(p.t(job).finish, at(4, 17))
        p.setDuration(first, .days(3, sizes: p.unitSizes))
        XCTAssertEqual(p.t(job).start, at(2, 17))
        XCTAssertEqual(p.t(job).finish, at(5, 17))
        XCTAssertEqual(p.t(job).duration.minutes, 3 * 1440)
        XCTAssertTrue(p.t(job).splits.isEmpty)
    }

    /// H-509 Task 6: a milestone under way whose predecessor moves on gets the move as its duration, still to do.
    func testAMilestoneUnderWayGrows() {
        var first = 0, stone = 0
        var p = plan { p in
            first = p.add("First", 1)
            stone = p.add("Stone", 0, after: [first])
        }
        XCTAssertTrue(p.setPercentComplete(stone, 50))
        p.setDuration(first, .days(3, sizes: p.unitSizes))
        XCTAssertEqual(p.t(stone).duration.minutes, 2 * 480)
        XCTAssertEqual(p.t(stone).percentComplete, 0)
        XCTAssertEqual(p.t(stone).start, at(2, 17))
        XCTAssertEqual(p.t(stone).finish, at(6, 17))
    }

    /// H-196 Task 15, H-216 Task 4: a percentage that ends before anybody has started is no progress.
    func testAPercentageBeforeAnyoneStartsStaysNought() {
        func percent(_ value: Int) -> PlanTask {
            var job = 0
            var p = plan { p in
                job = p.add("Job", 5)
                p.edit(job) { $0.type = .fixedDuration }
                p.assign(resource: person("Pat", [.thursday, .friday], in: &p), to: job)
            }
            p.setPercentComplete(job, value)
            return p.t(job)
        }
        XCTAssertEqual(percent(60).percentComplete, 0)
        XCTAssertNil(percent(60).actualStart)
        XCTAssertEqual(percent(80).percentComplete, 80)
        XCTAssertEqual(percent(80).actualStart, at(2, 8))
    }

    /// H-117 Task 23, H-129 Task 25, H-051 Task 5: what the slack of a task under way counts to.
    func testSlackOfDatedTasksUnderWay() {
        func slack(_ kind: ConstraintKind, _ date: WallTime?, deadline: WallTime? = nil) -> Int {
            var job = 0
            let p = plan { p in
                job = p.add("Job", 2)
                p.add("End", 10)
                set(job, kind, date, in: &p)
                p.edit(job) { $0.actualStart = at(2, 8); $0.percentComplete = 50; $0.deadline = deadline }
            }
            XCTAssertEqual(p.t(job).finish, at(3, 17), "\(kind)")
            return p.t(job).totalSlack
        }
        XCTAssertEqual(slack(.asSoonAsPossible, nil), 8 * 480)
        XCTAssertEqual(slack(.mustFinishOn, at(10, 17)), 5 * 480)
        XCTAssertEqual(slack(.asLateAsPossible, nil), 0)
        XCTAssertEqual(slack(.asLateAsPossible, nil, deadline: at(2, 17)), -480)
    }

    // MARK: Late dates

    /// H-120, H-196, H-227, H-262: what follows only its start doesn't hold a manually scheduled task.
    func testAStartLinkDoesNotHoldAManualTask() {
        func slack(manual: Bool) -> Int {
            var job = 0
            let p = plan { p in
                job = p.add("Job", 5)
                let after = p.add("After", 1, after: [job], type: .startToStart)
                p.add("End", 10)
                p.edit(after) { $0.deadline = at(4, 17) }
                if manual { p.edit(job) { $0.isManual = true; $0.manualStart = at(2, 8) } }
            }
            return p.t(job).totalSlack
        }
        XCTAssertEqual(slack(manual: false), 2 * 480)
        XCTAssertEqual(slack(manual: true), 5 * 480)
    }

    /// H-392 Task 8, H-552 Task 9: a manual task under way that is needed sooner finishes late when it was put. The Saturday
    /// this one starts on counts as a working day.
    func testAManualTaskUnderWayIsNotShownLate() {
        var job = 0
        let p = plan { p in
            job = p.add("Job", 2)
            let after = p.add("After", 1, after: [job])
            p.edit(after) { $0.deadline = at(9, 17) }
            p.edit(job) { $0.isManual = true; $0.manualStart = at(7, 8); $0.actualStart = at(7, 8); $0.percentComplete = 50 }
        }
        XCTAssertEqual(p.t(job).finish, at(9, 17))
        XCTAssertEqual(p.t(job).lateFinish, at(9, 17))
    }

    /// H-163 Task 7, H-275 Task 23: what follows a pinned task, however far down, goes by the late dates of a task that is
    /// as late as possible and already late.
    func testWhatFollowsAPinnedTaskGoesByLateDates() {
        func after(pinned: Bool) -> Project {
            plan { p in
                let short = p.add("Short", 1), long = p.add("Long", 2)
                let next = p.add("Next", 1, after: [short, long])
                let late = p.add("Late", 5)
                p.add("After", 1, after: [next, late])
                // Short can wait a day for Long. Late should be done on Wednesday like Next, two days before it can be.
                if pinned { set(short, .asLateAsPossible, in: &p) }
                set(late, .asLateAsPossible, in: &p)
                for uid in [next, late] { p.edit(uid) { $0.deadline = at(4, 17) } }
            }
        }
        func task(_ name: String, _ p: Project) -> PlanTask { p.tasks.first { $0.name == name }! }
        XCTAssertEqual(task("Short", after(pinned: true)).start, at(3, 8))
        for pinned in [true, false] {
            XCTAssertEqual(task("Late", after(pinned: pinned)).start, at(2, 8))
            XCTAssertEqual(task("Late", after(pinned: pinned)).totalSlack, -2 * 480)
        }
        XCTAssertEqual(task("After", after(pinned: true)).start, at(5, 8))
        XCTAssertEqual(task("After", after(pinned: false)).start, at(9, 8))
    }

    // MARK: From the finish

    /// H-164 Task 3, H-329 Task 5, H-584 Task 5: where dates win, a date typed at a weekend is kept, and starts the plan.
    func testADateAtAWeekendIsKeptFromTheFinish() {
        var held = 0
        let p = finishPlan(linksWin: false) { p in
            held = p.add("Held", 2)
            let visit = p.add("Visit", 1, after: [held])
            set(held, .startNoEarlierThan, at(14, 8), in: &p)
            set(visit, .mustStartOn, at(10, 8), in: &p)
        }
        XCTAssertEqual(p.t(held).start, at(14, 8))
        XCTAssertEqual(p.t(held).finish, at(17, 17))
        let q = finishPlan(linksWin: false) { p in set(p.add("Visit", 1), .mustStartOn, at(7, 8), in: &p) }
        XCTAssertEqual(q.startDate, at(7, 8))
    }

    /// H-155 Task 2, H-189 Task 3: a Finish No Earlier Than task needed before its date doesn't start the plan where dates win.
    func testAFinishDateDoesNotStartThePlan() {
        let p = finishPlan(linksWin: false) { p in
            let before = p.add("Before", 2)
            let visit = p.add("Visit", 1, after: [before], type: .startToStart, lag: .days(3, sizes: p.unitSizes))
            set(before, .finishNoEarlierThan, at(20, 17), in: &p)
            set(visit, .mustStartOn, at(10, 8), in: &p)
        }
        XCTAssertEqual(p.startDate, at(10, 8))
    }

    /// H-261 Task 11, H-350 Task 32: one that is as late as possible stays at its early dates for a deadline it can't meet, too.
    func testAnAsLateAsPossibleTaskStaysForItsDeadline() {
        var last = 0
        let p = finishPlan(linksWin: true) { p in
            let visit = p.add("Visit", 1)
            last = p.add("Last", 1, after: [visit])
            set(visit, .mustStartOn, at(23, 8), in: &p)
            set(last, .asLateAsPossible, in: &p)
            p.edit(last) { $0.deadline = at(10, 17) }
        }
        XCTAssertEqual(p.t(last).start, at(24, 8))
        XCTAssertEqual(p.t(last).lateFinish, at(10, 17))
    }

    /// H-324 Tasks 12 and 18, H-322 Task 14: a follower that is as late as possible, or finishes no earlier than its
    /// date, goes late anyway, so it doesn't leave the task before it on its date.
    func testAFollowerThatGoesLateHasNoRoom() {
        func start(_ kind: ConstraintKind, _ date: WallTime?) -> WallTime {
            var dated = 0
            let p = finishPlan(linksWin: true) { p in
                dated = p.add("Dated", 1)
                let next = p.add("Next", 1, after: [dated])
                let visit = p.add("Visit", 1, after: [next])
                let other = p.add("Other", 1, after: [next])
                set(dated, .startNoEarlierThan, at(18, 8), in: &p)
                set(visit, .mustStartOn, at(17, 8), in: &p)
                set(other, kind, date, in: &p)
            }
            return p.t(dated).start
        }
        XCTAssertEqual(start(.asSoonAsPossible, nil), at(18, 8))
        XCTAssertEqual(start(.asLateAsPossible, nil), at(13, 8))
        XCTAssertEqual(start(.finishNoEarlierThan, at(20, 17)), at(13, 8))
    }

    // MARK: People

    /// A real plan: someone whose work was set to none is there when the links say, outside working time too, and the
    /// others alone decide when the task is done.
    func testSomeoneWithNoWorkStartsWhenTheLinksSay() {
        var job = 0
        let p = plan { p in
            let first = p.add("First", 4)
            job = p.add("Job", 1, after: [first])
            let ann = person("Ann", [.monday, .tuesday, .wednesday, .thursday], in: &p), ben = p.addResource(name: "Ben")
            p.assign(resource: ann, to: job)
            p.assign(resource: ben, to: job)
            let row = p.assignments.firstIndex { $0.resourceUID == ben }!
            p.assignments[row].work = 0
            p.assignments[row].start = at(5, 17)
            p.assignments[row].finish = at(5, 17)
            // With Ben there on Friday and Ann on Monday it had become two days.
            p.edit(job) { $0.duration.minutes = 480 }
        }
        XCTAssertEqual(p.t(job).start, at(5, 17))
        XCTAssertEqual(p.t(job).finish, at(9, 17))
        XCTAssertEqual(p.t(job).duration.minutes, 480)
        XCTAssertEqual(p.t(job).work, 480)
    }
}
