// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

extension Project {
    /// Inserts another plan as a summary row named after it, with its tasks,
    /// links, assignments, resources and calendars (SPEC 7.7, phase 8), the way
    /// Project's Insert Project does before the result is saved as one file.
    ///
    /// - Resources and calendars with a name already in this plan are the same
    ///   resource or calendar (P-001: one Pat, booked by both plans, peaks at 2);
    ///   others are added with new UIDs.
    /// - `parentUID`: the summary to insert under (the plan's end when nil); the
    ///   rows go after its last subtask, one level below it.
    /// - Links between the plans are added afterwards with `addLink` (P-002).
    ///
    /// Returns the new summary's UID.
    @discardableResult
    public mutating func insertProject(_ other: Project, under parentUID: Int? = nil) -> Int {
        // Calendars: same name, same calendar.
        var calendarMap: [Int: Int] = [:]
        var added = Set<Int>()
        for calendar in other.calendars {
            if let same = calendars.first(where: { $0.name == calendar.name }) {
                calendarMap[calendar.uid] = same.uid
            } else {
                let uid = nextCalendarUID
                var copy = calendar
                copy.uid = uid
                calendars.append(copy)
                calendarMap[calendar.uid] = uid
                added.insert(uid)
            }
        }
        for index in calendars.indices where added.contains(calendars[index].uid) {
            calendars[index].baseCalendarUID = calendars[index].baseCalendarUID.flatMap { calendarMap[$0] }
        }

        // Resources: same name, same resource.
        var resourceMap: [Int: Int] = [:]
        for resource in other.resources {
            if let same = resources.first(where: { $0.name == resource.name && $0.type == resource.type }) {
                resourceMap[resource.uid] = same.uid
            } else {
                var copy = resource
                copy.uid = nextResourceUID
                copy.calendarUID = resource.calendarUID.flatMap { calendarMap[$0] }
                resources.append(copy)
                resourceMap[resource.uid] = copy.uid
            }
        }

        // Where the rows go and at what level.
        var insertAt = tasks.count
        var baseLevel = 1
        if let parentUID, let parent = taskIndex(uid: parentUID) {
            baseLevel = tasks[parent].outlineLevel + 1
            insertAt = parent + 1
            while insertAt < tasks.count && tasks[insertAt].outlineLevel > tasks[parent].outlineLevel { insertAt += 1 }
        }

        // Tasks, with new UIDs.
        let summaryUID = nextTaskUID
        var summary = PlanTask(uid: summaryUID, name: other.name, outlineLevel: baseLevel,
                               duration: .zero, start: other.startDate)
        summary.isSummary = true
        var rows = [summary]
        var taskMap: [Int: Int] = [:]
        var next = summaryUID + 1
        for task in other.tasks { taskMap[task.uid] = next; next += 1 }
        for task in other.tasks {
            var copy = task
            copy.uid = taskMap[task.uid] ?? copy.uid
            copy.outlineLevel = task.outlineLevel + baseLevel
            copy.calendarUID = task.calendarUID.flatMap { calendarMap[$0] }
            copy.predecessors = task.predecessors.compactMap { link in
                guard let mapped = taskMap[link.predecessorUID] else { return nil }
                var moved = link
                moved.predecessorUID = mapped
                return moved
            }
            rows.append(copy)
        }
        tasks.insert(contentsOf: rows, at: insertAt)

        // Assignments, with new UIDs.
        var assignmentUID = nextAssignmentUID
        for assignment in other.assignments {
            guard let taskUID = taskMap[assignment.taskUID], let resourceUID = resourceMap[assignment.resourceUID] else { continue }
            var copy = assignment
            copy.uid = assignmentUID
            copy.taskUID = taskUID
            copy.resourceUID = resourceUID
            assignments.append(copy)
            assignmentUID += 1
        }
        reschedule()
        return summaryUID
    }
}
