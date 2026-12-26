// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// How Microsoft Project levelled the random plans when stopped day by day (docs/SPEC.md, 6.10 and 7.1).
final class Run4LevelTests: XCTestCase {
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

    private let standard = LevelingOptions(order: .standard)

    /// H-208, H-235: an As Late As Possible task stays where it is, also when the other cannot move.
    func testAsLateAsPossibleNeverMoves() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 1); b = p.add("B", 1)
            p.addLink(from: b, to: p.add("Next", 1), lag: .zero)
            p.edit(a) { $0.priority = 1000 }
            p.edit(b) { $0.constraint = Constraint(.asLateAsPossible) }
            return [a, b]
        }
        let start = p.t(b).start
        p.edit(a) { $0.constraint = Constraint(.startNoEarlierThan, date: start) }
        p.reschedule()
        XCTAssertEqual(p.t(a).start, start)
        XCTAssertEqual(p.levelResources(standard).unresolved.count, 1)
        XCTAssertEqual(p.t(b).start, start)
    }

    /// PL-111 to PL-113: beside one on a calendar with a shorter day, a task goes where the work of every day they share fits.
    func testGoesWhereItFitsBesideAShorterDay() {
        var a = 0, b = 0
        let p = pats { p in
            var week: [Weekday: DaySchedule] = [:]
            for day in Weekday.allCases where day != .saturday && day != .sunday { week[day] = DaySchedule([WorkInterval(10, 0, 12, 0), WorkInterval(13, 0, 15, 0)]) }
            p.calendars.append(ProjectCalendar(uid: 50, name: "Four hours", week: week))
            a = p.add("A", 1.5); b = p.add("B", 1)
            p.edit(a) { $0.calendarUID = 50; $0.priority = 600 }
            return [a, b]
        }
        for splits in [false, true] {
            var q = p
            q.levelResources(LevelingOptions(order: .priorityStandard, splitsTasks: splits))
            XCTAssertEqual(q.t(a).finish, at(4, 15))
            // Four hours of A and four of B on Monday and Tuesday: from Monday 13:00, or with a stop from 10:00 to 15:00.
            XCTAssertEqual(q.t(b).start, splits ? at(2, 8) : at(2, 13))
            XCTAssertEqual(q.t(b).splits, splits ? [TaskSplit(offset: 120, length: 240, levelingLength: 240)] : [])
            XCTAssertEqual(q.t(b).finish, at(3, 12))
        }
    }

    /// H-163 Task 22, PL-33 Task 21: a delay counts from where the link to its start puts a task; a finish its other
    /// links ask for only holds it where the delay would have it finish too early.
    func testADelayCountsFromTheStart() {
        for (days, start, shown) in [(2, at(6, 8), at(4, 8)), (7, at(9, 8), at(2, 8))] {
            var b = 0
            var p = plan { p in
                let gate = p.add("Gate", 0), a = p.add("A", 5)
                b = p.add("B", 1, after: [gate])
                p.addLink(from: a, to: b, type: .finishToFinish)
            }
            p.reschedule()
            XCTAssertEqual(p.t(b).start, at(6, 8))
            p.edit(b) { $0.levelingDelay = PlanDuration(minutes: days * 1440, unit: .days, isElapsed: true) }
            p.reschedule()
            XCTAssertEqual(p.t(b).start, start)
            XCTAssertEqual(p.t(b).earlyStart, shown)
        }
    }

    /// H-015 Task 23, H-134 Task 18: a fixed duration starts by its own calendar, but its delay counts from its first work.
    func testAFixedDurationsDelayCountsFromTheFirstWork() {
        var b = 0
        var p = pats { p in b = p.add("B", 3); p.edit(b) { $0.type = .fixedDuration }; return [b] }
        let own = 60
        p.calendars.append(ProjectCalendar(uid: own, name: "Pat", baseCalendarUID: p.calendarUID, exceptions: [CalendarException(name: "Off", firstDay: at(2, 8).dayIndex, lastDay: at(2, 8).dayIndex)]))
        let pat = p.resources.firstIndex { $0.name == "Pat" }!
        p.resources[pat].calendarUID = own
        p.reschedule()
        XCTAssertEqual(p.t(b).start, at(2, 8))
        p.edit(b) { $0.levelingDelay = PlanDuration(minutes: 1440, unit: .days, isElapsed: true) }
        p.reschedule()
        XCTAssertEqual(p.t(b).start, at(4, 8))
    }

    /// H-214 Task 3: what is left of a task under way moves, also where a Must Start On date wins.
    func testTheRestOfAMustStartOnTaskMoves() {
        var a = 0, b = 0
        var p = pats { p in
            a = p.add("A", 1); b = p.add("B", 2)
            p.edit(a) { $0.priority = 1000; $0.constraint = Constraint(.startNoEarlierThan, date: at(3, 8)) }
            p.edit(b) { $0.constraint = Constraint(.mustStartOn, date: at(2, 8)) }
            return [a, b]
        }
        p.edit(b) { $0.actualStart = $0.start; $0.percentComplete = 50 }
        p.reschedule()
        p.levelResources(LevelingOptions(order: .standard, splitsTasks: true))
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(b).finish, at(4, 17))
    }

    /// H-300, H-134: with splitting off, of two tasks that have both moved the one that starts first now goes on,
    /// whatever slack they have.
    func testOfTwoThatHaveMovedTheFirstToStartGoesOn() {
        for splits in [false, true] {
            var m = 0, n = 0
            var p = pats { p in
                let long = p.add("Long", 3), short = p.add("Short", 2)
                m = p.add("M", 4); n = p.add("N", 2)
                for task in [long, short] { p.edit(task) { $0.priority = 1000 } }
                for task in [m, n] { p.addLink(from: task, to: p.add("Next", 1)) }
                p.edit(n) { $0.deadline = at(9, 17) }
                return [long, short, m, n]
            }
            for index in 0..<3 { p.assignments[index].units = 0.5; p.assignments[index].work /= 2 }
            p.reschedule()
            p.levelResources(LevelingOptions(order: .standard, splitsTasks: splits))
            // N would have less slack left. M got as far as Wednesday beside Long, and N to Thursday.
            XCTAssertEqual(p.t(m).start, at(4, 8))
            XCTAssertEqual(p.t(m).splits.isEmpty, !splits)
            XCTAssertEqual(p.t(n).start, splits ? at(5, 8) : at(10, 8))
        }
    }

    /// H-256 Task 11: a split read from daily work counts from the task's start, also when everyone on it begins later.
    func testASplitIsCountedFromTheTasksStart() throws {
        var b = 0
        var p = pats { p in b = p.add("B", 3); return [b] }
        p.assignments[0].delay = 480
        p.edit(b) { $0.splits = [TaskSplit(offset: 960, length: 960)] }
        p.reschedule()
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.assignments[0].start, at(3, 8))
        let back = try MSPDIReader.read(MSPDIWriter.data(p)).project
        XCTAssertEqual(back.t(b).splits, p.t(b).splits)
        XCTAssertEqual(back.assignments[0].finish, p.assignments[0].finish)
    }
}
