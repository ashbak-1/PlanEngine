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

    /// H-008 Task 12, H-045 Task 26: a manual task that starts on a Saturday.
    func testPeopleAreOnAManualTaskFromItsStartToItsFinish() {
        var site = 0
        var p = plan { p in
            site = p.add("Site", 2)
            p.edit(site) { $0.isManual = true; $0.manualStart = at(7, 8); $0.manualFinish = at(9, 17) }
            p.add("Outside", 20)
        }
        p.assign(resource: p.addResource(name: "Ann"), to: site)
        XCTAssertEqual(p.assignments[0].start, at(7, 8))
        XCTAssertEqual(p.assignments[0].finish, at(9, 17))
        // PP-21, H-067 Task 27: once started, its late start is still its late finish less its length.
        p.setPercentComplete(site, 50)
        XCTAssertEqual(p.t(site).lateStart, at(26, 8))
    }

    /// PP-19, PP-20, H-070 Task 7: Ann is done on the 6th, Ben, who was away for two days, on the 10th.
    func testALongerDurationGivesMoreWorkToThoseStillAtIt() {
        var build = 0
        var p = plan { p in
            build = p.add("Build", 5)
            p.add("Outside", 20)
        }
        let ann = p.addResource(name: "Ann"), ben = p.addResource(name: "Ben")
        p.addResourceException(ben, CalendarException(name: "Leave", firstDay: at(4, 0).dayIndex, lastDay: at(5, 0).dayIndex))
        p.assign(resource: ann, to: build)
        p.assign(resource: ben, to: build)
        XCTAssertEqual(p.t(build).duration.minutes, 7 * 480)
        p.setPercentComplete(build, 50)
        p.setDuration(build, .days(9))
        XCTAssertEqual(p.t(build).finish, at(12, 17))
        XCTAssertEqual(p.assignments.map(\.work), [40 * 60, 56 * 60])
        XCTAssertEqual(p.assignments.map(\.finish), [at(6, 17), at(12, 17)])
        XCTAssertEqual(p.t(build).percentComplete, 39, "28 of 72 hours")
        p.setDuration(build, .days(4))
        XCTAssertEqual(p.assignments.map(\.work), [32 * 60, 16 * 60])
        XCTAssertEqual(p.t(build).percentComplete, 88, "28 of 32 hours")
    }

    /// H-032 Task 17: 32 hours each, one of them away for two days; six days become four and a half.
    func testShorterFixedWorkIsSqueezedIntoTheTime() {
        var job = 0
        var p = plan { p in
            job = p.add("Job", 4)
            p.edit(job) { $0.type = .fixedWork }
        }
        let ann = p.addResource(name: "Ann"), ben = p.addResource(name: "Ben")
        p.addResourceException(ben, CalendarException(name: "Leave", firstDay: at(3, 0).dayIndex, lastDay: at(4, 0).dayIndex))
        for person in [ann, ben] {
            p.assignments.append(Assignment(uid: person, taskUID: job, resourceUID: person, units: 1, work: 32 * 60))
        }
        p.reschedule()
        XCTAssertEqual(p.t(job).finish, at(9, 17))
        p.setDuration(job, .days(4.5))
        for _ in 0..<2 {
            XCTAssertEqual(p.t(job).finish, at(6, 12))
            XCTAssertEqual(p.assignments.map(\.work), [32 * 60, 32 * 60])
            XCTAssertEqual(p.assignments.map(\.units), [1, 1])
            XCTAssertEqual(p.assignments.map(\.finish), [at(5, 17), at(6, 12)])
            p.reschedule()
        }
    }

    /// H-002 Task 2, H-028 Task 1, H-045 Task 47, H-074 Task 1: with links winning, "must finish on" a Saturday
    /// finishes on Friday evening. "Finish no earlier than", and dates winning, keep the date.
    func testMustFinishOnASaturdayFinishesOnFridayWhenLinksWin() {
        for (honour, kind, finish) in [
            (false, ConstraintKind.mustFinishOn, at(6, 17)), (false, .finishNoEarlierThan, at(7, 17)), (true, .mustFinishOn, at(7, 17)),
        ] {
            var job = 0
            let p = plan { p in
                job = p.add("Job", 2)
                p.edit(job) { $0.constraint = Constraint(kind, date: at(7, 17)) }
                p.add("Outside", 15)
                p.honorConstraints = honour
            }
            XCTAssertEqual(p.t(job).start, at(5, 8))
            XCTAssertEqual(p.t(job).finish, finish)
            XCTAssertEqual(p.t(job).earlyFinish, finish)
        }
    }

    /// H-064 Task 10, H-081 Task 9: the date falls on a day off of someone on the task, so the work
    /// counted back from it is done on Wednesday, and so is the task.
    func testMustFinishOnFinishesWhenThePeopleOnItAreDone() {
        var job = 0
        let p = plan { p in
            let ann = p.addResource(name: "Ann"), ben = p.addResource(name: "Ben")
            p.addResourceException(ann, CalendarException(name: "Leave", firstDay: at(12, 0).dayIndex, lastDay: at(13, 0).dayIndex))
            job = p.add("Job", 3)
            p.edit(job) { $0.constraint = Constraint(.mustFinishOn, date: at(13, 17)) }
            for person in [ann, ben] {
                p.assignments.append(Assignment(uid: person, taskUID: job, resourceUID: person, units: 1, work: 24 * 60))
            }
            p.add("Outside", 15)
            p.honorConstraints = false
        }
        XCTAssertEqual(p.t(job).start, at(9, 8))
        XCTAssertEqual(p.t(job).finish, at(11, 17))
        XCTAssertEqual(p.assignments.map(\.finish), [at(11, 17), at(11, 17)])
    }

    /// H-007 Task 15, H-032 Tasks 31 and 40, H-094 Task 30, H-098 Task 27: with dates winning, "start no later than"
    /// a Saturday starts on the Saturday; the work begins on Monday.
    func testStartNoLaterThanASaturdayIsKeptAsTyped() {
        var job = 0
        let p = plan { p in
            let before = p.add("Before", 10)
            job = p.add("Job", 2, after: [before])
            p.edit(job) { $0.constraint = Constraint(.startNoLaterThan, date: at(7, 8)) }
        }
        XCTAssertEqual(p.t(job).start, at(7, 8))
        XCTAssertEqual(p.t(job).finish, at(10, 17))
    }

    /// H-031 Task 34, H-084 Task 24: a "finish no earlier than" task with a link of its own has no more slack than an SS
    /// follower leaves it, past its date or on it (DF-50, DF-51 B on flat; H-036 Task 7). Without one it is free (DF-30, G-010).
    func testAStartFollowerLimitsATaskHeldPastItsFinishNoEarlierThanDate() {
        for (first, linked, slack) in [(5.0, true, 0), (1.0, true, 0), (1.0, false, 13 * 480)] {
            var job = 0
            let p = plan { p in
                let before = p.add("Before", first)
                job = p.add("Job", 2, after: linked ? [before] : [])
                p.edit(job) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(5, 17)) }
                let beside = p.add("Beside", 15)
                p.edit(beside) { $0.predecessors = [Dependency(predecessorUID: job, type: .startToStart)] }
            }
            XCTAssertEqual(p.t(job).finish, first == 5 ? at(10, 17) : at(5, 17))
            XCTAssertEqual(p.t(job).totalSlack, slack)
        }
    }

    /// H-040 Task 31, H-041 Task 17: with several critical paths, an As Late As Possible task that nothing follows
    /// goes to the finish of the summary directly above it; without one, or with one critical path, to the plan's.
    func testAsLateAsPossibleGoesToItsSummarysFinishWithSeveralCriticalPaths() {
        for (multiple, finish) in [(true, at(6, 17)), (false, at(20, 17))] {
            var late = 0, top = 0
            let p = plan { p in
                p.multipleCriticalPaths = multiple
                p.add("Phase", 1)
                p.add("Work", 5, level: 2)
                late = p.add("Late", 1, level: 2)
                p.edit(late) { $0.constraint = Constraint(.asLateAsPossible) }
                p.add("Outside", 15)
                top = p.add("Top", 1)
                p.edit(top) { $0.constraint = Constraint(.asLateAsPossible) }
            }
            XCTAssertEqual(p.t(late).finish, finish)
            XCTAssertEqual(p.t(top).finish, at(20, 17))
        }
    }

    /// H-001 Task 44, H-093 Task 21 and 12 more: someone a fixed-duration task once left nothing to do gets no work
    /// again, also when it moves, and is shown at its start. The task then starts when its link says, 17:00.
    func testSomeoneWithNoWorkOnAFixedDurationTaskKeepsNone() {
        var job = 0
        var p = plan { p in
            let before = p.add("Before", 1)
            job = p.add("Job", 2, after: [before])
            p.edit(job) { $0.type = .fixedDuration }
        }
        let ann = p.addResource(name: "Ann"), ben = p.addResource(name: "Ben")
        for person in [ann, ben] {
            p.assignments.append(Assignment(uid: person, taskUID: job, resourceUID: person, units: 1, work: 0))
        }
        p.reschedule()
        // Never scheduled before, both are given what they can do.
        XCTAssertEqual(p.assignments.map(\.work), [16 * 60, 16 * 60])
        XCTAssertEqual(p.t(job).start, at(3, 8))
        p.assignments[1].work = 0
        p.assignments[1].start = at(3, 8)
        p.assignments[1].finish = at(3, 8)
        p.reschedule()
        XCTAssertEqual(p.t(job).start, at(2, 17))
        XCTAssertEqual(p.t(job).finish, at(4, 17))
        XCTAssertEqual(p.assignments.map(\.work), [16 * 60, 0])
        XCTAssertEqual(p.assignments.map(\.start), [at(3, 8), at(2, 17)])
        XCTAssertEqual(p.assignments[1].finish, at(2, 17))
        // Another duration gives them none either (H-299 Task 10, H-628 Task 31, H-1049 Task 17).
        p.setDuration(job, .days(3))
        XCTAssertEqual(p.assignments.map(\.work), [24 * 60, 0])
    }

    /// H-065 Task 3, H-053 Task 1 and 5 more: what a started, late task leaves the ones its finish follows is counted
    /// from the late finish it is shown with, its own finish, and not from the date it was needed by.
    func testAStartedLateTasksShownFinishHoldsTheOnesBeforeIt() {
        for type in [LinkType.finishToFinish, .startToFinish] {
            var job = 0, begun = 0
            let p = plan { p in
                job = p.add("Job", 1)
                begun = p.add("Begun", 5)
                p.edit(begun) { $0.predecessors = [Dependency(predecessorUID: job, type: type)] }
                p.setPercentComplete(begun, 20)
                let visit = p.add("Visit", 1, after: [begun])
                p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(4, 8)) }
                p.add("Long", 20)
            }
            XCTAssertEqual(p.t(begun).lateFinish, at(6, 17))
            XCTAssertEqual(p.t(begun).totalSlack, -3 * 480)
            XCTAssertEqual(p.t(job).lateFinish, type == .finishToFinish ? at(6, 17) : at(9, 17))
        }
    }

    /// H-032 Tasks 2 and 9, H-094 Task 2: an As Late As Possible task is late for a summary that is late and has started.
    /// X-010 Task 5: for one that hasn't, it never is.
    func testAStartedLateSummaryMakesAnAsLateAsPossibleTaskLate() {
        for started in [false, true] {
            var late = 0
            let p = plan { p in
                late = p.add("Late", 2)
                p.edit(late) { $0.constraint = Constraint(.asLateAsPossible) }
                p.add("Phase", 1, after: [late])
                let first = p.add("First", 5, level: 2)
                p.edit(first) { $0.deadline = at(6, 17) }
                let other = p.add("Other", 5, level: 2)
                if started { p.setPercentComplete(other, 20) }
            }
            XCTAssertEqual(p.t(late).start, at(2, 8))
            XCTAssertEqual(p.t(late).totalSlack, started ? -2 * 480 : 0)
        }
    }

    /// H-056 Task 5, H-094 Task 35: a material on a task that two people work on at different times is there from the
    /// first one's start to the last one's finish, and the late start leaves it that long. H-014: without one, not.
    func testAMaterialNeedsItsWholeTimeBeforeTheLateFinish() {
        for material in [false, true] {
            var job = 0
            var p = plan { p in
                job = p.add("Job", 2)
                p.add("Long", 20)
            }
            let ann = p.addResource(name: "Ann"), ben = p.addResource(name: "Ben")
            p.addResourceException(ben, CalendarException(name: "Leave", firstDay: at(2, 0).dayIndex, lastDay: at(3, 0).dayIndex))
            for person in [ann, ben] {
                p.assignments.append(Assignment(uid: person, taskUID: job, resourceUID: person, units: 1, work: 16 * 60))
            }
            if material {
                let tiles = p.addResource(name: "Tiles", type: .material)
                p.assignments.append(Assignment(uid: tiles, taskUID: job, resourceUID: tiles, units: 5, work: 300))
            }
            p.reschedule()
            XCTAssertEqual(p.t(job).finish, at(5, 17))
            XCTAssertEqual(p.t(job).lateFinish, at(27, 17))
            XCTAssertEqual(p.t(job).lateStart, material ? at(24, 8) : at(26, 8))
        }
    }

    /// DF-08, H-019 Task 20: the day off a manual task was put on counts as a working day.
    func testAManualTaskWorksOnTheDayOffItStartsOn() {
        for (start, days, finish) in [(at(7, 8), 2.0, at(9, 17)), (at(8, 13), 1.0, at(9, 12)), (at(7, 8), 0.5, at(7, 12)), (at(6, 8), 2.0, at(9, 17))] {
            var job = 0
            var p = plan { p in
                job = p.add("Job", 4)
                p.setManual(job, true)
                p.setManualStart(job, start)
            }
            p.setDuration(job, .days(days))
            XCTAssertEqual(p.t(job).start, start)
            XCTAssertEqual(p.t(job).finish, finish)
        }
    }

    /// DF-05, H-008 Task 29: a link that finishes a task on a Saturday. With a person and a material on it, its finish
    /// is shown on the Friday; with either alone, or finished by its own date, on the Saturday.
    func testAPersonAndAMaterialShowTheEndOfTheirWork() {
        for (person, material, dated, finish) in [(true, true, false, at(6, 17)), (true, false, false, at(7, 8)),
                                                  (false, true, false, at(7, 8)), (true, true, true, at(7, 8))] {
            var job = 0
            var p = plan { p in
                let lead = p.add("Lead", 1)
                job = p.add("Job", 3)
                if dated {
                    p.edit(job) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(7, 8)) }
                } else {
                    p.edit(job) { $0.predecessors = [Dependency(predecessorUID: lead, type: .startToFinish, lag: PlanDuration(minutes: 5 * 1440, isElapsed: true))] }
                }
                p.add("Long", 20)
            }
            let ann = p.addResource(name: "Ann"), tiles = p.addResource(name: "Tiles", type: .material)
            if person { p.assignments.append(Assignment(uid: 1, taskUID: job, resourceUID: ann, units: 1, work: 24 * 60)) }
            if material { p.assignments.append(Assignment(uid: 2, taskUID: job, resourceUID: tiles, units: 5, work: 300)) }
            p.reschedule()
            XCTAssertEqual(p.t(job).start, at(4, 8))
            XCTAssertEqual(p.t(job).finish, finish)
            XCTAssertEqual(p.t(job).earlyFinish, at(7, 8))
        }
    }

    /// DF-07: from the finish, an SS link from a summary doesn't make the subtasks after it count early.
    /// Neither subtask has room, as in DF-07: one that had would make the other count early (SPEC 6.11 point 6).
    func testAnSSLinkFromASummaryLeavesSubtasksWhereTheyWerePut() {
        var next = 0, long = 0
        let p = plan { p in
            p.scheduleFromStart = false
            p.honorConstraints = false
            p.finishDate = at(27, 17)
            let visit = p.add("Visit", 2)
            p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(18, 8)) }
            let stage = p.add("Stage", 1, after: [visit])
            let late = p.add("Late", 3, level: 2)
            p.edit(late) { $0.constraint = Constraint(.finishNoLaterThan, date: at(20, 17)) }
            next = p.add("Next", 1)
            p.edit(next) { $0.predecessors = [Dependency(predecessorUID: stage, type: .startToStart)] }
            p.add("Mid", 8, level: 2)
            long = p.add("Long", 10, level: 2)
        }
        XCTAssertEqual(p.t(long).start, at(16, 8))
        XCTAssertEqual(p.t(next).start, at(16, 8))
        XCTAssertEqual(p.t(next).finish, at(27, 17))
    }

    /// PM-31, DF-27: from the finish, a summary starts where its late subtask was put, whether links or dates win.
    /// Only when what follows the subtask still fits does the summary's own broken link make it count early.
    func testASummaryFromTheFinishCountsALateSubtaskWhereItWasPut() {
        for honour in [false, true] {
            var phase = 0, long = 0, stage = 0, dated = 0
            let p = plan { p in
                p.scheduleFromStart = false
                p.honorConstraints = honour
                p.finishDate = at(27, 17)
                let visit = p.add("Visit", 2)
                p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(16, 8)) }
                phase = p.add("Phase", 1, after: [visit])
                long = p.add("Long", 10, level: 2)
                guard honour else { return }
                stage = p.add("Stage", 1, after: [visit])
                dated = p.add("Dated", 2, level: 2)
                p.edit(dated) { $0.deadline = at(12, 17) }
                p.add("Next", 1, after: [dated])
            }
            XCTAssertEqual(p.t(long).start, at(16, 8))
            XCTAssertEqual(p.t(phase).start, at(16, 8))
            XCTAssertEqual(p.t(phase).finish, at(27, 17))
            guard honour else { continue }
            XCTAssertEqual(p.t(dated).start, at(11, 8))
            XCTAssertEqual(p.t(stage).start, at(18, 8))
            XCTAssertEqual(p.t(stage).finish, at(19, 17))
        }
    }

    /// DF-15: the plan's finish is not worked out again after an ALAP task has moved.
    func testTheFinishStaysWhenAnALAPTaskPushesAFollowerPastIt() {
        var end = 0
        let p = plan { p in
            let late = p.add("Late", 2)
            p.edit(late) { $0.constraint = Constraint(.asLateAsPossible) }
            let mid = p.add("Mid", 3, after: [late])
            end = p.add("End", 1)
            p.calendars.append(.twentyFourHours(uid: 50))
            p.edit(end) {
                $0.calendarUID = 50
                $0.duration = PlanDuration(minutes: 64 * 60)
                $0.predecessors = [Dependency(predecessorUID: mid, type: .startToStart, lag: PlanDuration(minutes: 480))]
            }
            p.add("Long", 19)
        }
        XCTAssertEqual(p.t(end).finish, at(27, 8))
        XCTAssertEqual(p.finishDate, at(26, 17))
        XCTAssertEqual(p.t(end).lateFinish, at(26, 17))
    }

    /// DF-16, H-095 Task 14: past the end of its people's work a fixed-duration task is finished.
    func testAPercentagePastAllWorkFinishesAFixedDurationTask() {
        for (percent, shown) in [(25, 25), (50, 50), (60, 100), (75, 100)] {
            var job = 0, tiled = 0
            var p = plan { p in
                p.calendars.append(.twentyFourHours(uid: 50))
                job = p.add("Job", 2)
                tiled = p.add("Tiled", 2)
                for uid in [job, tiled] { p.edit(uid) { $0.type = .fixedDuration; $0.calendarUID = 50 } }
                p.add("Long", 5)
            }
            p.assign(resource: p.addResource(name: "Ann"), to: job)
            p.assign(resource: p.addResource(name: "Tiles", type: .material), to: tiled)
            XCTAssertEqual(p.assignments[0].finish, at(2, 17))
            p.setPercentComplete(job, percent)
            p.setPercentComplete(tiled, percent)
            XCTAssertEqual(p.t(job).percentComplete, shown)
            XCTAssertEqual(p.t(job).actualFinish, shown == 100 ? at(3, 0) : nil)
            XCTAssertEqual(p.t(tiled).percentComplete, percent)
        }
    }

    /// DF-16: a file that leaves a person's work out doesn't say they have none.
    func testAnAssignmentWithoutWorkInTheFileIsWorkedOut() throws {
        var job = 0
        var p = plan { p in
            job = p.add("Job", 2)
            p.edit(job) { $0.type = .fixedDuration }
        }
        p.assign(resource: p.addResource(name: "Ann"), to: job)
        var text = String(decoding: MSPDIWriter.data(p), as: UTF8.self)
        let from = try XCTUnwrap(text.range(of: "<Assignments>")).lowerBound
        for name in ["Work", "RemainingWork", "RegularWork", "Start", "Finish"] {
            text = String(text[..<from]) + String(text[from...]).replacingOccurrences(of: "<\(name)>[^<]*</\(name)>", with: "", options: .regularExpression)
        }
        var read = try MSPDIReader.read(Data(text.utf8)).project
        read.reschedule()
        XCTAssertEqual(read.assignments.first?.work, 16 * 60)
    }

    /// From the finish (27 March, Must Start On 16 March), how far what follows a dated task pulls it: DF-22, DF-25,
    /// H-010, H-021, H-092.
    func testWhatPullsADatedTaskEarlierFromTheFinish() {
        func start(_ honour: Bool, _ build: (inout Project, Int) -> Void) -> (WallTime, Int) {
            var visit = 0
            let p = plan { p in
                p.scheduleFromStart = false
                p.honorConstraints = honour
                p.finishDate = at(27, 17)
                visit = p.add("Visit", 2)
                p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(16, 8)) }
                build(&p, visit)
            }
            return (p.t(visit).start, p.t(visit).totalSlack)
        }
        func dated(_ p: inout Project, _ visit: Int) {
            let dated = p.add("Dated", 2, after: [visit])
            p.edit(dated) { $0.deadline = at(12, 17) }
            p.add("Next", 1, after: [dated])
        }
        // A deadline on a task with a follower that has room doesn't pull it, whether another late one is there or not.
        XCTAssertEqual(start(false, dated).0, at(16, 8))
        XCTAssertEqual(start(false) { p, visit in
            dated(&p, visit)
            let alone = p.add("Alone", 2, after: [visit])
            p.edit(alone) { $0.deadline = at(12, 17) }
        }.0, at(16, 8))
        // Every follower late: the one that needs it soonest does. One that isn't ASAP always does.
        XCTAssertEqual(start(false) { p, visit in
            let after = p.add("After", 9, after: [visit])
            p.add("Last", 1, after: [after])
        }.0, at(12, 8))
        XCTAssertEqual(start(false) { p, visit in
            dated(&p, visit)
            let limited = p.add("Limited", 2, after: [visit])
            p.edit(limited) { $0.constraint = Constraint(.finishNoLaterThan, date: at(13, 17)) }
        }.0, at(10, 8))
        // Where dates win it stays, as late as they make it (DF-23).
        let kept = start(true, dated)
        XCTAssertEqual(kept.0, at(16, 8))
        XCTAssertEqual(kept.1, -40 * 60)
    }

    /// DF-01 to DF-04, DF-13, PM-21 to PM-24: from the finish, a late task with a deadline and a link of its own that
    /// nothing follows stays at its early dates; its summary counts its late ones, and what it follows is as late as before.
    func testALateTaskWithADeadlineAtTheEndStaysEarlyFromTheFinish() {
        for honour in [false, true] {
            for followed in [false, true] {
                var visit = 0, phase = 0, build = 0
                let p = plan { p in
                    p.scheduleFromStart = false
                    p.honorConstraints = honour
                    p.finishDate = at(27, 17)
                    visit = p.add("Visit", 2)
                    p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(16, 8)) }
                    phase = p.add("Phase", 1)
                    build = p.add("Build", 2, level: 2, after: [visit])
                    p.edit(build) { $0.deadline = at(12, 17) }
                    if followed { p.add("Next", 1, after: [build]) }
                }
                XCTAssertEqual(p.t(build).start, followed ? at(11, 8) : at(18, 8))
                XCTAssertEqual(p.t(build).lateStart, at(11, 8))
                XCTAssertEqual(p.t(visit).totalSlack, followed && !honour ? 0 : -40 * 60)
                if !followed { XCTAssertEqual(p.t(phase).start, at(11, 8)) }
            }
        }
    }

    /// DF-26, DF-09, DF-24, H-024: from the finish where links win, what follows a started task that its own links hold
    /// back goes to its early dates, and what follows that; its people stay at its late ones.
    func testWhatFollowsAStartedTaskGoesToItsEarlyDates() {
        for honour in [false, true] {
            var visit = 0, begun = 0, plain = 0, next = 0, limited = 0
            var p = plan { p in
                p.scheduleFromStart = false
                p.honorConstraints = honour
                p.finishDate = at(27, 17)
                visit = p.add("Visit", 2)
                p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(23, 8)) }
                begun = p.add("Begun", 5)
                p.edit(begun) { $0.predecessors = [Dependency(predecessorUID: visit, lag: PlanDuration(minutes: 960))] }
                plain = p.add("Plain", 2, after: [begun])
                next = p.add("Next", 1, after: [plain])
                limited = p.add("Limited", 3, after: [begun])
                p.edit(limited) { $0.constraint = Constraint(.finishNoLaterThan, date: at(27, 17)) }
            }
            p.assign(resource: p.addResource(name: "Ann"), to: plain)
            XCTAssertEqual(p.t(plain).start, at(25, 8))
            p.setPercentComplete(begun, 10)
            if honour {
                XCTAssertEqual(p.t(plain).start, at(25, 8))
                continue
            }
            XCTAssertEqual(p.t(begun).finish, at(24, 17))
            XCTAssertEqual(p.t(begun).earlyFinish, at(26, 17))
            XCTAssertEqual(p.t(begun).totalSlack, -16 * 60)
            XCTAssertEqual(p.t(plain).start, at(27, 8))
            XCTAssertEqual(p.t(plain).lateStart, at(25, 8))
            XCTAssertEqual(p.assignments[0].start, at(25, 8))
            XCTAssertEqual(p.t(next).start, at(31, 8))
            XCTAssertEqual(p.t(limited).start, at(27, 8))
        }
    }

    /// DF-33, DF-34: a late subtask whose own link is broken counts early only when what follows it still fits.
    func testALateSubtaskCountsEarlyWhenItsFollowerStillFits() {
        for honour in [false, true] {
            var fits = 0, tight = 0, long = 0
            let p = plan { p in
                p.scheduleFromStart = false
                p.honorConstraints = honour
                p.finishDate = at(27, 17)
                let visit = p.add("Visit", 2)
                p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(16, 8)) }
                fits = p.add("Phase 2", 1)
                let build = p.add("Build 2", 2, level: 2, after: [visit])
                p.edit(build) { $0.deadline = at(12, 17) }
                p.add("Next 2", 1, after: [build])
                tight = p.add("Phase 3", 1)
                let next = p.add("Next 3", 1, after: [p.add("Build 3", 2, level: 2, after: [visit])])
                p.edit(next) { $0.deadline = at(12, 17); $0.outlineLevel = 1 }
                long = p.add("Phase 4", 1)
                p.add("Build 4", 9, level: 2, after: [visit])
            }
            XCTAssertEqual(p.t(fits).start, at(18, 8))
            XCTAssertEqual(p.t(tight).start, at(10, 8))
            XCTAssertEqual(p.t(long).start, at(17, 8))
        }
    }

    /// DF-30, DF-35, DF-36: what SS and SF followers ask of a "finish no earlier than" task held past its date.
    func testWhatFollowersAskOfATaskHeldPastItsFinishNoEarlierThanDate() {
        for honour in [false, true] {
            var plain = 0, deadline = 0, beyond = 0, followed = 0, inside = 0
            let p = plan { p in
                p.honorConstraints = honour
                p.add("Long", 40) // 24 April
                let before = p.add("Before", 8)
                func job(_ name: String, after: [Int] = [before], level: Int = 1) -> Int {
                    let job = p.add(name, 2, level: level, after: after)
                    p.edit(job) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(5, 17)) }
                    return job
                }
                func follow(_ job: Int, _ type: LinkType) {
                    let next = p.add("After", 10)
                    p.edit(next) { $0.predecessors = [Dependency(predecessorUID: job, type: type)]; $0.outlineLevel = 1 }
                }
                plain = job("Plain"); follow(plain, .startToStart)
                deadline = job("Deadline"); follow(deadline, .startToStart)
                p.edit(deadline) { $0.deadline = at(20, 17) }
                beyond = job("Beyond"); follow(beyond, .startToFinish)
                followed = job("Followed"); follow(followed, .startToStart)
                p.add("Next", 5, after: [followed])
                p.add("Phase", 1, after: [before])
                inside = job("Inside", after: [], level: 2); follow(inside, .startToStart)
            }
            XCTAssertEqual(p.t(plain).totalSlack, 176 * 60)
            XCTAssertEqual(p.t(deadline).totalSlack, 176 * 60)
            XCTAssertEqual(p.t(beyond).totalSlack, 256 * 60)
            XCTAssertEqual(p.t(followed).totalSlack, 200 * 60)
            XCTAssertEqual(p.t(inside).totalSlack, 240 * 60)
        }
    }

    /// DF-23, H-069 Tasks 17 and 38: from the finish a "no later than" date moves the task, not its early dates.
    func testFromTheFinishANoLaterThanDateLeavesTheEarlyDates() {
        for kind in [ConstraintKind.finishNoLaterThan, .startNoLaterThan] {
            var limited = 0, next = 0
            let p = plan { p in
                p.scheduleFromStart = false
                p.honorConstraints = true
                p.finishDate = at(27, 17)
                let visit = p.add("Visit", 2)
                p.edit(visit) { $0.constraint = Constraint(.mustStartOn, date: at(16, 8)) }
                limited = p.add("Limited", 2, after: [visit])
                p.edit(limited) { $0.constraint = Constraint(kind, date: kind == .startNoLaterThan ? at(11, 8) : at(12, 17)) }
                next = p.add("Next", 1, after: [limited])
            }
            XCTAssertEqual(p.t(limited).start, at(11, 8))
            XCTAssertEqual(p.t(limited).earlyStart, at(18, 8))
            XCTAssertEqual(p.t(limited).totalSlack, -5 * 480)
            XCTAssertEqual(p.t(next).start, at(20, 8))
        }
    }

    /// DF-38 to DF-40: neither having no duration, nor the kind of link that holds it, nor a limit exactly at its early
    /// start frees a "finish no earlier than" task held past its date from its SS follower.
    func testAnSSFollowerLimitsAMilestoneHeldPastItsDate() {
        for honour in [false, true] {
            for days in [0.0, 2] {
                for (length, slack) in [(32.0, 0), (31, 480), (10, 176 * 60)] {
                    var job = 0
                    let p = plan { p in
                        p.honorConstraints = honour
                        p.add("Long", 40)
                        let before = p.add("Before", 8)
                        let x = p.add("X", 5, after: [before])
                        let y = p.add("Y", 0, after: [before])
                        p.edit(y) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(4, 17)) }
                        job = p.add("B", days)
                        p.edit(job) {
                            $0.constraint = Constraint(.finishNoEarlierThan, date: at(5, 17))
                            $0.predecessors = [Dependency(predecessorUID: x, type: .startToStart), Dependency(predecessorUID: y)]
                        }
                        let c = p.add("C", length)
                        p.edit(c) { $0.predecessors = [Dependency(predecessorUID: job, type: .startToStart)] }
                    }
                    XCTAssertEqual(p.t(job).earlyStart, at(12, 8))
                    XCTAssertEqual(p.t(job).totalSlack, slack)
                }
            }
        }
    }

    /// DF-41 to DF-47, DF-50, DF-51: which "finish no earlier than" tasks an SS follower limits.
    func testAnAutomaticSummaryFreesATaskFromItsSSFollower() {
        for honour in [false, true] {
            var jobs: [String: Int] = [:]
            let p = plan { p in
                p.honorConstraints = honour
                p.add("Long", 40)
                let before = p.add("Before", 8)
                for (name, level, kind, manual) in [
                    ("Top", 1, ConstraintKind.finishNoEarlierThan, false), ("Phase", 2, .finishNoEarlierThan, false),
                    ("Manual", 2, .finishNoEarlierThan, true), ("SNET", 2, .startNoEarlierThan, false),
                ] {
                    if level == 2 {
                        let phase = p.add("In \(name)", 1)
                        if manual { p.edit(phase) { $0.isManual = true; $0.manualStart = at(2, 8); $0.manualFinish = at(13, 17) } }
                    }
                    let job = p.add(name, 2, level: level, after: [before])
                    p.edit(job) { $0.constraint = Constraint(kind, date: kind == .startNoEarlierThan ? at(4, 8) : at(5, 17)) }
                    let next = p.add("After \(name)", 10)
                    p.edit(next) { $0.predecessors = [Dependency(predecessorUID: job, type: .startToStart)]; $0.outlineLevel = 1 }
                    jobs[name] = job
                }
            }
            XCTAssertEqual(jobs.mapValues { p.t($0).totalSlack / 60 }, ["Top": 176, "Phase": 240, "Manual": 176, "SNET": 176])
        }
    }

    /// DF-48, DF-49, H-044 Task 26: a lead that doesn't hold the task limits its late finish, in a phase too.
    func testALeadLimitsTheLateFinishInAPhaseToo() {
        for level in [1, 2] {
            var job = 0
            let p = plan { p in
                p.add("Long", 40)
                let before = p.add("Before", 8)
                p.add("Phase", 1)
                job = p.add("Job", 2, level: level, after: [before])
                p.edit(job) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(5, 17)) }
                let next = p.add("Next", 10)
                p.edit(next) {
                    $0.predecessors = [Dependency(predecessorUID: job, type: .startToStart, lag: PlanDuration(minutes: -480))]
                    $0.outlineLevel = 1
                }
                p.add("Last", 5, after: [next])
            }
            XCTAssertEqual(p.t(job).lateFinish, p.t(p.tasks.first { $0.name == "Next" }!.uid).lateFinish)
        }
    }

    /// DF-52, DF-53: with several critical paths a task nothing limits finishes late when it finishes early.
    func testAFreedTaskEndsItsPathWhereItFinishes() {
        var late = 0, early = 0
        let p = plan { p in
            p.multipleCriticalPaths = true
            p.add("Long", 40)
            let before = p.add("Before", 8)
            func job(_ name: String, _ deadline: WallTime) -> Int {
                p.add("Phase \(name)", 1)
                let job = p.add(name, 2, level: 2, after: [before])
                p.edit(job) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(5, 17)); $0.deadline = deadline }
                let next = p.add("After \(name)", 10)
                p.edit(next) { $0.predecessors = [Dependency(predecessorUID: job, type: .startToStart)]; $0.outlineLevel = 1 }
                return job
            }
            late = job("Late", at(20, 17))
            early = job("Early", at(6, 17))
        }
        XCTAssertEqual(p.t(late).totalSlack, 0)
        XCTAssertEqual(p.t(late).lateFinish, p.t(late).earlyFinish)
        XCTAssertEqual(p.t(early).lateStart, at(6, 17))
        XCTAssertEqual(p.t(early).totalSlack, -3 * 480)
    }

    /// DF-54, DF-55, H-164: a phase put later than its early dates has slack, none of it free, but not with several critical paths.
    func testAPhaseFromTheFinishHasNoFreeSlack() {
        for multiple in [false, true] {
            var phase = 0
            let p = plan { p in
                p.scheduleFromStart = false
                p.multipleCriticalPaths = multiple
                p.finishDate = at(27, 17)
                p.add("Long", 15)
                phase = p.add("Phase", 1)
                let job = p.add("Job", 2, level: 2)
                p.edit(job) { $0.constraint = Constraint(.asLateAsPossible) }
            }
            XCTAssertEqual(p.t(phase).freeSlack, 0)
            XCTAssertEqual(p.t(phase).totalSlack > 0, !multiple)
        }
    }

    /// H-009 Tasks 13 and 16, H-015 Task 4: a stop is at one time for everyone, whatever hours each works and whenever they start.
    func testAStopIsAtTheSameTimeForEveryone() throws {
        for (mornings, late) in [(true, false), (false, true)] {
            var job = 0, ann = 0, ben = 0
            var p = plan { p in
                var calendar = ProjectCalendar(uid: 50, name: "Mornings", baseCalendarUID: p.calendarUID)
                for day in Weekday.allCases where !day.isWeekend { calendar.week[day] = DaySchedule([WorkInterval(8, 0, 12, 0)]) }
                p.calendars.append(calendar)
                job = p.add("Job", 4)
                ann = p.addResource(name: "Ann")
                ben = p.addResource(name: "Ben")
                if mornings { p.resources[p.resources.firstIndex { $0.uid == ann }!].calendarUID = 50 }
            }
            p.assign(resource: ann, to: job)
            if late {
                p.assign(resource: ben, to: job)
                p.assignments[1].delay = 480
                p.reschedule()
            }
            p.splitTask(job, from: at(4, 8), to: at(6, 8))
            let file = MSPDIWriter.data(p), back = try MSPDIReader.read(file).project
            XCTAssertEqual(back.t(job).splits, p.t(job).splits)
            XCTAssertEqual(back.assignments.map(\.customShape), p.assignments.map(\.customShape))
            // Nobody works in the stop.
            var pieces = 0
            for piece in String(decoding: file, as: UTF8.self).components(separatedBy: "<TimephasedData>").dropFirst() {
                func value(_ name: String) -> String { piece.components(separatedBy: "<\(name)>")[1].components(separatedBy: "<")[0] }
                let start = value("Start"), finish = value("Finish")
                pieces += 1
                if start >= "2026-03-04T08:00:00" && finish <= "2026-03-06T08:00:00" { XCTAssertEqual(value("Value"), "PT0H0M0S", "\(start) \(mornings) \(late)") }
            }
            XCTAssertGreaterThan(pieces, 4)
        }
    }
}
