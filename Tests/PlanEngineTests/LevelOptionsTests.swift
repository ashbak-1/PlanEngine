// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Whom levelling is for, manually scheduled tasks and delays that are there already (docs/SPEC.md, 7.1).
final class LevelOptionsTests: XCTestCase {
    /// Ann has A and B on Monday and Tuesday, Bob has C and D, and nothing is critical.
    private func twoPeople(_ change: (inout Project) -> Void = { _ in }) -> Project {
        plan { p in
            p.add("End", 20)
            let ann = p.addResource(name: "Ann"), bob = p.addResource(name: "Bob")
            for (name, person) in [("A", ann), ("B", ann), ("C", bob), ("D", bob)] { p.assign(resource: person, to: p.add(name, 2)) }
            change(&p)
        }
    }
    private func start(_ name: String, _ p: Project) -> WallTime { p.tasks.first { $0.name == name }!.start }
    private func uid(_ name: String, _ p: Project) -> Int { p.resources.first { $0.name == name }!.uid }

    func testLevelsOnlyTheChosenPeople() {
        for alone in [false, true] {
            var p = twoPeople()
            let report = p.levelResources(LevelingOptions(individualAssignments: alone, people: [uid("Bob", p)]))
            XCTAssertEqual(["A", "B", "C", "D"].map { start($0, p) }, [at(2, 8), at(2, 8), at(2, 8), at(4, 8)])
            XCTAssertEqual(report.delayedTasks, [p.tasks.first { $0.name == "D" }!.uid])
            XCTAssertTrue(report.unresolved.isEmpty)
        }
    }

    /// The delays of what the others work on stay, and those of the chosen people are worked out anew.
    func testClearsOnlyTheDelaysOfTheChosenPeople() {
        var p = twoPeople()
        p.levelResources()
        XCTAssertEqual(["B", "D"].map { start($0, p) }, [at(4, 8), at(4, 8)])
        p.edit(p.tasks.first { $0.name == "D" }!.uid) { $0.levelingDelay = PlanDuration(minutes: 7 * 1440, unit: .days, isElapsed: true) }
        p.reschedule()
        p.levelResources(LevelingOptions(people: [uid("Ann", p)]))
        XCTAssertEqual(["B", "D"].map { start($0, p) }, [at(4, 8), at(9, 8)])
        p.levelResources(LevelingOptions(people: [uid("Bob", p)]))
        XCTAssertEqual(["B", "D"].map { start($0, p) }, [at(4, 8), at(4, 8)])
    }

    func testDelaysCanStayAndGrow() {
        var p = twoPeople()
        let b = p.tasks.first { $0.name == "B" }!.uid
        p.edit(b) { $0.levelingDelay = PlanDuration(minutes: 1440, unit: .days, isElapsed: true) }
        p.reschedule()
        XCTAssertEqual(start("B", p), at(3, 8))
        p.levelResources(LevelingOptions(clearsDelays: false))
        XCTAssertEqual(start("B", p), at(4, 8))
        XCTAssertEqual(p.t(b).levelingDelay.minutes, 2 * 1440)
        // Levelled already, nothing moves.
        XCTAssertTrue(p.levelResources(LevelingOptions(clearsDelays: false)).delayedTasks.isEmpty)
        XCTAssertEqual(start("B", p), at(4, 8))
    }

    func testManualTasksCanStay() {
        func levelled(_ options: LevelingOptions) -> [WallTime] {
            var p = twoPeople { p in
                let b = p.tasks.first { $0.name == "B" }!.uid
                p.edit(b) { $0.isManual = true; $0.manualStart = at(2, 8); $0.manualFinish = at(3, 17); $0.priority = 100 }
            }
            p.levelResources(options)
            return ["A", "B"].map { start($0, p) }
        }
        XCTAssertEqual(levelled(LevelingOptions()), [at(2, 8), at(4, 8)])
        XCTAssertEqual(levelled(LevelingOptions(movesManualTasks: false)), [at(4, 8), at(2, 8)])
        XCTAssertEqual(levelled(LevelingOptions(splitsTasks: true, movesManualTasks: false)), [at(4, 8), at(2, 8)])
    }

    func testAPersonWhoCannotBeLevelledIsLeftOut() {
        for alone in [false, true] {
            var p = twoPeople { p in p.resources[0].passThrough.set("CanLevel", "0", in: .resource) }
            p.levelResources(LevelingOptions(individualAssignments: alone))
            XCTAssertEqual(["A", "B", "C", "D"].map { start($0, p) }, [at(2, 8), at(2, 8), at(2, 8), at(4, 8)])
        }
    }

    /// A is stopped for B, which has a date, unless it may not be split.
    func testATaskThatCannotBeSplitIsDelayedWhole() {
        func levelled(canSplit: Bool) -> (start: WallTime, splits: Int) {
            var p = plan { p in
                p.add("End", 20)
                let ann = p.addResource(name: "Ann")
                let a = p.add("A", 3), b = p.add("B", 1)
                for task in [a, b] { p.assign(resource: ann, to: task) }
                p.edit(b) { $0.constraint = Constraint(.mustStartOn, date: at(3, 8)) }
                if !canSplit { p.edit(a) { $0.passThrough.set("LevelingCanSplit", "0", in: .task) } }
            }
            p.levelResources(LevelingOptions(splitsTasks: true))
            let a = p.tasks.first { $0.name == "A" }!
            return (a.start, a.splits.count)
        }
        XCTAssertEqual(levelled(canSplit: true).start, at(2, 8))
        XCTAssertEqual(levelled(canSplit: true).splits, 1)
        XCTAssertEqual(levelled(canSplit: false).start, at(4, 8))
        XCTAssertEqual(levelled(canSplit: false).splits, 0)
    }
}
