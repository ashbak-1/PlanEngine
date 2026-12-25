// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

extension Project {
    /// For each task, the index of its parent (the nearest earlier task with a
    /// lower outline level), or nil at the top level (SPEC 5.1).
    public func parentIndices() -> [Int?] {
        var parents: [Int?] = []
        parents.reserveCapacity(tasks.count)
        var stack: [(index: Int, level: Int)] = []
        for index in tasks.indices {
            let level = tasks[index].outlineLevel
            while let top = stack.last, top.level >= level { stack.removeLast() }
            parents.append(stack.last?.index)
            stack.append((index, level))
        }
        return parents
    }

    /// The index just past the last descendant of the task at `index`.
    public func subtreeEnd(of index: Int) -> Int {
        guard index < tasks.count else { return tasks.count }
        let level = tasks[index].outlineLevel
        var end = index + 1
        while end < tasks.count && tasks[end].outlineLevel > level { end += 1 }
        return end
    }

    /// "1", "1.1", "1.2", "2" for each task.
    public func outlineNumbers() -> [String] {
        var counters: [Int] = []
        var out: [String] = []
        out.reserveCapacity(tasks.count)
        for task in tasks {
            let level = max(1, task.outlineLevel)
            if counters.count >= level {
                counters.removeLast(counters.count - level)
                counters[level - 1] += 1
            } else {
                while counters.count < level { counters.append(1) }
            }
            out.append(counters.map(String.init).joined(separator: "."))
        }
        return out
    }

    /// Indexes of the tasks shown when the summaries in `collapsed` (UIDs) are closed.
    public func visibleTaskIndices(collapsed: Set<Int>) -> [Int] {
        var out: [Int] = []
        var index = 0
        while index < tasks.count {
            out.append(index)
            if collapsed.contains(tasks[index].uid) {
                index = subtreeEnd(of: index)
            } else {
                index += 1
            }
        }
        return out
    }

    /// Keeps levels valid (the first task at 1, no task more than one level
    /// below the row above) and sets each task's summary flag.
    /// Returns how many levels had to be changed.
    @discardableResult
    public mutating func normalizeOutline() -> Int {
        var changed = 0
        var previous = 0
        for index in tasks.indices {
            let wanted = min(max(1, tasks[index].outlineLevel), previous + 1)
            if wanted != tasks[index].outlineLevel {
                tasks[index].outlineLevel = wanted
                changed += 1
            }
            previous = wanted
        }
        for index in tasks.indices {
            tasks[index].isSummary = index + 1 < tasks.count && tasks[index + 1].outlineLevel > tasks[index].outlineLevel
        }
        return changed
    }

    /// Whether `ancestor` (a UID) is above `uid` in the outline.
    public func isAncestor(_ ancestor: Int, of uid: Int) -> Bool {
        guard let start = taskIndex(uid: ancestor), let target = taskIndex(uid: uid) else { return false }
        return target > start && target < subtreeEnd(of: start)
    }
}
