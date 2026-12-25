// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Time must grow in proportion to the plan (SPEC 9). Compares two sizes on the
/// same machine, so it doesn't depend on how fast that machine is.
final class ScaleTests: XCTestCase {
    /// A chain whose length in days grows with the task count, beside tasks with slack to its end.
    private func plan(_ count: Int) -> Project {
        var project = Project(startDate: at(0, 8))
        for uid in 1...count {
            var task = PlanTask(uid: uid, name: "T\(uid)")
            task.duration = .days(1)
            if uid > 2 && uid % 2 == 1 { task.predecessors = [Dependency(predecessorUID: uid - 2)] }
            project.tasks.append(task)
        }
        return project
    }

    /// The same with someone on every task, and if asked for someone else who has no work on it.
    private func plan(_ count: Int, withIdlePeople: Bool) -> Project {
        var project = plan(count)
        project.resources = [Resource(uid: 1, name: "Ann"), Resource(uid: 2, name: "Ben")]
        for uid in 1...count {
            project.assignments.append(Assignment(uid: 2 * uid, taskUID: uid, resourceUID: 1, work: 480))
            guard withIdlePeople else { continue }
            var idle = Assignment(uid: 2 * uid + 1, taskUID: uid, resourceUID: 2)
            (idle.start, idle.finish) = (at(0, 8), at(0, 8))
            project.assignments.append(idle)
        }
        return project
    }

    private func seconds(_ plan: Project) -> Double {
        var project = plan
        let clock = ContinuousClock()
        let best = (0..<5).map { _ in clock.measure { project.reschedule() } }.min()!
        return Double(best.components.seconds) + Double(best.components.attoseconds) / 1e18
    }

    func testReschedulingGrowsInProportionToThePlan() {
        let small = seconds(plan(2_000)), large = seconds(plan(8_000))
        XCTAssertLessThan(large / small, 9, "four times the tasks took \(large / small) times as long")
    }

    func testPeopleWithoutWorkDoNotSlowALargePlanDown() {
        let without = seconds(plan(4_000, withIdlePeople: false)), with = seconds(plan(4_000, withIdlePeople: true))
        XCTAssertLessThan(with / without, 3, "people without work took \(with / without) times as long")
    }

    func testWorkingMinutesMatchesCountingDayByDay() {
        let calendar = ProjectCalendar.standard(uid: 1)
        let fast = WorkingTime(calendar: calendar)
        // From the middle outwards, so the running total has to grow both ways.
        for (a, b) in [(200, 260), (10, 230), (300, 12), (-40, 500), (500, -400)] {
            for (m, n) in [(0, 0), (485, 1000), (720, 780), (1439, 1)] {
                let from = at(0, 0).adding(minutes: a * 1440 + m), to = at(0, 0).adding(minutes: b * 1440 + n)
                var counted = 0
                let slow = WorkingTime(calendar: calendar)
                var t = min(from, to)
                while t < max(from, to) {
                    let next = min(WallTime(day: t.dayIndex + 1), max(from, to))
                    for interval in slow.schedule(onDay: t.dayIndex).intervals {
                        let end = next.dayIndex == t.dayIndex ? next.minuteOfDay : 1440
                        counted += max(0, min(interval.end, end) - max(interval.start, t.minuteOfDay))
                    }
                    t = next
                }
                XCTAssertEqual(fast.workingMinutes(from: from, to: to), from <= to ? counted : -counted)
            }
        }
    }
}
