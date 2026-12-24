// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Rules seen by comparing PlanEngine with plans people had saved with Microsoft Project
/// (docs/CONFORMANCE.md, 3.16). The plans here are made up; the G cases ask Project the same.
final class RealPlanRuleTests: XCTestCase {
    /// `task` is half done when its predecessor turns out to take 11 days instead of 8.
    private func underWay(_ type: TaskType, link: LinkType? = .finishToFinish, date: WallTime? = nil) -> PlanTask {
        var survey = 0, report = 0
        var p = plan { p in
            survey = p.add("Survey", 2)
            report = p.add("Report", 4)
            p.edit(report) { $0.type = type }
        }
        if let link { p.edit(report) { $0.predecessors = [Dependency(predecessorUID: survey, type: link)] } }
        p.reschedule()
        p.setPercentComplete(report, 50)
        p.edit(survey) { $0.duration.minutes = 11 * 480 }
        if let date { p.edit(report) { $0.constraint = Constraint(.finishNoEarlierThan, date: date) } }
        p.reschedule()
        return p.t(report)
    }

    func testAStartedTaskWaitsToFinishWithItsPredecessor() {
        let report = underWay(.fixedUnits)
        XCTAssertEqual(report.start, at(2, 8))
        XCTAssertEqual(report.finish, at(16, 17), "it finishes when Survey does")
        XCTAssertEqual(report.duration.minutes, 4 * 480)
    }

    func testAStartedTaskWaitsForItsOwnEarliestFinish() {
        XCTAssertEqual(underWay(.fixedWork, link: nil, date: at(12, 17)).finish, at(12, 17))
    }

    /// Its duration takes in the wait instead (run 3: G-007 and G-009).
    func testProgressNeverSplitsAFixedDurationTask() {
        let report = underWay(.fixedDuration)
        XCTAssertEqual(report.finish, at(16, 17))
        XCTAssertEqual(report.duration.minutes, 11 * 480)
        XCTAssertEqual(report.percentComplete, 18, "two days of eleven")
        XCTAssertTrue(report.splits.isEmpty)
        let started = underWay(.fixedDuration, link: .finishToStart)
        XCTAssertEqual(started.start, at(4, 8))
        XCTAssertEqual(started.finish, at(18, 17), "its last two days follow Survey's finish on the 16th")
        XCTAssertEqual(started.duration.minutes, 11 * 480)
        XCTAssertEqual(underWay(.fixedDuration, link: nil, date: at(12, 17)).finish, at(5, 17))
    }

    func testAnEarliestDatePlacesATaskBeforeThePlanStarts() {
        var early = 0, first = 0, linked = 0, plain = 0
        let p = plan { p in
            early = p.add("Early", 2)
            p.edit(early) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(25, 17, month: 2)) }
            first = p.add("First", 2)
            p.edit(first) { $0.constraint = Constraint(.startNoEarlierThan, date: at(24, 8, month: 2)) }
            plain = p.add("Plain", 1)
            linked = p.add("Linked", 4, after: [plain])
            p.edit(linked) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(3, 17)) }
        }
        XCTAssertEqual(p.t(early).start, at(24, 8, month: 2))
        XCTAssertEqual(p.t(early).finish, at(25, 17, month: 2))
        XCTAssertEqual(p.t(first).start, at(24, 8, month: 2))
        XCTAssertEqual(p.t(plain).start, at(2, 8))
        XCTAssertEqual(p.t(linked).start, at(3, 8))
    }

    /// A manually scheduled stage from Monday 2 March to `last`, with subtasks, beside three weeks of work.
    private func stage(until last: WallTime, days: Double) -> (Project, [String: Int]) {
        var ids: [String: Int] = [:]
        let p = plan { p in
            let stage = p.add("Stage", days)
            p.edit(stage) { $0.isManual = true; $0.manualStart = at(2, 8); $0.manualFinish = last }
            let draft = p.add("Draft", 2, level: 2)
            let review = p.add("Review", 2, level: 2, after: [draft])
            let dated = p.add("Dated", 1, level: 2)
            p.edit(dated) { $0.constraint = Constraint(.startNoEarlierThan, date: at(4, 8)) }
            let visit = p.add("Visit", 2, level: 2)
            p.edit(visit) { $0.isManual = true; $0.manualStart = at(3, 8); $0.manualFinish = at(4, 17) }
            let notes = p.add("Notes", 1, level: 2)
            let outside = p.add("Outside", 15)
            let after = p.add("After", 1, after: [notes, outside])
            ids = ["Stage": stage, "Draft": draft, "Review": review, "Dated": dated, "Visit": visit,
                   "Notes": notes, "Outside": outside, "After": after]
        }
        return (p, ids)
    }

    /// G-001: only the plan's finish and their own links limit its subtasks.
    func testAManualSummaryDoesNotLimitItsSubtasks() {
        let (p, id) = stage(until: at(13, 17), days: 10)
        XCTAssertEqual(p.t(id["Review"]!).lateFinish, p.finishDate)
        XCTAssertEqual(p.t(id["Draft"]!).lateFinish, at(19, 17))
        XCTAssertEqual(p.t(id["Visit"]!).lateFinish, p.finishDate)
        XCTAssertEqual(p.t(id["Dated"]!).lateFinish, p.finishDate)
        XCTAssertEqual(p.t(id["Notes"]!).lateFinish, at(20, 17), "one that something follows")
        XCTAssertEqual(p.t(id["Stage"]!).totalSlack, 480, "8 hours")
    }

    /// G-002.
    func testAnOverrunManualSummary() {
        let (p, id) = stage(until: at(2, 17), days: 1)
        let summary = p.t(id["Stage"]!)
        XCTAssertEqual(p.t(id["Review"]!).totalSlack, 96 * 60)
        XCTAssertFalse(p.t(id["Review"]!).isCritical)
        XCTAssertEqual(p.t(id["Visit"]!).totalSlack, 104 * 60)
        XCTAssertEqual(summary.finish, at(2, 17), "the date it was given")
        XCTAssertEqual(summary.duration.minutes, 4 * 480, "the subtasks' span")
        XCTAssertEqual(summary.lateStart, at(3, 8), "Visit's own start")
        XCTAssertEqual(summary.totalSlack, 480)
        XCTAssertFalse(summary.isCritical)
    }

    func testASummaryOfManualTasksHasTheirDates() {
        var phase = 0, outer = 0
        let p = plan { p in
            outer = p.add("Programme", 1)
            phase = p.add("Workshops", 1, level: 2)
            for day in [4, 6] {
                let uid = p.add("Day \(day)", 1, level: 3)
                p.edit(uid) { $0.isManual = true; $0.manualStart = at(day, 8); $0.manualFinish = at(day, 17) }
            }
            let stage = p.add("Stage", 5, level: 2)
            p.edit(stage) { $0.isManual = true; $0.manualStart = at(2, 8); $0.manualFinish = at(10, 17) }
            p.add("Step", 1, level: 3)
            p.add("Outside", 15)
        }
        XCTAssertEqual(p.t(phase).lateStart, at(4, 8))
        XCTAssertEqual(p.t(phase).lateFinish, at(6, 17))
        XCTAssertEqual(p.t(phase).totalSlack, 0)
        XCTAssertEqual(p.t(outer).finish, at(10, 17), "a manual summary counts with its own dates")
    }

    func testStartLinksDoNotLimitAFinishNoEarlierThanTask() {
        var early = 0, plain = 0
        let p = plan { p in
            early = p.add("Early", 3)
            p.edit(early) { $0.constraint = Constraint(.finishNoEarlierThan, date: at(4, 17)) }
            plain = p.add("Plain", 3)
            let beside = p.add("Beside", 10)
            p.edit(beside) { $0.predecessors = [early, plain].map { Dependency(predecessorUID: $0, type: .startToStart) } }
            p.add("Outside", 15)
        }
        XCTAssertEqual(p.t(early).lateFinish, p.finishDate)
        XCTAssertEqual(p.t(plain).lateStart, at(9, 8))
    }

    func testAStartedFixedDurationTaskDoesNotMakeItsPredecessorLate() {
        var survey = 0, build = 0
        var p = plan { p in
            survey = p.add("Survey", 3)
            build = p.add("Build", 5, after: [survey])
            p.edit(build) { $0.type = .fixedDuration }
            p.add("Outside", 15)
        }
        p.setPercentComplete(build, 40)
        p.edit(survey) { $0.duration.minutes = 7 * 480 }
        p.reschedule()
        XCTAssertEqual(p.t(build).start, at(5, 8))
        XCTAssertEqual(p.t(build).finish, at(13, 17), "its last three days follow Survey's finish on the 10th")
        XCTAssertEqual(p.t(build).percentComplete, 29)
        XCTAssertEqual(p.t(survey).totalSlack, 0)
    }

    /// A duration set by hand is kept, whatever the work comes to at people's units.
    func testWorkSpreadOverADurationSetByHand() {
        var a = 0
        var p = plan { p in a = p.add("A", 10) }
        for name in ["Ann", "Ben"] { p.assign(resource: p.addResource(name: name), to: a) }
        for row in p.assignments.indices {
            p.assignments[row].work = 16 * 60
            p.assignments[row].start = at(2, 8)
            p.assignments[row].finish = at(13, 17)
        }
        p.edit(a) { $0.duration.minutes = 10 * 480 }
        var saved = p
        saved.reschedule()
        XCTAssertEqual(saved.t(a).finish, at(13, 17), "everyone was saved at work for all ten days")
        for row in p.assignments.indices { p.assignments[row].finish = at(3, 17) }
        p.reschedule()
        XCTAssertEqual(p.t(a).finish, at(3, 17), "saved for as long as their work takes")
    }
}
