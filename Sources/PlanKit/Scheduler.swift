// PlanKit: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// Critical-path scheduling (SPEC 6).
public enum Scheduler {
    /// Recalculates every task's dates, slack and critical flag, the summaries,
    /// the assignments' dates and the project finish.
    public static func schedule(_ project: inout Project) {
        project.normalizeOutline()
        guard project.scheduleFromStart else {
            project.scheduleWarnings = [PlanWarning("This plan is scheduled from its finish date, which this version does not support. It is shown read-only with the dates it was saved with.")]
            return
        }
        var run = SchedulingRun(project: project)
        run.run()
        run.apply(to: &project)
    }
}

/// One scheduling pass over a plan. Leaf tasks are one node each; a summary is
/// a gate node (what its links and constraints impose on its children) and a
/// roll-up node (its children's span) (SPEC 6.2).
struct SchedulingRun {
    let project: Project
    let count: Int
    let parent: [Int?]
    let children: [[Int]]
    let isSummary: [Bool]
    /// Valid links: (predecessor index, successor index, link).
    var links: [(pred: Int, succ: Int, link: Dependency)] = []
    var incoming: [[Int]]
    var outgoing: [[Int]]
    var ignoredLinks = Set<Int>()
    var order: [Int] = []
    var warnings: [PlanWarning] = []

    let projectTime: WorkingTime
    let elapsedTime = WorkingTime.elapsed()
    var taskTime: [WorkingTime]

    // Forward pass
    var earlyStart: [WallTime]
    var earlyFinish: [WallTime]
    var gateStart: [WallTime?]
    var gateFinish: [WallTime?]
    // Backward pass
    var lateStart: [WallTime]
    var lateFinish: [WallTime]
    var rollupStartCeiling: [WallTime?]
    var rollupFinishCeiling: [WallTime]
    var projectFinish: WallTime
    /// ALAP tasks pinned at their late start for the second round.
    var pinnedStart: [WallTime?]

    init(project: Project) {
        self.project = project
        let count = project.tasks.count
        self.count = count
        let parent = project.parentIndices()
        self.parent = parent
        var children = Array(repeating: [Int](), count: count)
        for index in 0..<count {
            if let p = parent[index] { children[p].append(index) }
        }
        self.children = children
        self.isSummary = children.map { !$0.isEmpty }

        projectTime = WorkingTime(calendarUID: project.calendarUID, calendars: project.calendars)
        var byCalendar: [Int: WorkingTime] = [:]
        var taskTime: [WorkingTime] = []
        for task in project.tasks {
            if let uid = task.calendarUID, project.calendar(uid: uid) != nil {
                if byCalendar[uid] == nil {
                    byCalendar[uid] = WorkingTime(calendarUID: uid, calendars: project.calendars)
                }
                taskTime.append(byCalendar[uid]!)
            } else {
                taskTime.append(projectTime)
            }
        }
        self.taskTime = taskTime

        let start = project.startDate
        earlyStart = Array(repeating: start, count: count)
        earlyFinish = Array(repeating: start, count: count)
        gateStart = Array(repeating: nil, count: count)
        gateFinish = Array(repeating: nil, count: count)
        lateStart = Array(repeating: start, count: count)
        lateFinish = Array(repeating: start, count: count)
        rollupStartCeiling = Array(repeating: nil, count: count)
        rollupFinishCeiling = Array(repeating: start, count: count)
        projectFinish = start
        pinnedStart = Array(repeating: nil, count: count)
        incoming = Array(repeating: [], count: count)
        outgoing = Array(repeating: [], count: count)

        var indexByUID: [Int: Int] = [:]
        for (index, task) in project.tasks.enumerated() { indexByUID[task.uid] = index }
        for (succ, task) in project.tasks.enumerated() {
            for link in task.predecessors {
                guard let pred = indexByUID[link.predecessorUID], pred != succ else {
                    warnings.append(PlanWarning("A link into “\(task.name)” points at a task that is not in the plan or at the task itself; it is ignored."))
                    continue
                }
                let linkIndex = links.count
                links.append((pred, succ, link))
                incoming[succ].append(linkIndex)
                outgoing[pred].append(linkIndex)
            }
        }
    }

    // MARK: Graph

    /// Node ids: `i` is task i's leaf node or gate; `count + i` is summary i's roll-up.
    private func inNode(_ task: Int) -> Int { task }
    private func outNode(_ task: Int) -> Int { isSummary[task] ? count + task : task }

    /// Topological order of the nodes. Links inside a cycle are ignored (SPEC 6.2).
    mutating func buildOrder() {
        for _ in 0..<8 {
            let nodeCount = count * 2
            var edges = Array(repeating: [Int](), count: nodeCount)
            var indegree = Array(repeating: 0, count: nodeCount)
            var active = Array(repeating: false, count: nodeCount)
            for task in 0..<count {
                active[task] = true
                if isSummary[task] { active[count + task] = true }
            }
            func addEdge(_ from: Int, _ to: Int) {
                edges[from].append(to)
                indegree[to] += 1
            }
            for task in 0..<count {
                if let p = parent[task] {
                    addEdge(inNode(p), inNode(task))
                    addEdge(outNode(task), count + p)
                }
            }
            for (index, link) in links.enumerated() where !ignoredLinks.contains(index) {
                addEdge(outNode(link.pred), inNode(link.succ))
            }
            var queue: [Int] = []
            for node in 0..<nodeCount where active[node] && indegree[node] == 0 { queue.append(node) }
            var head = 0
            var result: [Int] = []
            while head < queue.count {
                let node = queue[head]
                head += 1
                result.append(node)
                for next in edges[node] {
                    indegree[next] -= 1
                    if indegree[next] == 0 { queue.append(next) }
                }
            }
            let activeCount = active.filter { $0 }.count
            if result.count == activeCount {
                order = result
                return
            }
            var stuck = Set<Int>()
            for node in 0..<nodeCount where active[node] && indegree[node] > 0 { stuck.insert(node % count) }
            var droppedAny = false
            for (index, link) in links.enumerated() where !ignoredLinks.contains(index) {
                if stuck.contains(link.pred) && stuck.contains(link.succ) {
                    ignoredLinks.insert(index)
                    droppedAny = true
                    let predName = project.tasks[link.pred].name
                    let succName = project.tasks[link.succ].name
                    warnings.append(PlanWarning("The link from “\(predName)” to “\(succName)” is part of a loop and is ignored when scheduling."))
                }
            }
            if !droppedAny { break }
        }
        // Still cyclic (should not happen): fall back to outline order.
        var fallback: [Int] = []
        for task in 0..<count {
            fallback.append(task)
        }
        for task in (0..<count).reversed() where isSummary[task] { fallback.append(count + task) }
        order = fallback
    }

    // MARK: Helpers

    func durationTime(_ task: Int) -> WorkingTime {
        project.tasks[task].duration.isElapsed ? elapsedTime : taskTime[task]
    }

    func lagTime(_ link: Dependency, successor: Int) -> WorkingTime {
        link.lag.isElapsed ? elapsedTime : taskTime[successor]
    }

    func lagMinutes(_ link: Dependency) -> Int {
        link.percentLag == nil ? link.lag.minutes : 0
    }

    func finish(of task: Int, from start: WallTime) -> WallTime {
        let minutes = project.tasks[task].duration.minutes
        return minutes <= 0 ? start : durationTime(task).addWorking(start, minutes)
    }

    func start(of task: Int, toFinishAt finish: WallTime) -> WallTime {
        let minutes = project.tasks[task].duration.minutes
        return minutes <= 0 ? finish : durationTime(task).addWorking(finish, -minutes)
    }

    func normalizedStart(of task: Int, _ t: WallTime) -> WallTime {
        project.tasks[task].duration.minutes > 0 ? durationTime(task).nextWorkingStart(t) : t
    }

    static func later(_ a: WallTime?, _ b: WallTime) -> WallTime {
        guard let a else { return b }
        return max(a, b)
    }

    static func earlier(_ a: WallTime?, _ b: WallTime) -> WallTime {
        guard let a else { return b }
        return min(a, b)
    }

    /// The early dates a successor sees for a task: a leaf's own, or a summary's roll-up.
    func predecessorDates(_ task: Int) -> (start: WallTime, finish: WallTime) {
        (earlyStart[task], earlyFinish[task])
    }

    // MARK: Forward pass (SPEC 6.3 to 6.5)

    mutating func forwardPass() {
        let honor = project.honorConstraints
        for node in order {
            if node >= count {
                let task = node - count
                let kids = children[task]
                guard let first = kids.first else { continue }
                var spanStart = earlyStart[first]
                var spanFinish = earlyFinish[first]
                for kid in kids.dropFirst() {
                    spanStart = min(spanStart, earlyStart[kid])
                    spanFinish = max(spanFinish, earlyFinish[kid])
                }
                earlyStart[task] = spanStart
                earlyFinish[task] = spanFinish
                continue
            }
            let task = node
            let item = project.tasks[task]
            var startFloor: WallTime? = isSummary[task] ? nil : project.startDate
            var finishFloor: WallTime? = nil
            var startCeiling: WallTime? = nil
            var finishCeiling: WallTime? = nil
            var fixedStart: WallTime? = nil
            var fixedFinish: WallTime? = nil

            if let p = parent[task] {
                if let floor = gateStart[p] { startFloor = SchedulingRun.later(startFloor, floor) }
                if let floor = gateFinish[p] { finishFloor = SchedulingRun.later(finishFloor, floor) }
            }
            for linkIndex in incoming[task] where !ignoredLinks.contains(linkIndex) {
                let entry = links[linkIndex]
                let pred = predecessorDates(entry.pred)
                let time = lagTime(entry.link, successor: task)
                let lag = lagMinutes(entry.link)
                switch entry.link.type {
                case .finishToStart: startFloor = SchedulingRun.later(startFloor, time.addWorking(pred.finish, lag))
                case .startToStart: startFloor = SchedulingRun.later(startFloor, time.addWorking(pred.start, lag))
                case .finishToFinish: finishFloor = SchedulingRun.later(finishFloor, time.addWorking(pred.finish, lag))
                case .startToFinish: finishFloor = SchedulingRun.later(finishFloor, time.addWorking(pred.start, lag))
                }
            }
            if let date = item.constraint.date {
                switch item.constraint.kind {
                case .asSoonAsPossible, .asLateAsPossible: break
                case .startNoEarlierThan: startFloor = SchedulingRun.later(startFloor, date)
                case .finishNoEarlierThan: finishFloor = SchedulingRun.later(finishFloor, date)
                case .mustStartOn:
                    if honor && !isSummary[task] { fixedStart = date } else { startFloor = SchedulingRun.later(startFloor, date) }
                case .mustFinishOn:
                    if honor && !isSummary[task] { fixedFinish = date } else { finishFloor = SchedulingRun.later(finishFloor, date) }
                case .startNoLaterThan:
                    if honor { startCeiling = date }
                case .finishNoLaterThan:
                    if honor { finishCeiling = date }
                }
            }
            if let pinned = pinnedStart[task] { startFloor = SchedulingRun.later(startFloor, pinned) }

            if isSummary[task] {
                gateStart[task] = startFloor
                gateFinish[task] = finishFloor
                continue
            }

            var es: WallTime
            if let fixed = fixedStart {
                es = normalizedStart(of: task, fixed)
            } else if let fixed = fixedFinish {
                es = start(of: task, toFinishAt: fixed)
            } else {
                es = normalizedStart(of: task, startFloor ?? project.startDate)
                if let floor = finishFloor {
                    let fromFinish = start(of: task, toFinishAt: floor)
                    if fromFinish > es { es = fromFinish }
                }
                if let ceiling = startCeiling, es > ceiling {
                    es = normalizedStart(of: task, ceiling)
                    if es > ceiling { es = ceiling }
                }
                if let ceiling = finishCeiling, finish(of: task, from: es) > ceiling {
                    es = start(of: task, toFinishAt: ceiling)
                }
            }
            var ef = finish(of: task, from: es)
            if let actual = item.actualStart {
                es = actual
                ef = finish(of: task, from: actual)
            }
            if let actual = item.actualFinish {
                ef = actual
                if item.actualStart == nil, actual < es { es = start(of: task, toFinishAt: actual) }
            }
            earlyStart[task] = es
            earlyFinish[task] = ef
        }
        var latest = project.startDate
        for task in 0..<count where !isSummary[task] { latest = max(latest, earlyFinish[task]) }
        projectFinish = latest
    }

    // MARK: Backward pass (SPEC 6.7)

    mutating func backwardPass() {
        for task in 0..<count {
            rollupStartCeiling[task] = nil
            rollupFinishCeiling[task] = projectFinish
            lateStart[task] = earlyStart[task]
            lateFinish[task] = projectFinish
        }
        for node in order.reversed() {
            if node < count && isSummary[node] {
                // Gate: the summary's late span, as links into it see it.
                let kids = children[node]
                guard let first = kids.first else { continue }
                var spanStart = lateStart[first]
                var spanFinish = lateFinish[first]
                for kid in kids.dropFirst() {
                    spanStart = min(spanStart, lateStart[kid])
                    spanFinish = max(spanFinish, lateFinish[kid])
                }
                lateStart[node] = spanStart
                lateFinish[node] = spanFinish
                continue
            }
            let task = node >= count ? node - count : node
            let item = project.tasks[task]
            var finishCeiling = projectFinish
            var startCeiling: WallTime? = nil
            if let p = parent[task] {
                finishCeiling = min(finishCeiling, rollupFinishCeiling[p])
                if let ceiling = rollupStartCeiling[p] { startCeiling = SchedulingRun.earlier(startCeiling, ceiling) }
            }
            for linkIndex in outgoing[task] where !ignoredLinks.contains(linkIndex) {
                let entry = links[linkIndex]
                let succ = entry.succ
                let time = lagTime(entry.link, successor: succ)
                let lag = lagMinutes(entry.link)
                switch entry.link.type {
                case .finishToStart: finishCeiling = min(finishCeiling, time.addWorking(lateStart[succ], -lag))
                case .startToStart: startCeiling = SchedulingRun.earlier(startCeiling, time.addWorking(lateStart[succ], -lag))
                case .finishToFinish: finishCeiling = min(finishCeiling, time.addWorking(lateFinish[succ], -lag))
                case .startToFinish: startCeiling = SchedulingRun.earlier(startCeiling, time.addWorking(lateFinish[succ], -lag))
                }
            }
            if let date = item.constraint.date {
                switch item.constraint.kind {
                case .mustStartOn, .startNoLaterThan: startCeiling = SchedulingRun.earlier(startCeiling, date)
                case .mustFinishOn, .finishNoLaterThan: finishCeiling = min(finishCeiling, date)
                default: break
                }
            }
            if let deadline = item.deadline { finishCeiling = min(finishCeiling, deadline) }

            if node >= count {
                rollupFinishCeiling[task] = finishCeiling
                rollupStartCeiling[task] = startCeiling
                continue
            }

            if item.actualFinish != nil {
                lateStart[task] = earlyStart[task]
                lateFinish[task] = earlyFinish[task]
                continue
            }
            var late = start(of: task, toFinishAt: finishCeiling)
            var lateEnd = finishCeiling
            if let ceiling = startCeiling, ceiling < late {
                late = ceiling
                lateEnd = finish(of: task, from: ceiling)
            }
            if item.actualStart != nil {
                // Work under way keeps its start; only its finish can float.
                late = earlyStart[task]
            }
            lateStart[task] = late
            lateFinish[task] = lateEnd
        }
    }

    // MARK: Whole run

    mutating func run() {
        buildOrder()
        forwardPass()
        backwardPass()
        var pinnedAny = false
        for task in 0..<count where !isSummary[task] {
            let item = project.tasks[task]
            if item.constraint.kind == .asLateAsPossible && item.actualStart == nil && lateStart[task] > earlyStart[task] {
                pinnedStart[task] = lateStart[task]
                pinnedAny = true
            }
        }
        if pinnedAny {
            forwardPass()
            backwardPass()
        }
        if projectTime.fellBackToElapsed || taskTime.contains(where: { $0.fellBackToElapsed }) {
            warnings.append(PlanWarning("A calendar has no working time for ten years or more; dates on it were counted as 24 hours a day."))
        }
    }

    // MARK: Results (SPEC 6.8, 5.2, 5.5)

    func apply(to project: inout Project) {
        let limit = project.criticalSlackLimit * project.minutesPerDay
        for task in 0..<count {
            project.tasks[task].isSummary = isSummary[task]
            project.tasks[task].earlyStart = earlyStart[task]
            project.tasks[task].earlyFinish = earlyFinish[task]
            project.tasks[task].lateStart = lateStart[task]
            project.tasks[task].lateFinish = lateFinish[task]
            project.tasks[task].start = earlyStart[task]
            project.tasks[task].finish = earlyFinish[task]
        }
        // Leaf slack and the critical path.
        for task in 0..<count where !isSummary[task] {
            let time = taskTime[task]
            let item = project.tasks[task]
            let startSlack = time.workingMinutes(from: earlyStart[task], to: lateStart[task])
            let finishSlack = time.workingMinutes(from: earlyFinish[task], to: lateFinish[task])
            let total = min(startSlack, finishSlack)
            var free: Int? = nil
            for linkIndex in outgoing[task] where !ignoredLinks.contains(linkIndex) {
                let entry = links[linkIndex]
                let succ = entry.succ
                let lagClock = lagTime(entry.link, successor: succ)
                let lag = lagMinutes(entry.link)
                let from: WallTime
                let to: WallTime
                switch entry.link.type {
                case .finishToStart: from = lagClock.addWorking(earlyFinish[task], lag); to = earlyStart[succ]
                case .startToStart: from = lagClock.addWorking(earlyStart[task], lag); to = earlyStart[succ]
                case .finishToFinish: from = lagClock.addWorking(earlyFinish[task], lag); to = earlyFinish[succ]
                case .startToFinish: from = lagClock.addWorking(earlyStart[task], lag); to = earlyFinish[succ]
                }
                let room = time.workingMinutes(from: from, to: to)
                free = free.map { min($0, room) } ?? room
            }
            let finished = item.isFinished
            project.tasks[task].totalSlack = finished ? 0 : total
            project.tasks[task].freeSlack = finished ? 0 : max(0, min(free ?? total, total))
            project.tasks[task].isCritical = !finished && total <= limit
        }
        // Summaries, deepest first.
        let calendarTime = projectTime
        for task in (0..<count).reversed() where isSummary[task] {
            let kids = children[task]
            let anyCritical = kids.contains { project.tasks[$0].isCritical }
            let leastSlack = kids.map { project.tasks[$0].totalSlack }.min() ?? 0
            project.tasks[task].isCritical = anyCritical
            project.tasks[task].totalSlack = leastSlack
            project.tasks[task].freeSlack = 0
            let span = calendarTime.workingMinutes(from: earlyStart[task], to: earlyFinish[task])
            project.tasks[task].duration = PlanDuration(minutes: max(0, span), unit: .days)
            var weighted = 0.0
            var total = 0.0
            var startedDates: [WallTime] = []
            var finishedDates: [WallTime] = []
            var allFinished = true
            for kid in kids {
                let child = project.tasks[kid]
                let weight = Double(max(child.duration.minutes, 0))
                weighted += weight * Double(child.percentComplete)
                total += weight
                if let started = child.actualStart { startedDates.append(started) }
                if let done = child.actualFinish { finishedDates.append(done) } else { allFinished = false }
            }
            if total > 0 {
                project.tasks[task].percentComplete = Int((weighted / total).rounded())
            } else {
                let sum = kids.reduce(0) { $0 + project.tasks[$1].percentComplete }
                let average = kids.isEmpty ? 0 : sum / kids.count
                project.tasks[task].percentComplete = average
            }
            project.tasks[task].actualStart = startedDates.min()
            project.tasks[task].actualFinish = allFinished ? finishedDates.max() : nil
            project.tasks[task].isMilestone = false
        }
        // Work and assignments.
        var workByTask: [Int: Int] = [:]
        var datesByTask: [Int: (WallTime, WallTime)] = [:]
        for task in project.tasks { datesByTask[task.uid] = (task.start, task.finish) }
        for index in project.assignments.indices {
            let uid = project.assignments[index].taskUID
            if let dates = datesByTask[uid] {
                project.assignments[index].start = dates.0
                project.assignments[index].finish = dates.1
            }
            workByTask[uid, default: 0] += project.assignments[index].work
        }
        for task in 0..<count {
            project.tasks[task].work = workByTask[project.tasks[task].uid] ?? 0
        }
        // Summary work is the sum of its children's.
        for task in (0..<count).reversed() where isSummary[task] {
            let childWork = children[task].reduce(0) { $0 + project.tasks[$1].work }
            project.tasks[task].work = childWork
        }
        project.finishDate = projectFinish
        project.scheduleWarnings = warnings
    }
}
