// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Plans scheduled from their finish, as Microsoft Project answered the FN probes and the random plans of
/// conformance run 3 (docs/SPEC.md, 6.11 and 7.1). Every plan here finishes on Friday 27 March 2026.
final class Run3FinishTests: XCTestCase {
    private func finishPlan(linksWin: Bool = true, severalPaths: Bool = false, _ build: (inout Project) -> Void) -> Project {
        plan { p in
            p.scheduleFromStart = false
            p.honorConstraints = !linksWin
            p.multipleCriticalPaths = severalPaths
            p.finishDate = at(27, 17)
            build(&p)
        }
    }

    private func person(_ name: String, off days: [Weekday], in p: inout Project) -> Int {
        let uid = p.calendars.map(\.uid).max()! + 1
        var calendar = ProjectCalendar(uid: uid, name: name, baseCalendarUID: p.calendarUID)
        for day in days { calendar.week[day] = .nonWorking }
        p.calendars.append(calendar)
        let resource = p.addResource(name: name)
        p.resources[p.resources.firstIndex { $0.uid == resource }!].calendarUID = uid
        return resource
    }

    private func set(_ uid: Int, _ kind: ConstraintKind, _ date: WallTime? = nil, in p: inout Project) {
        p.edit(uid) { $0.constraint = Constraint(kind, date: date) }
    }

    /// FN-01: a phase counts a late subtask by its early dates when what follows that stays early, not when it is fixed.
    func testASummaryCountsALateSubtaskThatCouldStayEarlyWithItsEarlyDates() {
        var roomy = 0, fixed = 0
        let p = finishPlan { p in
            let visit = p.add("Visit", 2)
            set(visit, .mustStartOn, at(16, 8), in: &p)
            func phase(_ limit: ConstraintKind) -> Int {
                let phase = p.add("Phase", 1)
                let work = p.add("Work", 2, level: 2, after: [visit])
                let after = p.add("After", 1, after: [work])
                set(after, limit, at(13, 8), in: &p)
                if limit == .startNoEarlierThan { p.edit(after) { $0.deadline = at(13, 17) } }
                return phase
            }
            fixed = phase(.mustStartOn)
            roomy = phase(.startNoEarlierThan)
        }
        XCTAssertEqual(p.t(fixed).start, at(11, 8))
        XCTAssertEqual(p.t(fixed).finish, at(12, 17))
        XCTAssertEqual(p.t(roomy).start, at(18, 8))
        XCTAssertEqual(p.t(roomy).finish, at(19, 17))
        for work in p.tasks where work.name == "Work" { XCTAssertEqual(work.start, at(11, 8)) }
    }

    /// FN-07: a follower takes the place of the plan's finish as the limit, also when it is later.
    func testAFollowerAfterThePlansFinishIsTheLimit() {
        var before = 0, alone = 0, far = 0
        let p = finishPlan { p in
            far = p.add("Far", 2)
            set(far, .mustStartOn, at(1, 8, month: 4), in: &p)
            before = p.add("Before", 2)
            p.edit(far) { $0.predecessors = [Dependency(predecessorUID: before, type: .finishToStart, lag: .zero)] }
            alone = p.add("Alone", 2)
        }
        XCTAssertEqual(p.t(far).start, at(1, 8, month: 4))
        XCTAssertEqual(p.t(before).lateFinish, at(31, 17))
        XCTAssertEqual(p.t(alone).lateFinish, at(27, 17))
    }

    /// FN-12: a Must Start On date on a Saturday is kept as typed.
    func testMustStartOnADayOffIsKeptAsTyped() {
        var job = 0
        let p = finishPlan { p in
            job = p.add("Job", 2)
            set(job, .mustStartOn, at(14, 8), in: &p)
        }
        XCTAssertEqual(p.t(job).start, at(14, 8))
        XCTAssertEqual(p.t(job).finish, at(17, 17))
    }

    /// FN-06: where dates win, a follower that needs the finish earlier leaves an SNET task on its date;
    /// one that needs its start earlier moves it.
    func testADatedTaskMovesForItsStartOnly() {
        func start(_ link: LinkType) -> WallTime {
            var job = 0
            let p = finishPlan(linksWin: false) { p in
                job = p.add("Job", 2)
                set(job, .startNoEarlierThan, at(16, 8), in: &p)
                let after = p.add("After", 1, after: [job], type: link)
                set(after, .mustStartOn, at(12, 8), in: &p)
            }
            return p.t(job).start
        }
        XCTAssertEqual(start(.finishToStart), at(16, 8))
        XCTAssertEqual(start(.startToStart), at(12, 8))
    }

    /// FN-33, FN-34: what is left of a half-done task goes as late as what follows allows, and what comes before has until
    /// then. An As Soon As Possible one stays, and so does one that only the plan's finish limits.
    func testWhatIsLeftOfAStartedTaskGoesLate() {
        func half(_ kind: ConstraintKind, follower: Bool) -> (job: PlanTask, before: PlanTask) {
            var job = 0, before = 0
            var p = finishPlan { p in
                set(p.add("Early", 1), .mustStartOn, at(12, 8), in: &p)
                before = p.add("Before", 2)
                job = p.add("Job", 3, after: [before])
                set(job, kind, in: &p)
                let beside = p.add("Beside", 1, after: [job], type: .startToStart, lag: .days(1, sizes: p.unitSizes))
                p.edit(beside) { $0.deadline = at(13, 17) }
                if follower { set(p.add("Last", 1, after: [job]), .mustStartOn, at(24, 8), in: &p) }
            }
            p.setPercentComplete(job, 50)
            return (p.t(job), p.t(before))
        }
        let late = half(.asLateAsPossible, follower: true)
        XCTAssertEqual(late.job.start, at(12, 8))
        XCTAssertEqual(late.job.finish, at(23, 17))
        XCTAssertEqual(late.job.duration.minutes, 3 * 480)
        XCTAssertEqual(late.before.lateFinish, at(20, 12))
        XCTAssertEqual(half(.asSoonAsPossible, follower: true).job.finish, at(16, 17))
        XCTAssertEqual(half(.asLateAsPossible, follower: false).job.finish, at(16, 17))
    }

    /// FN-40: the stop counts as duration where that is what is set.
    func testTheStopOfAFixedDurationTaskIsDuration() {
        var job = 0
        var p = finishPlan { p in
            job = p.add("Job", 3)
            p.edit(job) { $0.type = .fixedDuration }
            set(job, .asLateAsPossible, in: &p)
            let beside = p.add("Beside", 1, after: [job], type: .startToStart, lag: .days(1, sizes: p.unitSizes))
            p.edit(beside) { $0.deadline = at(13, 17) }
            set(p.add("Last", 1, after: [job]), .mustStartOn, at(24, 8), in: &p)
        }
        p.setPercentComplete(job, 50)
        for _ in 0..<2 {
            XCTAssertEqual(p.t(job).finish, at(23, 17))
            XCTAssertEqual(p.t(job).duration.minutes, 8 * 480)
            XCTAssertEqual(p.t(job).percentComplete, 19)
            p.reschedule()
        }
    }

    /// H-021 Tasks 7, 26 and 27, PM-32: everybody works up to the task's finish, so whoever needs less time starts later.
    func testPeopleWorkUpToTheFinish() {
        var job = 0, first = 0, second = 0
        let p = finishPlan { p in
            p.add("Long", 15)
            job = p.add("Job", 5)
            set(job, .asLateAsPossible, in: &p)
            let ann = person("Ann", off: [.thursday, .friday], in: &p), dee = person("Dee", off: [], in: &p)
            first = p.assign(resource: ann, to: job)!
            second = p.assign(resource: dee, to: job)!
        }
        let dee = p.assignments.first { $0.uid == second }!, ann = p.assignments.first { $0.uid == first }!
        XCTAssertEqual(p.t(job).finish, at(27, 17))
        XCTAssertEqual(dee.start, at(23, 8))
        XCTAssertEqual(dee.finish, at(27, 17))
        XCTAssertEqual(ann.finish, at(25, 17))
        XCTAssertEqual(ann.start, p.t(job).start)
        XCTAssertEqual(ann.start, at(17, 8))
    }

    /// FN-35: a late task with a deadline and a link of its own keeps its early dates, whatever the deadline, and a deadline
    /// after the plan's finish is its late finish.
    func testALateTaskKeepsItsEarlyDatesForItsDeadline() {
        for kind in [ConstraintKind.asSoonAsPossible, .startNoEarlierThan] {
            for (deadline, slack) in [(at(26, 17), -3), (at(27, 17), -2), (at(30, 17), -1)] {
                var job = 0
                let p = finishPlan { p in
                    let visit = p.add("Visit", 2)
                    set(visit, .mustStartOn, at(24, 8), in: &p)
                    job = p.add("Job", 4, after: [visit])
                    p.edit(job) {
                        $0.constraint = kind == .asSoonAsPossible ? Constraint(kind) : Constraint(kind, date: at(3, 8))
                        $0.deadline = deadline
                    }
                }
                XCTAssertEqual(p.t(job).start, at(26, 8))
                XCTAssertEqual(p.t(job).lateFinish, deadline)
                XCTAssertEqual(p.t(job).totalSlack, slack * 480)
            }
        }
    }

    /// FN-08, FN-38: with several critical paths each chain ends when it finishes early, and one that starts late starts there.
    func testEveryChainIsCritical() {
        var a = 0, b = 0, alone = 0
        let p = finishPlan(severalPaths: true) { p in
            a = p.add("A", 3)
            b = p.add("B", 2, after: [a])
            alone = p.add("Alone", 2)
            set(alone, .asLateAsPossible, in: &p)
            p.add("Long", 15)
        }
        XCTAssertEqual(p.t(b).lateFinish, p.t(b).earlyFinish)
        XCTAssertTrue(p.t(b).isCritical)
        XCTAssertEqual(p.t(alone).start, at(26, 8))
        XCTAssertEqual(p.t(alone).earlyStart, at(26, 8))
        XCTAssertEqual(p.t(alone).totalSlack, 0)
    }

    /// PL-40 Eve: a moved task is compared again where it is now, so it goes on past a task it meets there.
    func testAMovedTaskGivesWayAgain() {
        var first = 0, second = 0, other = 0
        var p = finishPlan { p in
            first = p.add("First", 2)
            second = p.add("Second", 2, after: [first])
            other = p.add("Other", 2)
            p.add("Long", 20)
            let eve = p.addResource(name: "Eve")
            for task in [first, second, other] {
                set(task, .asLateAsPossible, in: &p)
                p.assign(resource: eve, to: task)
            }
        }
        p.levelResources(LevelingOptions(order: .standard))
        XCTAssertEqual(p.t(second).start, at(26, 8))
        XCTAssertEqual(p.t(first).start, at(24, 8))
        XCTAssertEqual(p.t(other).start, at(20, 8))
        XCTAssertEqual(p.t(other).lateStart, at(20, 8))
        XCTAssertEqual(p.t(other).lateFinish, at(27, 17))
        XCTAssertEqual(p.t(other).freeSlack, 0)
    }

    /// FN-11: free slack goes no further than the task's own late start.
    func testFreeSlackEndsAtTheLateStart() {
        var job = 0
        let p = finishPlan { p in
            job = p.add("Job", 2)
            set(job, .finishNoLaterThan, at(18, 17), in: &p)
            p.add("Long", 15)
        }
        XCTAssertEqual(p.t(job).start, at(17, 8))
        XCTAssertEqual(p.t(job).freeSlack, 0)
    }
}
