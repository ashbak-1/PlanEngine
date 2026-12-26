// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// How Microsoft Project levelled the PL probes and the random plans of conformance run 3 (docs/SPEC.md, 7.1).
final class Run3LevelTests: XCTestCase {
    /// A plan with a far milestone, so nothing is critical, and Pat on each of `tasks`.
    private func pats(_ build: (inout Project) -> [Int]) -> Project {
        var p = plan { p in
            p.add("End", 20)
            let tasks = build(&p)
            let pat = p.addResource(name: "Pat")
            for task in tasks { p.assign(resource: pat, to: task) }
        }
        p.reschedule()
        return p
    }

    private func begin(_ uid: Int, in p: inout Project) {
        p.edit(uid) { $0.actualStart = $0.start; $0.percentComplete = 25 }
        p.reschedule()
    }

    private let standard = LevelingOptions(order: .standard)

    /// PL-18, PL-20, PL-31: less slack left after giving way goes first, whatever the row.
    func testLessSlackLeftGoesFirst() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 2); b = p.add("B", 2)
            p.edit(b) { $0.constraint = Constraint(.startNoLaterThan, date: at(20, 8)) }
            return [a, b]
        }
        p.levelResources(standard)
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(a).start, at(4, 8))
    }

    /// PL-31, PL-32: a date does not go first by itself, in Standard or in Priority order.
    func testADateDoesNotGoFirstByItself() {
        for order in [LevelingOptions.Order.standard, .priorityStandard] {
            var a = 0, b = 0
            var p = pats { p in
                a = p.add("A", 2); b = p.add("B", 2)
                p.edit(b) { $0.constraint = Constraint(.startNoEarlierThan, date: at(2, 8)) }
                return [a, b]
            }
            p.levelResources(LevelingOptions(order: order))
            XCTAssertEqual(p.t(a).start, at(2, 8))
            XCTAssertEqual(p.t(b).start, at(4, 8))
        }
    }

    /// PL-68: of three on a day the second best is placed before the third.
    func testTheBestStayAndTheNextMoves() {
        var tasks: [Int] = []
        var p = pats { p in
            tasks = [p.add("A", 1), p.add("B", 2), p.add("C", 3)]
            return tasks
        }
        p.levelResources(standard)
        XCTAssertEqual(tasks.map { p.t($0).start }, [at(9, 8), at(5, 8), at(2, 8)])
    }

    /// PL-79: a task that has moved gives way where nothing follows either; else the one with less slack left stays.
    func testAMovedTaskAndTheOneItMeets() {
        // W stays, M gives way and would go on where X starts. M has less slack than X.
        for followed in [false, true] {
            var w = 0, m = 0, x = 0
            var p = pats { p in
                let gate = p.add("Gate", 0)
                w = p.add("W", 3); m = p.add("M", 2); x = p.add("X", 3)
                p.edit(w) { $0.deadline = at(4, 17) }
                p.edit(m) { $0.deadline = at(11, 17) }
                p.edit(x) { $0.deadline = at(19, 17) }
                p.addLink(from: gate, to: x, lag: .days(3))
                if followed { p.addLink(from: m, to: p.add("Next", 1)) }
                return [w, m, x]
            }
            p.levelResources(standard)
            XCTAssertEqual(p.t(w).start, at(2, 8))
            XCTAssertEqual(p.t(m).start, followed ? at(5, 8) : at(10, 8))
            XCTAssertEqual(p.t(x).start, followed ? at(9, 8) : at(5, 8))
        }
    }

    /// PL-46: within slack a task goes as far as its slack, though the clash stays.
    func testWithinSlackGoesAsFarAsTheSlack() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 4); b = p.add("B", 4)
            p.edit(a) { $0.deadline = at(5, 17) }
            p.edit(b) { $0.deadline = at(9, 17) }
            return [a, b]
        }
        XCTAssertEqual(p.t(b).totalSlack, 2 * 480)
        p.levelResources(LevelingOptions(order: .standard, onlyWithinSlack: true))
        XCTAssertEqual(p.t(a).start, at(2, 8))
        XCTAssertEqual(p.t(b).start, at(4, 8))
    }

    /// PL-53 to PL-58: from the finish a task moves earlier, and the higher row does when they are alike.
    func testFromTheFinishTasksMoveEarlier() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 2); b = p.add("B", 2)
            return [a, b]
        }
        p.scheduleFromStart = false
        p.finishDate = at(27, 17)
        for uid in [a, b] { p.edit(uid) { $0.constraint = Constraint(.asLateAsPossible) } }
        p.reschedule()
        XCTAssertEqual(p.t(a).start, at(26, 8))
        let report = p.levelResources(standard)
        XCTAssertEqual(report.delayedTasks, [a])
        XCTAssertEqual(p.t(a).start, at(24, 8))
        XCTAssertEqual(p.t(a).finish, at(25, 17))
        XCTAssertLessThan(p.t(a).levelingDelay.minutes, 0)
        XCTAssertEqual(p.t(b).start, at(26, 8))
        p.clearLeveling()
        XCTAssertEqual(p.t(a).start, at(26, 8))
    }

    /// H-407 Task 19, H-542 Tasks 1 and 2: such a plan starts with the task levelling moved furthest, and what is as soon as possible
    /// starts then as well.
    func testFromTheFinishThePlansStartFollowsLevelling() {
        var a = 0, notes = 0
        var p = plan { p in
            a = p.add("A", 2); let b = p.add("B", 2); notes = p.add("Notes", 1)
            p.scheduleFromStart = false
            p.finishDate = at(27, 17)
            let pat = p.addResource(name: "Pat")
            for uid in [a, b] { p.assign(resource: pat, to: uid); p.edit(uid) { $0.constraint = Constraint(.asLateAsPossible) } }
        }
        XCTAssertEqual([p.startDate, p.t(notes).start], [at(26, 8), at(26, 8)])
        p.levelResources(standard)
        XCTAssertEqual([p.startDate, p.t(a).start, p.t(notes).start], [at(24, 8), at(24, 8), at(24, 8)])
        p.clearLeveling()
        XCTAssertEqual([p.startDate, p.t(notes).start], [at(26, 8), at(26, 8)])
    }

    /// PL-17 Ben: by ID a task under way gives way on its first day, and holds its place from the next.
    func testByIDWhatBeganEarlierGoesOn() {
        var a = 0, b = 0
        var p = pats { p in a = p.add("A", 2); b = p.add("B", 2); return [a, b] }
        begin(b, in: &p)
        p.levelResources(LevelingOptions(order: .idOnly))
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(b).finish, at(4, 12))
        XCTAssertEqual(p.t(a).start, at(4, 13))
    }

    /// PL-24: what is left of a task under way waits as a whole when splitting is off.
    func testOnlyTheRestOfATaskUnderWayMoves() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 2); b = p.add("B", 5)
            p.edit(a) { $0.priority = 1000; $0.constraint = Constraint(.startNoEarlierThan, date: at(3, 8)) }
            return [a, b]
        }
        begin(b, in: &p)
        p.levelResources(standard)
        XCTAssertEqual(p.t(a).start, at(3, 8))
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(b).levelingDelay.minutes, 0)
        XCTAssertEqual(p.t(b).splits, [TaskSplit(offset: 600, length: 840, levelingLength: 840)])
    }

    /// PL-12: with splitting on, a task at work before the clash stops there; one that clashes at its start waits.
    func testSplitsWhereSomeoneIsNeededElsewhere() {
        var a = 0, b = 0
        let before = pats { p in
            a = p.add("A", 2); b = p.add("B", 5)
            p.edit(a) { $0.priority = 1000; $0.constraint = Constraint(.startNoEarlierThan, date: at(4, 8)) }
            return [a, b]
        }
        var p = before
        p.levelResources(LevelingOptions(order: .standard, splitsTasks: true))
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(b).splits, [TaskSplit(offset: 960, length: 960, levelingLength: 960)])
        XCTAssertEqual(p.t(b).finish, at(10, 17))
        p = before
        p.levelResources(standard)
        XCTAssertEqual(p.t(b).start, at(6, 8))
        XCTAssertTrue(p.t(b).splits.isEmpty)
    }

    /// PL-14: moving the predecessor would take its successor along, so the successor moves.
    func testAMoveDoesNotTakeTheBetterTaskAlong() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 2); b = p.add("B", 2)
            p.edit(a) { $0.predecessors = [Dependency(predecessorUID: b, type: .startToStart, lag: .zero)] }
            return [a, b]
        }
        p.levelResources(LevelingOptions(order: .idOnly))
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(a).start, at(4, 8))
    }

    /// PL-27 and PL-11: a Must Start On task moves where links win, and stays where dates do.
    func testMustDatesMoveWhereLinksWin() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 2); b = p.add("B", 2)
            p.edit(a) { $0.priority = 1000 }
            p.edit(b) { $0.constraint = Constraint(.mustStartOn, date: at(2, 8)) }
            return [a, b]
        }
        p.honorConstraints = false
        p.levelResources(standard)
        XCTAssertEqual(p.t(b).start, at(4, 8))
        p.honorConstraints = true
        let report = p.levelResources(standard)
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(report.unresolved.count, 1)
    }

    /// PL-17 Ann: a manually scheduled task is moved, and clearing puts it back.
    func testAManualTaskMovesAndComesBack() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 2); b = p.add("B", 2)
            p.edit(b) { $0.isManual = true; $0.manualStart = at(2, 8) }
            return [a, b]
        }
        p.levelResources(LevelingOptions(order: .idOnly))
        XCTAssertEqual(p.t(b).start, at(4, 8))
        XCTAssertEqual(p.t(b).levelingDelay.minutes, 2880)
        p.clearLeveling()
        XCTAssertEqual(p.t(b).start, at(2, 8))
    }

    /// H-012 Task 8, which Project hung on, asks for more than a day holds: levelling ends all the same,
    /// also when every task is linked to every other's start and nobody has any time.
    func testLevellingAlwaysEnds() {
        for order in [LevelingOptions.Order.idOnly, .standard, .priorityStandard] {
            for splits in [false, true] {
                var tasks: [Int] = []
                var p = pats { p in
                    for n in 0..<12 {
                        let task = p.add("T\(n)", Double(1 + n % 4), after: tasks.last.map { [$0] } ?? [], type: n % 3 == 0 ? .startToFinish : .startToStart)
                        if n % 5 == 0 { p.edit(task) { $0.priority = 1000 } }
                        tasks.append(task)
                    }
                    return tasks
                }
                for index in p.assignments.indices where index % 4 == 0 { p.assignments[index].units = 2.5 }
                p.reschedule()
                XCTAssertFalse(p.levelResources(LevelingOptions(order: order, splitsTasks: splits)).unresolved.isEmpty)
            }
        }
    }

    /// H-192 Tasks 2 and 7: a task does not give way when that would move a priority 1000 task that is in the way too,
    /// or one that had to give way on the same day (H-519).
    func testAFollowerOnTheSameDayHoldsATask() {
        for (priority, type) in [(1000, LinkType.startToStart), (500, .startToStart), (1000, .finishToStart)] {
            var a = 0, b = 0, c = 0
            var p = pats { p in
                a = p.add("A", 2); b = p.add("B", 1); c = p.add("C", 1, after: [b], type: type)
                p.edit(c) { $0.priority = priority }
                return [a, b, c]
            }
            p.levelResources(LevelingOptions(order: .idOnly))
            XCTAssertEqual(p.t(a).start, at(type == .startToStart ? 3 : 2, 8))
            XCTAssertEqual(p.t(b).start, at(type == .startToStart ? 2 : 4, 8))
        }
    }

    /// PL-88: with splitting on, a task higher up goes round what is done of one under way, and what is left of that waits.
    func testIDOrderWithSplittingGoesRoundDoneWork() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 3); b = p.add("B", 2)
            p.edit(b) { $0.constraint = Constraint(.startNoEarlierThan, date: at(3, 8)) }
            return [a, b]
        }
        p.edit(b) { $0.actualStart = $0.start; $0.percentComplete = 25 }
        p.reschedule()
        p.levelResources(LevelingOptions(order: .idOnly, splitsTasks: true))
        XCTAssertEqual(p.t(a).start, at(2, 8))
        XCTAssertEqual(p.t(a).finish, at(5, 12))
        XCTAssertEqual(p.t(b).start, at(3, 8))
        XCTAssertEqual(p.t(b).finish, at(6, 17))
    }

    /// PL-90: a task under way goes first in Standard order, with splitting on as well.
    func testATaskUnderWayGoesFirst() {
        for splits in [false, true] {
            var a = 0, b = 0
            var p = pats { p in
                a = p.add("A", 3); b = p.add("B", 2)
                return [a, b]
            }
            p.edit(b) { $0.actualStart = $0.start; $0.percentComplete = 25 }
            p.edit(a) { $0.deadline = at(4, 17) }
            p.reschedule()
            p.levelResources(LevelingOptions(order: .standard, splitsTasks: splits))
            XCTAssertEqual(p.t(a).start, at(4, 8))
            XCTAssertEqual(p.t(b).finish, at(3, 17))
        }
    }

    /// PL-91 Mon 1d high: a manual task that starts on a Sunday moves to Monday with all its work, and the next one waits for that.
    func testAManualTaskLeavesADayOffWithAllItsWork() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 3); b = p.add("B", 1)
            p.edit(a) { $0.isManual = true; $0.manualStart = at(8, 8) }
            p.edit(b) { $0.constraint = Constraint(.startNoEarlierThan, date: at(9, 8)) }
            return [a, b]
        }
        p.levelResources(LevelingOptions(order: .idOnly))
        XCTAssertEqual(p.t(a).start, at(9, 8))
        XCTAssertEqual(p.t(a).finish, at(11, 17))
        XCTAssertEqual(p.t(b).start, at(12, 8))
    }

    /// PL-89: in ID order what is left of a task under way gives way on the day its progress has got to, not after it.
    func testIDOrderHoldsATaskUnderWayFromTheNextDay() {
        for (percent, start, finish) in [(10, at(4, 15, 24), at(4, 15, 24)), (50, at(3, 8), at(6, 17))] {
            var a = 0, b = 0
            var p = pats { p in
                a = p.add("A", 3); b = p.add("B", 2)
                return [a, b]
            }
            p.edit(b) { $0.actualStart = $0.start; $0.percentComplete = percent }
            p.reschedule()
            p.levelResources(LevelingOptions(order: .idOnly))
            XCTAssertEqual(p.t(a).start, start)
            XCTAssertEqual(p.t(b).finish, finish)
        }
    }

    /// PL-104: a task of fixed duration that gives way to one with a shorter day goes to the end of that day, and on
    /// again only while it still clashes, also with splitting on.
    func testAFixedDurationWaitsForTheEndOfAShortDay() {
        for splits in [false, true] {
            var a = 0, b = 0
            var p = pats { p in
                var week: [Weekday: DaySchedule] = [:]
                for day in Weekday.allCases where day != .saturday && day != .sunday { week[day] = DaySchedule([WorkInterval(8, 0, 12, 0), WorkInterval(13, 0, 15, 0)]) }
                p.calendars.append(ProjectCalendar(uid: 50, name: "Short day", week: week))
                a = p.add("A", 1.25); b = p.add("B", 0.75)
                p.edit(a) { $0.calendarUID = 50; $0.priority = 600 }
                p.edit(b) { $0.type = .fixedDuration }
                return [a, b]
            }
            p.reschedule()
            p.levelResources(LevelingOptions(order: .priorityStandard, splitsTasks: splits))
            XCTAssertEqual(p.t(a).finish, at(3, 12))
            // Two hours on Monday, and the other four fit beside A on Tuesday.
            XCTAssertEqual(p.t(b).start, at(2, 15))
        }
    }

    /// PL-108 0.5 3d +0.5: a task that can be split works until a finished one begins, and then waits as long as the day has too much work.
    /// With splitting off all of it does, from the moment it had to leave (TR-016 P5).
    func testATaskStopsForFinishedWork() {
        for splits in [false, true] {
            var a = 0, b = 0
            var p = pats { p in
                a = p.add("A", 1); b = p.add("B", 1)
                p.edit(a) { $0.constraint = Constraint(.startNoEarlierThan, date: at(2, 13)) }
                return [a, b]
            }
            p.assignments[0].units = 0.5
            p.reschedule()
            p.edit(a) { $0.actualStart = $0.start; $0.actualFinish = $0.finish; $0.percentComplete = 100 }
            p.reschedule()
            p.levelResources(LevelingOptions(order: .standard, splitsTasks: splits))
            XCTAssertEqual(p.t(b).start, at(2, splits ? 8 : 15))
            // Monday 13:00 to 15:00.
            if splits { XCTAssertEqual(p.t(b).finish, at(3, 10)) }
        }
    }

    /// PL-109, PL-110: a follower's levelling delay is not room for its predecessor, by a link that sets its finish too.
    func testAFollowersDelayIsNoRoom() {
        for type in [LinkType.finishToFinish, .startToStart] {
            var x = 0, s = 0
            var p = pats { p in
                let a = p.add("A", 2)
                x = p.add("P", 2); s = p.add("S", 2, after: [x], type: type)
                p.edit(a) { $0.priority = 600 }
                return [a, s]
            }
            let free = p.t(x).freeSlack
            p.levelResources(LevelingOptions(order: .priorityStandard))
            XCTAssertGreaterThan(p.t(s).levelingDelay.minutes, 0)
            XCTAssertEqual(p.t(x).freeSlack, free)
        }
    }
}
