// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// The work of assignments in thousandths of a minute, and what their overtime costs in cents: as Project's own files have them.
package struct WorkAmounts {
    package var work = 0.0, worked = 0.0, overtime = 0.0, overtimeWorked = 0.0, overtimeCost = 0.0, overtimeSpent = 0.0
    package var isAssigned = false

    package init() {}

    package init(_ assignment: Assignment, _ type: ResourceType, _ progress: WorkProgress?) {
        let spread = progress?.spread ?? WorkSpread()
        func sum(_ value: (WorkSpread.Step) -> Double) -> Double {
            let done = spread.done.reduce(0) { $0 + value($1) }, all = spread.left.reduce(done) { $0 + value($1) }
            return all > 0 ? done / all : -1
        }
        let byWork = sum(\.work), byTime = sum(\.minutes)
        let share = byWork >= 0 ? byWork : byTime >= 0 ? byTime : 0
        // Project gives money a little work of its own on a task that lasts.
        let minutes = type != .cost ? assignment.exactWork(of: type) : assignment.costAmount > 0 && progress?.span ?? 0 > 0 ? assignment.costAmount * 0.006
            : (spread.done + spread.left).reduce(0) { $0 + $1.work }
        work = (minutes * 1000).withoutNoise
        overtime = type == .cost ? 0 : Double(min(assignment.work, assignment.overtimeWork)) * 1000
        overtimeWorked = (overtime * share).withoutNoise
        worked = (work * share).withoutNoise
        isAssigned = true
    }

    /// Rounded to a hundredth of a second, as Project's XML has them, so that what is done and what is left still add up.
    mutating func round() {
        func rounded(_ thousandths: Double) -> Double { (thousandths * 6).rounded() / 6 }
        work = rounded(work)
        worked = rounded(worked)
    }

    package mutating func price(_ rate: Double) {
        overtimeCost = overtime / 60_000 * rate * 100
        overtimeSpent = overtimeWorked / 60_000 * rate * 100
    }

    package mutating func add(_ other: WorkAmounts) {
        work += other.work
        worked += other.worked
        overtime += other.overtime
        overtimeWorked += other.overtimeWorked
        overtimeCost += other.overtimeCost
        overtimeSpent += other.overtimeSpent
        isAssigned = isAssigned || other.isAssigned
    }

    /// Added up for every task with those under it, by its UID, and for the project under 0. Only work resources do work.
    package static func byTask(_ project: Project, _ progress: [Int: WorkProgress]) -> [Int: WorkAmounts] {
        let resources = Dictionary(project.resources.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [Int: WorkAmounts] = [:]
        for assignment in project.assignments {
            guard let resource = resources[assignment.resourceUID], resource.uid > 0 else { continue }
            var amounts = WorkAmounts(assignment, resource.type, progress[assignment.uid])
            if resource.type != .work {
                amounts = WorkAmounts()
                amounts.isAssigned = true
            } else if amounts.overtime > 0 {
                amounts.price(resource.rateEntries(table: assignment.costRateTable).first?.overtimeRate ?? 0)
            }
            out[assignment.taskUID, default: WorkAmounts()].add(amounts)
        }
        // From the bottom up, each task's go to the one it is under.
        var above: [Int] = [0], parents: [(uid: Int, parent: Int)] = []
        for task in project.tasks {
            let level = min(max(1, task.outlineLevel), above.count)
            parents.append((task.uid, above[level - 1]))
            above = Array(above.prefix(level)) + [task.uid]
        }
        for (uid, parent) in parents.reversed() where uid != parent { if let own = out[uid] { out[parent, default: WorkAmounts()].add(own) } }
        return out
    }
}

extension WorkProgress {
    /// Whether an assignment has begun and whether it is done, as Project has it. `type` is nil for the row of a task nobody is on, and
    /// `everyone` is how far all of those on the task are.
    package func state(of assignment: Assignment, _ type: ResourceType?, on task: PlanTask, _ everyone: @autoclosure () -> [WorkProgress]) -> (isStarted: Bool, isFinished: Bool) {
        /// Whether the task has begun and nothing on it is done yet, for one who starts then: only that they have begun says when the task did (docs/MPP.md 4.3).
        func hasOnlyBegun() -> Bool {
            guard task.actualStart != nil || task.percentComplete > 0, task.duration.minutes > 0, !task.isSummary else { return false }
            let all = everyone()
            return all.allSatisfy(\.spread.done.isEmpty) && stop <= max(task.start, all.map(\.stop).min() ?? task.start)
        }
        let isStarted = !spread.done.isEmpty || (task.duration.minutes == 0 && (isAside ? assignment.actualCost > 0 : task.percentComplete > 0))
            || (type == nil ? task.actualStart != nil : hasOnlyBegun())
        // Someone with nothing to do on a task that lasts is done when it is.
        let isFinished = isAside ? isStarted && spread.left.isEmpty && (span > 0 || assignment.actualCost >= assignment.costAmount)
            : task.isFinished && (isStarted || (type != nil && type != .cost && assignment.work == 0))
        return (isStarted, isFinished)
    }

    package typealias Reached = (stop: WallTime, resume: WallTime)

    /// How far the tasks that have begun are, by UID. A task has got as far as the one on it who has done least, and a summary as far as the
    /// subtask that is behind the others. `rows` are the UIDs of each task's assignments.
    package static func reached(_ tasks: [PlanTask], _ rows: [Int: [Int]], _ progress: (assignments: [Int: WorkProgress], unassigned: [Int: WorkProgress])) -> [Int: Reached] {
        guard tasks.contains(where: { $0.percentComplete > 0 || $0.actualStart != nil }) else { return [:] }
        func first(_ own: Reached?, _ other: Reached?) -> Reached? {
            guard let own, let other else { return own ?? other }
            return (min(own.stop, other.stop), min(own.resume, other.resume))
        }
        var out: [Int: Reached] = [:]
        // From the bottom up: what is under each level so far, waiting for the task above it, and whether any of it has begun.
        var under: [(reached: Reached?, hasBegun: Bool)] = []
        for task in tasks.reversed() {
            let level = max(1, task.outlineLevel), hasBegun = task.percentComplete > 0 || task.actualStart != nil || task.actualFinish != nil
            while under.count <= level + 1 { under.append((nil, false)) }
            var own: (reached: Reached?, hasBegun: Bool) = ((task.start, task.start), hasBegun)
            if task.isSummary {
                own = under[level + 1]
            } else if task.isFinished {
                own.reached = (task.finish, task.finish)
            } else if hasBegun {
                let each = progress.unassigned[task.uid].map { [$0] } ?? rows[task.uid]?.compactMap { progress.assignments[$0] }.filter { !$0.isAside } ?? []
                own.reached = each.reduce(nil) { first($0, ($1.stop, $1.resume)) } ?? own.reached
            }
            for deeper in (level + 1)..<under.count { under[deeper] = (nil, false) }
            if own.hasBegun { out[task.uid] = own.reached }
            under[level] = (first(under[level].reached, own.reached), under[level].hasBegun || own.hasBegun)
        }
        return out
    }
}

extension Double {
    /// Whole where only adding up shares keeps it from being so.
    package var withoutNoise: Double { abs(self - rounded()) < 1e-4 ? rounded() : self }
}
