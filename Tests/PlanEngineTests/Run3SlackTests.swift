// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Late dates and slack Microsoft Project showed in conformance run 3 (docs/SPEC.md, 6.7 and 6.8).
final class Run3SlackTests: XCTestCase {
    /// A person who works on `days` only, 8 to 5.
    func person(_ name: String, _ days: [Weekday], in p: inout Project) -> Int {
        let uid = p.calendars.map(\.uid).max()! + 1
        var calendar = ProjectCalendar(uid: uid, name: name, baseCalendarUID: p.calendarUID)
        for day in Weekday.allCases where !days.contains(day) { calendar.week[day] = .nonWorking }
        p.calendars.append(calendar)
        let resource = p.addResource(name: name)
        p.resources[p.resources.firstIndex { $0.uid == resource }!].calendarUID = uid
        return resource
    }

    /// H-005 Task 24: the material is there from the first person's start to the last one's finish.
    func testAMaterialRunsWithThePeople() {
        var p = Project(name: "Test", startDate: at(2, 8))
        let job = p.add("Job", 5)
        p.edit(job) { $0.type = .fixedDuration }
        let pat = person("Pat", [.tuesday, .wednesday, .thursday], in: &p)
        let tiles = p.addResource(name: "Tiles", type: .material)
        p.assign(resource: pat, to: job)
        let supply = p.assign(resource: tiles, to: job)!
        p.reschedule()
        XCTAssertEqual(p.t(job).start, at(2, 8))
        XCTAssertEqual(p.t(job).finish, at(6, 17))
        XCTAssertEqual(p.assignments.first { $0.uid == supply }?.start, at(3, 8))
        XCTAssertEqual(p.assignments.first { $0.uid == supply }?.finish, at(5, 17))
    }

    /// H-020 Task 45, H-005 Task 24: three days of fixed duration, for someone who is there Monday to
    /// Wednesday, can't start as late as Wednesday to finish by Friday: they would have one day, not three.
    func testALateFixedDurationTaskLeavesItsPeopleTheirTime() {
        var p = Project(name: "Test", startDate: at(2, 8))
        let job = p.add("Job", 3)
        p.add("End", 10)
        p.edit(job) { $0.type = .fixedDuration }
        let pat = person("Pat", [.monday, .tuesday, .wednesday], in: &p)
        p.assign(resource: pat, to: job)
        p.reschedule()
        XCTAssertEqual(p.t(job).lateFinish, at(13, 17))
        XCTAssertEqual(p.t(job).lateStart, at(9, 8))
        XCTAssertEqual(p.t(job).totalSlack, 5 * 480)
    }

    /// A task a date holds until Sunday: its late finish is the limit itself only while it can still
    /// start when it does (X-023 Task 18), and the end of working time before it otherwise (H-005 Task 3).
    func testALimitAtAnotherTimeOfDay() {
        func late(_ limit: WallTime) -> PlanTask {
            var p = Project(name: "Test", startDate: at(2, 8))
            let job = p.add("Job", 1)
            p.edit(job) {
                $0.constraint = Constraint(.finishNoEarlierThan, date: at(8, 17))
                $0.deadline = limit
            }
            let pat = person("Pat", [.monday, .tuesday, .wednesday, .thursday], in: &p)
            p.assign(resource: pat, to: job)
            p.reschedule()
            XCTAssertEqual(p.t(job).start, at(5, 8))
            XCTAssertEqual(p.t(job).finish, at(8, 17))
            return p.t(job)
        }
        XCTAssertEqual(late(at(6, 12)).lateStart, at(5, 8))
        XCTAssertEqual(late(at(6, 12)).lateFinish, at(6, 12))
        XCTAssertEqual(late(at(6, 12)).totalSlack, -240)
        XCTAssertEqual(late(at(5, 8)).lateStart, at(4, 8))
        XCTAssertEqual(late(at(5, 8)).lateFinish, at(4, 17))
    }

    /// A start-to-start link with a day's lead: it limits the late start only when that makes the task
    /// late (H-020 Task 1); otherwise the task just finishes late with its successor (X-009 Task 5).
    func testALeadLimitsTheLateStartOfALateTaskOnly() {
        func late(_ deadline: WallTime) -> PlanTask {
            var job = 0
            return plan { p in
                job = p.add("Job", 5)
                let next = p.add("Next", 3, after: [job], type: .startToStart, lag: .days(-1, sizes: p.unitSizes))
                p.edit(next) {
                    $0.constraint = Constraint(.startNoEarlierThan, date: at(9, 8))
                    $0.deadline = deadline
                }
                p.add("End", 20)
            }.t(job)
        }
        // Next is due on the 12th, so at the latest it starts on the 10th; Job could start on the 11th
        // for the link, but finishes on the 12th with it.
        XCTAssertEqual(late(at(12, 17)).lateFinish, at(12, 17))
        XCTAssertEqual(late(at(12, 17)).lateStart, at(6, 8))
        // Next is due on 27 February, so it should start on the 25th and Job on the 26th.
        XCTAssertEqual(late(at(27, 17, month: 2)).lateStart, at(26, 8, month: 2))
        XCTAssertEqual(late(at(27, 17, month: 2)).lateFinish, at(4, 17))
        XCTAssertEqual(late(at(27, 17, month: 2)).totalSlack, -960)
    }

    /// A date holds Job three days before its predecessor ends, and Job is due before that too: it is as
    /// late as its links say, not as both together (H-018 Task 7, H-014 Task 15, H-004 Task 11).
    func testATaskHeldByItsDateIsAsLateAsItsLinksSayWhateverItsDeadline() {
        func slack(_ deadline: WallTime) -> Int {
            var job = 0
            var p = plan { p in
                let first = p.add("First", 8)
                job = p.add("Job", 2, after: [first])
                p.edit(job) {
                    $0.constraint = Constraint(.startNoLaterThan, date: at(9, 8))
                    $0.deadline = deadline
                }
            }
            p.honorConstraints = true
            p.reschedule()
            XCTAssertEqual(p.t(job).start, at(9, 8))
            return p.t(job).totalSlack
        }
        XCTAssertEqual(slack(at(13, 17)), -3 * 480, "the links: 12 March")
        XCTAssertEqual(slack(at(9, 17)), -3 * 480, "a day late for the deadline as well")
        // Its date, not its deadline, is a last task's late start (PS-12 to PS-15).
        XCTAssertEqual(slack(at(3, 17)), -3 * 480, "the deadline does not count")
    }

    /// H-017 Task 23: a finish-to-finish link does not move a Start No Later Than task where dates win,
    /// but its slack says how far it is from the finish the link asks for.
    func testAFinishLinkDoesNotMoveAStartNoLaterThanTask() {
        var job = 0
        var p = plan { p in
            let first = p.add("First", 8)
            job = p.add("Job", 2, after: [first], type: .finishToFinish)
            p.add("End", 20)
            p.edit(job) { $0.constraint = Constraint(.startNoLaterThan, date: at(16, 8)) }
            p.honorConstraints = false
        }
        XCTAssertEqual(p.t(job).finish, at(11, 17), "links win")
        p.honorConstraints = true
        p.multipleCriticalPaths = true
        p.reschedule()
        XCTAssertEqual(p.t(job).start, at(2, 8))
        XCTAssertEqual(p.t(job).finish, at(3, 17))
        XCTAssertEqual(p.t(job).lateStart, at(16, 8))
        XCTAssertEqual(p.t(job).lateFinish, at(17, 17))
        XCTAssertEqual(p.t(job).totalSlack, -6 * 480)
        XCTAssertTrue(p.t(job).isCritical)
    }

    /// Multiple critical paths: a subtask with a successor of its own is not held by what follows its
    /// summary (H-017 Tasks 10 and 11); one without is (H-007 Tasks 27 and 28).
    func testASummarysSuccessorHoldsOnlySubtasksWithoutTheirOwn() {
        var linked = 0, last = 0
        var p = plan { p in
            let phase = p.add("Phase", 1)
            linked = p.add("Linked", 2, level: 2)
            last = p.add("Last", 5, level: 2)
            let own = p.add("Own", 1, after: [linked])
            p.edit(own) { $0.constraint = Constraint(.startNoEarlierThan, date: at(18, 8)) }
            p.add("After", 1, after: [phase])
        }
        XCTAssertEqual(p.t(linked).lateFinish, at(17, 17), "one critical path: due by the plan's finish")
        p.multipleCriticalPaths = true
        p.reschedule()
        XCTAssertEqual(p.t(last).lateFinish, at(6, 17), "due when After starts")
        XCTAssertEqual(p.t(linked).lateFinish, at(17, 17), "due when Own starts, not After")
    }

    /// PS-08, H-008 Tasks 11 and 38: where links win, a link that sets its start places a Must Finish On
    /// task, even to finish before its date. Finish links alone leave it there.
    func testWhereLinksWinAStartLinkReplacesMustFinishOn() {
        var tasks: [Int] = []
        var p = plan { p in
            let first = p.add("First", 5)
            tasks = [p.add("FF", 2, after: [first], type: .finishToFinish), p.add("SS", 2, after: [first], type: .startToStart),
                     p.add("SS and FF", 2, after: [first], type: .startToStart), p.add("None", 2)]
            p.edit(tasks[2]) { $0.predecessors.append(Dependency(predecessorUID: first, type: .finishToFinish)) }
            for task in tasks { p.edit(task) { $0.constraint = Constraint(.mustFinishOn, date: at(13, 17)) } }
        }
        p.honorConstraints = false
        p.reschedule()
        XCTAssertEqual(tasks.map { p.t($0).finish }, [at(13, 17), at(3, 17), at(6, 17), at(13, 17)])
    }

    /// PS-10: a lead whose limit is exactly the task's start leaves it no slack, and none to lose either.
    func testALeadsLimitOnTheStartItself() {
        var job = 0
        let p = plan { p in
            let first = p.add("First", 5)
            job = p.add("Job", 3, after: [first])
            let next = p.add("Next", 2, after: [job], type: .startToStart, lag: .days(-0.5, sizes: p.unitSizes))
            p.edit(next) { $0.deadline = at(10, 12) }
        }
        XCTAssertEqual(p.t(job).lateStart, at(9, 8))
        XCTAssertEqual(p.t(job).totalSlack, 0)
    }

    /// PS-01 to PS-05: with multiple critical paths a chain's last task has no slack, unless a deadline or
    /// date of its own gives it another limit.
    func testALastTasksOwnLimitReplacesItsFinish() {
        func last(_ change: @escaping (inout PlanTask) -> Void) -> PlanTask {
            var job = 0
            var p = plan { p in
                let first = p.add("First", 5)
                job = p.add("Job", 3, after: [first])
                p.add("Long", 20)
                p.edit(job, change)
            }
            p.multipleCriticalPaths = true
            p.reschedule()
            return p.t(job)
        }
        func slack(_ change: @escaping (inout PlanTask) -> Void) -> Int { last(change).totalSlack / 60 }
        XCTAssertEqual(slack { _ in }, 0)
        XCTAssertEqual(slack { $0.deadline = at(18, 17) }, 40)
        XCTAssertEqual(slack { $0.deadline = at(10, 17) }, 0, "inside the task")
        let missed = last { $0.deadline = at(5, 17) }
        XCTAssertEqual([missed.lateStart, missed.lateFinish], [at(5, 17), at(11, 17)])
        XCTAssertEqual(missed.totalSlack, -480)
        XCTAssertEqual(slack { $0.constraint = Constraint(.startNoLaterThan, date: at(16, 8)) }, 40)
        XCTAssertEqual(slack { $0.constraint = Constraint(.finishNoLaterThan, date: at(18, 17)) }, 40)
        XCTAssertEqual(last { $0.constraint = Constraint(.asLateAsPossible) }.finish, at(27, 17))
    }
}
