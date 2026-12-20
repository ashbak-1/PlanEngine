// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// The calendars one task is scheduled on (SPEC 6.6): one per work assignment,
/// or the task's own calendar when it has none.
struct TaskClock {
    /// One clock per scheduled assignment, or a single task clock.
    let parts: [WorkingTime]
    /// The task calendar, else the project calendar: used for lags and slack.
    let base: WorkingTime

    /// When the task starts if it may start at `t`: when its first assignment can.
    func start(from t: WallTime, duration: Int) -> WallTime {
        guard duration > 0 else { return t }
        return parts.map { $0.nextWorkingStart(t) }.min() ?? t
    }

    /// When the task finishes if it may start at `t`: when its last assignment does.
    func finish(from t: WallTime, duration: Int) -> WallTime {
        guard duration > 0 else { return t }
        return parts.map { $0.addWorking($0.nextWorkingStart(t), duration) }.max() ?? t
    }

    /// The latest start that lets every assignment finish by `f`. Also the
    /// earliest start at which the task's finish reaches `f`.
    func latestStart(finishingBy f: WallTime, duration: Int) -> WallTime {
        guard duration > 0 else { return f }
        return parts.map { $0.addWorking(f, -duration) }.min() ?? f
    }

    /// The latest moment at or before `t` the task can be finishing: the end of the
    /// last working time before it on any of its assignments' calendars (R-004: a
    /// Monday-to-Wednesday person's task finishes late on Wednesday, not Friday).
    func previousWorkingEnd(_ t: WallTime) -> WallTime {
        parts.map { $0.previousWorkingEnd(t) }.max() ?? base.previousWorkingEnd(t)
    }

    var fellBack: Bool { base.anyFellBack || parts.contains { $0.anyFellBack } }
}

/// Builds and caches the working-time clocks for a plan's tasks and assignments.
final class ClockFactory {
    let project: Project
    let projectTime: WorkingTime
    let elapsed = WorkingTime.elapsed()
    private var byCalendar: [Int: WorkingTime] = [:]
    private var combined: [String: WorkingTime] = [:]
    private let resources: [Int: Resource]

    init(project: Project) {
        self.project = project
        self.projectTime = WorkingTime(calendarUID: project.calendarUID, calendars: project.calendars)
        var resources: [Int: Resource] = [:]
        for resource in project.resources { resources[resource.uid] = resource }
        self.resources = resources
    }

    func calendar(_ uid: Int?) -> WorkingTime {
        guard let uid, project.calendar(uid: uid) != nil else { return projectTime }
        if uid == project.calendarUID { return projectTime }
        if let cached = byCalendar[uid] { return cached }
        let time = WorkingTime(calendarUID: uid, calendars: project.calendars)
        byCalendar[uid] = time
        return time
    }

    /// The task calendar, else the project calendar.
    func base(_ task: PlanTask) -> WorkingTime { calendar(task.calendarUID) }

    func resource(_ uid: Int) -> Resource? { resources[uid] }

    /// Whether an assignment is scheduled on its resource's calendar. *Scheduling ignores
    /// resource calendars* counts only on a task with its own calendar, as in Project
    /// (run 2b, R-004: set on a task without one, Project still used the part-time calendar).
    func isScheduled(_ assignment: Assignment, of task: PlanTask) -> Bool {
        guard !ignoresResourceCalendars(task), !task.duration.isElapsed, assignment.units > 0,
              let resource = resources[assignment.resourceUID], resource.type == .work
        else { return false }
        return true
    }

    func ignoresResourceCalendars(_ task: PlanTask) -> Bool {
        guard task.ignoresResourceCalendars, let uid = task.calendarUID else { return false }
        return project.calendar(uid: uid) != nil
    }

    /// The resource's calendar, intersected with the task calendar when the task has one.
    func clock(for assignment: Assignment, of task: PlanTask) -> WorkingTime {
        let resourceTime = calendar(resources[assignment.resourceUID]?.calendarUID)
        guard let taskCalendar = task.calendarUID, project.calendar(uid: taskCalendar) != nil else { return resourceTime }
        let key = "\(taskCalendar)/\(resources[assignment.resourceUID]?.calendarUID ?? project.calendarUID)"
        if let cached = combined[key] { return cached }
        let time = WorkingTime(intersecting: [calendar(taskCalendar), resourceTime])
        combined[key] = time
        return time
    }

    func taskClock(_ task: PlanTask, assignments: [Assignment]) -> TaskClock {
        let base = self.base(task)
        if task.duration.isElapsed { return TaskClock(parts: [elapsed], base: base) }
        // A fixed-duration task's dates are on its own calendar; its assignments fit
        // inside them (R-004, R-011).
        if task.type == .fixedDuration { return TaskClock(parts: [base], base: base) }
        let scheduled = assignments.filter { isScheduled($0, of: task) }
        if scheduled.isEmpty { return TaskClock(parts: [base], base: base) }
        return TaskClock(parts: scheduled.map { clock(for: $0, of: task) }, base: base)
    }

    /// The days an assignment works between `start` and `finish` on `clock`.
    static func workingDays(from start: WallTime, to finish: WallTime, on clock: WorkingTime) -> [Int] {
        guard finish > start else { return [] }
        var days: [Int] = []
        var day = start.dayIndex
        let last = finish.dayIndex
        while day <= last && days.count < 3660 {
            let low = max(start, WallTime(day: day))
            let high = min(finish, WallTime(day: day + 1))
            if high > low && clock.workingMinutes(from: low, to: high) > 0 { days.append(day) }
            day += 1
        }
        return days
    }
}
