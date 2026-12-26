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

    /// PP-07, X-023 Task 13 and H-006 Task 37: where dates win, it does not wait at all.
    func testATaskThatWouldWaitPastItsWinningFinishDateGoesOn() {
        for kind in [ConstraintKind.finishNoLaterThan, .mustFinishOn] {
            var (p, survey, build) = halfBuilt()
            p.edit(build) { $0.constraint = Constraint(kind, date: at(13, 17)) }
            setDays(9, survey, &p)
            XCTAssertEqual(p.t(build).finish, at(12, 17), "\(kind), PP-07")
            p.honorConstraints = false
            p.reschedule()
            XCTAssertEqual(p.t(build).finish, at(16, 17), "\(kind), where links win")
        }
    }

    /// G-009, and the plan calculated again: the duration takes in the wait once.
    func testAFixedDurationTaskUnderWayTakesInTheWait() {
        var (p, survey, build) = halfBuilt(.fixedDuration)
        let ann = p.addResource(name: "Ann")
        p.assign(resource: ann, to: build)
        setDays(8, survey, &p)
        for _ in 0..<2 {
            XCTAssertEqual(p.t(build).finish, at(13, 17))
            XCTAssertEqual(p.t(build).duration.minutes, 5 * 480)
            XCTAssertEqual(p.t(build).percentComplete, 40)
            XCTAssertEqual(p.t(build).work, 4 * 480, "its work stays")
            p.reschedule()
        }
    }

    /// G-009, H-108 Task 17: those on it wait too, until its links let it go on. A link to its finish only makes it longer, and they
    /// go straight on (G-007, H-214 Task 4), as they do where it has a Finish No Later Than date (H-697 Task 23, H-761 Task 32).
    func testThePeopleOnAFixedDurationWaitWithIt() {
        for (link, date, resume) in [(LinkType.finishToStart, nil, at(12, 8)), (.finishToFinish, nil, at(11, 8)), (.finishToStart, at(20, 17), at(11, 8))] {
            var survey = 0, build = 0, errand = 0
            var p = plan { p in
                survey = p.add("Survey", 5)
                build = p.add("Build", 4, after: [survey], type: link)
                p.edit(build) { $0.type = .fixedDuration; $0.constraint = Constraint(.startNoEarlierThan, date: at(9, 8)) }
            }
            let ann = p.addResource(name: "Ann")
            p.assign(resource: ann, to: build)
            p.setPercentComplete(build, 50)
            if let date { p.edit(build) { $0.constraint = Constraint(.finishNoLaterThan, date: date) } }
            setDays(link == .finishToFinish ? 10 : 8, survey, &p)
            XCTAssertEqual(p.t(build).finish, at(13, 17))
            XCTAssertEqual(p.t(build).duration.minutes, 5 * 480)
            XCTAssertEqual(p.assignments[0].work, 4 * 480)
            let progress = WorkProgress.of(p).assignments[p.assignments[0].uid]!
            XCTAssertEqual(progress.stop, at(10, 17))
            XCTAssertEqual(progress.resume, resume, "\(link)")
            XCTAssertEqual(progress.spread.left, [WorkSpread.Step(minutes: 960, work: 960)], "the wait is no step of its own")
            XCTAssertEqual(p.assignments[0].finish, resume.adding(days: 1).adding(minutes: 540))
            // Levelling knows she is free on the 11th while she waits (H-604 Task 10).
            errand = p.add("Errand", 1)
            p.edit(errand) { $0.priority = 100; $0.constraint = Constraint(.startNoEarlierThan, date: at(11, 8)) }
            p.assign(resource: ann, to: errand)
            p.reschedule()
            p.levelResources()
            XCTAssertEqual(p.t(errand).start, resume == at(12, 8) ? at(11, 8) : at(13, 8))
            XCTAssertEqual(p.t(build).finish, at(13, 17))
        }
    }

    /// H-009 Task 30, H-017 Tasks 6 and 12, H-021 Task 11: moved over someone's leave, a fixed-duration
    /// task keeps the work its people had and lasts until they have done it.
    func testAFixedDurationTaskThatMovesKeepsItsWork() {
        var before = 0, visit = 0
        var p = plan { p in
            before = p.add("Before", 1)
            visit = p.add("Visit", 2, after: [before])
            p.edit(visit) { $0.type = .fixedDuration }
        }
        let ann = p.addResource(name: "Ann"), ben = p.addResource(name: "Ben")
        p.addResourceException(ann, CalendarException(name: "Leave", firstDay: at(10, 0).dayIndex, lastDay: at(10, 0).dayIndex))
        p.assign(resource: ann, to: visit)
        p.assign(resource: ben, to: visit)
        XCTAssertEqual(p.t(visit).work, 4 * 480)
        setDays(5, before, &p)
        XCTAssertEqual(p.t(visit).start, at(9, 8))
        XCTAssertEqual(p.t(visit).finish, at(11, 17), "Ann is away on the 10th")
        XCTAssertEqual(p.t(visit).duration.minutes, 3 * 480)
        XCTAssertEqual(p.assignments.map(\.work), [960, 960])
        XCTAssertEqual(p.assignments.map(\.finish), [at(11, 17), at(10, 17)])
        setDays(4, visit, &p)
        XCTAssertEqual(p.assignments.map(\.work), [3 * 480, 960], "a longer duration gives more work to those still at it (R-011), not to Ben, who was done (H-020 Task 45)")
    }

    /// T-009: a person on a summary.
    func testASummarysOwnPersonHasTheirOwnEarnedValue() {
        var stage = 0, step = 0
        var p = plan { p in
            stage = p.add("Stage", 1)
            step = p.add("Step", 2, level: 2)
            p.resources.append(Resource(uid: 1, name: "Manager", type: .work))
            p.resources[0].standardRate = 90
            p.assignments.append(Assignment(uid: 1, taskUID: stage, resourceUID: 1, units: 0.5, work: 480))
        }
        p.setPercentComplete(step, 50)
        p.setStatusDate(at(20, 17))
        XCTAssertEqual(p.assignments[0].earnedValue.acwp, 360, accuracy: 0.001)
        XCTAssertEqual(p.resources[0].earnedValue.cv, -360, accuracy: 0.001)
        XCTAssertEqual(p.t(stage).actualCost, 360, accuracy: 0.001)
        XCTAssertEqual(p.t(stage).earnedValue.acwp, 0, accuracy: 0.001)
        p.setBaseline(0)
        XCTAssertEqual(p.t(stage).earnedValue.bcws, 720, accuracy: 0.001)
        XCTAssertEqual(p.t(stage).earnedValue.bcwp, 360, accuracy: 0.001)
        XCTAssertEqual(p.t(stage).earnedValue.acwp, 0, accuracy: 0.001)
    }

    /// PP-12 and H-008: where links win, a start link puts a Must Finish On task where it asks;
    /// finish links alone leave it on its date.
    func testAStartLinkOverridesAMustFinishDateWhereLinksWin() {
        for (type, finish) in [(LinkType.finishToStart, at(6, 17)), (.startToStart, at(3, 17)), (.finishToFinish, at(12, 17)), (.startToFinish, at(12, 17))] {
            var task = 0
            let p = plan { p in
                p.honorConstraints = false
                let before = p.add("Before", 3)
                task = p.add("Task", 2, after: [before])
                p.edit(task) {
                    $0.predecessors[0].type = type
                    $0.constraint = Constraint(.mustFinishOn, date: at(12, 17))
                }
            }
            XCTAssertEqual(p.t(task).finish, finish, "\(type)")
        }
        var both = 0
        let q = plan { p in
            p.honorConstraints = false
            let before = p.add("Before", 3), first = p.add("First", 1)
            both = p.add("Both", 2, after: [before, first])
            p.edit(both) {
                $0.predecessors[0].type = .finishToFinish
                $0.constraint = Constraint(.mustFinishOn, date: at(12, 17))
            }
        }
        XCTAssertEqual(q.t(both).finish, at(4, 17))
        var alone = 0
        let p = plan { p in
            p.honorConstraints = false
            alone = p.add("Alone", 2)
            p.edit(alone) { $0.constraint = Constraint(.mustFinishOn, date: at(12, 17)) }
        }
        XCTAssertEqual(p.t(alone).finish, at(12, 17))
    }

    /// H-007 Task 1: people with different calendars, and a duration set by hand.
    func testADurationSetByHandGivesEachPersonTheTimeTheyHaveInIt() {
        var job = 0
        var p = plan { p in job = p.add("Job", 5) }
        let ann = p.addResource(name: "Ann"), ben = p.addResource(name: "Ben")
        p.addResourceException(ben, CalendarException(name: "Leave", firstDay: at(3, 0).dayIndex, lastDay: at(4, 0).dayIndex))
        p.assign(resource: ann, to: job)
        p.assign(resource: ben, to: job, units: 0.5)
        setDays(4, job, &p)
        XCTAssertEqual(p.t(job).finish, at(5, 17))
        XCTAssertEqual(p.t(job).duration.minutes, 4 * 480)
        XCTAssertEqual(p.assignments.map(\.work), [4 * 480, 480])
    }

    /// H-015 Task 1 and H-016 Task 6: fixed work over a longer duration.
    func testLongerFixedWorkKeepsItsUnits() {
        var job = 0
        var p = plan { p in job = p.add("Job", 3) }
        let ann = p.addResource(name: "Ann"), ben = p.addResource(name: "Ben")
        p.assign(resource: ann, to: job)
        p.assign(resource: ben, to: job)
        p.edit(job) { $0.type = .fixedWork }
        setDays(5, job, &p)
        XCTAssertEqual(p.assignments.map(\.units), [1, 1])
        XCTAssertEqual(p.assignments.map(\.work), [3 * 480, 3 * 480])
        XCTAssertEqual(p.assignments.map(\.finish), [at(6, 17), at(6, 17)])
        XCTAssertEqual(p.t(job).duration.minutes, 5 * 480)
        XCTAssertEqual(p.resources[0].peakUnits, 0.6, accuracy: 0.001)
        p.reschedule()
        XCTAssertEqual(p.t(job).finish, at(6, 17), "it stays")
    }

    /// H-019 Task 20 and H-020 Task 36: people on a manually scheduled task.
    func testAManualTasksDurationIsItsOwnWorkingTime() {
        var visit = 0
        var p = plan { p in visit = p.add("Visit", 5) }
        let ann = p.addResource(name: "Ann")
        p.addResourceException(ann, CalendarException(name: "Leave", firstDay: at(4, 0).dayIndex, lastDay: at(5, 0).dayIndex))
        p.assign(resource: ann, to: visit)
        p.setManual(visit, true)
        XCTAssertEqual(p.t(visit).finish, at(10, 17), "until Ann is done")
        XCTAssertEqual(p.t(visit).duration.minutes, 7 * 480)
        XCTAssertEqual(p.assignments[0].work, 5 * 480)
        setDays(4, visit, &p)
        XCTAssertEqual(p.t(visit).finish, at(5, 17))
        XCTAssertEqual(p.t(visit).duration.minutes, 4 * 480)
        XCTAssertEqual(p.assignments[0].work, 2 * 480)
    }

    /// PP-14: where dates win, finish links do not place a Start No Later Than task.
    func testFinishLinksDoNotPlaceAStartNoLaterThanTask() {
        var early = 0, late = 0
        let p = plan { p in
            let survey = p.add("Survey", 4)
            early = p.add("Early", 1, after: [survey])
            late = p.add("Late", 1, after: [survey])
            for (task, day) in [(early, 10), (late, 3)] {
                p.edit(task) {
                    $0.predecessors[0].type = .finishToFinish
                    $0.constraint = Constraint(.startNoLaterThan, date: at(day, 8))
                }
            }
        }
        XCTAssertEqual([p.t(early).start, p.t(late).start], [at(2, 8), at(2, 8)])
        XCTAssertEqual([p.t(early).totalSlack, p.t(late).totalSlack], [-3 * 480, -3 * 480], "as late as the link says it should start")
    }

    /// G-007 and PP-01: what is done is kept to the minute when the duration takes in a wait.
    func testWhatIsDoneStaysExactWhenTheDurationChanges() throws {
        var (p, survey, build) = halfBuilt(.fixedDuration)
        setDays(10, survey, &p)
        XCTAssertEqual(p.t(build).duration.minutes, 7 * 480)
        XCTAssertEqual(p.t(build).percentComplete, 29)
        XCTAssertEqual(p.t(build).actualDuration, 2 * 480)
        XCTAssertEqual(try MSPDIReader.read(MSPDIWriter.data(p)).project.t(build).actualDuration, 2 * 480)
        setDays(6, survey, &p)
        XCTAssertEqual(p.t(build).duration.minutes, 7 * 480, "it stays as long when the wait goes (PP-01)")
        p.setPercentComplete(build, 50)
        XCTAssertNil(p.t(build).actualDuration)
    }

    /// Survey (2 days), then Build with Ben and with Ann, who is on leave on 4 and 5 March; 25% done.
    private func builtByTwo() -> (plan: Project, survey: Int, build: Int) {
        var survey = 0, build = 0
        var p = plan { p in
            survey = p.add("Survey", 2)
            build = p.add("Build", 5, after: [survey])
        }
        let ben = p.addResource(name: "Ben"), ann = p.addResource(name: "Ann")
        p.addResourceException(ann, CalendarException(name: "Leave", firstDay: at(4, 0).dayIndex, lastDay: at(5, 0).dayIndex))
        p.assign(resource: ben, to: build)
        p.assign(resource: ann, to: build)
        p.setPercentComplete(build, 25)
        return (p, survey, build)
    }

    /// H-031 Tasks 33 to 35 with progress: Pour, as late as possible, then Check, which has a date, a day before Build may go on. Build is under
    /// way, so Check has until its progress point. If it had until the plan's finish, Pour would go later, Build would wait
    /// longer, and with that the plan would finish later and Pour could go later still, each time it is scheduled.
    func testATaskAsLateAsPossibleLeavesTimeForWhatIsUnderWay() {
        var pour = 0, check = 0, build = 0
        var p = plan { p in
            pour = p.add("Pour", 2); check = p.add("Check", 1, after: [pour]); build = p.add("Build", 10)
            p.edit(pour) { $0.constraint = Constraint(.asLateAsPossible) }
            p.edit(check) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(3, 17)) }
            p.edit(build) {
                $0.type = .fixedDuration
                $0.actualStart = at(2, 8)
                $0.percentComplete = 40
                $0.predecessors = [Dependency(predecessorUID: check, type: .startToStart, lag: PlanDuration(minutes: 480, unit: .days))]
            }
        }
        for _ in 0..<3 {
            XCTAssertEqual([p.t(pour).start, p.t(pour).finish], [at(3, 8), at(4, 17)])
            XCTAssertEqual([p.t(check).start, p.t(check).finish], [at(5, 8), at(5, 17)])
            XCTAssertEqual([p.t(build).finish, p.finishDate], [at(13, 17), at(13, 17)])
            XCTAssertEqual(p.t(build).duration.minutes, 10 * 480)
            p.reschedule()
        }
    }

    /// PP-09 and PP-10: two people, one of them on leave until after the progress point.
    func testWhatIsLeftOfEveryonesWorkGoesOnFromOneDate() {
        var (p, survey, build) = builtByTwo()
        XCTAssertEqual(p.t(build).duration.minutes, 7 * 480)
        XCTAssertEqual(p.t(survey).lateFinish, at(5, 15), "where Ben has got to")
        setDays(8, survey, &p)
        for _ in 0..<2 {
            XCTAssertEqual(p.t(build).duration.minutes, 54 * 60)
            XCTAssertEqual(p.t(build).percentComplete, 26)
            XCTAssertEqual(p.t(build).finish, at(18, 17))
            XCTAssertEqual(p.assignments.map(\.start), [at(4, 8), at(12, 8)])
            XCTAssertEqual(p.assignments.map(\.finish), [at(17, 10), at(18, 17)])
            p.reschedule()
        }
    }
}
