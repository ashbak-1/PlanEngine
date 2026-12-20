// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// A date in March 2026 (2 March 2026 is a Monday) unless another month is given.
func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 3) -> WallTime {
    WallTime(year: 2026, month: month, day: day, hour: hour, minute: minute)
}

/// A plan starting Monday 2 March 2026 at 08:00 on the Standard calendar, scheduled after `build`.
func plan(_ build: (inout Project) -> Void) -> Project {
    var project = Project(name: "Test", startDate: at(2, 8))
    build(&project)
    project.reschedule()
    return project
}

extension Project {
    /// Appends a task without rescheduling. Returns its UID.
    @discardableResult
    mutating func add(_ name: String, _ days: Double, level: Int = 1, after predecessors: [Int] = [],
                      type: LinkType = .finishToStart, lag: PlanDuration = .zero) -> Int {
        let uid = nextTaskUID
        var task = PlanTask(uid: uid, name: name, outlineLevel: level,
                            duration: .days(days, sizes: unitSizes), start: startDate)
        task.predecessors = predecessors.map { Dependency(predecessorUID: $0, type: type, lag: lag) }
        tasks.append(task)
        return uid
    }

    func t(_ uid: Int) -> PlanTask { task(uid: uid)! }

    mutating func edit(_ uid: Int, _ change: (inout PlanTask) -> Void) {
        change(&tasks[taskIndex(uid: uid)!])
    }
}
