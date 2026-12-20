// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// Critical-path scheduling (SPEC 6).
public enum Scheduler {
    /// Recalculates every task's dates, slack and critical flag, the summaries,
    /// the assignments, costs and resource loads, and the project's start or finish.
    public static func schedule(_ project: inout Project) {
        project.normalizeOutline()
        finishLinksIntoSummariesBecomeFinishToStart(&project)
        fitDurationsToAssignments(&project)
        var run = SchedulingRun(project: project)
        run.run()
        run.apply(to: &project)
        EarnedValueCalculator.apply(to: &project)
        FormulaCalculator.apply(to: &project)
    }
}

extension Scheduler {
    /// How long an assignment's regular work takes at its units and contour
    /// (SPEC 6.14): overtime shortens it (O family), a contour stretches it so its
    /// peak is the assignment's units (C family: early peak doubles it).
    static func assignmentSpan(_ assignment: Assignment) -> Int? {
        guard assignment.units > 0 else { return nil }
        let regular = Double(max(0, assignment.work - assignment.overtimeWork))
        return Int((regular / (assignment.units * assignment.contour.average)).rounded())
    }

    /// A task whose work assignments have overtime or a contour lasts as long as the
    /// longest of them (Project recalculates it on opening: C-003 10 days became 20).
    /// Fixed-duration tasks keep their duration.
    static func fitDurationsToAssignments(_ project: inout Project) {
        let workResources = Set(project.resources.filter { $0.type == .work }.map(\.uid))
        var byTask: [Int: [Assignment]] = [:]
        for assignment in project.assignments where workResources.contains(assignment.resourceUID) {
            byTask[assignment.taskUID, default: []].append(assignment)
        }
        for index in project.tasks.indices {
            let task = project.tasks[index]
            guard !task.isSummary, !task.isManual, task.type != .fixedDuration, !task.duration.isElapsed,
                  let own = byTask[task.uid], own.contains(where: { $0.contour != .flat || $0.overtimeWork > 0 }),
                  let span = own.compactMap(assignmentSpan).max() else { continue }
            if abs(span - task.duration.minutes) > 1 { project.tasks[index].duration.minutes = span }
        }
    }

    /// A summary can't be the successor of a finish-to-finish or start-to-finish link;
    /// Project makes such a link finish-to-start, lag kept (answer key: all 29 FF and
    /// SF links into a summary saved as FS, e.g. S-004).
    static func finishLinksIntoSummariesBecomeFinishToStart(_ project: inout Project) {
        let parents = project.parentIndices()
        var isSummary = Array(repeating: false, count: project.tasks.count)
        for parent in parents.compactMap({ $0 }) { isSummary[parent] = true }
        for index in project.tasks.indices where isSummary[index] {
            for row in project.tasks[index].predecessors.indices
            where project.tasks[index].predecessors[row].type.toFinish {
                project.tasks[index].predecessors[row].type = .finishToStart
            }
        }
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
    /// Leaf tasks that are inactive, themselves or through a summary (SPEC 6.12).
    let isInactive: [Bool]
    /// Valid links: (predecessor index, successor index, link).
    var links: [(pred: Int, succ: Int, link: Dependency)] = []
    var incoming: [[Int]]
    var outgoing: [[Int]]
    var ignoredLinks = Set<Int>()
    var order: [Int] = []
    var warnings: [PlanWarning] = []

    let clocks: ClockFactory
    var taskClock: [TaskClock]
    /// Assignment indexes per task index.
    var assignmentsOf: [[Int]]

    /// The start the forward pass works from: the project start, or, scheduling
    /// from the finish, the earliest late start (SPEC 6.11).
    var planStart: WallTime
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
    /// Set during the backward pass that places a plan scheduled from its finish.
    var placingFromFinish = false
    /// Where an inactive task's successors see it: a zero-length task placed by its
    /// own links alone (SPEC 6.12).
    var shadow: [WallTime]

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
        let isSummary = children.map { !$0.isEmpty }
        self.isSummary = isSummary
        var inactive = Array(repeating: false, count: count)
        for index in 0..<count {
            inactive[index] = !project.tasks[index].isActive || (parent[index].map { inactive[$0] } ?? false)
        }
        // A summary is not inactive itself here; its inactive children are left out of it.
        self.isInactive = (0..<count).map { inactive[$0] && !isSummary[$0] }

        let factory = ClockFactory(project: project)
        clocks = factory
        var indexByUID: [Int: Int] = [:]
        for (index, task) in project.tasks.enumerated() { indexByUID[task.uid] = index }
        var assignmentsOf = Array(repeating: [Int](), count: count)
        for (index, assignment) in project.assignments.enumerated() {
            if let task = indexByUID[assignment.taskUID] { assignmentsOf[task].append(index) }
        }
        self.assignmentsOf = assignmentsOf
        var taskClock: [TaskClock] = []
        taskClock.reserveCapacity(count)
        for (index, task) in project.tasks.enumerated() {
            let own = assignmentsOf[index].map { project.assignments[$0] }
            taskClock.append(factory.taskClock(task, assignments: own))
        }
        self.taskClock = taskClock

        let start = project.startDate
        planStart = start
        earlyStart = Array(repeating: start, count: count)
        earlyFinish = Array(repeating: start, count: count)
        gateStart = Array(repeating: nil, count: count)
        gateFinish = Array(repeating: nil, count: count)
        lateStart = Array(repeating: start, count: count)
        lateFinish = Array(repeating: start, count: count)
        rollupStartCeiling = Array(repeating: nil, count: count)
        rollupFinishCeiling = Array(repeating: start, count: count)
        projectFinish = project.scheduleFromStart ? start : project.finishDate
        pinnedStart = Array(repeating: nil, count: count)
        shadow = Array(repeating: start, count: count)
        incoming = Array(repeating: [], count: count)
        outgoing = Array(repeating: [], count: count)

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
        var fallback: [Int] = []
        for task in 0..<count { fallback.append(task) }
        for task in (0..<count).reversed() where isSummary[task] { fallback.append(count + task) }
        order = fallback
    }

    // MARK: Helpers

    func lagTime(_ link: Dependency, successor: Int) -> WorkingTime {
        link.lag.isElapsed ? clocks.elapsed : taskClock[successor].base
    }

    /// The lag in minutes. A percentage lag is that share of the predecessor's
    /// duration (Project run 2, K-004: SS+25% after a 3-day task is 6 hours); after an
    /// inactive predecessor, which its successors see as zero-length, it is none (K-005).
    func lagMinutes(_ link: Dependency, predecessor: Int, seenBySuccessor: Bool = true) -> Int {
        guard let percent = link.percentLag else { return link.lag.minutes }
        // The inactive task's own late dates keep the lag (K-002, K-005, K-013).
        if seenBySuccessor && isInactive[predecessor] { return 0 }
        return Int((Double(percent.linkLag) * Double(minutes(predecessor)) / 100).rounded())
    }

    /// The children that roll up into a summary: its active ones, or all if none is (SPEC 6.12).
    func rollupChildren(_ task: Int) -> [Int] {
        let active = children[task].filter { !isInactive[$0] }
        return active.isEmpty ? children[task] : active
    }

    /// Whether a task ends a chain: no successors of its own or through a summary above it.
    func endsChain(_ task: Int) -> Bool {
        var current: Int? = task
        while let index = current {
            if outgoing[index].contains(where: { !ignoredLinks.contains($0) }) { return false }
            current = parent[index]
        }
        return true
    }

    func minutes(_ task: Int) -> Int { project.tasks[task].duration.minutes }

    /// The duration plus the stops a split puts inside it (SPEC 6.15).
    func span(_ task: Int) -> Int { SchedulingRun.span(project.tasks[task]) }

    static func span(_ item: PlanTask) -> Int {
        let length = item.duration.minutes
        guard !item.splits.isEmpty, length > 0 else { return length }
        return length + item.splits.filter { $0.offset < length }.reduce(0) { $0 + $1.length }
    }

    func finish(of task: Int, from start: WallTime) -> WallTime {
        taskClock[task].finish(from: start, duration: span(task))
    }

    func start(of task: Int, toFinishAt finish: WallTime) -> WallTime {
        taskClock[task].latestStart(finishingBy: finish, duration: span(task))
    }

    func normalizedStart(of task: Int, _ t: WallTime) -> WallTime {
        taskClock[task].start(from: t, duration: span(task))
    }

    static func later(_ a: WallTime?, _ b: WallTime) -> WallTime {
        guard let a else { return b }
        return max(a, b)
    }

    static func earlier(_ a: WallTime?, _ b: WallTime) -> WallTime {
        guard let a else { return b }
        return min(a, b)
    }

    var latestEarlyFinish: WallTime {
        var latest = planStart
        for task in 0..<count where !isSummary[task] && !isInactive[task] { latest = max(latest, earlyFinish[task]) }
        return latest
    }

    // MARK: Forward pass (SPEC 6.3 to 6.5, 6.9, 6.10)

    mutating func forwardPass() {
        let honor = project.honorConstraints
        for node in order {
            if node >= count {
                let task = node - count
                let kids = rollupChildren(task)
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

            if !isSummary[task] && item.isManual {
                var es = item.manualStart ?? item.start
                var ef = finish(of: task, from: es)
                if let actual = item.actualStart {
                    es = actual
                    ef = finish(of: task, from: actual)
                }
                if let actual = item.actualFinish { ef = actual }
                earlyStart[task] = es
                earlyFinish[task] = ef
                continue
            }

            var startFloor: WallTime? = isSummary[task] ? nil : planStart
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
                // An inactive predecessor counts as zero-length where its links put it (SPEC 6.12).
                let predStart = isInactive[entry.pred] ? shadow[entry.pred] : earlyStart[entry.pred]
                let predFinish = isInactive[entry.pred] ? shadow[entry.pred] : earlyFinish[entry.pred]
                let time = lagTime(entry.link, successor: task)
                let lag = lagMinutes(entry.link, predecessor: entry.pred)
                switch entry.link.type {
                case .finishToStart: startFloor = SchedulingRun.later(startFloor, time.addWorking(predFinish, lag))
                case .startToStart: startFloor = SchedulingRun.later(startFloor, time.addWorking(predStart, lag))
                case .finishToFinish: finishFloor = SchedulingRun.later(finishFloor, time.addWorking(predFinish, lag))
                case .startToFinish: finishFloor = SchedulingRun.later(finishFloor, time.addWorking(predStart, lag))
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
                es = normalizedStart(of: task, startFloor ?? planStart)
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
                let delay = item.levelingDelay
                if delay.minutes > 0 {
                    let delayClock = delay.isElapsed ? clocks.elapsed : taskClock[task].base
                    es = normalizedStart(of: task, delayClock.addWorking(es, delay.minutes))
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
            if isInactive[task] { shadow[task] = shadowTime(of: task) }
        }
    }

    /// Where an inactive task's successors see it: zero-length, placed by its links
    /// alone, not by a summary's constraint (Project run 2: K-001, K-010, K-016).
    func shadowTime(of task: Int) -> WallTime {
        var at = planStart
        for linkIndex in incoming[task] where !ignoredLinks.contains(linkIndex) {
            let entry = links[linkIndex]
            let predStart = isInactive[entry.pred] ? shadow[entry.pred] : earlyStart[entry.pred]
            let predFinish = isInactive[entry.pred] ? shadow[entry.pred] : earlyFinish[entry.pred]
            let time = lagTime(entry.link, successor: task)
            let lag = lagMinutes(entry.link, predecessor: entry.pred)
            switch entry.link.type {
            case .finishToStart, .finishToFinish: at = max(at, time.addWorking(predFinish, lag))
            case .startToStart, .startToFinish: at = max(at, time.addWorking(predStart, lag))
            }
        }
        return at
    }

    // MARK: Backward pass (SPEC 6.7)

    mutating func backwardPass() {
        for task in 0..<count {
            rollupStartCeiling[task] = nil
            rollupFinishCeiling[task] = projectFinish
            lateStart[task] = earlyStart[task]
            lateFinish[task] = projectFinish
        }
        let multiple = project.multipleCriticalPaths && project.scheduleFromStart
        for node in order.reversed() {
            if node < count && isSummary[node] {
                let kids = rollupChildren(node)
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
                finishCeiling = rollupFinishCeiling[p]
                if let ceiling = rollupStartCeiling[p] { startCeiling = SchedulingRun.earlier(startCeiling, ceiling) }
            }
            if node >= count && project.honorConstraints, let date = item.constraint.date,
               item.constraint.kind == .finishNoLaterThan || item.constraint.kind == .mustFinishOn {
                // A summary's finish limit is its subtasks' late finish even after the
                // plan's finish (Project run 2: K-012, K-014).
                finishCeiling = date
            }
            if multiple && node < count && !isInactive[task] && endsChain(task) {
                // Multiple critical paths: a chain's last task finishes late when it finishes early (K-004, K-020).
                finishCeiling = min(finishCeiling, earlyFinish[task])
            }
            for linkIndex in outgoing[task] where !ignoredLinks.contains(linkIndex) {
                let entry = links[linkIndex]
                let succ = entry.succ
                if isInactive[succ] {
                    // An inactive successor counts as zero-length at its late finish, with no lag (K-010, K-016).
                    if entry.link.type == .finishToStart || entry.link.type == .finishToFinish {
                        finishCeiling = min(finishCeiling, lateFinish[succ])
                    } else {
                        startCeiling = SchedulingRun.earlier(startCeiling, lateFinish[succ])
                    }
                    continue
                }
                let time = lagTime(entry.link, successor: succ)
                let lag = lagMinutes(entry.link, predecessor: task, seenBySuccessor: false)
                // Taking a lead off counts forwards; the limit is then the next working
                // start, the latest moment it stands for (S-011: 5 March 08:00 for an elapsed task).
                func back(_ t: WallTime) -> WallTime {
                    let moved = time.addWorking(t, -lag)
                    return lag < 0 ? time.nextWorkingStart(moved) : moved
                }
                switch entry.link.type {
                case .finishToStart: finishCeiling = min(finishCeiling, back(lateStart[succ]))
                case .startToStart: startCeiling = SchedulingRun.earlier(startCeiling, back(lateStart[succ]))
                case .finishToFinish: finishCeiling = min(finishCeiling, back(lateFinish[succ]))
                case .startToFinish: startCeiling = SchedulingRun.earlier(startCeiling, back(lateFinish[succ]))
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

            let pinned = !project.honorConstraints
                && (item.constraint.kind == .mustStartOn || item.constraint.kind == .mustFinishOn)
            if pinned && placingFromFinish && item.actualStart == nil, let date = item.constraint.date {
                // Placing a plan scheduled from its finish, such a task stays on its
                // constraint date and its predecessors move earlier (S-030: the project
                // start moved to Saturday 28 February for a Must Start On of 3 March).
                if item.constraint.kind == .mustStartOn {
                    lateStart[task] = normalizedStart(of: task, date)
                    lateFinish[task] = finish(of: task, from: lateStart[task])
                } else {
                    lateFinish[task] = date
                    lateStart[task] = start(of: task, toFinishAt: date)
                }
                continue
            }
            if item.actualFinish != nil || pinned {
                // With honor constraints off a Must Start On or Must Finish On task's late
                // dates are its early dates, deadline or not (S-002, S-010, S-018, S-021, S-041).
                lateStart[task] = earlyStart[task]
                lateFinish[task] = earlyFinish[task]
                continue
            }
            var lateEnd = finishCeiling
            if minutes(task) > 0 && !item.duration.isElapsed {
                // A late finish at the start of working time is shown at the end of the
                // previous working time (K-006: 4 March 17:00, not 5 March 08:00); a
                // milestone keeps the time itself (X-014).
                // Without a task calendar, the end of the last working time on any of its
                // resources' calendars (R-004); with one, on the task calendar (X-004).
                lateEnd = item.calendarUID == nil ? taskClock[task].previousWorkingEnd(finishCeiling)
                    : taskClock[task].base.previousWorkingEnd(finishCeiling)
            }
            var late = start(of: task, toFinishAt: lateEnd)
            if let ceiling = startCeiling, ceiling < late {
                late = ceiling
                lateEnd = finish(of: task, from: ceiling)
            }
            if item.actualStart != nil {
                late = earlyStart[task]
            }
            lateStart[task] = late
            lateFinish[task] = lateEnd
        }
    }

    // MARK: Whole run

    /// Pins As Late As Possible tasks at their late start. Returns whether any moved.
    mutating func pinLateTasks() -> Bool {
        var pinnedAny = false
        for task in 0..<count where !isSummary[task] {
            let item = project.tasks[task]
            if item.constraint.kind == .asLateAsPossible && item.actualStart == nil && !item.isManual
                && lateStart[task] > earlyStart[task] {
                pinnedStart[task] = lateStart[task]
                pinnedAny = true
            }
        }
        return pinnedAny
    }

    mutating func run() {
        buildOrder()
        if project.scheduleFromStart {
            planStart = project.startDate
            forwardPass()
            projectFinish = latestEarlyFinish
            backwardPass()
            if pinLateTasks() {
                forwardPass()
                projectFinish = latestEarlyFinish
                backwardPass()
            }
        } else {
            // SPEC 6.11: late dates against the fixed finish first.
            let fixedFinish = project.finishDate
            planStart = project.startDate
            forwardPass()
            projectFinish = fixedFinish
            placingFromFinish = true
            backwardPass()
            placingFromFinish = false
            var earliest = fixedFinish
            for task in 0..<count where !isSummary[task] && !isInactive[task] { earliest = min(earliest, lateStart[task]) }
            planStart = earliest
            forwardPass()
            projectFinish = fixedFinish
            backwardPass()
            if pinLateTasks() {
                forwardPass()
                projectFinish = fixedFinish
                backwardPass()
            }
        }
        if clocks.projectTime.anyFellBack || taskClock.contains(where: { $0.fellBack }) {
            warnings.append(PlanWarning("A calendar has no working time for ten years or more; dates on it were counted as 24 hours a day."))
        }
    }

    // MARK: Results (SPEC 6.8, 5.2, 5.5 to 5.7)

    func apply(to project: inout Project) {
        let limit = project.criticalSlackLimit * project.minutesPerDay
        for task in 0..<count {
            project.tasks[task].isSummary = isSummary[task]
            project.tasks[task].earlyStart = earlyStart[task]
            project.tasks[task].earlyFinish = earlyFinish[task]
            project.tasks[task].lateStart = lateStart[task]
            project.tasks[task].lateFinish = lateFinish[task]
            if isSummary[task] && !project.scheduleFromStart {
                // From the finish, a summary's late dates are its own dates (all 12
                // summaries in from-finish plans, S-002 to S-035), not its subtasks' span.
                project.tasks[task].lateStart = earlyStart[task]
                project.tasks[task].lateFinish = earlyFinish[task]
            }
            project.tasks[task].start = earlyStart[task]
            project.tasks[task].finish = earlyFinish[task]
            if project.tasks[task].isManual && project.tasks[task].manualStart == nil {
                project.tasks[task].manualStart = earlyStart[task]
            }
        }
        // Leaf slack and the critical path.
        for task in 0..<count where !isSummary[task] {
            let time = taskClock[task].base
            let item = project.tasks[task]
            let startSlack = time.workingMinutes(from: earlyStart[task], to: lateStart[task])
            let finishSlack = time.workingMinutes(from: earlyFinish[task], to: lateFinish[task])
            // A started task's slack is at its finish; its start has happened (K-010, K-019).
            let started = item.actualStart != nil && item.actualFinish == nil
            let total = started ? finishSlack : min(startSlack, finishSlack)
            if started {
                // Shown no earlier than the actual start plus the duration (K-010: −6 hours of
                // slack, late finish shown at the early finish).
                project.tasks[task].lateFinish = max(lateFinish[task], finish(of: task, from: lateStart[task]))
            }
            var free: Int? = nil
            for linkIndex in outgoing[task] where !ignoredLinks.contains(linkIndex) {
                let entry = links[linkIndex]
                let succ = entry.succ
                let lagClock = lagTime(entry.link, successor: succ)
                let lag = lagMinutes(entry.link, predecessor: task)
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
            project.tasks[task].freeSlack = finished || isInactive[task] ? 0 : max(0, min(free ?? total, total))
            // An inactive task is never critical (SPEC 6.12).
            project.tasks[task].isCritical = !finished && !isInactive[task] && total <= limit
        }

        // Assignments: dates on their own calendars, work, costs.
        var resourceByUID: [Int: Resource] = [:]
        for resource in project.resources { resourceByUID[resource.uid] = resource }
        for task in 0..<count {
            let item = project.tasks[task]
            let length = item.duration.minutes
            let gaps = SchedulingRun.span(item) - length
            for index in assignmentsOf[task] {
                let assignment = project.assignments[index]
                let resource = resourceByUID[assignment.resourceUID]
                let scheduled = !isSummary[task] && length > 0 && clocks.isScheduled(assignment, of: item)
                let clock = scheduled ? clocks.clock(for: assignment, of: item) : clocks.base(item)
                if scheduled && item.type == .fixedDuration {
                    // A fixed-duration task keeps its dates on its own calendar; the
                    // assignment works inside them on the resource's, and its work is
                    // what the resource can do there (R-004, R-011: a day of leave
                    // takes a day's work off).
                    let start = clock.nextWorkingStart(earlyStart[task])
                    let end = clock.previousWorkingEnd(item.actualFinish ?? earlyFinish[task])
                    project.assignments[index].start = start
                    project.assignments[index].finish = max(start, end)
                    if assignment.contour == .flat && assignment.overtimeWork == 0 && !item.isManual {
                        let available = clock.workingMinutes(from: earlyStart[task], to: earlyFinish[task])
                        project.assignments[index].work = Int((assignment.units * Double(available)).rounded())
                    }
                } else if scheduled {
                    let start = clock.nextWorkingStart(earlyStart[task])
                    let own = assignment.contour != .flat || assignment.overtimeWork > 0
                        ? Scheduler.assignmentSpan(assignment) ?? length : length
                    project.assignments[index].start = start
                    // Done, an assignment still ends when its own work does (R-002: the
                    // added person finished on the 6th, the task on the 10th).
                    let end = clock.addWorking(start, own + gaps)
                    project.assignments[index].finish = item.actualFinish.map { min($0, end) } ?? end
                } else {
                    project.assignments[index].start = earlyStart[task]
                    project.assignments[index].finish = earlyFinish[task]
                }
                let placed = project.assignments[index]
                let costs = Costing.costs(of: placed, resource: resource, task: item,
                                          taskStart: earlyStart[task], taskFinish: earlyFinish[task]) {
                    WorkProfile(clock: clock, start: placed.start, finish: placed.finish,
                                contour: placed.contour, splits: item.splits)
                } stopTime: {
                    // Where % complete has got to, on the task's own time (R-006).
                    let base = self.taskClock[task].base
                    return base.addWorking(self.earlyStart[task],
                                           Int((Double(item.percentComplete) / 100 * Double(SchedulingRun.span(item))).rounded()))
                }
                project.assignments[index].cost = costs.cost
                project.assignments[index].actualCost = costs.actual
            }
        }

        // Leaf work and cost.
        for task in 0..<count where !isSummary[task] {
            let item = project.tasks[task]
            let own = assignmentsOf[task].map { project.assignments[$0] }
            // A material resource's "work" is its quantity; it is not part of the task's work (Project run 1: R-003).
            project.tasks[task].work = own.filter { resourceByUID[$0.resourceUID]?.type == .work }.reduce(0) { $0 + $1.work }
            let assignmentCost = own.reduce(0.0) { $0 + $1.cost }
            let assignmentActual = own.reduce(0.0) { $0 + $1.actualCost }
            project.tasks[task].cost = assignmentCost + item.fixedCost
            project.tasks[task].actualCost = assignmentActual + SchedulingRun.actualFixedCost(item)
        }

        // Summaries, deepest first.
        let calendarTime = clocks.projectTime
        for task in (0..<count).reversed() where isSummary[task] {
            let kids = rollupChildren(task)
            // A summary's slack is measured on its own dates like a task's, and it is
            // critical by its own slack (answer key: 48 of 49 summaries' slack, all 203
            // summaries' critical flags; K-014: 16 hours, not its subtask's 0).
            let summaryTime = taskClock[task].base
            let summarySlack = !project.scheduleFromStart ? 0 :
                min(summaryTime.workingMinutes(from: earlyStart[task], to: lateStart[task]),
                    summaryTime.workingMinutes(from: earlyFinish[task], to: lateFinish[task]))
            var summaryFree: Int? = nil
            for linkIndex in outgoing[task] where !ignoredLinks.contains(linkIndex) {
                let entry = links[linkIndex]
                let succ = entry.succ
                let lagClock = lagTime(entry.link, successor: succ)
                let lag = lagMinutes(entry.link, predecessor: task)
                let room: Int
                switch entry.link.type {
                case .finishToStart: room = summaryTime.workingMinutes(from: lagClock.addWorking(earlyFinish[task], lag), to: earlyStart[succ])
                case .startToStart: room = summaryTime.workingMinutes(from: lagClock.addWorking(earlyStart[task], lag), to: earlyStart[succ])
                case .finishToFinish: room = summaryTime.workingMinutes(from: lagClock.addWorking(earlyFinish[task], lag), to: earlyFinish[succ])
                case .startToFinish: room = summaryTime.workingMinutes(from: lagClock.addWorking(earlyStart[task], lag), to: earlyFinish[succ])
                }
                summaryFree = summaryFree.map { min($0, room) } ?? room
            }
            project.tasks[task].totalSlack = summarySlack
            project.tasks[task].freeSlack = max(0, min(summaryFree ?? summarySlack, summarySlack))
            let span = calendarTime.workingMinutes(from: earlyStart[task], to: earlyFinish[task])
            project.tasks[task].duration = PlanDuration(minutes: max(0, span), unit: .days)
            var weighted = 0.0
            var total = 0.0
            var startedDates: [WallTime] = []
            var finishedDates: [WallTime] = []
            var allFinished = true
            var childWork = 0
            var childCost = 0.0
            var childActual = 0.0
            for kid in kids {
                let child = project.tasks[kid]
                let weight = Double(max(child.duration.minutes, 0))
                weighted += weight * Double(child.percentComplete)
                total += weight
                if let started = child.actualStart { startedDates.append(started) }
                if let done = child.actualFinish { finishedDates.append(done) } else { allFinished = false }
                childWork += child.work
                childCost += child.cost
                childActual += child.actualCost
            }
            let percent: Int
            if total > 0 {
                percent = Int((weighted / total).rounded())
            } else {
                let sum = kids.reduce(0) { $0 + project.tasks[$1].percentComplete }
                percent = kids.isEmpty ? 0 : sum / kids.count
            }
            project.tasks[task].percentComplete = percent
            project.tasks[task].isCritical = percent < 100 && summarySlack <= limit
            // A started summary's actual start is its start, not its first subtask's
            // (answer key: all 81 started summaries; X-020: 2 March, its child 18 March).
            project.tasks[task].actualStart = startedDates.isEmpty ? nil : project.tasks[task].start
            project.tasks[task].actualFinish = allFinished ? finishedDates.max() : nil
            project.tasks[task].isMilestone = false
            project.tasks[task].work = childWork
            let summary = project.tasks[task]
            project.tasks[task].cost = childCost + summary.fixedCost
            project.tasks[task].actualCost = childActual + SchedulingRun.actualFixedCost(summary)
        }

        applyResourceTotals(to: &project)

        if project.scheduleFromStart {
            project.finishDate = projectFinish
        } else {
            project.startDate = planStart
        }
        project.scheduleWarnings = warnings
    }

    /// Fixed cost charged so far, by its accrual (SPEC 5.6).
    static func actualFixedCost(_ task: PlanTask) -> Double {
        switch task.fixedCostAccrual {
        case .start: return task.actualStart != nil || task.percentComplete > 0 ? task.fixedCost : 0
        case .end: return task.isFinished ? task.fixedCost : 0
        case .prorated: return task.fixedCost * Double(task.percentComplete) / 100
        }
    }

    /// Each resource's cost, work, peak units and over-allocation (SPEC 5.6, 5.7).
    func applyResourceTotals(to project: inout Project) {
        var taskByUID: [Int: PlanTask] = [:]
        for task in project.tasks { taskByUID[task.uid] = task }
        var load: [Int: [Int: Double]] = [:]
        var cost: [Int: Double] = [:]
        var work: [Int: Int] = [:]
        // An inactive task does not use its resources (SPEC 6.12, [verify]).
        let inactiveUIDs = Set((0..<count).filter { isInactive[$0] }.map { project.tasks[$0].uid })
        var overallocated = Set<Int>()
        for assignment in project.assignments where !inactiveUIDs.contains(assignment.taskUID) {
            cost[assignment.resourceUID, default: 0] += assignment.cost
            work[assignment.resourceUID, default: 0] += assignment.work
            guard let task = taskByUID[assignment.taskUID], let resource = clocks.resource(assignment.resourceUID),
                  resource.type == .work else { continue }
            // An assignment that ignores its resource's calendar still loads the resource (Project run 1: R-004).
            let clock = clocks.isScheduled(assignment, of: task) ? clocks.clock(for: assignment, of: task) : clocks.base(task)
            let shaped = assignment.contour != .flat || !task.splits.isEmpty
            let profile = shaped ? WorkProfile(clock: clock, start: assignment.start, finish: assignment.finish,
                                               contour: assignment.contour, splits: task.splits) : nil
            for day in ClockFactory.workingDays(from: assignment.start, to: assignment.finish, on: clock) {
                var units = assignment.units
                if let profile {
                    // A contour books its share of the units; a split books none (C family).
                    guard let share = profile.peak(from: max(assignment.start, WallTime(day: day)),
                                                   to: min(assignment.finish, WallTime(day: day + 1))) else { continue }
                    units *= share
                }
                load[assignment.resourceUID, default: [:]][day, default: 0] += units
            }
        }
        // A resource whose tasks are all complete peaks at 0 (answer key: all 5 such
        // resources); one with work left counts its finished tasks too (R-002: 2.0).
        var unfinished = Set<Int>()
        for assignment in project.assignments where !inactiveUIDs.contains(assignment.taskUID) {
            if let task = taskByUID[assignment.taskUID], !task.isFinished { unfinished.insert(assignment.resourceUID) }
        }
        for uid in Array(load.keys) where !unfinished.contains(uid) { load[uid] = [:] }
        for resource in project.resources where !resource.availability.isEmpty {
            // Over-allocated against the units available that day (SPEC 5.11).
            let days = load[resource.uid] ?? [:]
            if days.contains(where: { $0.value > resource.availableUnits(at: WallTime(day: $0.key)) + 0.000_5 }) {
                overallocated.insert(resource.uid)
            }
        }
        for index in project.resources.indices {
            let uid = project.resources[index].uid
            // Project gives every material resource a peak of 1 (all 45 in the answer key,
            // with or without assignments).
            let peak = project.resources[index].type == .material ? 1 : load[uid]?.values.max() ?? 0
            project.resources[index].cost = cost[uid] ?? 0
            project.resources[index].work = work[uid] ?? 0
            project.resources[index].peakUnits = peak
            project.resources[index].isOverallocated = project.resources[index].type == .work
                && (project.resources[index].availability.isEmpty
                    ? peak > project.resources[index].maxUnits + 0.000_5 : overallocated.contains(uid))
        }
    }
}
