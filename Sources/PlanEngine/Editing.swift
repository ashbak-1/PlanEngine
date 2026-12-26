// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// Edits (SPEC 7). Each one reschedules the plan when it is done.
extension Project {
    public mutating func reschedule() {
        Scheduler.schedule(&self)
    }

    public var nextTaskUID: Int { (tasks.map(\.uid).max() ?? 0) + 1 }
    public var nextResourceUID: Int { (resources.map(\.uid).max() ?? 0) + 1 }
    public var nextAssignmentUID: Int { (assignments.map(\.uid).max() ?? 0) + 1 }
    public var nextCalendarUID: Int { (calendars.map(\.uid).max() ?? 0) + 1 }

    // MARK: Tasks

    /// Adds a task after the row `after` (and its subtasks), at that row's level,
    /// or at the end. Returns the new task's UID.
    @discardableResult
    public mutating func addTask(name: String = "New Task", after uid: Int? = nil, duration: PlanDuration? = nil) -> Int {
        let newUID = nextTaskUID
        var position = tasks.count
        var level = 1
        if let uid, let index = taskIndex(uid: uid) {
            position = subtreeEnd(of: index)
            level = tasks[index].outlineLevel
        }
        let length = duration ?? PlanDuration(minutes: minutesPerDay, unit: .days, isEstimated: true)
        var task = PlanTask(uid: newUID, name: name, outlineLevel: level, duration: length, start: startDate)
        task.isMilestone = length.minutes == 0
        if !scheduleFromStart { task.constraint = Constraint(.asLateAsPossible) }
        tasks.insert(task, at: position)
        reschedule()
        return newUID
    }

    /// Deletes the tasks with these UIDs, their subtasks, their links and their assignments.
    public mutating func deleteTasks(_ uids: Set<Int>) {
        var doomed = Set<Int>()
        for uid in uids {
            guard let index = taskIndex(uid: uid) else { continue }
            for row in index..<subtreeEnd(of: index) { doomed.insert(tasks[row].uid) }
        }
        guard !doomed.isEmpty else { return }
        tasks.removeAll { doomed.contains($0.uid) }
        for index in tasks.indices {
            tasks[index].predecessors.removeAll { doomed.contains($0.predecessorUID) }
        }
        assignments.removeAll { doomed.contains($0.taskUID) }
        reschedule()
    }

    /// Changes any entered field of a task, then reschedules.
    public mutating func updateTask(_ uid: Int, _ change: (inout PlanTask) -> Void) {
        guard let index = taskIndex(uid: uid) else { return }
        change(&tasks[index])
        reschedule()
    }

    public mutating func renameTask(_ uid: Int, to name: String) {
        updateTask(uid) { $0.name = name }
    }

    /// Whether the task can move one level down (there is a row above at its level or deeper).
    public func canIndent(_ uid: Int) -> Bool {
        guard let index = taskIndex(uid: uid), index > 0 else { return false }
        return tasks[index - 1].outlineLevel >= tasks[index].outlineLevel
    }

    public func canOutdent(_ uid: Int) -> Bool {
        guard let index = taskIndex(uid: uid) else { return false }
        return tasks[index].outlineLevel > 1
    }

    /// Moves the task and its subtasks one level down, under the row above.
    public mutating func indent(_ uid: Int) {
        guard canIndent(uid), let index = taskIndex(uid: uid) else { return }
        let end = subtreeEnd(of: index)
        for row in index..<end { tasks[row].outlineLevel += 1 }
        let newParent = parentIndices()[index]
        if let parentIndex = newParent {
            let parentUID = tasks[parentIndex].uid
            // A summary has no links to its own subtasks.
            tasks[index].predecessors.removeAll { $0.predecessorUID == parentUID }
            tasks[parentIndex].predecessors.removeAll { $0.predecessorUID == uid }
            assignments.removeAll { $0.taskUID == parentUID }
            keepGivenDates(ofNewSummary: parentIndex)
        }
        reschedule()
    }

    /// Moves the task and its subtasks one level up.
    public mutating func outdent(_ uid: Int) {
        guard canOutdent(uid), let index = taskIndex(uid: uid) else { return }
        let end = subtreeEnd(of: index), oldParent = parentIndices()[index]
        for row in index..<end { tasks[row].outlineLevel -= 1 }
        // The rows that were level with it are its subtasks now.
        if subtreeEnd(of: index) > index + 1 { keepGivenDates(ofNewSummary: index) }
        if let oldParent, tasks[oldParent].isManual, subtreeEnd(of: oldParent) == oldParent + 1,
           let start = tasks[oldParent].manualStart, let finish = tasks[oldParent].manualFinish {
            // No summary any more, it lasts from the start to the finish it was given, not as long as its subtasks did.
            tasks[oldParent].duration.minutes = ClockFactory(project: self).base(tasks[oldParent]).workingMinutes(from: start, to: finish)
            tasks[oldParent].manualFinish = finish
        }
        reschedule()
    }

    /// A manually scheduled task keeps its dates when it gets its first subtask (SPEC 6.9).
    private mutating func keepGivenDates(ofNewSummary index: Int) {
        guard tasks[index].isManual, !tasks[index].isSummary, tasks[index].manualFinish == nil else { return }
        tasks[index].manualFinish = tasks[index].finish
    }

    /// Sets a task's duration and keeps its assignments in step (SPEC 5.5). To change several tasks and
    /// schedule once, pass `reschedules: false` and reschedule afterwards.
    public mutating func setDuration(_ uid: Int, _ duration: PlanDuration, reschedules: Bool = true) {
        if changeDuration(uid, duration), reschedules { reschedule() }
    }

    /// Returns false when there is nothing to change.
    private mutating func changeDuration(_ uid: Int, _ duration: PlanDuration) -> Bool {
        guard let index = taskIndex(uid: uid) else { return false }
        if tasks[index].isSummary {
            // A manually scheduled summary's is the time between the dates it was given (PM-02, PM-05, PM-10
            // to PM-12); any other's comes from its subtasks.
            guard tasks[index].isManual, let start = tasks[index].manualStart else { return false }
            let clocks = ClockFactory(project: self)
            tasks[index].manualFinish = (duration.isElapsed ? clocks.elapsed : clocks.base(tasks[index])).addWorking(start, max(0, duration.minutes))
            return true
        }
        var length = duration
        length.minutes = max(0, length.minutes)
        let previous = tasks[index].duration.minutes
        let wasZero = previous == 0
        if length.minutes == previous {
            // Nothing to spread over the assignments (R-014: 12 days, as it already was).
            tasks[index].duration = length
            return true
        }
        let before = tasks[index]
        tasks[index].duration = length
        if before.actualStart != nil, !before.isFinished, before.percentComplete > 0, length.minutes > 0 {
            // What is done stays done: 28 hours are 39% of 72 (PP-20, PP-21).
            let done = before.actualDuration ?? Int(rounding: Double(previous) * Double(before.percentComplete) / 100)
            if done < length.minutes {
                tasks[index].percentComplete = Int(rounding: 100 * Double(done) / Double(length.minutes))
                tasks[index].actualDuration = done
            }
        }
        if length.minutes == 0 {
            tasks[index].isMilestone = true
        } else if wasZero {
            tasks[index].isMilestone = false
        }
        // What each person can do in the new duration, when they differ or the task has its own dates.
        let clocks = ClockFactory(project: self)
        let own = assignments.filter { $0.taskUID == uid }
        var fitted = length.minutes > 0 && !length.isElapsed ? clocks.fit(tasks[index], assignments: own) : nil
        if tasks[index].isManual, let fitted { tasks[index].manualFinish = fitted.finish }
        // Someone who is done while the task still goes on is not given more to do by a longer one: it goes on
        // with the others from where it finished (PP-19, H-070 Task 7, H-020 Task 45, a fixed-duration one).
        let people = own.filter { clocks.isScheduled($0, of: before) }
        let done = before.isManual || length.isElapsed || length.minutes <= previous ? [] : Set(people.filter { person in
            person.isFlat && person.finish > person.start && person.finish < before.finish
                && clocks.clock(for: person, of: before).workingMinutes(from: person.finish, to: before.finish) > 0
        }.map(\.uid))
        if !done.isEmpty && done.count < people.count && tasks[index].type != .fixedDuration {
            let others = people.filter { !done.contains($0.uid) }.map { (uid: $0.uid, clock: clocks.clock(for: $0, of: before)) }
            let finish = ClockFactory.finish(of: others.map(\.clock), from: before.finish, minutes: length.minutes - previous)
            var time: [Int: Int] = [:]
            for (uid, clock) in others { time[uid] = clock.workingMinutes(from: before.start, to: finish) }
            fitted = (finish, time)
        }
        if length.minutes > 0 && length.minutes < previous && fitted != nil && !before.isManual {
            // In a shorter one too, nobody counts after they are done (H-550 Task 20).
            let spans = people.filter { $0.finish > $0.start }.map { (clock: clocks.clock(for: $0, of: before), from: $0.start, to: $0.finish) }
            if spans.count == people.count, let finish = ClockFactory.finish(of: spans, minutes: length.minutes) {
                var time: [Int: Int] = [:]
                for (person, span) in zip(people, spans) { time[person.uid] = finish > span.from ? span.clock.workingMinutes(from: span.from, to: min(span.to, finish)) : 0 }
                fitted = (finish, time)
            }
        }
        for row in assignments.indices where assignments[row].taskUID == uid {
            // A material's units and a cost resource's amount do not follow the duration
            // (SPEC 5.6).
            guard resource(uid: assignments[row].resourceUID)?.type == .work, !done.contains(assignments[row].uid) else { continue }
            if tasks[index].type == .fixedWork {
                guard length.minutes > 0 else { continue }
                // The same work at the same units, over the longer or shorter time: the load on the person is
                // what changes (H-015 Task 1, H-016 Task 6; PP-18, H-032 Task 17, H-045 Task 24).
                let clock = clocks.isScheduled(assignments[row], of: tasks[index])
                    ? clocks.clock(for: assignments[row], of: tasks[index]) : clocks.base(tasks[index])
                let start = clock.nextWorkingStart(tasks[index].start)
                let finish = clock.previousWorkingEnd(fitted?.finish ?? clock.addWorking(start, SchedulingRun.span(tasks[index])))
                if length.minutes < previous && assignments[row].finish > assignments[row].start && assignments[row].finish <= finish { continue }
                assignments[row].start = start
                assignments[row].finish = max(start, finish)
            } else if previous == 0 || assignments[row].work > 0
                || clocks.clock(for: assignments[row], of: before).workingMinutes(from: before.start, to: before.finish) == 0 {
                // Someone with no work on it isn't given any by another duration (H-299 Task 10, H-628 Task 31, H-1049 Task 17),
                // unless they were away for all of it (DF-19).
                let work = Int(rounding: assignments[row].units * Double(fitted?.time[assignments[row].uid] ?? length.minutes))
                // A shorter one takes work away, it never adds any.
                assignments[row].work = length.minutes < previous ? min(assignments[row].work, work) : work
                forgetDates(ofAssignment: row)
            }
        }
        return true
    }

    /// Sets % complete and the actual dates that go with it (SPEC 6.5).
    /// Returns false, changing nothing, for a summary or an inactive task: Microsoft
    /// Project refuses progress on an inactive task (SPEC 6.12).
    @discardableResult
    public mutating func setPercentComplete(_ uid: Int, _ percent: Int) -> Bool { !setPercentComplete([uid: percent]).isEmpty }

    /// The same for several tasks, by their UIDs, rescheduling once. Returns the UIDs of those that took it.
    @discardableResult
    public mutating func setPercentComplete(_ percents: [Int: Int]) -> Set<Int> {
        var taken: Set<Int> = [], started: [Int] = []
        let clocks = ClockFactory(project: self)
        let people = Dictionary(grouping: assignments.filter { percents[$0.taskUID] != nil }, by: \.taskUID)
        for index in tasks.indices where !tasks[index].isSummary && tasks[index].isActive {
            guard let percent = percents[tasks[index].uid] else { continue }
            let isStart = tasks[index].percentComplete == 0 && tasks[index].actualStart == nil
            var value = min(100, max(0, percent))
            switch Self.workDone(on: tasks[index], by: people[tasks[index].uid] ?? [], percent: value, clocks: clocks) {
            case .all: value = 100
            case .none: value = 0
            case .some: break
            }
            tasks[index].percentComplete = value
            if value == 0 {
                tasks[index].actualStart = nil
                tasks[index].actualFinish = nil
            } else {
                if tasks[index].actualStart == nil { tasks[index].actualStart = tasks[index].start }
                if value == 100 {
                    if tasks[index].actualFinish == nil { tasks[index].actualFinish = tasks[index].finish }
                } else {
                    tasks[index].actualFinish = nil
                }
            }
            taken.insert(tasks[index].uid)
            if isStart && (1..<100).contains(value) { started.append(tasks[index].uid) }
        }
        guard !taken.isEmpty else { return [] }
        if started.count == 1 { Scheduler.schedule(&self, justStarted: started[0]) } else { reschedule() }
        return taken
    }

    private enum WorkDone { case none, some, all }

    /// How much of its people's work this percentage of a fixed-duration task reaches. Past the last of it the task is
    /// finished (DF-16, H-095 Task 14). Before the first of it, or when nobody has any time for it, nothing is done
    /// and it stays at 0% (H-196 Task 15, H-216 Task 4; H-059 Task 19, H-294 Task 11).
    private static func workDone(on task: PlanTask, by people: [Assignment], percent: Int, clocks: ClockFactory) -> WorkDone {
        guard task.type == .fixedDuration, !task.isManual, (1..<100).contains(percent), task.finish > task.start else { return .some }
        var first: WallTime?, last: WallTime?, hasPeople = false
        for assignment in people where assignment.units > 0 {
            guard clocks.resource(assignment.resourceUID)?.type == .work else { continue }
            hasPeople = true
            guard assignment.work > 0 else { continue }
            first = min(first ?? assignment.start, assignment.start)
            last = max(last ?? assignment.finish, assignment.finish)
        }
        guard hasPeople else { return .some }
        guard let first, let last else { return .none }
        let done = Int(rounding: Double(task.duration.minutes) * Double(percent) / 100)
        let reached = (task.duration.isElapsed ? clocks.elapsed : clocks.base(task)).addWorking(task.start, done)
        if last > task.start, last < task.finish, reached >= last { return .all }
        return first > task.start && reached <= first ? .none : .some
    }

    // MARK: Links

    /// Adds a link. Refuses a link to itself, a duplicate, a link between a
    /// summary and its own subtask, or one that would close a loop.
    @discardableResult
    public mutating func addLink(from predecessor: Int, to successor: Int, type: LinkType = .finishToStart,
                                 lag: PlanDuration = .zero) -> Bool {
        guard predecessor != successor,
              let succIndex = taskIndex(uid: successor), taskIndex(uid: predecessor) != nil,
              !tasks[succIndex].predecessors.contains(where: { $0.predecessorUID == predecessor }),
              !isAncestor(predecessor, of: successor), !isAncestor(successor, of: predecessor),
              !reaches(from: successor, to: predecessor)
        else { return false }
        tasks[succIndex].predecessors.append(Dependency(predecessorUID: predecessor, type: type, lag: lag))
        reschedule()
        return true
    }

    public mutating func removeLink(from predecessor: Int, to successor: Int) {
        guard let index = taskIndex(uid: successor) else { return }
        tasks[index].predecessors.removeAll { $0.predecessorUID == predecessor }
        reschedule()
    }

    /// Changes a link's type and lag.
    public mutating func updateLink(from predecessor: Int, to successor: Int, type: LinkType, lag: PlanDuration) {
        guard let index = taskIndex(uid: successor),
              let linkIndex = tasks[index].predecessors.firstIndex(where: { $0.predecessorUID == predecessor })
        else { return }
        tasks[index].predecessors[linkIndex].type = type
        tasks[index].predecessors[linkIndex].lag = lag
        tasks[index].predecessors[linkIndex].percentLag = nil
        reschedule()
    }

    /// Links each task to the next in the order given, finish-to-start.
    public mutating func linkInSequence(_ uids: [Int]) {
        guard uids.count > 1 else { return }
        var changed = false
        for pair in zip(uids, uids.dropFirst()) {
            guard pair.0 != pair.1,
                  let succIndex = taskIndex(uid: pair.1), taskIndex(uid: pair.0) != nil,
                  !tasks[succIndex].predecessors.contains(where: { $0.predecessorUID == pair.0 }),
                  !isAncestor(pair.0, of: pair.1), !isAncestor(pair.1, of: pair.0),
                  !reaches(from: pair.1, to: pair.0)
            else { continue }
            tasks[succIndex].predecessors.append(Dependency(predecessorUID: pair.0))
            changed = true
        }
        if changed { reschedule() }
    }

    /// Whether `target`'s dates depend on `start`'s through links and summaries,
    /// so a link from `target` to `start` would be circular.
    ///
    /// A task drives its link successors and, by roll-up, its summaries; a summary
    /// reached through a link drives its subtasks. A summary reached only by roll-up
    /// does not drive its other subtasks: a link from Build to Test, both somewhere
    /// under P-002-a, is not circular, and Project accepts it (P-002, P-003).
    func reaches(from start: Int, to target: Int) -> Bool {
        var successorsOf: [Int: [Int]] = [:]
        for task in tasks {
            for link in task.predecessors { successorsOf[link.predecessorUID, default: []].append(task.uid) }
        }
        let parents = parentIndices()
        struct Step: Hashable { var uid: Int; var rolledUp: Bool }
        var seen = Set<Step>()
        var stack = [Step(uid: start, rolledUp: false)]
        while let step = stack.popLast() {
            if step.uid == target { return true }
            guard seen.insert(step).inserted else { continue }
            stack.append(contentsOf: (successorsOf[step.uid] ?? []).map { Step(uid: $0, rolledUp: false) })
            guard let index = taskIndex(uid: step.uid) else { continue }
            if !step.rolledUp {
                for row in (index + 1)..<subtreeEnd(of: index) { stack.append(Step(uid: tasks[row].uid, rolledUp: false)) }
            }
            if let parentIndex = parents[index] { stack.append(Step(uid: tasks[parentIndex].uid, rolledUp: true)) }
        }
        return false
    }

    // MARK: Manual scheduling (SPEC 6.9)

    /// Switches a task between manual and automatic scheduling. A task switched
    /// to manual keeps its current start, a summary its finish too, whatever its subtasks do then (PM-06).
    public mutating func setManual(_ uid: Int, _ isManual: Bool) {
        guard let index = taskIndex(uid: uid) else { return }
        tasks[index].isManual = isManual
        tasks[index].manualStart = isManual ? tasks[index].start : nil
        tasks[index].manualFinish = isManual && tasks[index].isSummary ? tasks[index].finish : nil
        reschedule()
    }

    /// Moves a manually scheduled task.
    public mutating func setManualStart(_ uid: Int, _ start: WallTime) {
        guard let index = taskIndex(uid: uid), tasks[index].isManual else { return }
        tasks[index].manualStart = start
        tasks[index].manualFinish = nil
        reschedule()
    }

    /// Switches between scheduling from the start date and from the finish date (SPEC 6.11).
    public mutating func setScheduleFromStart(_ fromStart: Bool) {
        guard fromStart != scheduleFromStart else { return }
        scheduleFromStart = fromStart
        reschedule()
    }

    /// The fixed finish of a plan scheduled from its finish date.
    public mutating func setFinishDate(_ date: WallTime) {
        finishDate = date
        reschedule()
    }

    // MARK: Baselines

    /// Copies each task's current start, finish, duration and work into baseline `number` (0 to 10).
    public mutating func setBaseline(_ number: Int = 0) {
        guard (0...10).contains(number) else { return }
        for index in tasks.indices {
            let task = tasks[index]
            tasks[index].baselines[number] = Baseline(start: task.start, finish: task.finish,
                                                      duration: task.duration, work: task.work, cost: task.cost)
        }
        for index in assignments.indices {
            let assignment = assignments[index]
            assignments[index].baselines[number] = Baseline(start: assignment.start, finish: assignment.finish,
                                                            work: assignment.work, cost: assignment.cost)
        }
        reschedule()
    }

    // MARK: Earned value (SPEC 5.9)

    /// Sets the date earned value is measured at; nil to use the current date.
    public mutating func setStatusDate(_ date: WallTime?) {
        statusDate = date
        reschedule()
    }

    public mutating func setEarnedValueBaseline(_ number: Int) {
        guard (0...10).contains(number) else { return }
        earnedValueBaseline = number
        reschedule()
    }

    public mutating func setPhysicalPercentComplete(_ uid: Int, _ percent: Int) {
        guard let index = taskIndex(uid: uid), !tasks[index].isSummary else { return }
        tasks[index].physicalPercentComplete = min(100, max(0, percent))
        reschedule()
    }

    public mutating func setEarnedValueMethod(_ uid: Int, _ method: EarnedValueMethod) {
        guard let index = taskIndex(uid: uid) else { return }
        tasks[index].earnedValueMethod = method
        reschedule()
    }

    /// Makes the link's lag a percentage of the predecessor's duration (SPEC 5.4).
    public mutating func setPercentLag(from predecessor: Int, to successor: Int, percent: Double) {
        guard let index = taskIndex(uid: successor),
              let row = tasks[index].predecessors.firstIndex(where: { $0.predecessorUID == predecessor }) else { return }
        // Project writes the percentage itself: 50% is LinkLag 50, format 19 (run 2).
        tasks[index].predecessors[row].percentLag = PercentLag(linkLag: Int(rounding: percent), format: 19)
        tasks[index].predecessors[row].lag = .zero
        reschedule()
    }

    public mutating func clearBaseline(_ number: Int) {
        for index in tasks.indices { tasks[index].baselines[number] = nil }
        for index in assignments.indices { assignments[index].baselines[number] = nil }
        reschedule()
    }

    // MARK: Resources and assignments

    @discardableResult
    public mutating func addResource(name: String, type: ResourceType = .work) -> Int {
        let uid = nextResourceUID
        resources.append(Resource(uid: uid, name: name, type: type))
        return uid
    }

    public mutating func updateResource(_ resource: Resource) {
        guard let index = resources.firstIndex(where: { $0.uid == resource.uid }) else { return }
        resources[index] = resource
        reschedule()
    }

    public mutating func removeResource(_ uid: Int) {
        resources.removeAll { $0.uid == uid }
        assignments.removeAll { $0.resourceUID == uid }
        reschedule()
    }

    /// Assigns a resource to a non-summary task. Work = units x duration for a
    /// work resource. Returns the assignment UID, or nil if refused.
    @discardableResult
    public mutating func assign(resource resourceUID: Int, to taskUID: Int, units: Double = 1) -> Int? {
        guard let task = self.task(uid: taskUID), !task.isSummary,
              let resource = self.resource(uid: resourceUID),
              !assignments.contains(where: { $0.taskUID == taskUID && $0.resourceUID == resourceUID })
        else { return nil }
        let uid = nextAssignmentUID
        // A material's quantity is filled in when the plan is scheduled.
        let work = resource.type == .work ? Int(rounding: units * Double(task.duration.minutes)) : 0
        let shared = resource.type == .work && sharesWork(task) && workAssignments(of: taskUID).contains { assignments[$0].work > 0 }
        assignments.append(Assignment(uid: uid, taskUID: taskUID, resourceUID: resourceUID, units: units, work: work))
        if shared {
            // Effort-driven (SPEC 5.5): the task's work stays the same and is shared out.
            let existing = workAssignments(of: taskUID).filter { assignments[$0].uid != uid }
            shareWork(of: taskUID, total: existing.reduce(0) { $0 + assignments[$1].work })
        }
        reschedule()
        return uid
    }

    /// Microsoft Project's effort-driven rule applies: the task is marked effort-driven,
    /// or is fixed work, which Project always treats as effort-driven (run 2).
    func sharesWork(_ task: PlanTask) -> Bool {
        (task.isEffortDriven || task.type == .fixedWork) && !task.duration.isElapsed && !task.isSummary
    }

    func workAssignments(of taskUID: Int) -> [Int] {
        assignments.indices.filter {
            assignments[$0].taskUID == taskUID && resource(uid: assignments[$0].resourceUID)?.type == .work
        }
    }

    /// Shares `total` minutes of work among the task's work assignments in proportion
    /// to their units (SPEC 5.5). A fixed-duration task keeps its duration and its
    /// assignments' units fall to fit; otherwise the units stay and the duration
    /// becomes the work at the combined units.
    mutating func shareWork(of taskUID: Int, total: Int) {
        guard let index = taskIndex(uid: taskUID) else { return }
        let rows = workAssignments(of: taskUID)
        let units = rows.reduce(0.0) { $0 + assignments[$1].units }
        guard !rows.isEmpty, units > 0, total > 0 else { return }
        var given = 0
        for (n, row) in rows.enumerated() {
            // The last one takes what rounding leaves, so the total stays exact.
            let share = n == rows.count - 1 ? total - given
                : Int(rounding: Double(total) * assignments[row].units / units)
            assignments[row].work = share
            forgetDates(ofAssignment: row)
            given += share
        }
        if tasks[index].type == .fixedDuration {
            let length = tasks[index].duration.minutes
            guard length > 0 else { return }
            for row in rows {
                assignments[row].units = Double(assignments[row].work) / Double(length)
            }
        } else {
            tasks[index].duration.minutes = Int(rounding: Double(total) / units)
            tasks[index].isMilestone = false
        }
    }

    /// Has the scheduler work out again what a person can do in a fixed-duration task (SPEC 6.13), or how
    /// long the work of a fixed-work one takes them.
    private mutating func forgetDates(ofAssignment row: Int) {
        guard let task = task(uid: assignments[row].taskUID), task.type != .fixedUnits else { return }
        // Without work and with dates, a person would count as having nothing to do (SPEC 6.13).
        if assignments[row].work == 0 { assignments[row].start = WallTime(minutes: 0) }
        assignments[row].finish = assignments[row].start
    }

    /// Overtime on an assignment (SPEC 5.10): part of its work, done outside the
    /// calendar, so its task gets shorter unless it is fixed-duration (O family).
    public mutating func setOvertimeWork(_ assignmentUID: Int, minutes: Int) {
        guard let index = assignments.firstIndex(where: { $0.uid == assignmentUID }) else { return }
        assignments[index].overtimeWork = min(max(0, minutes), assignments[index].work)
        reschedule()
    }

    /// How an assignment's work is spread (SPEC 6.14); the task stretches so the
    /// contour's peak is the assignment's units.
    public mutating func setWorkContour(_ assignmentUID: Int, _ contour: WorkContour) {
        guard let index = assignments.firstIndex(where: { $0.uid == assignmentUID }) else { return }
        assignments[index].contour = contour
        assignments[index].customShape = nil
        reschedule()
    }

    /// The cost rate table an assignment is charged at, 0 (A) to 4 (E) (SPEC 5.10).
    public mutating func setCostRateTable(_ assignmentUID: Int, _ table: Int) {
        guard let index = assignments.firstIndex(where: { $0.uid == assignmentUID }) else { return }
        assignments[index].costRateTable = min(4, max(0, table))
        reschedule()
    }

    /// Stops a task's work from `from` to `to`, as Project's Split Task does
    /// (SPEC 6.15): the task keeps its duration and finishes later by the stop.
    public mutating func splitTask(_ uid: Int, from: WallTime, to: WallTime) {
        guard let index = taskIndex(uid: uid), to > from, !tasks[index].isSummary else { return }
        let task = tasks[index]
        let people = ClockFactory(project: self).splitClocks(task, assignments.filter { $0.taskUID == uid })
        let clockOffset = ClockFactory.minutes(from: task.start, to: from, on: people)
        let length = ClockFactory.minutes(from: from, to: to, on: people)
        guard clockOffset > 0, length > 0 else { return }
        // Stops already in the task before this one are not work done.
        var offset = clockOffset
        var shift = 0
        for split in task.splits.sorted(by: { $0.offset < $1.offset }) {
            if split.offset + shift < clockOffset { offset -= split.length }
            shift += split.length
        }
        guard offset > 0, offset < task.duration.minutes else { return }
        setSplits([uid: task.splits + [TaskSplit(offset: offset, length: length)]])
    }

    /// Joins a split task up again.
    public mutating func removeSplits(_ uid: Int) { setSplits([uid: []]) }

    /// Gives tasks these stops in place of the ones they have, by the tasks' UIDs, and reschedules.
    /// - Parameter reschedules: Off when the dates are worked out later, with other changes.
    public mutating func setSplits(_ splits: [Int: [TaskSplit]], reschedules: Bool = true) {
        let clocks = ClockFactory(project: self), rows = Dictionary(grouping: assignments.indices) { assignments[$0].taskUID }
        for index in tasks.indices where !tasks[index].isSummary {
            guard let new = splits[tasks[index].uid] else { continue }
            setStops(of: index, to: new, rows: rows[tasks[index].uid] ?? [], clocks: clocks)
        }
        if reschedules { reschedule() }
    }

    /// The amount of a cost resource's assignment (SPEC 5.6).
    public mutating func setCostAmount(_ assignmentUID: Int, _ amount: Double) {
        guard let index = assignments.firstIndex(where: { $0.uid == assignmentUID }) else { return }
        assignments[index].costAmount = max(0, amount)
        reschedule()
    }

    /// Adds days off (or other changed time) to a resource's own calendar,
    /// creating it from the project calendar if the resource has none.
    public mutating func addResourceException(_ resourceUID: Int, _ exception: CalendarException) {
        guard let index = resources.firstIndex(where: { $0.uid == resourceUID }) else { return }
        let calendarIndex: Int
        if let uid = resources[index].calendarUID,
           let existing = calendars.firstIndex(where: { $0.uid == uid }), !calendars[existing].isBaseCalendar {
            calendarIndex = existing
        } else {
            let uid = nextCalendarUID
            calendars.append(ProjectCalendar(uid: uid, name: resources[index].name,
                                             baseCalendarUID: resources[index].calendarUID ?? calendarUID))
            resources[index].calendarUID = uid
            calendarIndex = calendars.count - 1
        }
        calendars[calendarIndex].exceptions.append(exception)
        reschedule()
    }

    /// The days off and other exceptions on a resource's own calendar.
    public func resourceExceptions(_ resourceUID: Int) -> [CalendarException] {
        guard let uid = resource(uid: resourceUID)?.calendarUID, let own = self.calendar(uid: uid),
              !own.isBaseCalendar else { return [] }
        return own.exceptions
    }

    public mutating func removeResourceException(_ resourceUID: Int, at position: Int) {
        guard let uid = resource(uid: resourceUID)?.calendarUID,
              let index = calendars.firstIndex(where: { $0.uid == uid }), !calendars[index].isBaseCalendar,
              calendars[index].exceptions.indices.contains(position) else { return }
        calendars[index].exceptions.remove(at: position)
        reschedule()
    }

    public mutating func unassign(_ assignmentUID: Int) {
        guard let removed = assignments.first(where: { $0.uid == assignmentUID }) else { return }
        let task = self.task(uid: removed.taskUID)
        let isWork = resource(uid: removed.resourceUID)?.type == .work
        let total = workAssignments(of: removed.taskUID).reduce(0) { $0 + assignments[$1].work }
        assignments.removeAll { $0.uid == assignmentUID }
        if isWork, let task, sharesWork(task), !workAssignments(of: removed.taskUID).isEmpty {
            // Effort-driven (SPEC 5.5): the others take on the removed assignment's work.
            shareWork(of: removed.taskUID, total: total)
        }
        reschedule()
    }

    /// Changes an assignment's units; a work resource's work follows the task's duration, a material's its units.
    public mutating func setUnits(_ assignmentUID: Int, _ units: Double) {
        guard let index = assignments.firstIndex(where: { $0.uid == assignmentUID }) else { return }
        let value = max(0, units), before = assignments[index].units
        assignments[index].units = value
        if let task = self.task(uid: assignments[index].taskUID) {
            switch resource(uid: assignments[index].resourceUID)?.type {
            case .work:
                assignments[index].work = Int(rounding: value * Double(task.duration.minutes))
                forgetDates(ofAssignment: index)
            case .material:
                assignments[index].work = before > 0 ? Int(rounding: Double(assignments[index].work) * value / before) : 0
            default: break
            }
        }
        reschedule()
    }

    // MARK: Calendars and settings

    public mutating func updateCalendar(_ calendar: ProjectCalendar) {
        if let index = calendars.firstIndex(where: { $0.uid == calendar.uid }) {
            calendars[index] = calendar
        } else {
            calendars.append(calendar)
        }
        reschedule()
    }

    public mutating func setStartDate(_ date: WallTime) {
        startDate = date
        reschedule()
    }
}

extension Project {
    /// An empty plan on the Standard calendar, starting the Monday after `today` at 08:00 (SPEC 10).
    public static func blank(today: WallTime, name: String = "New Plan") -> Project {
        let weekday = today.weekday.rawValue
        let daysToMonday = ((Weekday.monday.rawValue - weekday) + 7) % 7
        let monday = today.startOfDay.adding(days: daysToMonday == 0 ? 7 : daysToMonday)
        var project = Project(name: name, startDate: monday.adding(minutes: 8 * 60))
        project.reschedule()
        return project
    }
}
