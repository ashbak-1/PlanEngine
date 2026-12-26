// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Levelling only a range of dates (docs/SPEC.md, 7.1). Where a test names a plan, the dates are those Project gave it (docs/CONFORMANCE.md, 3.29).
final class LevelRangeTests: XCTestCase {
    private typealias Work = (name: String, days: Double, units: Double, priority: Int)

    /// One person and what they have to do, all from Monday 2 March or a date of its own.
    private func onePerson(_ work: [Work], _ change: (inout Project) -> Void = { _ in }) -> Project {
        plan { p in
            let ann = p.addResource(name: "Ann")
            for item in work {
                let task = p.add(item.name, item.days)
                p.edit(task) { $0.priority = item.priority }
                p.assign(resource: ann, to: task, units: item.units)
            }
            change(&p)
        }
    }

    /// TS-007 P3: C has to wait for the other two.
    private var three: Project { onePerson([("A", 3, 0.5, 900), ("B", 0.5, 0.5, 800), ("C", 3, 1, 500)]) }

    /// People work on Mondays, Wednesdays and Fridays, and A only on the first two of them, with shorter hours.
    private func shortDays(_ p: inout Project) {
        for day in [Weekday.tuesday, .thursday] { p.calendars[0].week[day] = .nonWorking }
        let short = DaySchedule([WorkInterval(7, 0, 11, 0), WorkInterval(11, 30, 15, 30)])
        var week = Dictionary(uniqueKeysWithValues: Weekday.allCases.map { ($0, DaySchedule.nonWorking) })
        week[.monday] = short
        week[.wednesday] = short
        p.calendars.append(ProjectCalendar(uid: 2, name: "Short days", week: week))
        p.edit(task("A", p).uid) { $0.calendarUID = 2 }
    }

    private func task(_ name: String, _ p: Project) -> PlanTask { p.tasks.first { $0.name == name }! }
    private func dates(_ name: String, _ p: Project) -> [WallTime] { [task(name, p).start, task(name, p).finish] }

    private func levelled(_ p: Project, _ from: WallTime?, _ to: WallTime?, clears: Bool = true, splits: Bool = false) -> Project {
        var p = p
        p.levelResources(LevelingOptions(splitsTasks: splits, clearsDelays: clears, from: from, to: to))
        return p
    }

    func testLevelsOnlyTheDaysAskedFor() {
        for (from, to, expected) in [
            (at(2, 0), at(2, 23, 59), [at(3, 8), at(5, 17)]),
            (at(3, 0), at(3, 23, 59), [at(4, 8), at(6, 17)]),
            (at(3, 8), at(3, 17), [at(4, 8), at(6, 17)]),
            (at(2, 8), at(3, 17), [at(4, 8), at(6, 17)]),
            (at(3, 0), at(4, 23, 59), [at(5, 8), at(9, 17)]),
            (at(3, 13), at(4, 23, 59), [at(5, 8), at(9, 17)]),
            (at(4, 0), at(31, 23, 59, month: 12), [at(5, 8), at(9, 17)]),
            (nil, at(2, 23, 59), [at(3, 8), at(5, 17)]),
            (at(4, 0), nil, [at(5, 8), at(9, 17)]),
            (nil, nil, [at(5, 8), at(9, 17)]),
            // A range in which nobody has too much to do.
            (at(5, 0), nil, [at(2, 8), at(4, 17)]),
        ] as [(WallTime?, WallTime?, [WallTime])] {
            let p = levelled(three, from, to)
            XCTAssertEqual(dates("C", p), expected, "\(from?.iso8601 ?? "start") to \(to?.iso8601 ?? "end")")
            XCTAssertEqual(["A", "B"].map { task($0, p).levelingDelay.minutes }, [0, 0])
        }
    }

    /// TS-007 P1: up to a moment of a day, the day is gone through once. C, which finds no place on it, waits for the next one; only once levelling
    /// goes on after that day does C fill what the others leave of it.
    func testLevelsUpToAMomentOfADay() {
        let p = onePerson([("A", 3, 0.5, 900), ("B", 0.5, 0.5, 800), ("C", 0.5, 1, 500)])
        for (to, expected) in [
            (at(2, 8, 1), [at(3, 8), at(3, 12)]), (at(2, 17), [at(3, 8), at(3, 12)]), (at(2, 23, 59), [at(3, 8), at(3, 12)]),
            (at(3, 8, 1), [at(2, 15), at(3, 10)]), (at(4, 23, 59), [at(5, 8), at(5, 12)]),
        ] {
            XCTAssertEqual(dates("C", levelled(p, nil, to)), expected, "to \(to.iso8601)")
        }
    }

    /// TR-017 P8: on Tuesday there is too much to do until 09:30 only. A range from the afternoon leaves that.
    func testLeavesWhatIsOverBeforeTheRange() {
        let p = onePerson([("A", 21.5 / 8, 0.5, 600), ("B", 5.5 / 8, 1, 600), ("C", 2, 0.5, 500)]) { p in
            for (name, date) in [("A", at(2, 13)), ("B", at(2, 13)), ("C", at(3, 8))] { p.edit(self.task(name, p).uid) { $0.constraint = Constraint(.startNoEarlierThan, date: date) } }
        }
        XCTAssertEqual(["A", "B", "C"].map { dates($0, p) }, [[at(2, 13), at(5, 9, 30)], [at(2, 13), at(3, 9, 30)], [at(3, 8), at(4, 17)]])
        XCTAssertEqual(dates("C", levelled(p, at(3, 8), at(4, 23, 59))), [at(3, 9, 30), at(5, 9, 30)])
        XCTAssertEqual(dates("C", levelled(p, at(3, 13), at(4, 23, 59))), [at(3, 8), at(4, 17)])
    }

    /// TG-004 P5: levelled whole, C starts on Wednesday 4 March and B on 11 March. Levelling the 4th again takes C back to that day's start, but not
    /// to 2 March, where it was before. B keeps its delay.
    func testClearsOnlyWhatStartsInTheRange() {
        let plan = onePerson([("A", 3, 1, 900), ("B", 3, 0.5, 800), ("C", 0.5, 0.5, 500)], shortDays)
        let whole = levelled(plan, nil, nil)
        XCTAssertEqual(["B", "C"].map { task($0, whole).start }, [at(11, 15, 30), at(4, 15, 30)])
        let again = levelled(whole, at(4, 0), at(4, 23, 59))
        XCTAssertEqual(["B", "C"].map { task($0, again).start }, [at(11, 15, 30), at(4, 8)])
        XCTAssertEqual(["B", "C"].map { task($0, again).levelingDelay.minutes }, [13_410, 2_880])
        // Nothing is cleared where nothing starts, nor when what is there stays.
        for p in [levelled(whole, at(1, 0, month: 12), at(31, 0, month: 12)), levelled(whole, at(4, 0), at(4, 23, 59), clears: false)] {
            XCTAssertEqual(["B", "C"].map { task($0, p).start }, [at(11, 15, 30), at(4, 15, 30)])
        }
    }

    /// F-TG-004 P1 and P5: the same the other way round. What finds no place on Wednesday 29 April finishes with the working day before, and clearing is
    /// for what finishes in the range.
    func testFromTheFinish() {
        func fromFinish(_ last: Work, _ delays: [Int]) -> Project {
            onePerson([("A", 3, 1, 900), ("B", 3, 0.5, 800), last]) { p in
                shortDays(&p)
                p.scheduleFromStart = false
                p.finishDate = at(30, 17, month: 4)
                for (name, delay) in zip(["A", "B", "C"], delays) {
                    p.edit(self.task(name, p).uid) {
                        $0.constraint = Constraint(.asLateAsPossible)
                        $0.levelingDelay = PlanDuration(minutes: delay, unit: .days, isElapsed: true)
                    }
                }
            }
        }
        let p5 = fromFinish(("C", 0.5, 0.5, 500), [0, 0, 0])
        XCTAssertEqual(["A", "B", "C"].map { task($0, p5).finish }, [at(29, 15, 30, month: 4), at(29, 17, month: 4), at(29, 17, month: 4)])
        let day = levelled(p5, at(29, 8, month: 4), at(29, 17, month: 4))
        XCTAssertEqual(["A", "B", "C"].map { task($0, day).finish }, [at(27, 15, 30, month: 4), at(29, 17, month: 4), at(29, 17, month: 4)])
        XCTAssertEqual(task("A", day).levelingDelay.minutes, -2_880)

        let whole = fromFinish(("C", 0.5, 1, 500), [-10_290, -300, 0])
        XCTAssertEqual(["A", "B", "C"].map { task($0, whole).finish }, [at(22, 12, month: 4), at(29, 12, month: 4), at(29, 17, month: 4)])
        let again = levelled(whole, at(29, 0, month: 4), at(29, 23, 59, month: 4))
        XCTAssertEqual(["A", "B", "C"].map { task($0, again).levelingDelay.minutes }, [-10_290, 0, 0])
        XCTAssertEqual(["A", "B", "C"].map { task($0, again).finish }, [at(22, 12, month: 4), at(29, 17, month: 4), at(29, 17, month: 4)])
    }

    /// A task that starts in the range loses the stops that begin in it, as they come once those before are gone; later ones stay (TR-111 Task 2).
    func testClearsTheStopsThatBeginInTheRange() {
        let plan = onePerson([("Long", 5, 1, 100), ("Tuesday", 1, 1, 900), ("Thursday", 1, 1, 900)]) { p in
            for (name, date) in [("Tuesday", at(3, 8)), ("Thursday", at(5, 8))] { p.edit(self.task(name, p).uid) { $0.constraint = Constraint(.startNoEarlierThan, date: date) } }
        }
        let whole = levelled(plan, nil, nil, splits: true)
        func stops(_ from: WallTime, _ to: WallTime) -> [Int] { task("Long", levelled(whole, from, to, splits: true)).splits.map(\.offset) }
        XCTAssertEqual(task("Long", whole).splits.map { [$0.offset, $0.length] }, [[480, 480], [960, 480]])
        // Without its first stop, the second begins on Tuesday evening. Tuesday is levelled anew only where it is in the range.
        XCTAssertEqual(stops(at(2, 0), at(2, 23, 59)), [960])
        XCTAssertEqual(stops(at(2, 0), at(3, 23, 59)), [480])
        // It doesn't start on Wednesday or later.
        XCTAssertEqual(stops(at(4, 0), at(6, 23, 59)), [480, 960])
    }

    func testClearsTheDelayOfAManualTaskUpToTheRange() {
        var plan = three
        plan.edit(task("C", plan).uid) { $0.isManual = true; $0.manualStart = at(2, 8); $0.manualFinish = at(4, 17) }
        plan.reschedule()
        let whole = levelled(plan, nil, nil)
        XCTAssertEqual(dates("C", whole), [at(5, 8), at(9, 17)])
        for day in [at(5, 0), at(5, 8)] {
            let again = levelled(whole, day, at(5, 17))
            XCTAssertEqual(dates("C", again), [at(5, 8), at(9, 17)])
            XCTAssertEqual(task("C", again).levelingDelay.minutes, 3 * 1440)
        }
        var cleared = levelled(whole, at(5, 0), at(5, 17))
        cleared.clearLeveling()
        XCTAssertEqual(dates("C", cleared), [at(2, 8), at(4, 17)])
    }

    /// A manually scheduled task leaves a day off when levelling comes to that day, so not where the range starts after it.
    func testLeavesAManualTaskOnADayOffBeforeTheRange() {
        var plan = onePerson([("A", 1, 1, 500)])
        plan.edit(task("A", plan).uid) { $0.isManual = true; $0.manualStart = at(7, 8); $0.manualFinish = at(9, 17) }
        plan.reschedule()
        XCTAssertEqual(task("A", levelled(plan, at(7, 8), at(7, 17))).start, at(9, 8))
        XCTAssertEqual(task("A", levelled(plan, at(8, 8), at(20, 17))).start, at(7, 8))
        XCTAssertEqual(task("A", levelled(plan, at(2, 8), at(6, 17))).start, at(7, 8))
    }

    /// Someone who waits for the others on a task goes on waiting where the range leaves the task alone.
    func testKeepsTheWaitsOfSingleAssignments() {
        let plan = plan { p in
            let ann = p.addResource(name: "Ann"), bob = p.addResource(name: "Bob")
            let first = p.add("A", 2), both = p.add("Both", 3)
            p.edit(first) { $0.priority = 900 }
            for (person, task) in [(ann, first), (ann, both), (bob, both)] { p.assign(resource: person, to: task) }
        }
        var whole = plan
        whole.levelResources(LevelingOptions(individualAssignments: true))
        XCTAssertEqual(whole.assignments.map(\.levelingDelay), [0, 960, 0])
        XCTAssertEqual(whole.assignments.map(\.start), [at(2, 8), at(4, 8), at(2, 8)])
        for clears in [true, false] {
            var again = whole
            let report = again.levelResources(LevelingOptions(individualAssignments: true, clearsDelays: clears, from: at(16, 8), to: at(20, 17)))
            XCTAssertEqual(again.assignments, whole.assignments)
            XCTAssertEqual(report.delayedTasks, [])
        }
    }

    /// Whom levelling is for and which dates go together, for whole tasks and for single assignments.
    func testLevelsThosePeopleOnThoseDays() {
        let plan = plan { p in
            let ann = p.addResource(name: "Ann"), bob = p.addResource(name: "Bob")
            for (name, person) in [("A", ann), ("B", ann), ("C", bob), ("D", bob)] { p.assign(resource: person, to: p.add(name, 2)) }
        }
        for alone in [false, true] {
            var p = plan
            p.levelResources(LevelingOptions(individualAssignments: alone, people: [plan.resources.first { $0.name == "Bob" }!.uid], from: at(2, 8), to: at(2, 17)))
            XCTAssertEqual(["A", "B", "C", "D"].map { task($0, p).start }, [at(2, 8), at(2, 8), at(2, 8), at(3, 8)])
            p = plan
            p.levelResources(LevelingOptions(individualAssignments: alone, from: at(4, 8), to: at(6, 17)))
            XCTAssertEqual(p.tasks.map(\.start), plan.tasks.map(\.start))
        }
    }
}
