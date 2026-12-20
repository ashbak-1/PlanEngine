// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// What levelling did (SPEC 7.1).
public struct LevelingReport: Hashable, Sendable {
    /// UIDs of the tasks that were delayed, in the order they were placed.
    public var delayedTasks: [Int]
    /// Tasks levelling could not fix by delaying them, with the reason.
    public var unresolved: [String]

    public var summary: String {
        var parts: [String] = []
        switch delayedTasks.count {
        case 0: parts.append("No tasks needed to move.")
        case 1: parts.append("1 task was delayed.")
        default: parts.append("\(delayedTasks.count) tasks were delayed.")
        }
        parts.append(contentsOf: unresolved)
        return parts.joined(separator: "\n")
    }
}

extension Project {
    /// Sets every levelling delay back to 0 and reschedules.
    public mutating func clearLeveling() {
        for index in tasks.indices {
            tasks[index].levelingDelay = PlanDuration(minutes: 0, unit: .days, isElapsed: true)
        }
        reschedule()
    }

    /// Delays tasks so no work resource is booked above its maximum units on any day (SPEC 7.1).
    @discardableResult
    public mutating func levelResources() -> LevelingReport {
        clearLeveling()
        var report = LevelingReport(delayedTasks: [], unresolved: [])
        var resourceByUID: [Int: Resource] = [:]
        for resource in resources { resourceByUID[resource.uid] = resource }

        func workAssignments(_ task: PlanTask) -> [Assignment] {
            assignments.filter { $0.taskUID == task.uid && $0.units > 0 && resourceByUID[$0.resourceUID]?.type == .work }
        }

        // Which tasks may move, and in what order.
        var movable: [(uid: Int, priority: Int, start: WallTime, slack: Int, row: Int)] = []
        var fixed = Set<Int>()
        for (row, task) in tasks.enumerated() where !task.isSummary {
            let own = workAssignments(task)
            guard !own.isEmpty else { continue }
            let canMove = !task.isFinished && task.actualStart == nil && !task.isManual
                && task.constraint.kind != .mustStartOn && task.constraint.kind != .mustFinishOn
                && task.priority < 1000 && !task.duration.isElapsed && task.duration.minutes > 0
            if canMove {
                movable.append((task.uid, task.priority, task.start, task.totalSlack, row))
            } else {
                fixed.insert(task.uid)
            }
        }
        movable.sort { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            if a.start != b.start { return a.start < b.start }
            if a.slack != b.slack { return a.slack < b.slack }
            return a.row < b.row
        }

        var placed = fixed
        for candidate in movable {
            guard let task = self.task(uid: candidate.uid) else { continue }
            let own = workAssignments(task)
            if let over = own.first(where: { $0.units > (resourceByUID[$0.resourceUID]?.maxUnits ?? 1) + 0.000_5 }) {
                let name = resourceByUID[over.resourceUID]?.name ?? "A resource"
                report.unresolved.append("“\(task.name)”: \(name) is assigned above their maximum units, so delaying the task cannot fix it.")
                placed.insert(task.uid)
                continue
            }
            let booked = bookedLoad(of: placed)
            let factory = ClockFactory(project: self)
            let length = task.duration.minutes
            var delayDays = 0
            search: while delayDays <= 3650 {
                let start = task.start.adding(days: delayDays)
                for assignment in own {
                    let clock = factory.clock(for: assignment, of: task)
                    let assignmentStart = clock.nextWorkingStart(start)
                    let assignmentFinish = clock.addWorking(assignmentStart, length)
                    let limit = (resourceByUID[assignment.resourceUID]?.maxUnits ?? 1) + 0.000_5
                    for day in ClockFactory.workingDays(from: assignmentStart, to: assignmentFinish, on: clock)
                    where (booked[assignment.resourceUID]?[day] ?? 0) + assignment.units > limit {
                        delayDays += 1
                        continue search
                    }
                }
                break
            }
            if delayDays > 3650 {
                report.unresolved.append("“\(task.name)”: no free time was found within ten years.")
            } else if delayDays > 0, let index = taskIndex(uid: task.uid) {
                tasks[index].levelingDelay = PlanDuration(minutes: delayDays * 1440, unit: .days, isElapsed: true)
                reschedule()
                report.delayedTasks.append(task.uid)
            }
            placed.insert(task.uid)
        }
        return report
    }

    /// Units booked per resource per day by the assignments of the given tasks, at their current dates.
    func bookedLoad(of taskUIDs: Set<Int>) -> [Int: [Int: Double]] {
        let factory = ClockFactory(project: self)
        var load: [Int: [Int: Double]] = [:]
        var taskByUID: [Int: PlanTask] = [:]
        for task in tasks { taskByUID[task.uid] = task }
        for assignment in assignments where taskUIDs.contains(assignment.taskUID) {
            guard let task = taskByUID[assignment.taskUID], factory.isScheduled(assignment, of: task) else { continue }
            let clock = factory.clock(for: assignment, of: task)
            for day in ClockFactory.workingDays(from: assignment.start, to: assignment.finish, on: clock) {
                load[assignment.resourceUID, default: [:]][day, default: 0] += assignment.units
            }
        }
        return load
    }
}
