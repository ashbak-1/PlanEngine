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

    /// PL-18, PL-20: the earlier late finish goes first, whatever the row and the slack.
    func testTheEarlierLateFinishGoesFirst() {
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

    /// PL-02 against H-027 Task 14 and H-046 Task 32: a date counts only when levelling by priority.
    func testADateGoesFirstOnlyByPriority() {
        var a = 0, b = 0
        let before = pats { p in
            a = p.add("A", 2); b = p.add("B", 2)
            p.edit(b) { $0.constraint = Constraint(.startNoEarlierThan, date: at(2, 8)) }
            return [a, b]
        }
        var p = before
        p.levelResources(standard)
        XCTAssertEqual(p.t(a).start, at(2, 8))
        XCTAssertEqual(p.t(b).start, at(4, 8))
        p = before
        p.levelResources(LevelingOptions(order: .priorityStandard))
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(a).start, at(4, 8))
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
        XCTAssertEqual(p.t(b).splits, [TaskSplit(offset: 600, length: 840)])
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
        XCTAssertEqual(p.t(b).splits, [TaskSplit(offset: 960, length: 960)])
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
}
