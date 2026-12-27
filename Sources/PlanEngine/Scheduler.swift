// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// Critical-path scheduling (SPEC 6).
public enum Scheduler {
    /// Recalculates every task's dates, slack and critical flag, the summaries,
    /// the assignments, costs and resource loads, and the project's start or finish.
    public static func schedule(_ project: inout Project) { schedule(&project, justStarted: nil, isLevelled: false) }

    /// Schedules a plan in which the task with this UID has just got under way. If its links ask for more
    /// than its dates give, what is left of it waits for all of that, not only for what moves later on (SPEC 6.5).
    public static func schedule(_ project: inout Project, justStarted uid: Int) { schedule(&project, justStarted: uid, isLevelled: false) }

    /// The same, giving back the passes it made: levelling goes on from them.
    static func scheduled(_ project: inout Project) -> SchedulingRun {
        var run = passes(over: &project)
        apply(&run, to: &project)
        return run
    }

    static func schedule(_ project: inout Project, justStarted uid: Int?, isLevelled: Bool) {
        var run = passes(over: &project, justStarted: uid, isLevelled: isLevelled)
        // Nothing reads the tasks as they were after this, so the results go into them without a copy of them all.
        run.project.tasks = []
        apply(&run, to: &project)
    }

    private static func passes(over project: inout Project, justStarted uid: Int? = nil, isLevelled: Bool = false) -> SchedulingRun {
        project.normalizeOutline()
        finishLinksIntoSummariesBecomeFinishToStart(&project)
        fitDurationsToAssignments(&project)
        var run = SchedulingRun(project: project)
        run.growsMilestones = !isLevelled
        run.justStarted = uid.flatMap { project.taskIndex(uid: $0) }
        run.run()
        return run
    }

    /// Gives tasks the levelling delay that has them start no earlier than a moment, or finish no later in a plan scheduled from its finish.
    /// It still needs rescheduling.
    static func delay(_ project: inout Project, _ tasks: [Int], to moment: WallTime) {
        guard !tasks.isEmpty else { return }
        var run = SchedulingRun(project: project)
        run.levelsTo = (moment, Set(tasks))
        run.run()
        for task in tasks { project.tasks[task].levelingDelay = run.delays[task] }
    }

    private static func apply(_ run: inout SchedulingRun, to project: inout Project) {
        run.apply(to: &project)
        EarnedValueCalculator.apply(to: &project, clocks: run.clocks)
        project.scheduleWarnings += project.calculateCustomFields()
    }
}

extension Scheduler {
    /// How long an assignment's regular work takes at its units and contour
    /// (SPEC 6.14): overtime shortens it (O family), a contour stretches it so its
    /// peak is the assignment's units (C family: early peak doubles it).
    static func assignmentSpan(_ assignment: Assignment) -> Int? {
        guard assignment.units > 0 else { return nil }
        let regular = Double(max(0, assignment.work - assignment.overtimeWork))
        let span = regular / (assignment.units * assignment.shape.average)
        // Read from daily work in whole minutes, a shape is only that exact; its own length is (C-015).
        if let shape = assignment.customShape, abs(span - shape.length) < 0.005 * shape.length { return Int(rounding: shape.length) }
        return Int(rounding: span)
    }

    /// A task whose work assignments have overtime or a contour lasts as long as the
    /// longest of them (Project recalculates it on opening: C-003 10 days became 20).
    /// Fixed-duration tasks keep their duration.
    static func fitDurationsToAssignments(_ project: inout Project) {
        guard project.assignments.contains(where: { !$0.isFlat || $0.overtimeWork > 0 })
                || project.tasks.contains(where: { $0.isManual && $0.manualFinish == nil && !$0.isSummary }) else { return }
        let workResources = Set(project.resources.filter { $0.type == .work }.map(\.uid))
        var byTask: [Int: [Assignment]] = [:]
        for assignment in project.assignments where workResources.contains(assignment.resourceUID) {
            byTask[assignment.taskUID, default: []].append(assignment)
        }
        var clocks: ClockFactory? = nil
        for index in project.tasks.indices {
            let task = project.tasks[index]
            if task.isManual, task.manualFinish == nil, !task.isSummary, !task.duration.isElapsed, task.duration.minutes > 0, task.actualFinish == nil,
               let people = byTask[task.uid] {
                // One without a finish of its own lasts until its people are done, on its own calendar
                // (H-002 Task 9, H-006 Task 10, H-020 Task 36).
                let factory = clocks ?? ClockFactory(project: project)
                clocks = factory
                let start = task.manualStart ?? task.start
                let ends = people.compactMap { person -> WallTime? in
                    guard person.work > 0, factory.isScheduled(person, of: task), let span = assignmentSpan(person) else { return nil }
                    // The day it starts on counts as a working day (twice H-667 Task 10, H-1500 Task 16).
                    return factory.clock(for: person, of: task).counting(start).addWorking(start, span + SchedulingRun.span(task) - task.duration.minutes)
                }
                if let finish = ends.max() {
                    project.tasks[index].duration.minutes = factory.base(task).counting(start).workingMinutes(from: start, to: finish) - (SchedulingRun.span(task) - task.duration.minutes)
                    project.tasks[index].manualFinish = finish
                }
                continue
            }
            guard !task.isSummary, !task.isManual, task.type != .fixedDuration, !task.duration.isElapsed,
                  let own = byTask[task.uid], own.contains(where: { !$0.isFlat || $0.overtimeWork > 0 }),
                  let span = own.compactMap(assignmentSpan).max() else { continue }
            if abs(span - task.duration.minutes) > 1 { project.tasks[index].duration.minutes = span }
        }
    }

    /// A summary can't be the successor of a finish-to-finish or start-to-finish link;
    /// Project makes such a link finish-to-start, lag kept (answer key: all 29 FF and
    /// SF links into a summary saved as FS, e.g. S-004).
    static func finishLinksIntoSummariesBecomeFinishToStart(_ project: inout Project) {
        for index in project.tasks.indices where project.tasks[index].isSummary {
            for row in project.tasks[index].predecessors.indices
            where project.tasks[index].predecessors[row].type.toFinish {
                project.tasks[index].predecessors[row].type = .finishToStart
            }
        }
    }
}

/// What the passes read of a task, over and over: plain values, so that reading them
/// copies no names, notes or links.
struct TaskFacts {
    var duration: PlanDuration
    let constraint: Constraint
    let deadline: WallTime?
    let start: WallTime
    var manualStart: WallTime?
    var manualFinish: WallTime?
    let actualStart: WallTime?
    let actualFinish: WallTime?
    let percentComplete: Int
    let actualDuration: Int?
    let levelingDelay: PlanDuration
    let isManual: Bool
    let isFixedDuration: Bool
    let isFinished: Bool
    /// The duration plus the stops a split puts inside it (SPEC 6.15).
    var span: Int
    var splits: [TaskSplit]

    init(_ task: PlanTask) {
        duration = task.duration
        constraint = task.constraint
        deadline = task.deadline
        start = task.start
        manualStart = task.manualStart
        manualFinish = task.manualFinish
        actualStart = task.actualStart
        actualFinish = task.actualFinish
        percentComplete = task.percentComplete
        actualDuration = task.actualDuration
        levelingDelay = task.levelingDelay
        isManual = task.isManual
        isFixedDuration = task.type == .fixedDuration
        isFinished = task.isFinished
        span = SchedulingRun.span(task)
        splits = task.splits
    }
}

/// A link's rule, without what is only kept for the file.
struct LinkFacts {
    let type: LinkType
    let lag: PlanDuration
    let percentLag: PercentLag?

    init(_ link: Dependency) {
        type = link.type
        lag = link.lag
        percentLag = link.percentLag
    }
}

/// One scheduling pass over a plan. Leaf tasks are one node each; a summary is
/// a gate node (what its links and constraints impose on its children) and a
/// roll-up node (its children's span) (SPEC 6.2).
// Not copyable, so the compiler can't copy the whole run for a method or closure that only reads
// it; when it did, rescheduling took 40% longer.
struct SchedulingRun: ~Copyable {
    /// The plan as it was given. Its tasks may be gone once the passes are done (`Scheduler.schedule`).
    var project: Project
    /// Levelling changes the stops and the manual dates in them as it goes.
    var facts: [TaskFacts]
    let count: Int
    let parent: [Int?]
    let children: [[Int]]
    let isSummary: [Bool]
    /// Tasks and summaries that are inactive, themselves or through a summary above them (SPEC 6.12).
    let isOff: [Bool]
    /// Those of them that aren't summaries.
    let isInactive: [Bool]
    /// Active summaries with only inactive subtasks: zero-length tasks of their own (SPEC 6.12).
    let isHollow: [Bool]
    /// Valid links: (predecessor index, successor index, link).
    var links: [(pred: Int, succ: Int, link: LinkFacts)] = []
    var incoming: [[Int]]
    var outgoing: [[Int]]
    var ignoredLinks = Set<Int>()
    var order: [Int] = []
    var warnings: [PlanWarning] = []

    let clocks: ClockFactory
    var taskClock: [TaskClock]
    /// Assignment indexes per task index.
    var assignmentsOf: [[Int]]
    /// Each assignment's resource, as an index; nil when the plan does not have it.
    let resourceOf: [Int?]

    /// Each task's levelling delay; levelling changes them as it goes.
    var delays: [PlanDuration]
    /// A moment the levelling delays of these tasks are worked out for: they start no earlier, or from the finish end no later.
    var levelsTo: (moment: WallTime, tasks: Set<Int>)? = nil
    /// The order graph, kept for levelling: what follows each node, and how many come before it.
    private(set) var followers: [[Int]] = []
    private(set) var before: [Int] = []

    /// The start the forward pass works from: the project start, or, scheduling
    /// from the finish, the earliest late start (SPEC 6.11).
    var planStart: WallTime
    // Forward pass
    /// Where the task is scheduled; its successors follow these dates.
    var earlyStart: [WallTime]
    var earlyFinish: [WallTime]
    /// Early Start and Early Finish as Project shows them where they are not the scheduled
    /// dates: a task moved by levelling or As Late As Possible keeps the start (and for the
    /// latter the finish) it had before the move (L-001, X-012 Task 35).
    var shownEarlyStart: [WallTime?]
    /// What a levelling delay counts from: where a task starts by what sets its start, whatever finish its links ask for.
    private(set) var delayBase: [WallTime]
    var shownEarlyFinish: [WallTime?]
    /// The start the links alone ask for, where a date constraint holds the task before it;
    /// it has no more slack than that (X-002 Task 30: 33 hours late).
    var linkedStart: [WallTime?]
    /// The finish they ask for, where it is a finish they set.
    var linkedFinish: [WallTime?]
    var gateStart: [WallTime?]
    var gateFinish: [WallTime?]
    /// Whether a start-to-something link reaches the task's gate, so the project start does not hold it.
    var gateLinked: [Bool]
    /// The latest start that links on the summary, and on those above it, ask for: what is left
    /// of a started subtask waits for it (T-008).
    var gateWait: [WallTime?]
    // Backward pass
    var lateStart: [WallTime]
    var lateFinish: [WallTime]
    var rollupFinishCeiling: [WallTime]
    /// Whether an FS or FF link of the summary, or of one above it, sets that.
    var rollupFinishLinked: [Bool]
    /// The same limit counted from where the successors are scheduled, not their late
    /// dates: it places the tasks a plan scheduled from its finish keeps late (SPEC 6.11).
    var rollupScheduledCeiling: [WallTime]
    /// The same with late As Soon As Possible followers at their early dates, for what leads to a task that stays early (SPEC 6.11).
    var rollupEarlyCeiling: [WallTime]
    /// The same ceiling from the summaries' dates and deadlines alone, without their links.
    var rollupDateCeiling: [WallTime?]
    /// Where a plan scheduled from its finish puts each task.
    var scheduledStart: [WallTime]
    var scheduledFinish: [WallTime]
    var projectFinish: WallTime
    /// ALAP tasks pinned at their late start for the second round.
    var pinnedStart: [WallTime?]
    var pinnedFinish: [WallTime]
    /// The early dates before the pin, which Early Start and Early Finish go on showing.
    var firstEarlyStart: [WallTime]
    var firstEarlyFinish: [WallTime]
    /// The task's finish is where a link or a date put it, not where its working time ends.
    var finishDriven: [Bool]
    /// Set during the backward pass that places a plan scheduled from its finish.
    var placingFromFinish = false
    /// From the finish, once the late dates are known: inactive tasks can start before the plan does (SPEC 6.12).
    var opensEarlier = false
    /// From the finish: every task's late dates before anything was placed. A dated or As Late As
    /// Possible task is shown where it is scheduled, but its predecessors have until these.
    var openLateStart: [WallTime] = []
    /// From the finish, the latest start the successors of a task on its own date allow.
    var askedLateStart: [Int: WallTime] = [:]
    /// The same for what followers that could stay early ask by their late dates.
    var askedByLateDates: [Int: WallTime] = [:]
    /// From the finish, the stop before what is left of a started task, how much longer that makes it, and where it ends.
    var restLate: [Int: (gap: Int, more: Int, end: WallTime)] = [:]
    /// From the finish, when a task with a later deadline has to finish for its start to be in time for what follows it.
    var neededFinish: [Int: WallTime] = [:]
    /// From the finish where links win, the latest what follows a started task with a date lets it finish where it was put.
    var restCeiling: [Int: WallTime] = [:]
    /// Those that finish later there than their early finish: they hold no As Soon As Possible task.
    var hasRest: Set<Int> = []
    /// From the finish where links win: As Soon As Possible tasks that aren't late, or lead to one through such tasks.
    var hasRoom: [Bool] = []
    /// How much longer fixed-duration tasks last at their early dates than at their late ones, for the work their people have.
    var keptLength: [Int: Int] = [:]
    /// From the finish, when a started task finishes; its early finish is where its links would let it.
    var startedFinish: [Int: WallTime] = [:]
    /// From the finish where links win: started tasks, and those a link from one of these holds past their late dates.
    var heldLate: [Bool] = []
    /// The late starts of those with a date that such a link moved before it.
    var gaveWay: [Int: WallTime] = [:]
    /// Late tasks a plan scheduled from its finish has at their early dates.
    var worksLate: Set<Int> = []
    var openLateFinish: [WallTime] = []
    /// From the finish with several critical paths: the earliest of these below each summary, before which none of its
    /// subtasks starts.
    var openGroupStart: [WallTime] = []
    /// Set once that pass has placed the plan: `lateStart` then holds where.
    var placedFromFinish = false
    /// Where the successors of an inactive task or summary see it: a zero-length task placed by its
    /// own links alone (SPEC 6.12).
    var shadow: [WallTime]
    /// Backwards, the latest that what follows it lets such a zero-length task be; nil when nothing does.
    var shadowLate: [WallTime?]
    /// How long what is left of a started task waits for its predecessors, and how much longer
    /// that makes it than its own splits do.
    var stops: [Int?]
    var stretched: [Int]
    /// When what is left of a fixed duration under way goes on, where its links have it wait.
    var goesOn: [Int: WallTime] = [:]
    /// Levelling: a fixed duration that grew stays grown.
    var keepsGrowth = false
    /// The late finish an elapsed task as late as possible lasts until once it is under way.
    var grownTo: [Int: WallTime] = [:]
    /// With several critical paths, the early finishes before tasks as late as possible moved.
    var firstFinish: [WallTime] = []
    /// Whether tasks as late as possible keep their late dates whatever their predecessors do now.
    var holdsPinned = false
    /// How long milestones under way have become (`holdMilestone`).
    var milestoneGrowth: [Int: Int] = [:]
    /// Not while levelling, where Project's lengths don't follow from the dates (H-143 Task 14, H-259 Task 11).
    var growsMilestones = false
    /// What follows some late ALAP tasks goes by these dates of theirs (`pinLateTasks`).
    var countedStart: [Int: WallTime] = [:]
    var countedFinish: [Int: WallTime] = [:]
    /// The tasks and summaries that do so: those that follow a pinned one, however far down.
    var followsPinned: [Bool] = []
    /// The task that has just got under way.
    var justStarted: Int?

    init(project: Project) {
        self.project = project
        facts = project.tasks.map(TaskFacts.init)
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
        isOff = inactive
        isInactive = (0..<count).map { inactive[$0] && !isSummary[$0] }
        isHollow = (0..<count).map { isSummary[$0] && !inactive[$0] && children[$0].allSatisfy { inactive[$0] } }
        shadowLate = Array(repeating: nil, count: count)

        let factory = ClockFactory(project: project)
        clocks = factory
        var indexByUID: [Int: Int] = [:]
        indexByUID.reserveCapacity(count)
        for index in 0..<count { indexByUID[project.tasks[index].uid] = index }
        var assignmentsOf = Array(repeating: [Int](), count: count)
        for (index, assignment) in project.assignments.enumerated() {
            if let task = indexByUID[assignment.taskUID] { assignmentsOf[task].append(index) }
        }
        self.assignmentsOf = assignmentsOf
        var resourceIndex: [Int: Int] = [:]
        for (index, resource) in project.resources.enumerated() { resourceIndex[resource.uid] = index }
        resourceOf = project.assignments.map { resourceIndex[$0.resourceUID] }
        var taskClock: [TaskClock] = []
        taskClock.reserveCapacity(count)
        for index in 0..<count {
            taskClock.append(factory.taskClock(project.tasks[index], assignments: assignmentsOf[index].map { project.assignments[$0] }))
        }
        self.taskClock = taskClock

        delays = project.tasks.map(\.levelingDelay)
        let start = project.startDate
        planStart = start
        earlyStart = Array(repeating: start, count: count)
        earlyFinish = Array(repeating: start, count: count)
        shownEarlyStart = Array(repeating: nil, count: count)
        delayBase = Array(repeating: project.startDate, count: count)
        shownEarlyFinish = Array(repeating: nil, count: count)
        linkedStart = Array(repeating: nil, count: count)
        linkedFinish = Array(repeating: nil, count: count)
        gateLinked = Array(repeating: false, count: count)
        gateWait = Array(repeating: nil, count: count)
        gateStart = Array(repeating: nil, count: count)
        gateFinish = Array(repeating: nil, count: count)
        lateStart = Array(repeating: start, count: count)
        lateFinish = Array(repeating: start, count: count)
        rollupFinishCeiling = Array(repeating: start, count: count)
        rollupFinishLinked = Array(repeating: false, count: count)
        rollupScheduledCeiling = Array(repeating: start, count: count)
        rollupEarlyCeiling = rollupScheduledCeiling
        rollupDateCeiling = Array(repeating: nil, count: count)
        scheduledStart = Array(repeating: start, count: count)
        scheduledFinish = Array(repeating: start, count: count)
        projectFinish = project.scheduleFromStart ? start : project.finishDate
        pinnedStart = Array(repeating: nil, count: count)
        pinnedFinish = Array(repeating: start, count: count)
        firstEarlyStart = Array(repeating: start, count: count)
        firstEarlyFinish = Array(repeating: start, count: count)
        finishDriven = Array(repeating: false, count: count)
        shadow = Array(repeating: start, count: count)
        stops = Array(repeating: nil, count: count)
        stretched = Array(repeating: 0, count: count)
        incoming = Array(repeating: [], count: count)
        outgoing = Array(repeating: [], count: count)

        for succ in 0..<count {
            for link in project.tasks[succ].predecessors {
                guard let pred = indexByUID[link.predecessorUID], pred != succ else {
                    warnings.append(PlanWarning("A link into “\(project.tasks[succ].name)” points at a task that is not in the plan or at the task itself; it is ignored.",
                                                kind: .unknownPredecessor(link.predecessorUID, successor: project.tasks[succ].uid)))
                    continue
                }
                let linkIndex = links.count
                links.append((pred, succ, LinkFacts(link)))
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
            followers = edges
            before = indegree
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
                    warnings.append(PlanWarning("The link from “\(predName)” to “\(succName)” is part of a loop and is ignored when scheduling.",
                                                kind: .loop(predecessor: project.tasks[link.pred].uid, successor: project.tasks[link.succ].uid)))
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

    func lagTime(_ link: LinkFacts, successor: Int) -> WorkingTime {
        // An elapsed task has no working calendar of its own, so its lag is counted on the
        // project calendar (X-017 Task 15: 1 day after 3 March 17:00 is 4 March 17:00).
        if link.lag.isElapsed { return clocks.elapsed }
        return facts[successor].duration.isElapsed ? clocks.projectTime : taskClock[successor].base
    }

    /// The lag in minutes. A percentage lag is that share of the predecessor's
    /// duration (Project run 2, K-004: SS+25% after a 3-day task is 6 hours).
    func lagMinutes(_ link: LinkFacts, predecessor: Int) -> Int {
        guard let percent = link.percentLag else { return link.lag.minutes }
        return Int(rounding: Double(percent.linkLag) * Double(minutes(predecessor)) / 100)
    }

    /// The lag a successor waits: none after an inactive task or summary, of whatever kind (K-005, SPEC 6.12). Only
    /// the own dates of an inactive one count it.
    func lagMinutes(_ link: LinkFacts, from pred: Int, to succ: Int) -> Int {
        isOff[pred] && !isOff[succ] ? 0 : lagMinutes(link, predecessor: pred)
    }

    /// The children that roll up into a summary: into an active one only those that are active, into an inactive one all (SPEC 6.12).
    func rollupChildren(_ task: Int) -> [Int] {
        isOff[task] ? children[task] : children[task].filter { !isOff[$0] }
    }

    /// Every task below a summary that is not a summary itself, inactive ones left out as in `rollupChildren`.
    func leafTasks(under task: Int) -> [Int] {
        rollupChildren(task).flatMap { isSummary[$0] ? leafTasks(under: $0) : [$0] }
    }

    /// Whether a task ends a chain: no successors of its own or through a summary above it.
    func endsChain(_ task: Int) -> Bool {
        var current: Int? = task
        while let index = current {
            if follows(index) { return false }
            current = parent[index]
        }
        return true
    }

    /// Whether every subtask of a summary is finished. One without an active subtask has nothing to finish.
    private func isFinishedSummary(_ summary: Int) -> Bool {
        !isHollow[summary] && children[summary].allSatisfy { isSummary[$0] ? isFinishedSummary($0) : isInactive[$0] || facts[$0].actualFinish != nil }
    }

    /// Whether anything that isn't finished follows a task or summary over a link of its own, or over one from its finish.
    func follows(_ task: Int, finishOnly: Bool = false) -> Bool {
        outgoing[task].contains {
            !ignoredLinks.contains($0) && !(finishOnly && links[$0].link.type.fromStart)
                && (isSummary[links[$0].succ] || facts[links[$0].succ].actualFinish == nil)
        }
    }

    func minutes(_ task: Int) -> Int { facts[task].duration.minutes }

    /// The duration plus the stops a split puts inside it (SPEC 6.15).
    func span(_ task: Int) -> Int { facts[task].span + stretched[task] }

    /// The minutes of a started task that are done.
    func done(_ task: Int) -> Int {
        facts[task].actualDuration ?? Int(rounding: Double(minutes(task)) * Double(facts[task].percentComplete) / 100)
    }

    /// Working minutes from a started task's start to where what is left of it starts, stops counted.
    /// `own` leaves out the stop at that very point.
    func reached(_ task: Int, own: Bool = false) -> Int {
        let done = done(task)
        let before = facts[task].splits.reduce(0) { $0 + ($1.offset < done ? $1.length : 0) }
        return own ? done + before : done + before + (stops[task] ?? facts[task].splits.reduce(0) { $0 + ($1.offset == done ? $1.length : 0) })
    }

    /// What is left of a started task waits for its predecessors, which splits it where its
    /// progress has got to (SPEC 6.5). `floor` is where its links let it start, `finishFloor`
    /// where its links and its date want it to finish.
    mutating func splitInProgress(_ task: Int, from start: WallTime, floor: WallTime?, finishFloor: WallTime?) {
        let hadStop = stops[task] != nil
        stops[task] = nil
        stretched[task] = 0
        let item = facts[task]
        // One that has done nothing only waits where it did before (SPEC 6.5, H-264 Task 6).
        guard project.splitsInProgressTasks, project.scheduleFromStart, floor != nil || finishFloor != nil, !item.isFinished,
              item.percentComplete > 0 || item.splits.contains(where: { $0.offset == 0 && $0.length > 0 }),
              !item.isFixedDuration, minutes(task) > 0, !item.duration.isElapsed else { return }
        let had = reached(task) - reached(task, own: true)
        var gap = wait(of: task, from: start, had: had, floor: floor, finishFloor: finishFloor)
        if had > 0 {
            // A stop its links made goes when they no longer ask for it (T-002). One that was there for
            // another reason stays: someone split the task here, or chose when it goes on.
            let before = datesBefore(task) ? floorsBefore(of: task) : nil
            if let before {
                if wait(of: task, from: start, had: had, floor: before.start, finishFloor: before.finish) != had { gap = max(gap, had) }
            } else if gap == 0 {
                gap = had
            }
        }
        guard gap != had || hadStop else { return }
        if gap != had {
            stops[task] = gap
            stretched[task] = gap - had
        }
        taskClock[task].gaps = span(task) - minutes(task)
        taskClock[task].setStops(splits(of: task), from: start)
        taskClock[task].underWay?.stop = gap
    }

    /// How long what is left of a started task waits, for these limits on its start and finish.
    /// `had` is the stop already there, which does not count.
    func wait(of task: Int, from start: WallTime, had: Int, floor: WallTime?, finishFloor: WallTime?) -> Int {
        if let underWay = taskClock[task].underWay { return wait(of: taskClock[task], from: start, done: underWay.done, floor: floor, finishFloor: finishFloor, due: dueWhereDatesWin(task)) }
        let clock = taskClock[task].parts[0]
        var gap = floor.map { max(0, clock.workingMinutes(from: finish(of: task, from: start, working: reached(task, own: true)), to: $0)) } ?? 0
        if let finishFloor {
            gap += max(0, clock.workingMinutes(from: finish(of: task, from: start, working: span(task) + gap - had), to: finishFloor))
        }
        return withinDate(gap, of: task, from: start, length: span(task) - had)
    }

    /// The same where people work on it at different times: what is left of it waits as one (PP-10).
    func wait(of clock: TaskClock, from start: WallTime, done: Int, floor: WallTime?, finishFloor: WallTime?, due: WallTime?) -> Int {
        let reached = clock.progress(from: start, done: done)
        func time(_ from: WallTime, _ to: WallTime) -> Int { ClockFactory.working(clock.parts.map { ($0, from, to) }, from: from, to: to) }
        var waiting = clock
        waiting.underWay = (done, floor.map { time(reached, $0) } ?? 0)
        func finish() -> WallTime { waiting.placed(from: start)?.assignments.map(\.finish).max() ?? start }
        if let finishFloor {
            // Days off of someone's can swallow part of it, so until it does finish then (H-553 Task 20).
            for _ in 0..<50 {
                let more = time(finish(), finishFloor)
                guard more > 0 else { break }
                waiting.underWay?.stop += more
            }
        }
        guard let stop = waiting.underWay?.stop, stop > 0 else { return 0 }
        return due.map { finish() > $0 } ?? false ? 0 : stop
    }

    /// The finish date a task is held to where dates win. Finish No Later Than doesn't hold one with a fixed or an elapsed
    /// duration (H-122 Task 13, H-697 Task 23), or one that only SF links ask to finish later (H-687 Task 40).
    func dueWhereDatesWin(_ task: Int) -> WallTime? {
        let item = facts[task], limit = item.constraint
        guard project.honorConstraints, limit.kind == .finishNoLaterThan || limit.kind == .mustFinishOn else { return nil }
        if limit.kind == .finishNoLaterThan && (lastsLonger(task) || !incoming[task].isEmpty && incoming[task].allSatisfy { links[$0].link.type == .startToFinish }) { return nil }
        return limit.date
    }

    /// Where dates win, a started task does not wait past the date it is due by: it goes straight on
    /// (PP-07, X-023 Task 13, H-006 Task 37).
    func withinDate(_ wait: Int, of task: Int, from start: WallTime, length: Int) -> Int {
        guard wait > 0, let date = dueWhereDatesWin(task) else { return wait }
        return taskClock[task].parts[0].workingMinutes(from: finish(of: task, from: start, working: length), to: date) < wait ? 0 : wait
    }

    /// How much longer a fixed-duration task under way lasts because a predecessor moved: it is not
    /// split, its duration takes in the wait (G-007, G-009). Only the move counts, by the dates the
    /// predecessors had before: what they asked for until then is in the duration already.
    mutating func grow(_ task: Int, from start: WallTime, floor: WallTime?, finishFloor: WallTime?) {
        let item = facts[task]
        stretched[task] = 0
        goesOn[task] = nil
        guard lastsLonger(task), project.splitsInProgressTasks, project.scheduleFromStart, floor != nil || finishFloor != nil,
              !item.isFinished, item.percentComplete > 0, minutes(task) > 0, item.splits.isEmpty, datesBefore(task) else { return }
        let clock = taskClock[task].parts[0]
        let before: (start: WallTime?, finish: WallTime?) = task == justStarted ? (nil, nil) : floorsBefore(of: task)
        var more = 0
        if let floor {
            more = max(0, clock.workingMinutes(from: SchedulingRun.later(before.start, finish(of: task, from: start, working: done(task))), to: floor))
        }
        let waits = more > 0
        if let finishFloor, before.finish.map({ finishFloor > $0 }) ?? true {
            more += max(0, clock.workingMinutes(from: finish(of: task, from: start, working: minutes(task) + more), to: finishFloor))
        }
        stretched[task] = withinDate(more, of: task, from: start, length: minutes(task))
        // Those on it wait too, until its links let them go on (G-009), but not where it has a Finish No Later Than date
        // (H-697 Task 23, H-761 Task 32).
        if waits, stretched[task] > 0, item.constraint.kind != .finishNoLaterThan { goesOn[task] = floor }
    }

    /// A milestone under way whose predecessors move on is split like any other task, but takes the move into its duration too,
    /// all of it still to do: at 50%, 27.5 hours later, it goes on then for 27.5 hours (H-004 Task 31, H-259 Task 11, H-264
    /// Task 6, H-359 Task 29, H-509 Task 6, H-526 Task 34).
    mutating func holdMilestone(_ task: Int, from start: WallTime, floor: WallTime?) {
        let item = facts[task]
        milestoneGrowth[task] = nil
        guard growsMilestones, minutes(task) == 0, !item.isManual, !item.isFinished, item.percentComplete > 0, task != justStarted, project.splitsInProgressTasks,
              project.scheduleFromStart, let asked = floor, asked > start, project.tasks[task].actualStart != nil else { return }
        let before = floorsBefore(of: task)
        let clock = taskClock[task].base
        let more = clock.workingMinutes(from: max(before.start ?? start, start), to: asked)
        guard more > 0 else { return }
        let stop = clock.workingMinutes(from: start, to: asked)
        milestoneGrowth[task] = more
        stops[task] = stop
        stretched[task] = stop + more
    }

    /// Whether a task under way takes a wait into its duration instead of being split: one with a fixed duration, or
    /// an elapsed one of any type (H-176 Task 2, H-269 Task 6, H-278 Task 12).
    func lastsLonger(_ task: Int) -> Bool { facts[task].isFixedDuration || facts[task].duration.isElapsed && !facts[task].isManual }

    /// Whether the plan holds the dates a task had before this run: one read without them has no length.
    func datesBefore(_ task: Int) -> Bool { project.tasks[task].finish > project.tasks[task].start }

    /// The limits a started task's links, those of the summaries above it and its date put on what
    /// is left of it, by the dates its predecessors had before this run.
    func floorsBefore(of task: Int) -> (start: WallTime?, finish: WallTime?) {
        var start: WallTime? = nil
        var finish = facts[task].constraint.kind == .finishNoEarlierThan ? facts[task].constraint.date : nil
        var holder: Int? = task
        while let row = holder {
            for index in incoming[row] where !ignoredLinks.contains(index) {
                let entry = links[index]
                let before = project.tasks[entry.pred]
                let limit = linkLimit(entry.link, from: entry.pred, to: row, start: before.start, finish: before.finish)
                if entry.link.type.toFinish { finish = SchedulingRun.later(finish, limit) } else { start = SchedulingRun.later(start, limit) }
            }
            holder = parent[row]
        }
        return (start, finish)
    }

    /// The date a link lets its successor start, or finish, no earlier than, for these dates of its predecessor.
    func linkLimit(_ link: LinkFacts, from pred: Int, to succ: Int, start: WallTime, finish: WallTime) -> WallTime {
        let time = lagTime(link, successor: succ)
        let lag = lagMinutes(link, from: pred, to: succ)
        switch link.type {
        case .finishToStart: return time.addWorking(finish, lag)
        case .startToStart, .startToFinish: return time.addWorking(start, lag)
        case .finishToFinish:
            // A lead ends at the end of working time, not at the next start (S-001).
            let moved = time.addWorking(finish, lag)
            return lag < 0 ? time.previousWorkingEnd(moved) : moved
        }
    }

    /// The task's splits, with the one that waiting for its predecessors makes.
    func splits(of task: Int) -> [TaskSplit] {
        guard let stop = stops[task] else { return facts[task].splits }
        let done = done(task)
        let others = facts[task].splits.filter { $0.offset != done }
        guard stop > 0 else { return others }
        let levelling = facts[task].splits.reduce(0) { $0 + ($1.offset == done ? $1.levelingLength : 0) }
        return (others + [TaskSplit(offset: done, length: stop, levelingLength: min(stop, levelling))]).sorted { $0.offset < $1.offset }
    }

    static func span(_ item: PlanTask) -> Int {
        let length = item.duration.minutes
        guard !item.splits.isEmpty, length > 0 else { return length }
        return length + item.splits.filter { $0.offset < length }.reduce(0) { $0 + $1.length }
    }

    func finish(of task: Int, from start: WallTime) -> WallTime {
        taskClock[task].finish(from: start, duration: span(task))
    }

    func finish(of task: Int, from start: WallTime, working minutes: Int) -> WallTime {
        minutes > 0 ? taskClock[task].finish(from: start, duration: minutes) : start
    }

    func start(of task: Int, toFinishAt finish: WallTime) -> WallTime {
        taskClock[task].latestStart(finishingBy: finish, duration: span(task))
    }

    /// The latest start that lets a task finish by `finish`. A fixed-duration task keeps its own
    /// calendar, but it must also leave each person the working time they have in it now
    /// (H-005 Tasks 3 and 24, H-020 Task 45, H-002 Task 20, H-007 Task 27).
    func latestStart(of task: Int, toFinishAt finish: WallTime) -> WallTime {
        var latest = start(of: task, toFinishAt: finish)
        if !project.scheduleFromStart { return latest }
        for person in taskClock[task].people {
            // Someone whose work was set before needs the time for that, no more (H-020 Task 45).
            let kept = taskClock[task].keptWork?.filter { $0.clock === person }.map(\.length).max() ?? .max
            latest = min(latest, person.addWorking(finish, -min(kept, person.workingMinutes(from: earlyStart[task], to: earlyFinish[task]))))
        }
        if taskClock[task].suppliesSeveral && facts[task].constraint.kind != .asLateAsPossible {
            // A material is there from the first person's start to the last one's finish, and needs as long before
            // the late finish (H-047 Task 1, H-056 Tasks 5 and 8, H-094 Task 35). A task that is as late as possible
            // starts when everyone can (H-399 Task 25).
            let parts = taskClock[task].parts
            let length = ClockFactory.working(parts.map { ($0, earlyStart[task], earlyFinish[task]) }, from: earlyStart[task], to: earlyFinish[task])
            latest = min(latest, ClockFactory.start(of: parts, toFinishAt: finish, minutes: length))
        }
        return latest
    }

    /// The finish that goes with a late start: each person on a fixed-duration task needs the working time they have
    /// in it now after that too (H-109 Task 27).
    func lateFinish(of task: Int, from start: WallTime) -> WallTime {
        var latest = finish(of: task, from: start)
        if !project.scheduleFromStart { return latest }
        for person in taskClock[task].people {
            let kept = taskClock[task].keptWork?.filter { $0.clock === person }.map(\.length).max() ?? .max
            let length = min(kept, person.workingMinutes(from: earlyStart[task], to: earlyFinish[task]))
            if length > 0 { latest = max(latest, person.addWorking(person.nextWorkingStart(start), length)) }
        }
        return latest
    }

    func normalizedStart(of task: Int, _ t: WallTime) -> WallTime {
        taskClock[task].start(from: t, duration: span(task))
    }

    /// A task's late finish as Project shows it: once it has started, no earlier than its actual
    /// start plus its duration (K-010: −6 hours of slack, late finish shown at the early finish).
    func shownLateFinish(_ task: Int) -> WallTime {
        guard !isSummary[task], facts[task].actualStart != nil, facts[task].actualFinish == nil else { return lateFinish[task] }
        // A manual one that isn't to start later ends when it was put (H-392 Task 8, H-552 Task 9, H-575 Task 6, H-598 Task 6).
        if facts[task].isManual && project.scheduleFromStart && lateStart[task] <= earlyStart[task] { return max(lateFinish[task], earlyFinish[task]) }
        return max(lateFinish[task], finish(of: task, from: lateStart[task]))
    }

    /// Whether a task finishes on a Finish No Earlier Than or Must Finish On date of its own.
    private func finishesOnDate(_ task: Int) -> Bool {
        let constraint = facts[task].constraint
        return (constraint.kind == .finishNoEarlierThan || constraint.kind == .mustFinishOn) && constraint.date == earlyFinish[task]
    }

    /// Whether both a person and a material are on a task with work to do.
    private func hasPersonAndMaterial(_ task: Int) -> Bool {
        var person = false, material = false
        for index in assignmentsOf[task] {
            let type = resourceOf[index].map { project.resources[$0].type }
            if type == .work { person = true } else if type == .material { material = true }
        }
        return person && material && minutes(task) > 0 && !facts[task].duration.isElapsed && !facts[task].isFixedDuration
    }

    /// Whether `placed` ends where a finish floor put it.
    func finishDrivenBy(_ placed: (WallTime, WallTime), floor: WallTime?) -> Bool { floor == placed.1 }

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
        for node in order { place(node) }
    }

    /// Levelling: how long each of a task's assignments waits after it.
    mutating func setWaits(_ waits: [Int], of task: Int) {
        if waits.count == taskClock[task].parts.count && (taskClock[task].waits != nil || waits.contains { $0 > 0 }) { taskClock[task].waits = waits }
    }

    /// The dates for a start floor and a finish floor: the later start wins, and a
    /// finish-driven task keeps the finish asked for, working time or not (S-026).
    func dates(of task: Int, _ startFloor: WallTime?, _ finishFloor: WallTime?) -> (WallTime, WallTime) {
        let fromStart = startFloor.map { taskClock[task].startsAsAsked ? $0 : normalizedStart(of: task, $0) }
        if let floor = finishFloor {
            let fromFinish = start(of: task, toFinishAt: floor)
            if fromStart == nil || fromFinish >= fromStart! { return (fromFinish, floor) }
        }
        let start = fromStart ?? normalizedStart(of: task, planStart)
        return (start, finish(of: task, from: start))
    }

    /// Where a task's levelling delay takes it from a start.
    private func delayed(_ task: Int, _ start: WallTime) -> WallTime {
        let delay = delays[task], clock = delay.isElapsed ? clocks.elapsed : taskClock[task].base
        return workStart(of: task, normalizedStart(of: task, clock.addWorking(start, delay.minutes)))
    }

    /// When the first person gets to work on a task that starts at `start`. A fixed duration starts by the task's own
    /// calendar, but its delay counts from there (H-015 Task 23, H-134 Task 18, H-136 Task 15, H-177 Task 25).
    private func workStart(of task: Int, _ start: WallTime) -> WallTime {
        guard facts[task].isFixedDuration, !facts[task].isManual else { return start }
        return assignmentsOf[task].compactMap { row in
            clocks.isScheduled(project.assignments[row], of: project.tasks[task]) ? clocks.clock(for: project.assignments[row], of: project.tasks[task]).nextWorkingStart(start) : nil
        }.min() ?? start
    }

    /// Works out one node's early dates; everything it follows has its own already.
    mutating func place(_ node: Int) {
        if node >= count {
            let task = node - count
            let kids = rollupChildren(task)
            guard let first = kids.first else {
                // Without an active subtask it stands where its own links and dates put it, from the start also a No Later Than
                // one, or at the plan's start (SPEC 6.12).
                let latest = project.scheduleFromStart && facts[task].constraint.kind == .finishNoLaterThan ? facts[task].constraint.date : nil
                let at = max(planStart, gateStart[task] ?? planStart, gateFinish[task] ?? planStart, latest ?? planStart)
                earlyStart[task] = at
                earlyFinish[task] = at
                return
            }
            var spanStart = earlyStart[first]
            var spanFinish = earlyFinish[first]
            for kid in kids.dropFirst() {
                spanStart = min(spanStart, earlyStart[kid])
                spanFinish = max(spanFinish, earlyFinish[kid])
            }
            // A manually scheduled summary counts with its own dates too, whatever its subtasks'.
            for kid in kids where isSummary[kid] && facts[kid].isManual {
                if let own = facts[kid].manualStart { spanStart = min(spanStart, own) }
                if let own = facts[kid].manualFinish { spanFinish = max(spanFinish, own) }
            }
            earlyStart[task] = spanStart
            earlyFinish[task] = spanFinish
            return
        }
        let task = node
        let item = facts[task]
        stretched[task] = 0

        if !isSummary[task] && item.isManual {
            var es = item.manualStart ?? item.start
            func finish(from start: WallTime) -> WallTime { taskClock[task].parts[0].counting(start).addWorking(start, span(task)) }
            var ef = item.manualFinish.map { max(es, $0) } ?? finish(from: es)
            if let actual = item.actualStart, actual != es {
                es = actual
                ef = finish(from: actual)
            }
            if let actual = item.actualFinish { ef = actual }
            earlyStart[task] = es
            earlyFinish[task] = ef
            return
        }

        // Links and the gate above. Each start-driven link gives a start floor; each
        // finish-driven one a finish the task must reach (SPEC 6.3).
        var startFloor: WallTime? = nil
        var finishFloor: WallTime? = nil
        var linked = false
        if let p = parent[task] {
            startFloor = gateStart[p]
            finishFloor = gateFinish[p]
            linked = gateLinked[p]
        }
        var finishLinkBeforeStart = false
        /// What the links alone ask for, without the dates of the summaries above.
        var linkStart = parent[task].flatMap { gateWait[$0] }
        var linkFinish: WallTime? = nil
        let counts = !followsPinned.isEmpty && followsPinned[task]
        // From the finish, one that can stay at its early dates starts with a predecessor whose FF or SF link has a lead (SPEC 6.11).
        let countsLeads = placedFromFinish && !isSummary[task] && isStill(task)
        var leadStart: WallTime? = nil, otherFinish: WallTime? = nil
        for linkIndex in incoming[task] where !ignoredLinks.contains(linkIndex) {
            let entry = links[linkIndex]
            // An inactive predecessor counts as zero-length where its links put it, but not for another inactive one (SPEC 6.12).
            let passes = isOff[entry.pred] && !isOff[task]
            let predStart = passes ? shadow[entry.pred] : counts ? countedStart[entry.pred] ?? startForLinks(entry.pred) : startForLinks(entry.pred)
            let predFinish = passes ? shadow[entry.pred] : counts ? countedFinish[entry.pred] ?? finishForLinks(entry.pred) : finishForLinks(entry.pred)
            let limit = linkLimit(entry.link, from: entry.pred, to: task, start: predStart, finish: predFinish)
            if entry.link.type == .finishToFinish && !isSummary[task] && project.scheduleFromStart && item.actualStart == nil
                && start(of: task, toFinishAt: limit) < planStart {
                // A finish-to-finish link that would start the task before the project does doesn't count
                // (H-093 Task 4, H-103 Task 7, H-284 Task 20).
                continue
            }
            linked = true
            if countsLeads && entry.link.type.toFinish && lagMinutes(entry.link, from: entry.pred, to: task) < 0 {
                leadStart = SchedulingRun.later(leadStart, predStart)
                // A started one's finish counts all the same (H-010 Task 15).
                if facts[entry.pred].actualStart != nil { otherFinish = SchedulingRun.later(otherFinish, limit) }
            } else if entry.link.type.toFinish {
                otherFinish = SchedulingRun.later(otherFinish, limit)
            }
            if entry.link.type.toFinish {
                finishFloor = SchedulingRun.later(finishFloor, limit)
                linkFinish = SchedulingRun.later(linkFinish, limit)
                if entry.link.type == .finishToFinish && !isSummary[task] && start(of: task, toFinishAt: limit) < planStart { finishLinkBeforeStart = true }
            } else {
                startFloor = SchedulingRun.later(startFloor, limit)
                linkStart = SchedulingRun.later(linkStart, limit)
            }
        }
        let kind = item.constraint.kind
        let date = item.constraint.date
        if isSummary[task] {
            if item.isManual && project.scheduleFromStart {
                // A manually scheduled summary is where it was put, whatever it follows, and its
                // subtasks start no earlier than that (PM-41, PM-42).
                startFloor = item.manualStart ?? startFloor
                finishFloor = nil
                linkStart = nil
                linked = item.manualStart != nil || linked
            }
            if let date {
                switch kind {
                case .startNoEarlierThan, .mustStartOn: startFloor = SchedulingRun.later(startFloor, date)
                case .finishNoEarlierThan, .mustFinishOn: finishFloor = SchedulingRun.later(finishFloor, date)
                default: break
                }
            }
            if !openGroupStart.isEmpty { startFloor = SchedulingRun.later(startFloor, openGroupStart[task]) }
            gateStart[task] = startFloor
            gateFinish[task] = finishFloor
            gateLinked[task] = linked
            gateWait[task] = linkStart
            if isOff[task] { shadow[task] = shadowTime(of: task) }
            return
        }
        // An FS or SS link of its own or of a summary above it.
        let startLinked = startFloor != nil
        // The project start holds a task without links, and one a finish-to-finish link
        // would start before it; other links may start a task before the project does
        // (X-010 Task 19, S-021 Task C, against X-012 Task 17).
        // From the finish, nothing starts before the plan (S-020, S-022 Task B) but one with only a Finish No Earlier Than date
        // (H-203 Task 11, H-492 Task 20).
        // A task of its own with an earliest date is placed by the date, even before the project starts.
        let placedByDate = !linked && date != nil && (kind == .startNoEarlierThan || kind == .finishNoEarlierThan || kind == .mustFinishOn)
        let isStartAsked = startFloor != nil || kind == .startNoEarlierThan
        // Nor does the plan's start hold an inactive one there that is as late as it can be before that (SPEC 6.12).
        let opening = opensEarlier && isOff[task] ? min(planStart, lateStart[task]) : planStart
        if (!linked && !placedByDate) || finishLinkBeforeStart || !project.scheduleFromStart && !(placedByDate && kind == .finishNoEarlierThan) { startFloor = SchedulingRun.later(startFloor, opening) }
        if kind == .startNoEarlierThan, let date { startFloor = SchedulingRun.later(startFloor, date) }
        if !startLinked && !openGroupStart.isEmpty && (kind == .asLateAsPossible || kind == .startNoLaterThan || kind == .finishNoLaterThan || kind == .startNoEarlierThan) {
            // With several critical paths each chain has its own: one that starts late starts it late (SPEC 6.11).
            startFloor = SchedulingRun.later(startFloor, openLateStart[task])
        }

        var es: WallTime
        var ef: WallTime
        // Whether its links have it finish later than its levelling delay does, and what the delay counts from if not `es`.
        var isPastDelay = false, countsFrom: WallTime? = nil
        linkedStart[task] = nil
        linkedFinish[task] = nil
        // From the finish, a Must Start On or Must Finish On task is on its date even where links win
        // (H-001 Tasks 3, 6 and 15, H-010 Task 10, H-021 Task 3, H-022 Task 6, PS-20, PS-21).
        let fixed = !project.scheduleFromStart && (kind == .mustStartOn || kind == .mustFinishOn)
        // There a No Later Than date is met by going to the late dates; the early ones follow the links (DF-23 Limited 7).
        let free = !project.scheduleFromStart && (kind == .startNoLaterThan || kind == .finishNoLaterThan)
        if let date, project.honorConstraints || fixed, kind.isHard, !free {
            // The date wins over the links; the slack still counts from where they ask.
            (es, ef) = dates(of: task, startFloor, finishFloor)
            let asked = (es, ef)
            switch kind {
            case .mustStartOn:
                // From the finish it is shown early at the next working time, unless its late dates keep it on the date (FN-12 Late).
                es = placedFromFinish && !project.honorConstraints && lateStart[task] < date ? normalizedStart(of: task, date) : date
                ef = finish(of: task, from: date)
            case .mustFinishOn:
                es = start(of: task, toFinishAt: date)
                ef = date
            case .startNoLaterThan:
                // Links that only set its finish don't move its start; the slack still counts what
                // they ask for (H-017 Task 23, H-015 Tasks 11 and 13).
                (es, ef) = dates(of: task, startFloor, nil)
                // The date is kept as typed, also outside working time (H-007 Task 15, H-032 Tasks 31 and 40).
                if es > date { es = date; ef = finish(of: task, from: date) }
            default: // finish no later than
                let limit = start(of: task, toFinishAt: date)
                if es >= limit && ef >= date { es = limit; ef = date }
            }
            if !project.honorConstraints && !heldLate.isEmpty && linked && item.actualStart == nil {
                // What can't move earlier for it does move it (H-024 Tasks 16 and 24, H-034 Task 44, H-096 Task 10).
                let (start, finish) = heldFloors(task)
                if start != nil || finish != nil {
                    let moved = dates(of: task, start, finish)
                    // With multiple critical paths its other links count too then (H-251 Task 15).
                    if moved.0 > es { (es, ef) = project.multipleCriticalPaths ? asked : moved }
                }
            }
            if linked && asked.0 > es {
                // Counted on the task's calendar, whatever its resources' (X-023 Task 23).
                let floor = startFloor.map { minutes(task) > 0 && !item.duration.isElapsed ? taskClock[task].base.nextWorkingStart($0) : $0 }
                linkedFinish[task] = finishDrivenBy(asked, floor: finishFloor) ? asked.1 : nil
                linkedStart[task] = linkedFinish[task] != nil ? asked.0 : floor.map { max(es, min($0, asked.0)) } ?? asked.0
            }
        } else if kind == .mustStartOn, let date {
            // The links win over the date, which then works like Start No Earlier Than,
            // kept as typed even outside working time (X-010 Task 35). A task only
            // finish-driven links place ignores it (S-040, X-005 Task 5).
            if let floor = startFloor {
                if date >= floor {
                    es = date
                    ef = finish(of: task, from: es)
                    if let limit = finishFloor {
                        // Slack still counts what a finish-driven link asks for (X-003 Task 24).
                        let asked = start(of: task, toFinishAt: limit)
                        if asked > es { linkedStart[task] = asked }
                    }
                } else {
                    (es, ef) = dates(of: task, floor, finishFloor)
                }
            } else {
                (es, ef) = dates(of: task, nil, finishFloor)
                if project.scheduleFromStart, let asked = finishFloor {
                    // The date counts once a delay has it finish late enough (H-248 Task 9, H-269 Task 3).
                    let start = workStart(of: task, normalizedStart(of: task, date))
                    countsFrom = start
                    if delays[task].minutes > 0 {
                        if finish(of: task, from: delayed(task, start)) >= asked { (es, ef) = (start, finish(of: task, from: start)) } else { isPastDelay = true }
                    }
                }
            }
        } else {
            // Must Finish On gives way to a link that sets its start, also when that has it finish
            // earlier (S-014 Task B, H-005 Task 5, H-008 Tasks 11 and 38), not to finish links alone (PS-08).
            let linkedFloor = finishFloor
            if kind == .finishNoEarlierThan || (kind == .mustFinishOn && !startLinked), let date { finishFloor = SchedulingRun.later(finishFloor, date) }
            // From the finish, one with a Start No Later Than date doesn't wait for a finish its links ask for, even
            // where links win (H-034 Task 11, H-100 Task 34, H-145 Task 28, H-147 Task 16, H-164 Task 12, H-178 Task 8, S-038).
            // It does for a task that can't move earlier once its start links make it late too (H-1068 Task 11; not H-178 Task 8).
            if free && kind == .startNoLaterThan { finishFloor = !heldLate.isEmpty && startFloor.map { $0 > lateStart[task] } == true ? heldFloors(task).1 : nil }
            (es, ef) = dates(of: task, startFloor, finishFloor)
            if let leadStart, lateStart[task] >= es {
                if kind == .finishNoEarlierThan, let date { otherFinish = SchedulingRun.later(otherFinish, date) }
                let led = dates(of: task, SchedulingRun.later(startFloor, leadStart), otherFinish)
                if led.0 <= lateStart[task] { (es, ef) = led }
            }
            if isStartAsked, project.scheduleFromStart, linkedFloor != nil || kind == .mustFinishOn {
                // A delay counts from where what sets its start puts the task, or its own earliest finish date, as long
                // as it then finishes late enough for its links (H-192 Tasks 31 and 41, H-224 Task 29, H-238 Task 6).
                let base = workStart(of: task, dates(of: task, startFloor, kind == .finishNoEarlierThan ? date : nil).0)
                countsFrom = base
                if delays[task].minutes > 0 {
                    es = base
                    // One that Must Finish On a date counts from there while its delay is shorter (H-119 Task 22).
                    if kind == .mustFinishOn, let date, finish(of: task, from: delayed(task, base)) < date {
                        es = workStart(of: task, dates(of: task, startFloor, date).0)
                    }
                    if let linkedFloor, finish(of: task, from: delayed(task, es)) < linkedFloor {
                        (es, ef) = dates(of: task, startFloor, linkedFloor)
                        isPastDelay = true
                    }
                }
            }
            if kind == .mustFinishOn && project.scheduleFromStart && ef == date && es < ef {
                // The date only says when it starts; it finishes when its work does (H-028 Task 1, H-045 Task 47
                // and H-074 Task 1: a date at the weekend; H-064 Task 10 and H-081 Task 9: before days off).
                ef = finish(of: task, from: es)
            }
        }
        shownEarlyStart[task] = nil
        shownEarlyFinish[task] = nil
        delayBase[task] = countsFrom ?? workStart(of: task, normalizedStart(of: task, es))
        if let levelsTo, project.scheduleFromStart, levelsTo.tasks.contains(task) {
            let first = workStart(of: task, normalizedStart(of: task, levelsTo.moment))
            delays[task] = PlanDuration(minutes: max(0, first.minutes - delayBase[task].minutes), unit: .days, isElapsed: true)
        }
        let delay = delays[task]
        if isPastDelay {
            // Its links have it finish later than its delay does: it goes where they ask, and is shown early its
            // delay before that, working time or not (H-163 Task 22, PL-33 Task 21).
            shownEarlyStart[task] = delay.isElapsed ? es.adding(minutes: -delay.minutes) : taskClock[task].base.addWorking(es, -delay.minutes)
        } else if delay.minutes > 0 {
            if countsFrom == nil { es = delayBase[task] }
            shownEarlyStart[task] = es
            let first = es
            es = delayed(task, es)
            // Where dates win, its delay takes it no further than its latest date (PL-22, PL-23, H-015 Task 9).
            if project.honorConstraints, let date, kind == .startNoLaterThan || kind == .finishNoLaterThan {
                es = max(first, min(es, kind == .startNoLaterThan ? normalizedStart(of: task, date) : start(of: task, toFinishAt: date)))
            }
            ef = finish(of: task, from: es)
        }
        if let pinned = pinnedStart[task] {
            if project.scheduleFromStart {
                shownEarlyStart[task] = firstEarlyStart[task]
                shownEarlyFinish[task] = firstEarlyFinish[task]
            }
            if pinned > es || holdsPinned {
                es = pinned
                ef = pinnedFinish[task]
            }
        }
        if placedFromFinish && !isInactive[task] && lateStart[task] < es
            && (taskClock[task].base.workingMinutes(from: lateStart[task], to: es) == 0 || normalizedStart(of: task, lateStart[task]) == es) {
            // From the finish, a task keeps the start the late dates gave it, working time
            // or not (S-015 Task A: 07:00 on a calendar that starts at 08:00), and the one its links gave it when that
            // is earlier still (PP-27 Build, H-001 Tasks 2 and 5, H-157 Task 2: 17:00).
            es = startFloor.map { min($0, lateStart[task]) } ?? lateStart[task]
        }
        if let actual = item.actualStart {
            let ownFinish = linkFinish
            if kind == .finishNoEarlierThan, let date { linkFinish = SchedulingRun.later(linkFinish, date) }
            splitInProgress(task, from: actual, floor: linkStart, finishFloor: grownTo[task].map { SchedulingRun.later(linkFinish, $0) } ?? linkFinish)
            if lastsLonger(task) { grow(task, from: actual, floor: linkStart, finishFloor: linkFinish) }
            holdMilestone(task, from: actual, floor: linkStart)
            if let latest = grownTo[task], lastsLonger(task) {
                stretched[task] = max(stretched[task], taskClock[task].parts[0].workingMinutes(from: actual, to: latest) - minutes(task))
            }
            if placedFromFinish { holdRestLate(task) }
            es = actual
            ef = finish(of: task, from: actual)
            // Where dates win it doesn't wait for a link that has it finish later, but is that late (H-139 Task 16,
            // H-182 Task 5, H-252 Task 9, H-284 Task 13).
            if kind == .mustFinishOn || kind == .finishNoLaterThan, project.honorConstraints && project.scheduleFromStart,
               let linkFinish, linkFinish > ef { linkedFinish[task] = linkFinish }
            // It finishes at the very time asked for when no working time of its people lies in between (H-131 Task 34), but from the
            // finish it stays where it is then (H-545 Task 8), unless it must finish on a date (H-477 Task 9).
            if !placedFromFinish || kind == .mustFinishOn, let linkFinish, linkFinish > ef, taskClock[task].base.workingMinutes(from: ef, to: linkFinish) == 0
                || project.scheduleFromStart && taskClock[task].parts.allSatisfy({ $0.workingMinutes(from: ef, to: linkFinish) == 0 }) { ef = linkFinish }
            // So does one that must finish on a date outside working time where dates win, unless its links ask for later
            // (H-744 Task 5; not H-182 Task 5, H-586 Task 12).
            if kind == .mustFinishOn, project.honorConstraints && project.scheduleFromStart, let date, date > ef, linkStart.map({ $0 < date }) ?? true, linkFinish.map({ $0 <= date }) ?? true,
               taskClock[task].base.workingMinutes(from: ef, to: date) == 0 { ef = date }
            if placedFromFinish && item.actualFinish == nil && kind != .mustFinishOn, let asked = ownFinish.flatMap({ $0 > ef ? $0 : nil }) ?? [linkStart, linkFinish].compactMap({ $0 }).max(), asked > ef {
                // From the finish it is shown to finish no earlier than its links ask, and what follows it waits
                // for that (H-024 Task 8, H-096 Task 3); it stays where it is. Where its own FF and SF links ask for more
                // than its work does, they alone decide (H-938 Task 12).
                startedFinish[task] = ef
                ef = asked
            }
        }
        if let actual = item.actualFinish {
            ef = actual
            if item.actualStart == nil, actual < es { es = start(of: task, toFinishAt: actual) }
        }
        if item.actualStart != nil || item.actualFinish != nil { shownEarlyStart[task] = nil; shownEarlyFinish[task] = nil }
        keptLength[task] = nil
        if let people = taskClock[task].keptWork, es != project.tasks[task].start {
            var isEarlier = false
            if let finishFloor, ef == finishFloor, !project.scheduleFromStart || item.constraint.kind != .asLateAsPossible {
                // Where its finish is what is asked for, it starts early enough for that (H-034 Task 22, H-099 Task 20). From the start it
                // then lasts that much longer (H-119 Task 38, H-264 Tasks 2 and 10, H-611 Task 23; not H-086 Task 19, as late as possible).
                let early = min(es, SchedulingRun.later(startFloor, people.map { $0.clock.addWorking(ef, -$0.length) }.min() ?? es))
                isEarlier = early < es && project.scheduleFromStart
                es = early
            }
            // A fixed-duration task that moves lasts until its people have done the work they had.
            let end = people.map { $0.clock.addWorking($0.clock.nextWorkingStart(es), $0.length) }.max() ?? ef
            if end > ef || isEarlier {
                ef = max(ef, end)
                let more = taskClock[task].base.workingMinutes(from: es, to: ef) - minutes(task)
                // From the finish that shows in its early dates; it only lasts longer when it is put there (H-034 Task 22, H-308 Task 17).
                if keepsGrowth {
                    facts[task].duration.minutes += more
                    facts[task].span += more
                } else if project.scheduleFromStart { stretched[task] = more } else { keptLength[task] = more }
            }
        }
        if !heldLate.isEmpty && !item.isManual && !isInactive[task] && item.actualStart == nil && item.actualFinish == nil && lateStart[task] < es,
           kind == .startNoEarlierThan || kind == .mustStartOn || kind == .mustFinishOn || kind == .finishNoEarlierThan,
           isNeededBeforeDate(task), gaveWay[task] != nil || isHeld(task, start: lateStart[task], finish: lateFinish[task]) {
            // One needed before its date that can't go there for a task that can't move goes to where that lets it (H-496 Task 5),
            // also when it then has until later.
            let (start, finish) = heldFloors(task), late = gaveWay[task] ?? lateStart[task]
            let moved = dates(of: task, SchedulingRun.later(start, late), finish)
            if moved.0 < es { (es, ef) = moved; gaveWay[task] = late }
        }
        earlyStart[task] = es
        earlyFinish[task] = ef
        finishDriven[task] = ef != finish(of: task, from: es)
        if !heldLate.isEmpty {
            heldLate[task] = item.actualStart != nil || item.actualFinish != nil
                || !item.isManual && !isInactive[task] && lateStart[task] < es && isHeld(task, start: lateStart[task], finish: lateFinish[task])
        }
        if isOff[task] { shadow[task] = shadowTime(of: task) }
    }

    /// The latest start and finish asked by links, the task's own or its summaries', from tasks that can't move earlier.
    private func heldFloors(_ task: Int, aboveToo: Bool = true) -> (WallTime?, WallTime?) {
        var first: WallTime? = nil, last: WallTime? = nil
        var above: Int? = task
        while let row = above {
            for index in incoming[row] where holds(index) {
                let entry = links[index]
                let limit = linkLimit(entry.link, from: entry.pred, to: row, start: facts[entry.pred].actualStart ?? earlyStart[entry.pred], finish: earlyFinish[entry.pred])
                if entry.link.type.toFinish { last = SchedulingRun.later(last, limit) } else { first = SchedulingRun.later(first, limit) }
            }
            above = aboveToo ? parent[row] : nil
        }
        return (first, last)
    }

    /// Whether a link of the task's own from one that can't move earlier asks for more than these dates.
    private func isHeld(_ task: Int, start: WallTime, finish: WallTime) -> Bool {
        // With multiple critical paths a Finish No Earlier Than one is held only where its early dates are (H-1074 Task 30; not H-760 Task 11).
        let needsAll = project.multipleCriticalPaths && facts[task].constraint.kind == .finishNoEarlierThan
        let isOnDate = facts[task].constraint.kind == .startNoLaterThan && start == facts[task].constraint.date && !project.multipleCriticalPaths
        return incoming[task].contains { index in
            guard holds(index) else { return false }
            let entry = links[index]
            // An As Soon As Possible task is held by another that was put early, whatever the link asks (H-126 Task 22, H-496 Task 29).
            if isOpen(task) && !isSummary[entry.pred] && facts[entry.pred].actualStart == nil && facts[entry.pred].actualFinish == nil { return true }
            // A Start No Later Than one that would be on its date is held however little the link asks (H-158 Tasks 9 and 31), but not
            // by an SF link or by a summary's FF one, nor with multiple critical paths (H-077, H-256).
            if isOnDate && entry.link.type != .startToFinish && !(isSummary[entry.pred] && entry.link.type == .finishToFinish) { return true }
            let limit = linkLimit(entry.link, from: entry.pred, to: task, start: facts[entry.pred].actualStart ?? earlyStart[entry.pred], finish: isOpen(task) && isAskedToStart(entry.pred) ? startedFinish[entry.pred]! : earlyFinish[entry.pred])
            if needsAll && (entry.link.type.toFinish ? earlyFinish[task] : earlyStart[task]) > limit { return false }
            return (entry.link.type.toFinish ? finish : start) < limit
        }
    }

    /// Whether a task with a date is needed before that (H-251 Task 15 isn't).
    private func isNeededBeforeDate(_ task: Int) -> Bool {
        guard let date = facts[task].constraint.date else { return false }
        let kind = facts[task].constraint.kind
        return lateStart[task] < (kind == .mustStartOn || kind == .startNoEarlierThan ? date : start(of: task, toFinishAt: date))
    }

    /// Whether a task with a date for its start, or one it must finish on, turns out to be needed before it once the late dates are known.
    private func gaveWayLate(_ task: Int) -> Bool {
        let item = facts[task]
        return [.startNoEarlierThan, .finishNoEarlierThan, .mustStartOn, .mustFinishOn].contains(item.constraint.kind) && !isSummary[task] && !item.isManual && !isInactive[task] && item.actualStart == nil && item.actualFinish == nil
            && lateStart[task] < earlyStart[task] && isHeld(task, start: lateStart[task], finish: lateFinish[task])
    }

    /// Whether an FS link of its own from a task put before its early dates asks a started As Soon As Possible task to start after
    /// it finishes. That holds no As Soon As Possible task after it (H-096 Task 4, H-251 Task 9), but it does when that one
    /// must start or finish on its date (DF-26 Begun).
    private func isAskedToStart(_ task: Int) -> Bool {
        guard let own = startedFinish[task], facts[task].constraint.kind == .asSoonAsPossible else { return false }
        return incoming[task].contains { index in
            let entry = links[index]
            return !ignoredLinks.contains(index) && entry.link.type == .finishToStart && facts[entry.pred].constraint.kind != .mustStartOn && facts[entry.pred].constraint.kind != .mustFinishOn && linkLimit(entry.link, from: entry.pred, to: task, start: earlyStart[entry.pred], finish: earlyFinish[entry.pred]) > own && lateStart[entry.pred] < earlyStart[entry.pred]
        }
    }

    /// Whether a link comes from a task that can't move earlier, and holds its successor for it. A summary holds no Finish No Later
    /// Than one (H-308 Task 9, H-977 Task 43), and its finish doesn't hold the finish of a Must Finish On one (H-178 Task 42).
    private func holds(_ index: Int) -> Bool {
        let entry = links[index]
        guard !ignoredLinks.contains(index), cannotMove(entry.pred), !(hasRest.contains(entry.pred) && isOpen(entry.succ)) else { return false }
        guard isSummary[entry.pred] else { return true }
        let kind = facts[entry.succ].constraint.kind
        return kind != .finishNoLaterThan && !(kind == .mustFinishOn && entry.link.type == .finishToFinish)
    }

    private func cannotMove(_ pred: Int) -> Bool {
        !isOff[pred] && (heldLate[pred] || isSummary[pred] && facts[pred].actualStart != nil)
    }

    /// Where a task's links see it: a manually scheduled summary has the dates it was given, whatever
    /// its subtasks' (PM-30, PM-41).
    func startForLinks(_ task: Int) -> WallTime {
        if delays[task].minutes < 0 && !isSummary[task] { return earlyStart[task].adding(minutes: -delays[task].minutes) }
        return isSummary[task] && facts[task].isManual && project.scheduleFromStart ? facts[task].manualStart ?? earlyStart[task] : earlyStart[task]
    }

    func finishForLinks(_ task: Int) -> WallTime {
        // Levelling from the finish leaves the task's early dates, but what follows it waits for the delay too
        // (PL-53 to PL-56: two days earlier, and its follower's early start two days later).
        if delays[task].minutes < 0 && !isSummary[task] { return earlyFinish[task].adding(minutes: -delays[task].minutes) }
        return isSummary[task] && facts[task].isManual && project.scheduleFromStart ? facts[task].manualFinish ?? earlyFinish[task] : earlyFinish[task]
    }

    /// Where the successors of an inactive task or summary see it: zero-length, placed by its links
    /// alone, not by a summary's constraint (Project run 2: K-001, K-010, K-016) or links (SPEC 6.12).
    func shadowTime(of task: Int) -> WallTime {
        var at = planStart
        for linkIndex in incoming[task] where !ignoredLinks.contains(linkIndex) {
            let entry = links[linkIndex]
            let isPassed = isOff[entry.pred]
            let predStart = isPassed ? shadow[entry.pred] : earlyStart[entry.pred]
            let predFinish = isPassed ? shadow[entry.pred] : earlyFinish[entry.pred]
            let time = lagTime(entry.link, successor: task)
            let lag = isPassed ? 0 : lagMinutes(entry.link, predecessor: entry.pred)
            switch entry.link.type {
            case .finishToStart, .finishToFinish: at = max(at, time.addWorking(predFinish, lag))
            case .startToStart, .startToFinish: at = max(at, time.addWorking(predStart, lag))
            }
        }
        return at
    }

    // MARK: Backward pass (SPEC 6.7)

    /// A start with the task's levelling delay taken off.
    func beforeDelay(_ start: WallTime, of task: Int) -> WallTime {
        let delay = facts[task].levelingDelay
        return (delay.isElapsed ? clocks.elapsed : taskClock[task].base).addWorking(start, -delay.minutes)
    }

    mutating func backwardPass() {
        var all: [Bool] = []
        backwardPass(over: &all, sources: [])
    }

    /// With `stale`, only over the nodes marked in it and what they change; it comes back with every node gone over.
    mutating func backwardPass(over stale: inout [Bool], sources: [[Int]]) {
        let isPartial = !stale.isEmpty
        if !isPartial {
            for task in 0..<count {
                rollupFinishCeiling[task] = projectFinish
                rollupScheduledCeiling[task] = projectFinish
                rollupEarlyCeiling[task] = projectFinish
                rollupDateCeiling[task] = nil
                lateStart[task] = earlyStart[task]
                lateFinish[task] = projectFinish
            }
        }
        let multiple = project.multipleCriticalPaths && project.scheduleFromStart
        let fromFinish = !project.scheduleFromStart && !placingFromFinish
        if fromFinish && !isPartial { hasRoom = Array(repeating: false, count: 2 * count) }
        for node in order.reversed() {
            if isPartial && !stale[node] { continue }
            let isTask = node < count && !isSummary[node]
            let was = isPartial && isTask ? (scheduledStart[node], scheduledFinish[node], lateStart[node], lateFinish[node]) : nil
            let wasPassed = was == nil ? nil : shadowLate[node]
            defer {
                var changed = was == nil
                if fromFinish && isTask {
                    placeFromFinish(node)
                    let had = hasRoom[node]
                    // So does one with a date that a started task holds to its early dates (H-158 Task 31, H-619 Task 4, H-1043 Task 13).
                    hasRoom[node] = staysEarly(node) || wasPutEarly(node) && !isOpen(node) && !keepsEarlyDates(node) || leadsToRoom(node)
                    changed = changed || had != hasRoom[node]
                }
                if isPartial, changed || was! != (scheduledStart[node], scheduledFinish[node], lateStart[node], lateFinish[node]) || wasPassed != shadowLate[node] {
                    for source in sources[node] { stale[source] = true }
                }
            }
            if node < count && isSummary[node] {
                let kids = rollupChildren(node)
                guard let first = kids.first else {
                    // Without an active subtask it can be as late as what follows it allows, from the finish where that is scheduled (SPEC 6.12).
                    let ceiling = !fromFinish ? rollupFinishCeiling[node] : hasRoom[count + node] ? rollupEarlyCeiling[node] : rollupScheduledCeiling[node]
                    let latest = shadowLate[node].map { min($0, ceiling) } ?? ceiling
                    lateStart[node] = latest
                    lateFinish[node] = latest
                    if fromFinish {
                        scheduledStart[node] = latest
                        scheduledFinish[node] = latest
                    }
                    continue
                }
                if fromFinish { hasRoom[node] = kids.contains { hasRoom[$0] } }
                // A manually scheduled subtask counts by its own dates, not by its late ones.
                func stays(_ kid: Int) -> Bool { project.scheduleFromStart && facts[kid].isManual && !isSummary[kid] }
                var spanStart = stays(first) ? earlyStart[first] : lateStart[first]
                var spanFinish = stays(first) ? earlyFinish[first] : shownLateFinish(first)
                for kid in kids.dropFirst() {
                    spanStart = min(spanStart, stays(kid) ? earlyStart[kid] : lateStart[kid])
                    spanFinish = max(spanFinish, stays(kid) ? earlyFinish[kid] : shownLateFinish(kid))
                }
                // A manually scheduled summary counts with its own dates too, as it does going forwards.
                for kid in kids where project.scheduleFromStart && isSummary[kid] && facts[kid].isManual {
                    if let own = facts[kid].manualStart { spanStart = min(spanStart, own) }
                    if let own = facts[kid].manualFinish { spanFinish = max(spanFinish, own) }
                }
                lateStart[node] = spanStart
                lateFinish[node] = spanFinish
                if fromFinish {
                    var start: WallTime? = nil, finish: WallTime? = nil
                    for kid in kids {
                        let early = !isSummary[kid] && hasRoom[node] && isOpen(kid) && !keepsEarlyDates(kid)
                        start = SchedulingRun.earlier(start, early ? earlyStart[kid] : scheduledStart[kid])
                        finish = SchedulingRun.later(finish, early ? earlyFinish[kid] : scheduledFinish[kid])
                    }
                    scheduledStart[node] = start ?? spanStart
                    scheduledFinish[node] = finish ?? spanFinish
                }
                continue
            }
            let task = node >= count ? node - count : node
            let item = facts[task]
            if fromFinish && node >= count { hasRoom[node] = leadsToRoom(node) }
            if isPartial && node < count { neededFinish[task] = nil }
            var finishCeiling = projectFinish
            var startCeiling: WallTime? = nil
            // What SS and SF followers ask of a Finish No Earlier Than task, and whether an FS or FF one asks anything.
            var heldStart: WallTime? = nil
            var finishLinked = parent[task].map { rollupFinishLinked[$0] } ?? false
            var limited = false
            var finishDate: WallTime? = nil
            // An inactive task passes on what its successors ask, not the plan's finish. What another inactive one asks of
            // its start is for its own dates only.
            var passedOn: WallTime? = nil
            var ownStart: WallTime? = nil
            func limitFinish(_ t: WallTime) {
                limited = true
                passedOn = SchedulingRun.earlier(passedOn, t)
                if t < finishCeiling { finishCeiling = t }
            }
            // From the finish, everything but an As Soon As Possible task goes as late as its
            // successors allow where they are scheduled (S-016 Task B, S-020 and S-035 Task B).
            let givesWay = fromFinish && node < count && item.constraint.kind != .asSoonAsPossible && item.actualStart == nil
            // Where links win, a dated one goes to where its As Soon As Possible successors need it, wherever they
            // were put, unless one of them has room or leads to one that has (SPEC 6.11).
            let needed = givesWay && !project.honorConstraints && item.constraint.date != nil && item.actualStart == nil
            let staysPut = givesWay && leadsToRoom(task)
            let fixed = givesWay && project.honorConstraints && (item.constraint.kind == .mustStartOn || item.constraint.kind == .mustFinishOn)
            if let p = parent[task] { finishCeiling = givesWay ? leadsToRoom(node) ? rollupEarlyCeiling[p] : rollupScheduledCeiling[p] : rollupFinishCeiling[p] }
            var scheduledCeiling = parent[task].map { rollupScheduledCeiling[$0] } ?? projectFinish
            var earlyCeiling = parent[task].map { rollupEarlyCeiling[$0] } ?? projectFinish
            var dateCeiling = parent[task].flatMap { rollupDateCeiling[$0] }
            // With multiple critical paths, a task with successors of its own answers to them, not
            // to what follows its summaries (H-017 Tasks 10 and 11, H-004 Task 13, H-007 Task 5).
            // Likewise what is under a summary with successors answers to those, not to what follows the summaries further out
            // (H-033 Tasks 18 and 19, H-109 Task 13, H-139 Task 22, H-263 Task 29).
            let hasFollowers = multiple && node >= count && follows(task)
            if multiple && node < count && !outgoing[task].isEmpty || hasFollowers {
                finishCeiling = projectFinish
                finishLinked = false
            }
            if fromFinish && !finishLinked && finishCeiling == projectFinish && outgoing[task].contains(where: { index in
                let entry = links[index]
                return !ignoredLinks.contains(index) && (isSummary[entry.succ] ? !isFinishedSummary(entry.succ) : facts[entry.succ].actualFinish == nil)
                    && entry.link.type != .startToStart && (node < count || !entry.link.type.fromStart)
                    && (!isOff[entry.succ] || isOff[task] || shadowLate[entry.succ] != nil)
            }) {
                // From the finish, one with an FS, FF or SF successor answers to that, also after the plan's finish.
                finishCeiling = projectFinish.adding(minutes: 100 * 366 * 1440)
                scheduledCeiling = finishCeiling
                earlyCeiling = finishCeiling
            }
            // Inactive tasks aren't part of what makes the plan as long as it is, so its finish doesn't hold them (SPEC 6.12).
            let distant = projectFinish.adding(minutes: 100 * 366 * 1440)
            let isOpenEnded = isOff[task] && project.scheduleFromStart && !finishLinked && finishCeiling == projectFinish
            if isOpenEnded { finishCeiling = distant }
            // Nor does a summary's own deadline or No Later Than date hold its subtasks then (PS-16, PS-27).
            let heldByDates = node < count || !multiple
            if node >= count && heldByDates && !project.honorConstraints, let date = item.constraint.date,
               item.constraint.kind == .finishNoLaterThan || item.constraint.kind == .mustFinishOn {
                // A summary's finish limit is its subtasks' late finish even after the
                // plan's finish (Project run 2: K-012, K-014).
                finishCeiling = date
                dateCeiling = date
            }
            let started = item.actualStart != nil
            // An As Late As Possible task gives way to its successors as they are
            // scheduled, never to slack they have already lost (X-007 Task 2, X-010 Task 5).
            // A started summary's late start holds it all the same (H-019 Task 2, H-032 Tasks 2 and 9, H-094 Task 2).
            let late = item.constraint.kind == .asLateAsPossible && !isSummary[task] && !placingFromFinish
            for linkIndex in outgoing[task] where !ignoredLinks.contains(linkIndex) {
                let entry = links[linkIndex]
                let succ = entry.succ
                let next = facts[succ]
                if isOff[succ] {
                    if isOff[task] {
                        // Its own late dates go by the other's, lag and all; what comes before both sees neither (SPEC 6.12).
                        passedOn = shadowLate[succ].map { SchedulingRun.earlier(passedOn, $0) } ?? passedOn
                        let limit = lagTime(entry.link, successor: succ).addWorking(entry.link.type.toFinish ? lateFinish[succ] : lateStart[succ], -lagMinutes(entry.link, predecessor: task))
                        if entry.link.type.fromStart { ownStart = SchedulingRun.earlier(ownStart, limit) } else { finishCeiling = min(finishCeiling, limit) }
                    } else if let latest = shadowLate[succ] {
                        // An inactive successor counts as zero-length, as late as what follows it allows, and a lag onto it is
                        // none (K-010, K-016). One that nothing follows limits nothing.
                        let limit = lagTime(entry.link, successor: succ).addWorking(latest, 0)
                        if entry.link.type.fromStart {
                            startCeiling = SchedulingRun.earlier(startCeiling, limit)
                        } else {
                            limitFinish(limit)
                            scheduledCeiling = min(scheduledCeiling, limit)
                            earlyCeiling = min(earlyCeiling, limit)
                        }
                    }
                    continue
                }
                // A finished successor limits nothing (X-005 Task 9, X-021 Task 17), nor does a summary whose subtasks all are
                // (H-171 Task 5; from the finish H-632 Task 8, H-1077 Task 3).
                if !isSummary[succ] ? next.actualFinish != nil : isFinishedSummary(succ) { continue }
                let time = lagTime(entry.link, successor: succ)
                let lag = lagMinutes(entry.link, predecessor: task)
                // The others have as long as those have, not where they are scheduled (H-001 Tasks 7, 9, 14, 16, 17 and 20).
                let open = fromFinish && next.actualStart == nil && (isSummary[succ] || next.constraint.kind != .asSoonAsPossible)
                let asked = (needed || givesWay && staysPut) && isOpen(succ)
                // A link from its start doesn't move a Must Finish On one for one with a Must Start On or Start No Later Than date either,
                // but its slack counts what that asks (H-022 Task 6, H-162 Task 1, H-468 Task 7, H-544 Task 3).
                let hard = next.constraint.kind == .mustStartOn || next.constraint.kind == .startNoLaterThan
                if needed && item.constraint.kind == .mustFinishOn && entry.link.type.fromStart && !isSummary[succ] && hard && next.actualStart == nil {
                    askedByLateDates[task] = SchedulingRun.earlier(askedByLateDates[task], time.addWorking(entry.link.type == .startToFinish ? scheduledFinish[succ] : scheduledStart[succ], -lag))
                    continue
                }
                let givesWay = givesWay && !asked
                // A started one that is shown to finish later than it does (`startedFinish`) asks for that.
                let isShownLater = needed && staysPut && !isSummary[succ] && next.actualStart != nil && startedFinish[succ].map { $0 < earlyFinish[succ] } == true
                let succStart = asked && staysPut ? earlyStart[succ] : fixed ? min(scheduledStart[succ], lateStart[succ]) : givesWay ? (worksLate.contains(succ) ? lateStart[succ] : scheduledStart[succ]) : open ? openLateStart[succ] : late && !(isSummary[succ] && next.actualStart != nil) ? max(lateStart[succ], earlyStart[succ]) : lateStart[succ]
                let succFinish = asked && staysPut || isShownLater ? earlyFinish[succ] : fixed ? min(scheduledFinish[succ], lateFinish[succ]) : givesWay ? (worksLate.contains(succ) ? lateFinish[succ] : scheduledFinish[succ]) : open ? openLateFinish[succ] : late ? max(lateFinish[succ], earlyFinish[succ])
                    // A started one's as it is shown, when it is already late (H-029 Task 12, H-053 Task 1, H-061 Task 1, H-065 Task 3).
                    : neededFinish.isEmpty ? shownLateFinish(succ) : neededFinish[succ] ?? shownLateFinish(succ)
                if asked && staysPut && project.honorConstraints {
                    // It doesn't move for them, but its slack counts what they ask (DF-14, DF-23, H-079 Task 20).
                    let limit: WallTime
                    switch entry.link.type {
                    case .finishToStart: limit = latestStart(of: task, toFinishAt: time.addWorking(lateStart[succ], -lag))
                    case .finishToFinish: limit = latestStart(of: task, toFinishAt: time.addWorking(lateFinish[succ], -lag))
                    case .startToStart: limit = time.addWorking(lateStart[succ], -lag)
                    case .startToFinish: limit = time.addWorking(lateFinish[succ], -lag)
                    }
                    askedByLateDates[task] = SchedulingRun.earlier(askedByLateDates[task], limit)
                }
                if fromFinish && node >= count {
                    let countsEarly = isOpen(succ)
                    switch entry.link.type {
                    case .finishToStart:
                        // One that is under way needs it by the time its own progress reaches (H-024 Task 31).
                        let from = !isSummary[succ] && next.actualStart != nil ? progressPoint(succ) : worksLate.contains(succ) ? lateStart[succ] : scheduledStart[succ]
                        scheduledCeiling = min(scheduledCeiling, time.addWorking(from, -lag))
                        earlyCeiling = min(earlyCeiling, time.addWorking(countsEarly ? earlyStart[succ] : from, -lag))
                    case .finishToFinish:
                        let to = worksLate.contains(succ) ? lateFinish[succ] : scheduledFinish[succ]
                        scheduledCeiling = min(scheduledCeiling, time.addWorking(to, -lag))
                        earlyCeiling = min(earlyCeiling, time.addWorking(countsEarly ? earlyFinish[succ] : to, -lag))
                    default: break
                    }
                }
                if !entry.link.type.fromStart { finishLinked = true }
                switch entry.link.type {
                case .finishToStart:
                    var from = succStart
                    if !isSummary[succ] && next.actualStart != nil {
                        // A started successor needs its predecessor by the time its own
                        // progress reaches (X-006 Task 3, X-028 Task 17).
                        // An As Late As Possible one, by its actual start (H-117 Task 2).
                        from = late && project.scheduleFromStart ? (next.isManual ? succStart : earlyStart[succ]) : progressPoint(succ)
                        // A started milestone still has until its late finish (run 1: X-002 Task 21, X-014 Task 14).
                        if minutes(succ) == 0 { from = max(lateFinish[succ], earlyFinish[succ]) }
                    } else if !isSummary[succ] && next.levelingDelay.minutes > 0 && !next.isManual {
                        // The successor's levelling delay comes off too (L-002, V-010).
                        from = beforeDelay(from, of: succ)
                    }
                    var limit = time.addWorking(from, -lag)
                    if node < count, !isSummary[succ], next.actualStart != nil, next.isFixedDuration, project.scheduleFromStart {
                        // One of fixed duration was not split for this task, so it is not late for it.
                        limit = max(limit, earlyFinish[task])
                    }
                    limitFinish(limit)
                case .finishToFinish:
                    // Its levelling delay comes off here as well (PL-109, PL-110).
                    limitFinish(time.addWorking(!isSummary[succ] && next.levelingDelay.minutes > 0 && !next.isManual ? beforeDelay(succFinish, of: succ) : succFinish, -lag))
                case .startToStart, .startToFinish:
                    // Only a task still to start is held by its start, and a summary does
                    // not pass the limit to its subtasks (X-021 Task 4, X-026 Task 7).
                    if started && project.scheduleFromStart { continue }
                    if node >= count {
                        if isOff[task] || isHollow[task] { passedOn = SchedulingRun.earlier(passedOn, time.addWorking(entry.link.type == .startToStart ? succStart : succFinish, -lag)) }
                        // But after a lead that lets it start later than it does, its subtasks have until the successor's late finish,
                        // or its own early one when that is later (H-037 Tasks 27, 28 and 30, H-123 Task 17, H-170 Task 6).
                        if lag < 0 && project.scheduleFromStart && time.addWorking(entry.link.type == .startToStart ? succStart : succFinish, -lag) > earlyStart[task] {
                            limitFinish(max(succFinish, earlyFinish[task]))
                        }
                        continue
                    }
                    // A Finish No Earlier Than task has rules of its own (SPEC 6.7).
                    let hasDate = item.constraint.kind == .finishNoEarlierThan && project.scheduleFromStart
                    if entry.link.type == .startToStart && !isSummary[succ] && next.actualStart != nil {
                        // From the finish, the task has until what is left of a successor under way starts (H-049 Task 5, H-589 Task 8).
                        if fromFinish {
                            let limit = time.addWorking(progressPoint(succ), -lag)
                            startCeiling = SchedulingRun.earlier(startCeiling, lag != 0 ? time.nextWorkingStart(limit) : limit)
                            continue
                        }
                        // A started successor holds no start, but after such a lead its late finish still counts (H-209 Task 8, H-543 Task 17).
                        if lag < 0 && project.scheduleFromStart && time.addWorking(succStart, -lag) >= earlyStart[task] { limitFinish(max(succFinish, earlyFinish[task])) }
                        // It holds one that is as late as possible to where it did start (H-262 Task 6).
                        else if late && project.scheduleFromStart { startCeiling = SchedulingRun.earlier(startCeiling, time.addWorking(earlyStart[succ], -lag)) }
                        // Any other has to start by where its progress has got to (H-127 Task 6, H-129 Task 14, H-252 Task 8), or a
                        // milestone's late finish (H-184 Task 16, X-020 Task 6; H-187 Task 14). So has a Finish No Earlier Than one that
                        // answers to such links (H-031 Task 34, given progress).
                        else if project.scheduleFromStart && !item.isManual && (!hasDate || answersToStartLinks(task)) {
                            let limit = time.addWorking(minutes(succ) == 0 ? max(lateFinish[succ], earlyFinish[succ]) : progressPoint(succ), -lag)
                            if hasDate { heldStart = SchedulingRun.earlier(heldStart, limit) } else { startCeiling = SchedulingRun.earlier(startCeiling, limit) }
                        }
                        continue
                    }
                    var from = entry.link.type == .startToStart ? succStart : succFinish
                    // Its delay comes off here as well (PL-14, PL-15, PL-19 Dee; PL-109 for SF).
                    if !isSummary[succ] && next.levelingDelay.minutes > 0 && !next.isManual { from = beforeDelay(from, of: succ) }
                    var limit = time.addWorking(from, -lag)
                    if lag < 0 && project.scheduleFromStart {
                        if entry.link.type == .startToStart { limit = time.nextWorkingStart(limit) }
                        if limit > earlyStart[task] {
                            // After a lead that lets the task start later than it does, only the
                            // successor's late finish counts (X-009 Task 5, X-012 Task 24, X-007 Task 18), for one that is as late as
                            // possible too, however late the successor already is (H-314 Task 5, H-359 Task 6).
                            limitFinish(max(late ? shownLateFinish(succ) : succFinish, earlyFinish[task]))
                            continue
                        }
                        // One that does makes the task late (H-006 Task 3, H-016 Task 6, H-020 Task 1).
                    }
                    // It doesn't hold a manually scheduled one, which stays where it was put (H-120, H-196, H-227 and H-262),
                    // but for a lead into a summary (H-117 Task 27, H-265 Task 7).
                    if item.isManual && project.scheduleFromStart && !(lag < 0 && isSummary[succ]) { continue }
                    if hasDate {
                        if answersToStartLinks(task) { heldStart = SchedulingRun.earlier(heldStart, limit) }
                        continue
                    }
                    // From the finish, a task put where its successors allow starts in working time for an SS one, and at the very
                    // time for an SF one (H-024 Task 11, H-158 Tasks 2 and 5; H-022 Task 7).
                    if fromFinish && entry.link.type == .startToStart && lag != 0 { limit = time.nextWorkingStart(limit) }
                    startCeiling = SchedulingRun.earlier(startCeiling, limit)
                }
            }
            if isOff[task] || isHollow[task] {
                shadowLate[task] = startCeiling.map { SchedulingRun.earlier(passedOn, $0) } ?? passedOn
                if let ownStart, node < count { startCeiling = SchedulingRun.earlier(startCeiling, ownStart) }
            }
            // The last of a chain of inactive tasks has until it finishes, or an inactive summary of it does, also after the
            // plan's finish (SPEC 6.12).
            if isOpenEnded && finishCeiling == distant { finishCeiling = max(projectFinish, earlyFinish[task]) }
            // With several critical paths, a task that only SS and SF links follow ends its chain as well, whatever follows its
            // summaries (H-070 Tasks 16 and 18, H-139 Task 24, H-277 Task 38, H-288 Task 9), unless a lead limits its finish
            // (H-130 Task 14, H-212 Task 24, H-263 Task 15, H-295 Task 16).
            let onlyStartsFollow = multiple && node < count && !isInactive[task] && item.constraint.kind != .finishNoEarlierThan
                && item.constraint.kind != .finishNoLaterThan && !limited && follows(task) && !follows(task, finishOnly: true)
            let endsIts = (multiple || item.constraint.kind == .startNoLaterThan)
                && node < count && !isInactive[task] && (endsChain(task) || multiple && !outgoing[task].isEmpty && !follows(task)) || onlyStartsFollow
            // A last task's Start No Later Than date is its late start, whatever its deadline (PS-12 to PS-15), but not
            // under a summary (H-062 Task 19, H-075 Task 16, H-187 Task 26, H-268 Tasks 30 and 34).
            // So it is, or what a follower asks of its start if that is sooner, when only SS and SF links follow it (PS-26, H-119 Task 23).
            let startsFollowOnly = item.constraint.kind == .startNoLaterThan && !multiple && project.scheduleFromStart && node < count
                && !isInactive[task] && !limited && follows(task) && !follows(task, finishOnly: true)
            let lateOnDate = (endsIts && !onlyStartsFollow || startsFollowOnly) && (parent[task] == nil || !project.scheduleFromStart) && !started
                && item.constraint.kind == .startNoLaterThan && item.constraint.date != nil
            // Multiple critical paths: a chain's last task finishes late when it finishes early
            // (K-020), and so does a started one whose successors no longer hold it (K-004).
            // Not one with a limit of its own: a No Later Than date (PS-04, PS-05, PS-07), or
            // As Late As Possible, which goes to the plan's finish (PS-03, H-007 Task 33, H-015 Task 29).
            // That is where it finished before tasks as late as possible moved (H-262 Tasks 9 and 33).
            let chainFinish = firstFinish.isEmpty ? earlyFinish[task] : firstFinish[task]
            var deadlineAtStart: WallTime? = nil
            // Its own early deadline comes before a follower that limits its start (DF-52, DF-53 early deadline flat).
            if multiple && heldStart != nil && item.deadline.map({ $0 < earlyStart[task] }) == true { heldStart = item.deadline }
            // Nor does a Finish No Earlier Than task answer to a follower that doesn't limit it (H-041 Tasks 12 and 22).
            let letGo = started || heldStart.map({ $0 < earlyStart[task] }) ?? (item.constraint.kind == .finishNoEarlierThan)
            // A started one under a summary that only SS and SF links follow has until that finishes (H-109 Task 22).
            if multiple && (endsIts || letGo && node < count && !isInactive[task] && !limited && startCeiling == nil && !(started && finishCeiling < projectFinish)) {
                let kind = item.constraint.kind
                if !endsIts && !started {
                    // One with followers goes by a deadline only when that is before its early start (DF-52, DF-53).
                    limitFinish(chainFinish)
                    startCeiling = item.deadline.flatMap { $0 < earlyStart[task] ? $0 : nil }
                    deadlineAtStart = item.deadline
                } else if !started && onlyStartsFollow {
                    // Its deadline, or else its early finish, is then its late finish (H-041 Task 23, H-050 Task 15, H-293 Task 17),
                    // or limits the start of a Start No Later Than one (H-015 Task 9, H-071 Task 24, H-105 Task 18, H-270 Task 9).
                    if kind == .startNoLaterThan {
                        startCeiling = SchedulingRun.earlier(startCeiling, item.deadline ?? chainFinish)
                        deadlineAtStart = item.deadline
                    } else if kind != .asLateAsPossible {
                        limitFinish(item.deadline ?? chainFinish)
                    }
                } else if started || kind != .asLateAsPossible && !lateOnDate && kind != .finishNoLaterThan {
                    // A deadline takes the early finish's place when it is later (PS-02, PS-17); an earlier
                    // one only holds the late start (PS-01, H-015 Tasks 34 and 36, H-004 Task 36).
                    limitFinish(SchedulingRun.later(item.deadline, chainFinish))
                    deadlineAtStart = item.deadline
                } else if kind == .finishNoLaterThan {
                    // Its date is its late finish all the same (H-040 Task 33).
                    deadlineAtStart = item.deadline
                }
            }
            if multiple && endsIts && !onlyStartsFollow && !started && item.constraint.kind == .asLateAsPossible, let p = parent[task] {
                // Under a summary it goes no later than that finishes (H-028 Task 15, H-040 Task 31,
                // H-041 Task 17, H-046 Task 31, H-070 Task 30).
                limitFinish(earlyFinish[p])
            }
            if heldByDates, let date = item.constraint.date {
                switch item.constraint.kind {
                // One that has started no longer has a latest start (PP-07, H-013 Task 6).
                case .startNoLaterThan: if !started { startCeiling = SchedulingRun.earlier(startCeiling, date) }
                case .mustFinishOn, .finishNoLaterThan:
                    // Where links win, what follows a started Must Finish On task decides how late the rest of it is (H-589 Task 10, H-1068 Task 26).
                    if fromFinish && started && !project.honorConstraints && limited && item.constraint.kind == .mustFinishOn { break }
                    if fromFinish && node < count && item.deadline != nil {
                        // It limits where the task goes; the late finish shown is the deadline's
                        // (S-020, S-035 Task B, H-001 Task 6; without one H-001 Tasks 31 and 35).
                        startCeiling = SchedulingRun.earlier(startCeiling, start(of: task, toFinishAt: date))
                        finishDate = date
                    } else {
                        limitFinish(date)
                        dateCeiling = SchedulingRun.earlier(dateCeiling, date)
                    }
                default: break
                }
            }
            let successorsFinish = finishCeiling
            if heldByDates, let deadline = item.deadline {
                if fromFinish && node < count && !limited && finishCeiling == projectFinish && deadline > projectFinish && !lateOnDate {
                    // The last of a chain has until its deadline, also after the plan's finish (FN-35, FN-36).
                    finishCeiling = deadline
                } else if deadlineAtStart == nil && !lateOnDate { limitFinish(deadline) }
                dateCeiling = SchedulingRun.earlier(dateCeiling, deadline)
            }

            if node >= count {
                // With SS and SF ones alone, what is under it has until its early finish
                // (H-033 Task 26, H-047 Task 17, H-107 Task 19, H-109 Tasks 18 and 22, H-268 Task 18).
                if hasFollowers && !finishLinked { finishCeiling = min(finishCeiling, earlyFinish[task]) }
                rollupFinishCeiling[task] = finishCeiling
                rollupFinishLinked[task] = finishLinked
                rollupScheduledCeiling[task] = SchedulingRun.earlier(dateCeiling, scheduledCeiling)
                rollupEarlyCeiling[task] = SchedulingRun.earlier(dateCeiling, earlyCeiling)
                rollupDateCeiling[task] = dateCeiling
                continue
            }

            if !project.scheduleFromStart && !project.honorConstraints && !started && item.actualFinish == nil,
               item.constraint.kind == .mustStartOn || item.constraint.kind == .mustFinishOn, let date = item.constraint.date {
                // From the finish, where links win, such a task is on its date unless its
                // successors need it sooner (PS-29, PS-30, H-022 Task 13).
                let onDate = item.constraint.kind == .mustStartOn ? date : start(of: task, toFinishAt: date)
                // The plan's finish alone doesn't move it (FN-07 Far).
                var ceiling = successorsFinish == projectFinish && !limited ? startCeiling ?? onDate
                    : SchedulingRun.earlier(startCeiling, latestStart(of: task, toFinishAt: successorsFinish))
                // Its deadline does (H-542 Task 20, H-920 Task 11).
                if let deadline = item.deadline { ceiling = min(ceiling, latestStart(of: task, toFinishAt: deadline)) }
                lateStart[task] = min(onDate, ceiling)
                lateFinish[task] = item.constraint.kind == .mustFinishOn && onDate <= ceiling ? date : finish(of: task, from: lateStart[task])
                if worksUpToFinish(task) && ceiling < onDate && latestStart(of: task, toFinishAt: successorsFinish) == ceiling {
                    // Moved to finish by then, its people work up to that (H-431 Task 17).
                    lateFinish[task] = max(lateFinish[task], taskClock[task].previousWorkingEnd(successorsFinish))
                }
                // With a deadline, the late finish shown is that or what its successors allow
                // (H-001 Task 6, H-010 Task 10, PS-20, PS-21).
                if fromFinish && item.deadline != nil { lateFinish[task] = max(lateFinish[task], finishCeiling) }
                continue
            }
            let onItsDate = project.honorConstraints && item.constraint.date != nil
                && (item.constraint.kind == .mustStartOn || item.constraint.kind == .mustFinishOn)
            if onItsDate && placingFromFinish && item.actualStart == nil, let date = item.constraint.date {
                // Placing a plan scheduled from its finish, such a task stays on its
                // constraint date and its predecessors move earlier (S-030: the project
                // start moved to Saturday 28 February for a Must Start On of 3 March).
                if item.constraint.kind == .mustStartOn {
                    // The date as typed, which the plan can start on, also at a weekend (H-584 Task 5).
                    lateStart[task] = date
                    lateFinish[task] = finish(of: task, from: lateStart[task])
                } else {
                    lateFinish[task] = date
                    lateStart[task] = start(of: task, toFinishAt: date)
                }
                continue
            }
            if fromFinish && started {
                // From the finish, a started task's late dates are its own too (S-020, S-028 Task A).
                lateStart[task] = earlyStart[task]
                if item.actualFinish == nil, let deadline = item.deadline, deadline < successorsFinish {
                    putRestLate(task, before: finishCeiling, after: deadline)
                } else if item.actualFinish == nil && (limited || finishCeiling != projectFinish) { putRestLate(task, before: finishCeiling) }
                lateFinish[task] = startedFinish[task] ?? earlyFinish[task]
                restCeiling[task] = item.actualFinish == nil && item.deadline == nil ? placedCeiling(task) : nil
                // An As Soon As Possible one with a deadline shows that, or what its successors allow, as its late finish
                // (H-843 Task 19, H-948 Task 11).
                if item.actualFinish == nil && item.deadline != nil && item.constraint.kind == .asSoonAsPossible { lateFinish[task] = max(lateFinish[task], finishCeiling) }
                continue
            }
            if item.actualFinish != nil || onItsDate {
                // Finished, or fixed on its date: the late dates are its own, deadline or
                // not (S-002, S-010, S-018, S-021, S-041).
                lateStart[task] = earlyStart[task]
                lateFinish[task] = earlyFinish[task]
                if fromFinish && item.actualFinish == nil {
                    askedLateStart[task] = SchedulingRun.earlier(startCeiling, latestStart(of: task, toFinishAt: successorsFinish))
                }
                if fromFinish && item.actualFinish == nil && item.deadline != nil { lateFinish[task] = max(earlyFinish[task], finishCeiling) }
                continue
            }
            if item.constraint.kind == .mustStartOn, let date = item.constraint.date {
                // Its late start is its date, whatever its successors need (X-003 Task 13,
                // X-024 Task 2); once started, its late dates are its own (X-028 Task 35).
                lateStart[task] = started ? earlyStart[task] : date
                lateFinish[task] = started ? earlyFinish[task] : lateFinish(of: task, from: date)
                continue
            }
            if !project.scheduleFromStart && project.honorConstraints && item.constraint.kind == .finishNoEarlierThan,
               let date = item.constraint.date {
                // Where dates win, the task still can't finish before its date (S-003 Task B).
                if fromFinish && !started && finishCeiling < date {
                    askedLateStart[task] = SchedulingRun.earlier(startCeiling, latestStart(of: task, toFinishAt: successorsFinish))
                }
                finishCeiling = max(finishCeiling, date)
                if fromFinish && !started, let limit = startCeiling, finish(of: task, from: limit) < date {
                    // Nor does it start earlier for a follower that would make it do so (DF-54 SS late).
                    askedLateStart[task] = SchedulingRun.earlier(askedLateStart[task], limit)
                    startCeiling = nil
                }
            }
            var startsOnDate: WallTime? = nil
            if !project.scheduleFromStart && project.honorConstraints && !started && item.constraint.kind == .startNoEarlierThan,
               let date = item.constraint.date, latestStart(of: task, toFinishAt: finishCeiling) < date {
                // Nor does one whose followers need its finish earlier start before its date. One whose start they limit
                // does (FN-06, H-069 Task 3, H-079 Tasks 20 and 23, H-164 Tasks 3 and 14; H-079 Task 15, H-155 Tasks 7 and 9).
                if fromFinish { askedLateStart[task] = SchedulingRun.earlier(startCeiling, latestStart(of: task, toFinishAt: successorsFinish)) }
                startsOnDate = date
                finishCeiling = finish(of: task, from: startsOnDate!)
            }
            if item.constraint.kind == .mustFinishOn && project.scheduleFromStart, let date = item.constraint.date {
                // As for Must Start On (run 1: S-014 Task B, late after the plan's finish).
                // Under way it still has until then for what comes before it (H-276 Task 1).
                lateFinish[task] = started ? (multiple ? earlyFinish[task] : max(date, earlyFinish[task]))
                    : minutes(task) > 0 && !item.duration.isElapsed && !taskClock[task].endsAsAsked ? taskClock[task].previousWorkingEnd(date) : date
                lateStart[task] = started ? earlyStart[task] : latestStart(of: task, toFinishAt: lateFinish[task])
                continue
            }
            var lateEnd = finishCeiling
            if let held = heldStart, !finishLinked, held >= earlyStart[task]
                || project.scheduleFromStart && !multiple && taskClock[task].base.workingMinutes(from: held, to: earlyStart[task]) == 0 {
                // Also when that is before its early start by no working time (H-043 Task 13).
                let limit = max(held, earlyStart[task])
                // It goes by that alone, whatever its deadline or the plan's finish, but is never late for it (SPEC 6.7).
                lateStart[task] = limit
                lateFinish[task] = lateFinish(of: task, from: limit)
                continue
            }
            // A manually scheduled task keeps the limit's own time of day (M-001).
            // From the finish, so does a task with a deadline (H-001 Tasks 9 and 17, H-010 Task 10,
            // S-007 and S-012 Task B).
            let keepsTime = item.isManual || fromFinish && item.deadline != nil || taskClock[task].endsAsAsked
            if minutes(task) > 0 && !item.duration.isElapsed && !keepsTime {
                // A late finish at the start of working time is shown at the end of the
                // previous working time (K-006: 4 March 17:00, not 5 March 08:00); a
                // milestone keeps the time itself (X-014).
                // The end of the last working time on any of its resources' calendars (R-004).
                lateEnd = taskClock[task].previousWorkingEnd(finishCeiling)
            }
            var lateBegin = startsOnDate ?? latestStart(of: task, toFinishAt: lateEnd)
            // A finish-driven task that can still start when it does keeps the limit itself
            // (X-004 Task 20, X-022 Task 2, X-023 Task 18).
            // Also when the limit is later by no working time (H-225 Task 4).
            if finishDriven[task] && lateBegin == earlyStart[task] && (finishCeiling <= earlyFinish[task]
                || project.scheduleFromStart && (taskClock[task].base.workingMinutes(from: earlyFinish[task], to: finishCeiling) == 0
                    || taskClock[task].parts.allSatisfy({ $0.workingMinutes(from: earlyFinish[task], to: finishCeiling) == 0 }))) { lateEnd = finishCeiling }
            if let ceiling = startCeiling, ceiling < lateBegin {
                lateBegin = ceiling
                if finishDate.map({ start(of: task, toFinishAt: $0) }) != ceiling {
                    let end = lateFinish(of: task, from: ceiling)
                    // From the finish, one with a deadline shows that, or what its successors allow, as its late finish
                    // (H-100 Task 20, H-147 Task 12, H-159 Tasks 9 and 22); what comes before it goes by when it has to finish.
                    if fromFinish && item.deadline != nil { neededFinish[task] = end } else { lateEnd = end }
                }
            }
            // An early deadline doesn't hold the last Finish No Earlier Than task of a chain (H-150 and H-295 Task 37).
            if let deadline = deadlineAtStart, deadline < lateBegin, !(endsIts && !started && item.constraint.kind == .finishNoEarlierThan) { lateBegin = deadline }
            if lateOnDate, let date = item.constraint.date {
                // Even after the plan's finish (PS-15, PS-24, PS-25).
                lateBegin = startsFollowOnly ? SchedulingRun.earlier(startCeiling, date) : date
                lateEnd = lateFinish(of: task, from: lateBegin)
                if fromFinish, let deadline = item.deadline {
                    // A later deadline is the late finish shown; an earlier one makes it late by as much (FN-11, H-100 Task 36).
                    if deadline > lateEnd { neededFinish[task] = lateEnd; lateEnd = deadline }
                    else { askedLateStart[task] = latestStart(of: task, toFinishAt: deadline) }
                }
            }
            if item.duration.isElapsed && project.scheduleFromStart && !started && lateEnd < earlyFinish[task] && lateBegin < earlyStart[task]
                && clocks.projectTime.workingMinutes(from: lateEnd, to: earlyFinish[task]) == 0
                && clocks.projectTime.workingMinutes(from: lateBegin, to: earlyStart[task]) == 0 {
                // Of an elapsed duration, it isn't late by a night or a weekend (H-135 Task 16).
                lateBegin = earlyStart[task]
                lateEnd = earlyFinish[task]
            }
            if item.isManual && project.scheduleFromStart {
                // It stays where it was put, so it is never late (real plans).
                if lateEnd < earlyFinish[task] { lateEnd = earlyFinish[task] }
                if lateBegin < earlyStart[task] { lateBegin = earlyStart[task] }
            }
            // A started manual one has the late start its duration gives, no earlier than its own
            // (PP-08, PP-21, PP-25, H-046 Task 26, H-049 Task 4, H-067 Task 27, H-091 Task 14).
            if started && !(item.isManual && project.scheduleFromStart) { lateBegin = earlyStart[task] }
            // One with a deadline asks for the working time its late finish ends, however late in idle time that is
            // shown (H-322 Task 9, H-492 Task 17).
            if fromFinish && !started && item.deadline != nil && neededFinish[task] == nil && minutes(task) > 0 && !item.duration.isElapsed {
                let end = taskClock[task].previousWorkingEnd(lateEnd)
                if end < lateEnd { neededFinish[task] = end }
            }
            lateStart[task] = lateBegin
            lateFinish[task] = lateEnd
        }
    }

    /// From the finish with several critical paths, an As Soon As Possible task that ends a chain shows its early finish
    /// as its late one, or a later deadline. What comes before it still has until the plan's finish (SPEC 6.11).
    mutating func endChainsEarly(late: Bool = false) {
        for task in 0..<count where !isSummary[task] && isOpen(task) && (late ? lateStart[task] < earlyStart[task] && keepsEarlyDates(task) : lateStart[task] > earlyStart[task])
            && outgoing[task].allSatisfy(ignoredLinks.contains) {
            var above = parent[task], limited = false
            while let summary = above, !limited {
                limited = outgoing[summary].contains { !ignoredLinks.contains($0) && !links[$0].link.type.fromStart }
                above = parent[summary]
            }
            if limited { continue }
            lateStart[task] = earlyStart[task]
            lateFinish[task] = max(earlyFinish[task], facts[task].deadline ?? earlyFinish[task])
        }
    }

    /// Where the progress of a task under way has got to: what is left of it starts there.
    private func progressPoint(_ task: Int) -> WallTime {
        let point: WallTime
        if let underWay = taskClock[task].underWay {
            let clock = taskClock[task]
            point = clock.resume(after: clock.progress(from: earlyStart[task], done: underWay.done), stop: underWay.stop)
        } else if let rest = restLate[task], stops[task] == nil {
            // Its duration holds the stop (H-589 Task 8).
            let time = taskClock[task].parts[0]
            point = time.addWorking(time.addWorking(time.nextWorkingStart(earlyStart[task]), done(task)), rest.gap)
        } else {
            point = finish(of: task, from: earlyStart[task], working: reached(task))
        }
        return normalizedStart(of: task, point)
    }

    /// The latest finish what follows a started task with a date allows, where it was put: an As Soon As Possible one at the later of its
    /// early and late dates.
    private func placedCeiling(_ task: Int) -> WallTime? {
        guard !project.honorConstraints, facts[task].constraint.date != nil else { return nil }
        var ceiling: WallTime? = nil
        if let summary = parent[task], !(project.multipleCriticalPaths && !outgoing[task].isEmpty) {
            ceiling = leadsToRoom(task) ? rollupEarlyCeiling[summary] : rollupScheduledCeiling[summary]
            if ceiling == projectFinish { ceiling = nil }
        }
        for index in outgoing[task] where !ignoredLinks.contains(index) && !links[index].link.type.fromStart {
            let entry = links[index], succ = entry.succ, next = facts[succ]
            if isOff[succ] || (isSummary[succ] ? isFinishedSummary(succ) : next.actualFinish != nil) { continue }
            let toFinish = entry.link.type.toFinish, from: WallTime
            if isSummary[succ] {
                from = toFinish ? openLateFinish[succ] : openLateStart[succ]
            } else if next.actualStart != nil {
                from = toFinish ? shownLateFinish(succ) : minutes(succ) == 0 ? max(lateFinish[succ], earlyFinish[succ]) : progressPoint(succ)
            } else if isOpen(succ) {
                from = toFinish ? max(lateFinish[succ], earlyFinish[succ]) : max(lateStart[succ], earlyStart[succ])
            } else {
                from = toFinish ? scheduledFinish[succ] : scheduledStart[succ]
            }
            ceiling = SchedulingRun.earlier(ceiling, lagTime(entry.link, successor: succ).addWorking(from, -lagMinutes(entry.link, predecessor: task)))
        }
        return facts[task].constraint.kind == .finishNoLaterThan ? ceiling.map { min($0, facts[task].constraint.date ?? $0) } : ceiling
    }

    /// From the finish, what is left of a started task that isn't As Soon As Possible goes as late as what follows allows,
    /// with a stop before it (H-010 Task 2, H-138 Task 21). With a deadline before that, what is left of any starts after
    /// the deadline (H-164 Task 20, H-189 Task 9, H-256 Task 11, H-837 Tasks 20 and 31, H-1093 Task 39).
    private mutating func putRestLate(_ task: Int, before limit: WallTime, after deadline: WallTime? = nil) {
        let item = facts[task], done = done(task), length = minutes(task), had = item.splits.reduce(0) { $0 + $1.length }
        guard project.splitsInProgressTasks, !item.isManual, !isInactive[task], deadline != nil || item.constraint.kind != .asSoonAsPossible,
              done > 0, done < length, item.splits.allSatisfy({ abs($0.offset - done) <= 1 }) else { return }
        let clock = taskClock[task]
        var end = clock.previousWorkingEnd(limit)
        let gap: Int
        if let deadline {
            // Its duration holds the stop already where the duration is what is set.
            if (item.isFixedDuration || item.duration.isElapsed) && finish(of: task, from: earlyStart[task]) > deadline { return }
            if let underWay = clock.underWay {
                let reached = clock.progress(from: earlyStart[task], done: underWay.done)
                guard deadline > reached else { return }
                gap = ClockFactory.working(clock.parts.map { ($0, reached, deadline) }, from: reached, to: deadline)
                end = clock.parts.indices.map { clock.placed($0, length: clock.length($0, clock.nominal), from: earlyStart[task], reached: reached, resume: deadline).finish }.max() ?? end
            } else {
                let time = clock.parts[0]
                gap = time.workingMinutes(from: time.addWorking(time.nextWorkingStart(earlyStart[task]), done), to: deadline)
                end = time.addWorking(deadline, length - done)
            }
            // Its links may ask for a later finish (H-837 Tasks 20 and 31).
            end = max(end, clock.previousWorkingEnd(earlyFinish[task]))
        } else if let underWay = clock.underWay {
            let reached = clock.progress(from: earlyStart[task], done: underWay.done)
            let resume = clock.parts.indices.map { part in
                let own = clock.length(part, clock.nominal)
                return clock.parts[part].addWorking(end, min(0, clock.parts[part].workingMinutes(from: earlyStart[task], to: reached) - own))
            }.min() ?? end
            gap = resume > reached ? ClockFactory.working(clock.parts.map { ($0, reached, resume) }, from: reached, to: resume) : 0
        } else {
            let time = clock.parts[0]
            gap = time.workingMinutes(from: time.addWorking(time.nextWorkingStart(earlyStart[task]), done), to: time.addWorking(end, done - length))
        }
        guard gap > 0 else { return }
        restLate[task] = (gap, gap - had, end)
        holdRestLate(task)
        earlyFinish[task] = max(earlyFinish[task], end)
    }

    private mutating func holdRestLate(_ task: Int) {
        guard let rest = restLate[task] else { return }
        stretched[task] = rest.more
        // The stop counts as duration where the duration is what is set.
        if facts[task].isFixedDuration || facts[task].duration.isElapsed { stops[task] = nil } else { stops[task] = rest.gap }
        if facts[task].isFixedDuration { goesOn[task] = taskClock[task].parts[0].addWorking(finish(of: task, from: earlyStart[task], working: done(task)), rest.gap) }
        taskClock[task].gaps = rest.gap
        taskClock[task].setStops(splits(of: task), from: earlyStart[task])
        taskClock[task].underWay?.stop = rest.gap
        startedFinish[task] = rest.end
    }

    /// Whether what follows its start limits a Finish No Earlier Than task: one with a link of its own does, on its date
    /// or past it, but not inside an automatic summary (DF-41 to DF-51).
    private func answersToStartLinks(_ task: Int) -> Bool {
        if let summary = parent[task], !facts[summary].isManual { return false }
        return incoming[task].contains { !ignoredLinks.contains($0) && !isOff[links[$0].pred] }
    }

    /// An As Soon As Possible task that has not started.
    private func isOpen(_ node: Int) -> Bool {
        !isSummary[node] && facts[node].constraint.kind == .asSoonAsPossible && facts[node].actualStart == nil
            && !facts[node].isManual && !isInactive[node]
    }

    private func isStill(_ task: Int) -> Bool {
        facts[task].actualStart == nil && facts[task].actualFinish == nil && !facts[task].isManual && !isInactive[task]
    }

    /// Whether a task still to start is where its early dates have it, whatever follows: an As Soon As Possible one that isn't late,
    /// or another kept there for its deadline (SPEC 6.11).
    private func staysEarly(_ task: Int) -> Bool {
        if facts[task].actualStart != nil && facts[task].actualFinish == nil && !facts[task].isManual && !isInactive[task] {
            return facts[task].constraint.kind == .asSoonAsPossible && lateFinish[task] >= earlyFinish[task]
        }
        guard isStill(task) else { return false }
        if facts[task].constraint.kind == .asSoonAsPossible { return lateStart[task] >= earlyStart[task] && lateFinish[task] >= earlyFinish[task] }
        return lateStart[task] < earlyStart[task] && keepsEarlyDates(task)
    }

    /// Whether anything that follows a node, its own successors or those of the summaries above it, directly or through others,
    /// stays at its early dates.
    private func leadsToRoom(_ node: Int) -> Bool {
        let task = node >= count ? node - count : node
        return outgoing[task].contains { !ignoredLinks.contains($0) && hasRoom[links[$0].succ] } || parent[task].map { hasRoom[count + $0] } ?? false
    }

    /// Where a plan scheduled from its finish puts a task once its late dates are known:
    /// an As Soon As Possible one at its early dates or, if they are earlier, its late
    /// ones; any other at its late start (SPEC 6.11: S-006, S-007, S-012, S-013, S-034).
    mutating func placeFromFinish(_ task: Int) {
        let item = facts[task]
        var at = earlyStart[task], isLate = false
        if item.actualStart == nil && item.actualFinish == nil && !item.isManual,
           item.constraint.kind != .asSoonAsPossible || lateStart[task] < at || lateStart[task] == at && lateFinish[task] < earlyFinish[task] {
            if lateStart[task] < at && keepsEarlyDates(task) { worksLate.insert(task) } else { at = lateStart[task]; isLate = true }
        }
        scheduledStart[task] = at
        // One put at its late start finishes when its work does, also where that is its early start (H-099 Task 5, H-141 Task 11).
        // It keeps its own finish date as typed, unless what follows its start puts it there.
        let onDate = at == earlyStart[task] && earlyFinish[task] == item.constraint.date && lateFinish[task] >= earlyFinish[task]
        scheduledFinish[task] = isLate && !onDate ? finish(of: task, from: at) : startedFinish[task] ?? earlyFinish[task]
        if isLate && worksUpToFinish(task) {
            // Whoever is done sooner starts later: its people work up to its late finish (H-021 Tasks 7, 26 and 27, PM-32), or up to
            // its Finish No Later Than date when a later deadline is shown as that (H-162 Task 8).
            let limits = [lateFinish[task], item.constraint.kind == .finishNoLaterThan ? item.constraint.date : nil].compactMap { $0 }
            if let limit = limits.first(where: { start(of: task, toFinishAt: $0) <= at }) {
                scheduledFinish[task] = max(scheduledFinish[task], taskClock[task].previousWorkingEnd(limit))
            }
        }
        if isLate && taskClock[task].endsAsAsked && start(of: task, toFinishAt: lateFinish[task]) == at {
            scheduledFinish[task] = max(scheduledFinish[task], lateFinish[task])
        }
        if let levelsTo, levelsTo.tasks.contains(task) {
            let last = taskClock[task].previousWorkingEnd(levelsTo.moment)
            delays[task] = PlanDuration(minutes: min(0, last.minutes - scheduledFinish[task].minutes), unit: .days, isElapsed: true)
        }
        if delays[task].minutes < 0 {
            // Levelling moved it earlier, by so much time before its finish (PL-40, PL-53).
            let end = scheduledFinish[task].adding(minutes: delays[task].minutes)
            scheduledStart[task] = start(of: task, toFinishAt: end)
            scheduledFinish[task] = finish(of: task, from: scheduledStart[task])
            if worksUpToFinish(task) { scheduledFinish[task] = max(scheduledFinish[task], taskClock[task].previousWorkingEnd(end)) }
            // That is its late start then; its late finish stays the one it had (PL-40, PL-41, PL-53 to PL-58).
            lateStart[task] = scheduledStart[task]
        }
    }

    /// Whether the people on a task still to start work up to its finish, in a plan scheduled from its finish, where
    /// their calendars or work differ (SPEC 6.11).
    func worksUpToFinish(_ task: Int) -> Bool {
        let clock = taskClock[task]
        return !project.scheduleFromStart && facts[task].actualStart == nil && clock.parts.count > 1 && clock.waits == nil && clock.gaps == 0
            && (clock.lengths != nil || clock.parts.contains { $0 !== clock.parts[0] })
    }

    /// A late As Soon As Possible or Start No Earlier Than task with a deadline and links of its own, which nothing
    /// follows, stays at its early dates, whatever the deadline (SPEC 6.11 point 7; FN-35 to FN-38, H-069 Task 31).
    private func keepsEarlyDates(_ task: Int) -> Bool {
        guard let deadline = facts[task].deadline, [.asSoonAsPossible, .asLateAsPossible, .startNoEarlierThan, .finishNoEarlierThan].contains(facts[task].constraint.kind) else { return false }
        return outgoing[task].allSatisfy(ignoredLinks.contains)
            && incoming[task].contains {
                // A summary's start holds nothing (DF-07, H-052 Task 28).
                guard !ignoredLinks.contains($0), !isOff[links[$0].pred], !(isSummary[links[$0].pred] && links[$0].link.type == .startToStart) else { return false }
                // Nor does a link that allows its late dates (H-256 Task 28).
                let entry = links[$0]
                let limit = linkLimit(entry.link, from: entry.pred, to: task, start: earlyStart[entry.pred], finish: earlyFinish[entry.pred])
                return (entry.link.type.toFinish ? lateFinish[task] : lateStart[task]) < limit
            }
            // One whose late dates end before its deadline, at a weekend say, goes to them (H-155 Task 12, H-308 Task 18, H-431 Task 22,
            // H-463 Tasks 10 and 17, H-492 Task 17; not H-115 Task 29, elapsed).
            && finish(of: task, from: lateStart[task]) >= deadline
            // Nor does a Finish No Earlier Than one whose date is after its deadline (H-1077 Task 23).
            && !(facts[task].constraint.kind == .finishNoEarlierThan && facts[task].constraint.date.map { $0 > deadline } == true)
    }

    /// Takes the stop before what is left of each started task with a date away: it is placed anew.
    private mutating func dropStops() {
        guard !project.honorConstraints, project.splitsInProgressTasks else { return }
        for task in 0..<count where facts[task].actualStart != nil && !facts[task].splits.isEmpty {
            let item = facts[task], done = done(task)
            guard item.actualFinish == nil, item.constraint.date != nil, !isSummary[task], !item.isManual, !isInactive[task], !item.isFixedDuration, !item.duration.isElapsed,
                  done > 0, done < minutes(task), item.splits.allSatisfy({ abs($0.offset - done) <= 1 }) else { continue }
            facts[task].splits = []
            facts[task].span = minutes(task)
            project.tasks[task].splits = []
            taskClock[task].gaps = 0
            taskClock[task].contours = []
            taskClock[task].underWay?.stop = 0
        }
    }

    /// Finishes each started task with a date as late as what follows it now allows (H-308 Task 3, H-496 Task 4).
    private mutating func putRestsWhereAllowed() {
        for (task, ceiling) in restCeiling where ceiling > (startedFinish[task] ?? earlyFinish[task]) {
            let finish = earlyFinish[task], shown = startedFinish[task] ?? finish
            putRestLate(task, before: ceiling)
            earlyFinish[task] = finish
            guard let end = startedFinish[task], end > shown else { continue }
            lateFinish[task] = end
            scheduledFinish[task] = end
            if end > finish { hasRest.insert(task) }
        }
    }

    /// Where links win, puts a late task at its early dates when a link of its own from a started task, or from one
    /// put early for this reason, doesn't allow its late ones (SPEC 6.11).
    private mutating func followHeldTasks() {
        guard facts.contains(where: { $0.actualStart != nil }) else { return }
        for node in order where node < count {
            let item = facts[node]
            if isSummary[node] {
                // So does a summary that starts when such a task lets it, for what follows it (H-325 Tasks 3 and 9;
                // not H-126 Task 8, H-431 Task 16, which another task holds longer).
                heldLate[node] = !item.isManual && !isInactive[node] && lateStart[node] < earlyStart[node]
                    && heldFloors(node, aboveToo: false).0.map { taskClock[node].base.nextWorkingStart($0) >= earlyStart[node] } == true
                continue
            }
            heldLate[node] = item.actualStart != nil || item.actualFinish != nil
            if heldLate[node] || item.isManual || isInactive[node] { continue }
            if lateStart[node] >= earlyStart[node] {
                // One that gave way stays there, also when it then has until later (H-496 Task 5).
                if gaveWay[node] != nil && lateStart[node] > earlyStart[node] {
                    scheduledStart[node] = earlyStart[node]
                    scheduledFinish[node] = earlyFinish[node]
                }
                continue
            }
            guard isHeld(node, start: min(scheduledStart[node], lateStart[node]), finish: min(scheduledFinish[node], lateFinish[node])) else { continue }
            heldLate[node] = true
            if item.constraint.kind != .mustStartOn && item.constraint.kind != .mustFinishOn { worksLate.insert(node) }
            if item.constraint.kind == .startNoEarlierThan || item.constraint.kind == .mustStartOn || item.constraint.kind == .mustFinishOn || item.constraint.kind == .finishNoEarlierThan {
                let (start, finish) = heldFloors(node)
                let moved = dates(of: node, SchedulingRun.later(start, lateStart[node]), finish)
                if moved.0 < earlyStart[node], isNeededBeforeDate(node) { (earlyStart[node], earlyFinish[node]) = moved }
            }
            scheduledStart[node] = earlyStart[node]
            scheduledFinish[node] = earlyFinish[node]
        }
    }

    /// Moves every task to where a plan scheduled from its finish has it; Early Start and
    /// Early Finish go on showing the early dates.
    mutating func scheduleFromFinish() {
        if project.multipleCriticalPaths { endChainsEarly() }
        if !project.honorConstraints {
            putRestsWhereAllowed()
            followHeldTasks()
            leadToHeldTasks()
        }
        // In dependency order, so that whatever a subtask or its summaries follow has its dates already.
        for node in order {
            if node < count { continue }
            let task = node - count
            var first: WallTime? = nil, last: WallTime? = nil
            if isHollow[task] { continue }
            for kid in rollupChildren(task) {
                if !isSummary[kid] && scheduledStart[kid] > lateStart[kid] && isOpen(kid)
                    && keepsEarlyDates(kid) {
                    // A summary counts one kept at its early dates by its late ones (PM-21 to PM-24, DF-01 to DF-04).
                    first = SchedulingRun.earlier(first, lateStart[kid])
                    last = SchedulingRun.later(last, lateFinish[kid])
                    continue
                }
                let asEarly = !isSummary[kid] && countsEarly(kid)
                first = SchedulingRun.earlier(first, asEarly ? earlyStart[kid] : scheduledStart[kid])
                last = SchedulingRun.later(last, asEarly ? earlyFinish[kid] : scheduledFinish[kid])
                if isSummary[kid], facts[kid].isManual {
                    if let own = facts[kid].manualStart { first = SchedulingRun.earlier(first, own) }
                    if let own = facts[kid].manualFinish { last = SchedulingRun.later(last, own) }
                }
            }
            scheduledStart[task] = first ?? earlyStart[task]
            scheduledFinish[task] = last ?? earlyFinish[task]
        }
        // One that keeps its early dates for its deadline does so too, but its summaries still count its late ones (FN-38).
        if project.multipleCriticalPaths { endChainsEarly(late: true) }
        for (task, more) in keptLength where scheduledStart[task] == earlyStart[task] && scheduledFinish[task] == earlyFinish[task] { stretched[task] = more }
        for task in 0..<count {
            shownEarlyStart[task] = earlyStart[task]
            if !isSummary[task] && scheduledStart[task] < earlyStart[task] && facts[task].actualStart == nil
                && taskClock[task].base.workingMinutes(from: scheduledStart[task], to: earlyStart[task]) == 0 {
                // One put earlier by no working time shows that start as its early one too (FN-28 Task 3).
                shownEarlyStart[task] = scheduledStart[task]
            }
            shownEarlyFinish[task] = earlyFinish[task]
            earlyStart[task] = scheduledStart[task]
            earlyFinish[task] = scheduledFinish[task]
        }
    }

    /// Whether a summary counts this subtask with its early dates: an As Soon As Possible one put late, where the summary or anything
    /// in it leads to a task that stays early (SPEC 6.11 point 7).
    private func countsEarly(_ task: Int) -> Bool {
        guard parent[task].map({ hasRoom[$0] }) ?? false else { return false }
        if isOpen(task) { return scheduledStart[task] < earlyStart[task] }
        // So does a started one shown to finish later (H-126 Task 3, H-977 Task 16, H-1068 Task 9).
        return !project.honorConstraints && facts[task].constraint.kind == .asSoonAsPossible && facts[task].actualStart != nil && facts[task].actualFinish == nil
            && !facts[task].isManual && !isInactive[task] && scheduledFinish[task] < earlyFinish[task]
    }

    /// A task held to its early dates counts as one that stays there for what leads to it, unless its deadline keeps it there
    /// (H-1011 Task 25). A started task doesn't pass that on, but its summaries see what it leads to itself (H-1068 Tasks 9 and 11).
    private mutating func leadToHeldTasks() {
        guard heldLate.contains(true) else { return }
        for node in order.reversed() {
            if node >= count { hasRoom[node] = leadsToRoom(node); continue }
            if isSummary[node] {
                hasRoom[node] = rollupChildren(node).contains { hasRoom[$0] || !isSummary[$0] && facts[$0].actualStart != nil && leadsToRoom($0) }
            } else {
                hasRoom[node] = staysEarly(node) || facts[node].actualStart == nil && (wasPutEarly(node) && !keepsEarlyDates(node) || leadsToRoom(node))
            }
        }
    }

    /// Whether a task still to start was held to its early dates (`followHeldTasks`).
    private func wasPutEarly(_ task: Int) -> Bool {
        !heldLate.isEmpty && heldLate[task] && facts[task].actualStart == nil
    }

    // MARK: Whole run

    /// Pins As Late As Possible tasks at their late start. Returns whether any moved.
    mutating func pinLateTasks() -> Bool {
        var pinnedAny = false
        for task in 0..<count where !isSummary[task] {
            let item = facts[task]
            if item.constraint.kind == .asLateAsPossible && item.actualStart != nil && item.actualFinish == nil && item.percentComplete > 0
                && (item.duration.isElapsed || task == justStarted) && !item.isManual && project.splitsInProgressTasks && lateFinish[task] > earlyFinish[task] {
                // Under way, an elapsed one lasts until its late finish when that moves later (H-236 Task 16, H-274 Task 29), and
                // one of fixed duration does when it starts, as what follows its start no longer holds it (H-536 Task 23).
                grownTo[task] = lateFinish[task]
                pinnedAny = true
            }
            if item.constraint.kind == .asLateAsPossible && item.actualStart == nil && !item.isManual && lateStart[task] >= earlyStart[task] {
                let isLater = lateStart[task] > earlyStart[task]
                pinnedStart[task] = isLater ? lateStart[task] : earlyStart[task]
                pinnedFinish[task] = isLater ? lateFinish[task] : earlyFinish[task]
                firstEarlyStart[task] = shownEarlyStart[task] ?? earlyStart[task]
                firstEarlyFinish[task] = earlyFinish[task]
                if isLater { pinnedAny = true }
                else if lateFinish[task] > earlyFinish[task] && !item.duration.isElapsed {
                    // It may start no later but finish later, with what follows it after that (H-548 Task 26).
                    countedFinish[task] = lateFinish[task]
                    pinnedAny = true
                }
            }
        }
        if pinnedAny { countLateTasks() }
        return pinnedAny
    }

    /// An ALAP task that is already late stays where it is when one before it is pinned, but what follows it then goes by
    /// its late dates (H-163 Task 7, H-275 Task 23, H-359 Tasks 11 and 12, H-419 Task 34).
    private mutating func countLateTasks() {
        followsPinned = Array(repeating: false, count: count)
        var open = (0..<count).filter { pinnedStart[$0] != nil }
        while let task = open.popLast() {
            var from: Int? = task
            while let row = from {
                for index in outgoing[row] where !ignoredLinks.contains(index) {
                    var next = [links[index].succ]
                    while let succ = next.popLast() {
                        if followsPinned[succ] { continue }
                        followsPinned[succ] = true
                        if isSummary[succ] { next += children[succ] } else { open.append(succ) }
                    }
                }
                from = parent[row]
            }
        }
        for task in 0..<count where !isSummary[task] && pinnedStart[task] == nil && lateStart[task] < earlyStart[task] {
            let item = facts[task]
            guard item.constraint.kind == .asLateAsPossible && item.actualStart == nil && !item.isManual else { continue }
            countedStart[task] = lateStart[task]
            countedFinish[task] = lateFinish[task]
        }
    }

    mutating func run() {
        passes()
        if !project.scheduleFromStart { scheduleFromFinish() }
        if clocks.projectTime.anyFellBack || taskClock.contains(where: { $0.fellBack }) {
            warnings.append(PlanWarning("A calendar has no working time for ten years or more; dates on it were counted as 24 hours a day."))
        }
    }

    /// The forward and backward passes. From the finish, each task's place is then in `scheduledStart` and `scheduledFinish`.
    mutating func passes() {
        buildOrder()
        if project.scheduleFromStart {
            planStart = project.startDate
            forwardPass()
            projectFinish = latestEarlyFinish
            backwardPass()
            if pinLateTasks() {
                // The plan's finish stays what it was, also when a follower now ends later (DF-15, H-043).
                // They stay where they are now, also when a predecessor moves on after another of them
                // (H-262 Task 6, H-283 Task 14).
                holdsPinned = true
                if project.multipleCriticalPaths { firstFinish = earlyFinish }
                let asked = countedStart.isEmpty ? [] : linkedStart
                forwardPass()
                holdsPinned = false
                // The slack of a task held to its date counts from where those tasks are all the same (H-419 Tasks 36, 39 and 44).
                for (task, first) in asked.enumerated() { if let first, let now = linkedStart[task], now < first { linkedStart[task] = first } }
                backwardPass()
                firstFinish = []
            }
        } else {
            // SPEC 6.11: late dates against the fixed finish first.
            dropStops()
            let fixedFinish = project.finishDate
            planStart = project.startDate
            forwardPass()
            projectFinish = fixedFinish
            placingFromFinish = true
            backwardPass()
            placingFromFinish = false
            openLateStart = lateStart
            openLateFinish = lateFinish
            // Where dates win, one that finishes no earlier than its date doesn't bring the plan's start before it (H-155 Task 2, H-189 Task 3).
            planStart = earliestLateStart(before: fixedFinish, placedByDate: !project.honorConstraints)
            if project.multipleCriticalPaths {
                openGroupStart = openLateStart
                for node in order where node >= count {
                    let kids = rollupChildren(node - count)
                    if let first = kids.map({ openGroupStart[$0] }).min() { openGroupStart[node - count] = first }
                }
            }
            placedFromFinish = true
            if !project.honorConstraints { heldLate = Array(repeating: false, count: count) }
            forwardPass()
            backwardPass()
            if !restLate.isEmpty || !heldLate.isEmpty && (0..<count).contains(where: { gaveWayLate($0) }) {
                // What follows them waits for their new finish (FN-32, H-010 Task 15).
                forwardPass()
                backwardPass()
            }
            // Levelling, and where what follows them is put, can bring tasks before that start, and the plan starts with them
            // (H-407 Task 19, H-542 Task 2, H-1068 Task 1; not with one that its date alone places, H-1382 Task 2, H-854 Task 3).
            let earliest = earliestLateStart(before: planStart, placedByDate: false)
            if earliest < planStart {
                planStart = earliest
                forwardPass()
                backwardPass()
            }
            if (0..<count).contains(where: { isOff[$0] && lateStart[$0] < planStart }) {
                opensEarlier = true
                for node in order where isOff[node < count ? node : node - count] { place(node) }
            }
        }
    }

    /// The earliest late start of the tasks, or of all but Finish No Earlier Than ones still to start.
    private func earliestLateStart(before finish: WallTime, placedByDate: Bool) -> WallTime {
        var earliest = finish
        for task in 0..<count where !isSummary[task] && !isInactive[task] {
            if !placedByDate && facts[task].constraint.kind == .finishNoEarlierThan && facts[task].actualStart == nil { continue }
            earliest = min(earliest, lateStart[task])
        }
        return earliest
    }

    // MARK: Results (SPEC 6.8, 5.2, 5.5 to 5.7)

    // Mutating only because Swift 6.0's compiler crashes on it otherwise (the run isn't copyable).
    mutating func apply(to project: inout Project) {
        let limit = project.criticalSlackLimit * project.minutesPerDay
        for task in 0..<count {
            project.tasks[task].isSummary = isSummary[task]
            if stops[task] != nil { project.tasks[task].splits = splits(of: task) }
            if !isSummary[task] && (lastsLonger(task) || restLate[task] != nil && facts[task].duration.isElapsed) && stretched[task] > 0 {
                let length = minutes(task) + stretched[task]
                // What is done stays done: it is a smaller share of the longer task (G-007: 50% became 29%).
                let done = task == justStarted && grownTo[task] != nil && !facts[task].duration.isElapsed ? Int(rounding: Double(length) * Double(facts[task].percentComplete) / 100) : done(task)
                if !facts[task].isFinished { project.tasks[task].percentComplete = Int(rounding: Double(100 * done) / Double(length)) }
                project.tasks[task].duration.minutes = length
                if !facts[task].isFinished && facts[task].percentComplete > 0 { project.tasks[task].actualDuration = done }
            }
            if let length = milestoneGrowth[task] {
                project.tasks[task].duration.minutes = length
                project.tasks[task].percentComplete = 0
                project.tasks[task].actualDuration = 0
            }
            project.tasks[task].earlyStart = shownEarlyStart[task] ?? earlyStart[task]
            project.tasks[task].earlyFinish = shownEarlyFinish[task] ?? earlyFinish[task]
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
            if project.scheduleFromStart && finishDriven[task] && !isSummary[task] && !finishesOnDate(task) && hasPersonAndMaterial(task) {
                // Finished by a link outside working time, it shows when the work on it ends; Early Finish keeps the link's time.
                project.tasks[task].finish = max(earlyStart[task], taskClock[task].previousWorkingEnd(earlyFinish[task]))
            }
            if project.tasks[task].isManual && project.tasks[task].manualStart == nil {
                project.tasks[task].manualStart = earlyStart[task]
            }
        }
        // Leaf slack and the critical path.
        for task in 0..<count where !isSummary[task] {
            let item = facts[task]
            // An elapsed task's slack is elapsed time too (X-001 Task 19: 629 hours).
            let time = item.duration.isElapsed ? clocks.elapsed : taskClock[task].base
            // From the finish, slack counts from the early dates, not where the task was put (S-006 Task B).
            let slackStart = project.scheduleFromStart ? earlyStart[task] : shownEarlyStart[task] ?? earlyStart[task]
            let slackFinish = project.scheduleFromStart ? earlyFinish[task] : shownEarlyFinish[task] ?? earlyFinish[task]
            let startSlack = time.workingMinutes(from: slackStart, to: lateStart[task])
            let finishSlack = time.workingMinutes(from: slackFinish, to: lateFinish[task])
            // A started task's slack is at its finish; its start has happened (K-010, K-019).
            let started = item.actualStart != nil && item.actualFinish == nil
            // A manual one may start or finish outside working time, so its finish counts too.
            let atFinish = started || item.isManual && project.scheduleFromStart
            var total = atFinish ? finishSlack : min(startSlack, finishSlack)
            if !atFinish && project.scheduleFromStart, let asked = linkedStart[task] {
                // Held by its date before its links allow: it is at least that late (H-018 Task 7,
                // H-014 Task 15).
                total = min(total, linkedFinish[task].map { time.workingMinutes(from: $0, to: earlyFinish[task]) }
                    ?? time.workingMinutes(from: asked, to: earlyStart[task]))
            }
            if started {
                if item.constraint.kind == .mustFinishOn && project.scheduleFromStart, let date = item.constraint.date {
                    // Its slack counts to its date (H-117 Task 23, H-197 Task 7, H-250 Task 17), with several critical paths
                    // to its early finish when that is sooner (H-201 Task 7).
                    let latest = project.multipleCriticalPaths ? min(date, earlyFinish[task]) : date
                    total = time.workingMinutes(from: linkedFinish[task] ?? earlyFinish[task], to: latest)
                    if linkedFinish[task] == nil { lateFinish[task] = latest }
                } else if item.constraint.kind == .finishNoEarlierThan && project.scheduleFromStart, let date = item.constraint.date, date > lateFinish[task] {
                    // It can't be late for finishing by its earliest date (H-051 Task 5, H-061 Task 10, H-183 Task 14, H-184 Task 3).
                    lateFinish[task] = date
                    total = time.workingMinutes(from: earlyFinish[task], to: date)
                } else if item.constraint.kind == .asLateAsPossible && project.scheduleFromStart {
                    // Only a deadline makes one that is as late as possible late (H-129 Task 25, H-154 Task 10, H-188 Task 9; H-051 Task 16).
                    total = item.deadline.map { min(0, time.workingMinutes(from: earlyFinish[task], to: $0)) } ?? 0
                } else if let asked = linkedFinish[task] {
                    total = min(total, time.workingMinutes(from: asked, to: lateFinish[task]))
                }
                project.tasks[task].lateFinish = shownLateFinish(task)
            } else if item.actualFinish == nil && linkedStart[task] == nil && slackStart == earlyStart[task] && lateFinish[task] <= earlyFinish[task]
                        && (project.scheduleFromStart || lateStart[task] <= earlyStart[task]) {
                // Late by no working time is not late: the late dates are shown as the
                // scheduled ones (S-011 Task A, X-004 Tasks 3 and 8).
                let clock = minutes(task) == 0 ? time : taskClock[task].base
                if clock.workingMinutes(from: lateFinish[task], to: earlyFinish[task]) == 0
                    && clock.workingMinutes(from: lateStart[task], to: earlyStart[task]) == 0 {
                    total = 0
                    project.tasks[task].lateStart = earlyStart[task]
                    project.tasks[task].lateFinish = earlyFinish[task]
                }
            }
            // One kept on its date is as late as its successors make it (DF-14, DF-23, H-079 Task 1).
            if let asked = askedLateStart[task] { total = min(total, time.workingMinutes(from: earlyStart[task], to: asked)) }
            if let asked = askedByLateDates[task], asked < slackStart { total = min(total, time.workingMinutes(from: slackStart, to: asked)) }
            var free = freeRoom(task, on: time)
            if !project.scheduleFromStart {
                // Nor can it move past its own late finish (S-013 Task B).
                free = min(free ?? total, time.workingMinutes(from: earlyFinish[task], to: max(earlyFinish[task], lateFinish[task])))
                // Nor its late start: one that levelling moved earlier has none left (PL-53 to PL-58), nor has one whose
                // deadline is later than its date (FN-11).
                if lateStart[task] >= earlyStart[task] { free = min(free!, time.workingMinutes(from: earlyStart[task], to: lateStart[task])) }
            }
            let finished = item.isFinished
            project.tasks[task].totalSlack = finished ? 0 : total
            project.tasks[task].freeSlack = finished ? 0 : max(0, min(free ?? total, total))
            // An inactive task is never critical (SPEC 6.12).
            project.tasks[task].isCritical = !finished && !isInactive[task] && total <= limit
        }

        // Assignments: dates on their own calendars, work, costs.
        for task in 0..<count where !assignmentsOf[task].isEmpty {
            let item = project.tasks[task]
            let placed = (earlyStart[task], earlyFinish[task])
            defer { (earlyStart[task], earlyFinish[task]) = placed }
            if worksLate.contains(task) {
                // A late task kept or put at its early dates: its people and materials stay at its late ones
                // (H-024 Tasks 15, 33 and 45, H-034 Task 29, PM-24 Tied).
                (earlyStart[task], earlyFinish[task]) = (lateStart[task], lateFinish[task])
            }
            let length = item.duration.minutes
            let gaps = SchedulingRun.span(item) - length
            let underWay = taskClock[task].placed(from: earlyStart[task])
            if let underWay, abs(underWay.duration - length) > 1, let done = taskClock[task].underWay?.done, underWay.duration > 0 {
                // Someone who was away can now go on with the rest: 56 hours became 54 (PP-10).
                project.tasks[task].duration.minutes = underWay.duration
                project.tasks[task].percentComplete = Int(rounding: Double(100 * done) / Double(underWay.duration))
                project.tasks[task].actualDuration = done
            }
            var part = -1
            // The people first: a material's dates come from theirs.
            for people in 0..<2 { for index in assignmentsOf[task] {
                let assignment = project.assignments[index]
                let scheduled = !isSummary[task] && length > 0 && clocks.isScheduled(assignment, of: item)
                if scheduled != (people == 0) { continue }
                let resource = resourceOf[index].map { project.resources[$0] }
                let clock = scheduled ? clocks.clock(for: assignment, of: item) : clocks.base(item)
                if scheduled && item.isManual && assignment.delay + assignment.levelingDelay <= 0 {
                    // People on a manually scheduled task are on it from its start to its finish, as given:
                    // on a Saturday too, and whatever their work comes to (H-008 Task 12, H-045 Tasks 16 and 26).
                    project.assignments[index].start = earlyStart[task]
                    project.assignments[index].finish = earlyFinish[task]
                } else if scheduled && clocks.hasNoWork(assignment, of: item) {
                    // At the task's start, or its finish in a plan scheduled from its finish (16 of 16 in run 3).
                    let at = project.scheduleFromStart ? earlyStart[task] : earlyFinish[task]
                    project.assignments[index].start = at
                    project.assignments[index].finish = at
                } else if scheduled && item.type == .fixedDuration {
                    // A fixed-duration task keeps its dates on its own calendar; the
                    // assignment works inside them on the resource's, and its work is
                    // what the resource can do there (R-004, R-011: a day of leave
                    // takes a day's work off).
                    let start = clock.nextWorkingStart(earlyStart[task])
                    var end = clock.previousWorkingEnd(item.actualFinish ?? earlyFinish[task])
                    var assignment = assignment
                    if let next = goesOn[task], let length = Scheduler.assignmentSpan(assignment), assignment.finish > assignment.start {
                        // What is left of its work waits as the task does.
                        let reached = finish(of: task, from: earlyStart[task], working: done(task)), before = clock.workingMinutes(from: start, to: reached)
                        let more = clock.workingMinutes(from: reached, to: next) - assignment.shape.wait(after: before, of: length)
                        if let shape = assignment.shape.stopped(for: more, after: before, of: length) { assignment.customShape = shape }
                    }
                    if assignment.customShape != nil, assignment.overtimeWork == 0, !item.isManual, item.splits.isEmpty, let length = Scheduler.assignmentSpan(assignment) {
                        project.assignments[index].customShape = assignment.customShape
                        end = min(end, clock.addWorking(start, length))
                    }
                    if assignment.isFlat && assignment.overtimeWork == 0 && !item.isManual {
                        let available = clock.workingMinutes(from: earlyStart[task], to: earlyFinish[task])
                        var work = Int(rounding: assignment.units * Double(available))
                        if clocks.keepsWork(assignment, of: item) && assignment.work < work {
                            // Its work was set when the duration was, and stays when the task moves or grows.
                            work = assignment.work
                            if restLate[task] == nil {
                                var own = clock.addWorking(start, Int(rounding: Double(work) / assignment.units))
                                for stop in item.splits.isEmpty ? [] : ClockFactory.stops(of: item, from: earlyStart[task], on: taskClock[task].splitClocks) where stop.from < own {
                                    own = clock.addWorking(own, clock.workingMinutes(from: stop.from, to: stop.to))
                                }
                                end = min(end, own)
                            }
                        }
                        project.assignments[index].work = work
                    }
                    project.assignments[index].start = start
                    project.assignments[index].finish = max(start, end)
                } else if scheduled {
                    part += 1
                    if let own = underWay?.assignments[part] {
                        project.assignments[index].start = own.start
                        project.assignments[index].finish = own.finish
                        let costs = Costing.costs(of: project.assignments[index], resource: resource, task: item,
                                                  from: earlyStart[task], to: earlyFinish[task], clock: clock, base: taskClock[task].base, people: taskClock[task].splitClocks,
                                                  share: own.length > 0 ? Double(own.done) / Double(own.length) : 0)
                        project.assignments[index].cost = costs.cost
                        project.assignments[index].actualCost = costs.actual
                        continue
                    }
                    if !taskClock[task].contours.isEmpty, item.actualFinish == nil, !worksUpToFinish(task) {
                        let own = taskClock[task].stopped(part, from: earlyStart[task])
                        project.assignments[index].start = own.start
                        project.assignments[index].finish = own.finish
                        let costs = Costing.costs(of: project.assignments[index], resource: resource, task: item,
                                                  from: earlyStart[task], to: earlyFinish[task], clock: clock, base: taskClock[task].base, people: taskClock[task].splitClocks)
                        project.assignments[index].cost = costs.cost
                        project.assignments[index].actualCost = costs.actual
                        continue
                    }
                    // Its own delay is working time after the task's start (V-002: 4 days).
                    let wait = assignment.delay + assignment.levelingDelay
                    var start = clock.nextWorkingStart(earlyStart[task])
                    if wait > 0 { start = clock.nextWorkingStart(clock.addWorking(start, wait)) }
                    let own = taskClock[task].lengths?[part] ?? (!assignment.isFlat || assignment.overtimeWork > 0 || item.isManual
                        ? Scheduler.assignmentSpan(assignment) ?? length : length)
                    if worksUpToFinish(task) {
                        start = max(start, clock.addWorking(earlyFinish[task], -own))
                    }
                    project.assignments[index].start = start
                    // Done, an assignment still ends when its own work does (R-002: the
                    // added person finished on the 6th, the task on the 10th).
                    let end = clock.addWorking(start, own + gaps)
                    project.assignments[index].finish = item.actualFinish.map { min($0, end) } ?? end
                } else {
                    let (start, finish) = supplyDates(assignment, of: task, in: project)
                    project.assignments[index].start = start
                    project.assignments[index].finish = finish
                    // Without this Project takes the material for used up at once, and starts the task when the one before it ends (SPEC 5.6).
                    if assignment.work == 0, resource?.type == .material { project.assignments[index].work = Int(rounding: assignment.units * 60) }
                }
                if isSummary[task] { continue } // Costed once its own progress is known, below.
                let placed = project.assignments[index]
                let costs = Costing.costs(of: placed, resource: resource, task: item,
                                          from: earlyStart[task], to: earlyFinish[task],
                                          clock: clock, base: taskClock[task].base, people: taskClock[task].splitClocks)
                project.assignments[index].cost = costs.cost
                project.assignments[index].actualCost = costs.actual
            } }
            if !project.scheduleFromStart && !isSummary[task] && isStill(task) && hasPersonAndMaterial(task) {
                // From the finish, one put on a day before any of its people start shows the day they do; its early or late start keeps
                // the time (H-022 Task 11, H-324 Task 18, H-470 Task 12; not H-115 Task 2, put in a lunch hour).
                let first = assignmentsOf[task].filter { resourceOf[$0].map { project.resources[$0].type } == .work }.map { project.assignments[$0].start }.min()
                if let first, first.dayIndex > placed.0.dayIndex, first <= placed.1 { project.tasks[task].start = first }
            }
        }

        // Leaf work and cost.
        for task in 0..<count where !isSummary[task] {
            if let union = unionOfAssignments(task, in: project) { project.tasks[task].duration.minutes = union }
            let item = project.tasks[task]
            var work = 0
            var cost = item.fixedCost
            var actual = SchedulingRun.actualFixedCost(item)
            for row in assignmentsOf[task] {
                // A material resource's "work" is its quantity; it is not part of the task's work (Project run 1: R-003).
                if let resource = resourceOf[row], project.resources[resource].type == .work { work += project.assignments[row].work }
                cost += project.assignments[row].cost
                actual += project.assignments[row].actualCost
            }
            project.tasks[task].work = work
            project.tasks[task].cost = cost
            project.tasks[task].actualCost = actual
        }

        // Summaries, deepest first.
        let calendarTime = clocks.projectTime
        for task in (0..<count).reversed() where isSummary[task] {
            let kids = rollupChildren(task)
            // A summary's slack is measured on its own dates like a task's, and it is
            // critical by its own slack (answer key: 48 of 49 summaries' slack, all 203
            // summaries' critical flags; K-014: 16 hours, not its subtask's 0).
            let summaryTime = taskClock[task].base
            // A manually scheduled summary's is measured on the dates it was given.
            let own = facts[task].isManual && project.scheduleFromStart ? facts[task] : nil
            // From the finish it is how much earlier than its early dates it was put.
            let fromFinish = !project.scheduleFromStart
            let ownStart = own?.manualStart ?? (fromFinish ? shownEarlyStart[task] : nil) ?? earlyStart[task]
            let ownFinish = own?.manualFinish ?? (fromFinish ? shownEarlyFinish[task] : nil) ?? earlyFinish[task]
            var ownLateStart = fromFinish ? earlyStart[task] : lateStart[task], ownLateFinish = fromFinish ? earlyFinish[task] : lateFinish[task]
            if let given = own?.manualStart { ownLateStart = max(ownLateStart, given) }
            if let given = own?.manualFinish { ownLateFinish = max(ownLateFinish, given) }
            if own != nil {
                project.tasks[task].lateStart = ownLateStart
                project.tasks[task].lateFinish = ownLateFinish
            }
            let finishRoom = summaryTime.workingMinutes(from: ownFinish, to: ownLateFinish)
            // Once a subtask has started, only its finish counts, as for a task (X-005 Task 8).
            var summarySlack = own != nil && kids.allSatisfy({ project.tasks[$0].actualFinish != nil }) ? 0 : kids.contains { project.tasks[$0].actualStart != nil } ? finishRoom
                : min(summaryTime.workingMinutes(from: ownStart, to: ownLateStart), finishRoom)
            let summaryFree = freeRoom(task, on: summaryTime)
            if fromFinish && project.multipleCriticalPaths { summarySlack = min(0, summarySlack) }
            project.tasks[task].totalSlack = summarySlack
            // From the finish, a phase can have slack but none of it is free (DF-54, DF-55; H-068, H-079, H-155, H-178).
            project.tasks[task].freeSlack = fromFinish ? 0 : max(0, min(summaryFree ?? summarySlack, summarySlack))
            let span = calendarTime.workingMinutes(from: earlyStart[task], to: earlyFinish[task])
            project.tasks[task].duration = PlanDuration(minutes: max(0, span), unit: .days)
            if facts[task].isManual {
                // It shows the dates it was given and the length of its subtasks' span (G-001 to G-004).
                // Setting its duration cleared the finish.
                project.tasks[task].manualFinish = facts[task].manualFinish
                if let given = facts[task].manualStart { project.tasks[task].start = given; project.tasks[task].earlyStart = given }
                if let given = facts[task].manualFinish { project.tasks[task].finish = given; project.tasks[task].earlyFinish = given }
            }
            // From its subtasks at every level, by their durations (X-016 Task 6: 22%, where
            // the summaries below it would give 12).
            let leaves = leafTasks(under: task)
            var weighted = 0.0
            var total = 0.0
            for leaf in leaves {
                let weight = Double(max(project.tasks[leaf].duration.minutes, 0))
                weighted += weight * 100 * project.tasks[leaf].doneShare
                total += weight
            }
            var startedDates: [WallTime] = []
            var finishedDates: [WallTime] = []
            var allFinished = true
            var childWork = 0
            var childCost = 0.0
            var childActual = 0.0
            for kid in kids {
                let child = project.tasks[kid]
                if let started = child.actualStart { startedDates.append(started) }
                if let done = child.actualFinish { finishedDates.append(done) } else { allFinished = false }
                childWork += child.work
                childCost += child.cost
                childActual += child.actualCost
            }
            // Without any duration under it, it is complete or it is not (run 1: X-008 Task 20);
            // and short of 100% until all of it is done (run 1: X-026 Task 15).
            let percent = allFinished && !leaves.isEmpty ? 100 : total > 0 ? min(99, Int(rounding: weighted / total)) : 0
            project.tasks[task].percentComplete = percent
            // One whose subtasks overrun the dates it was given is never critical.
            let overrun = own != nil && (earlyFinish[task] > ownFinish || earlyStart[task] < ownStart)
            project.tasks[task].isCritical = percent < 100 && summarySlack <= limit && !overrun
            // A started summary's actual start is its start, not its first subtask's
            // (answer key: all 81 started summaries; X-020: 2 March, its child 18 March).
            project.tasks[task].actualStart = startedDates.isEmpty ? nil : project.tasks[task].start
            project.tasks[task].actualFinish = allFinished ? finishedDates.max() : nil
            project.tasks[task].isMilestone = false
            let summary = project.tasks[task]
            // Its own assignments work for as long as it lasts, on top of its subtasks' work.
            for index in assignmentsOf[task] {
                let resource = resourceOf[index].map { project.resources[$0] }
                let costs = Costing.costs(of: project.assignments[index], resource: resource, task: summary,
                                          from: earlyStart[task], to: earlyFinish[task],
                                          clock: summaryTime, base: summaryTime, people: [summaryTime])
                project.assignments[index].cost = costs.cost
                project.assignments[index].actualCost = costs.actual
                childCost += costs.cost
                childActual += costs.actual
                if resource?.type == .work { childWork += project.assignments[index].work }
            }
            project.tasks[task].work = childWork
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

    /// When an assignment that is not scheduled on a calendar of its own runs. A material or
    /// a cost is there from the first person's start to the last one's finish (H-005 Task 24,
    /// H-009 Task 35); on a task without people, for the task's own working time (H-015 Task 41).
    func supplyDates(_ assignment: Assignment, of task: Int, in project: Project) -> (WallTime, WallTime) {
        var start = earlyStart[task], finish = earlyFinish[task]
        guard !isSummary[task], minutes(task) > 0, !facts[task].duration.isElapsed,
              let resource = clocks.resource(assignment.resourceUID), resource.type != .work else { return (start, finish) }
        var people: (WallTime, WallTime)? = nil
        for index in assignmentsOf[task] where clocks.isScheduled(project.assignments[index], of: project.tasks[task])
            && !clocks.hasNoWork(project.assignments[index], of: project.tasks[task]) {
            let own = project.assignments[index]
            people = people.map { (min($0.0, own.start), max($0.1, own.finish)) } ?? (own.start, own.finish)
        }
        if let people { return people }
        let base = taskClock[task].base
        start = base.nextWorkingStart(start)
        finish = base.previousWorkingEnd(finish)
        return finish >= start ? (start, finish) : (earlyStart[task], earlyFinish[task])
    }

    /// The working time during which any of a task's assignments is at work, when their
    /// calendars or lengths differ: its duration (R-002: 56 hours for two people of 40
    /// hours, one away for two days; R-014: 96; R-018: 29 hours 20). Nil for other tasks.
    func unionOfAssignments(_ task: Int, in project: Project) -> Int? {
        let clock = taskClock[task]
        guard clock.parts.count > 1, clock.gaps == 0, clock.underWay == nil,
              clock.lengths != nil || clock.waits != nil || clock.parts.contains(where: { $0 !== clock.parts[0] }) else { return nil }
        let own = assignmentsOf[task].map { project.assignments[$0] }.filter { clocks.isScheduled($0, of: project.tasks[task]) }
        guard own.count == clock.parts.count, let first = own.map(\.start).min(), let last = own.map(\.finish).max(),
              last > first, last.dayIndex - first.dayIndex < WorkingTime.searchLimitDays else { return nil }
        var total = 0
        for day in first.dayIndex...last.dayIndex {
            var spans: [(from: Int, to: Int)] = []
            for (assignment, time) in zip(own, clock.parts) {
                let low = assignment.start.dayIndex < day ? 0 : assignment.start.dayIndex > day ? 1440 : assignment.start.minuteOfDay
                let high = assignment.finish.dayIndex > day ? 1440 : assignment.finish.dayIndex < day ? 0 : assignment.finish.minuteOfDay
                for interval in time.schedule(onDay: day).intervals where min(high, interval.end) > max(low, interval.start) {
                    spans.append((max(low, interval.start), min(high, interval.end)))
                }
            }
            var reached = 0
            for span in spans.sorted(by: { $0.from < $1.from }) {
                total += max(0, span.to - max(reached, span.from))
                reached = max(reached, span.to)
            }
        }
        return total
    }

    /// How far a task can move before the first of its links pushes a successor (SPEC 6.8);
    /// nil without successors that can still move. The lag comes off the successor's date and
    /// the room is counted on the task's own calendar (1,464 of 1,469 tasks in the answer key).
    func freeRoom(_ task: Int, on clock: WorkingTime) -> Int? {
        var free: Int? = nil
        for linkIndex in outgoing[task] where !ignoredLinks.contains(linkIndex) {
            let entry = links[linkIndex]
            let succ = entry.succ
            let next = facts[succ]
            if !isSummary[succ] && next.actualFinish != nil { continue }
            // Counting free slack, the lag before an elapsed task is elapsed time (X-019 Task 23, X-020 Task 5).
            let lagClock = next.duration.isElapsed && !isSummary[succ] ? clocks.elapsed : lagTime(entry.link, successor: succ)
            let lag = lagMinutes(entry.link, predecessor: task)
            // From the finish, up to the successor's early dates, not where it is scheduled
            // (H-001 Tasks 14, 16, 28 and 29).
            let fromFinish = !project.scheduleFromStart
            var succStart = fromFinish ? shownEarlyStart[succ] ?? earlyStart[succ] : earlyStart[succ]
            var succFinish = fromFinish ? shownEarlyFinish[succ] ?? earlyFinish[succ] : earlyFinish[succ]
            if !isSummary[succ] && next.levelingDelay.minutes > 0 && !next.isManual {
                // Levelling put the successor there, not the link (L-007, PL-109).
                succStart = beforeDelay(succStart, of: succ)
                succFinish = beforeDelay(succFinish, of: succ)
            }
            let from = entry.link.type == .finishToStart || entry.link.type == .finishToFinish ? finishForLinks(task) : startForLinks(task)
            let to = lagClock.addWorking(entry.link.type.toFinish ? succFinish : succStart, -lag)
            let room = clock.workingMinutes(from: from, to: to)
            free = free.map { min($0, room) } ?? room
        }
        return free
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
        var bookings = Array(repeating: [Booking](), count: project.resources.count)
        var cost = Array(repeating: 0.0, count: project.resources.count)
        var work = Array(repeating: 0, count: project.resources.count)
        // An inactive task does not use its resources (SPEC 6.12, [verify]).
        for task in 0..<count where !isInactive[task] {
            for row in assignmentsOf[task] {
                guard let index = resourceOf[row] else { continue }
                cost[index] += project.assignments[row].cost
                work[index] += project.assignments[row].work
                if project.resources[index].type == .work {
                    bookings[index].append(clocks.booking(project.assignments[row], of: project.tasks[task], others: assignmentsOf[task].map { project.assignments[$0] }))
                }
            }
        }
        for index in project.resources.indices {
            let load = ResourceLoad(bookings[index], of: project.resources[index], clocks)
            project.resources[index].cost = cost[index]
            project.resources[index].work = work[index]
            project.resources[index].peakUnits = load.peak
            project.resources[index].isOverallocated = load.isOverallocated
        }
    }
}
