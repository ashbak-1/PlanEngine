// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// How an assignment's work is spread, in steps of working time: how `.mpp` files hold
/// splits and work spread by hand (SPEC 6.14, 6.15).
public struct WorkSpread: Hashable, Sendable {
    /// Working minutes, and the minutes of work in them; none is a stop.
    public struct Step: Hashable, Sendable {
        public var minutes: Double
        public var work: Double
        /// Whether levelling made the stop (SPEC 7.1).
        public var isLeveling: Bool

        public init(minutes: Double, work: Double, isLeveling: Bool = false) {
            self.minutes = minutes
            self.work = work
            self.isLeveling = isLeveling
        }
    }

    /// From the assignment's start.
    public var done: [Step]
    /// From `resumes`, or straight after what is done.
    public var left: [Step]
    public var resumes: WallTime?
    /// Whether levelling is why what is left waits until `resumes`.
    public var isRestLeveled: Bool

    public init(done: [Step] = [], left: [Step] = [], resumes: WallTime? = nil, isRestLeveled: Bool = false) {
        self.done = done
        self.left = left
        self.resumes = resumes
        self.isRestLeveled = isRestLeveled
    }

    /// Whether the work stops on the way.
    public var hasStops: Bool { stopsWithin || (!done.isEmpty && !left.isEmpty && resumes != nil) }

    /// Whether it does within what is done or within what is left, and not only between the two.
    package var stopsWithin: Bool { (done + left).dropLast().contains { $0.work == 0 } }

    /// All of it, in minutes.
    package var work: Double { (done + left).reduce(0) { $0 + $1.work } }

    /// Turns the spreads into the tasks' splits and the assignments' own shapes. `spreads` are
    /// by assignment; `unassigned`, by task, are those kept for a task nobody is on.
    public static func apply(_ spreads: [Int: WorkSpread], unassigned: [Int: WorkSpread], to project: inout Project) {
        let clocks = ClockFactory(project: project), lookup = Lookup(project)
        func pieces(_ spread: WorkSpread, from start: WallTime, on clock: WorkingTime) -> [TimephasedWork.Piece] {
            var out: [TimephasedWork.Piece] = []
            func add(_ steps: [Step], from start: WallTime, isDone: Bool = false) {
                var time = 0.0, from = start
                for step in steps {
                    time += step.minutes
                    let to = clock.addWorking(start, Int(rounding: time))
                    // A stop begins where work would have gone on, not the evening before, as in Project's XML.
                    if step.work == 0 { from = clock.nextWorkingStart(from) }
                    if to > from { out.append(TimephasedWork.Piece(start: from, finish: to, work: step.work, isDone: isDone, isLeveling: step.isLeveling)) }
                    from = max(from, to)
                }
            }
            add(spread.done, from: start, isDone: true)
            let reached = out.last?.finish ?? start, resumes = max(reached, spread.resumes ?? reached)
            if spread.isRestLeveled, reached < resumes { out.append(TimephasedWork.Piece(start: reached, finish: resumes, work: 0, isLeveling: true)) }
            add(spread.left, from: resumes)
            return out
        }
        var byAssignment: [Int: [TimephasedWork.Piece]] = [:], byTask: [Int: [TimephasedWork.Piece]] = [:]
        for assignment in project.assignments {
            guard let spread = spreads[assignment.uid], let task = lookup.task(assignment.taskUID) else { continue }
            byAssignment[assignment.uid] = pieces(spread, from: assignment.start, on: clocks.clock(of: assignment, on: task).counting(task))
        }
        for (uid, spread) in unassigned {
            guard let task = lookup.task(uid) else { continue }
            byTask[uid] = pieces(spread, from: task.start, on: clocks.own(task).counting(task))
        }
        TimephasedWork.apply(byAssignment, unassigned: byTask, to: &project)
        for row in project.assignments.indices where spreads[project.assignments[row].uid] != nil {
            guard let shape = project.assignments[row].customShape, let contour = WorkContour.allCases.first(where: { shape.follows($0.shape) }) else { continue }
            project.assignments[row].contour = contour
            project.assignments[row].customShape = nil
        }
    }

    /// Whether the work changes pace on the way.
    package var isUneven: Bool {
        let rates = (done + left).filter { $0.work > 0 && $0.minutes > 0 }.map { $0.work / $0.minutes }
        guard let low = rates.min(), let high = rates.max() else { return false }
        return high - low > 0.01 * high
    }
}

private extension WorkShape {
    /// Whether it is another shape but for rounding to minutes.
    func follows(_ other: WorkShape) -> Bool {
        abs(average - other.average) < 0.005 && (0...40).allSatisfy { abs(done(at: Double($0) / 40) - other.done(at: Double($0) / 40)) < 0.005 }
    }
}

/// How far an assignment's work has got and how it is spread, as an `.mpp` file holds it.
package struct WorkProgress {
    package var spread = WorkSpread()
    /// The working time it goes by.
    let clock: WorkingTime
    /// Where work has got to: the start when there is no progress.
    package var stop: WallTime
    /// Where the rest carries on.
    package var resume: WallTime
    /// Whether the rest could have carried on sooner, as far as its progress goes.
    package var waits = false
    /// When it was worked on during the first day.
    package var firstHours: [(from: WallTime, to: WallTime)] = []
    /// Money beside others on its task, or an amount on a phase: how much of it is spent says nothing about how far the task is.
    package var isAside = false
    /// When money that is aside begins and ends, which goes by the task's own time and not by when the others work.
    package var dates: (start: WallTime, finish: WallTime)?
    /// Working minutes from its start to its finish, stops and all; for money that is aside, to the task's finish if that is later.
    package var span = 0

    /// Each assignment's by UID, and by task for the tasks nobody is assigned to.
    package static func of(_ project: Project) -> (assignments: [Int: WorkProgress], unassigned: [Int: WorkProgress]) {
        let clocks = ClockFactory(project: project), assigned = Dictionary(grouping: project.assignments, by: \.taskUID)
        let types = Dictionary(project.resources.lazy.map { ($0.uid, $0.type) }, uniquingKeysWith: { first, _ in first })
        var byAssignment: [Int: WorkProgress] = [:], byTask: [Int: WorkProgress] = [:], linked: [Int: WallTime]?
        for task in project.tasks {
            let mine = assigned[task.uid] ?? [], working = mine.filter { clocks.isScheduled($0, of: task) }
            let people = clocks.splitClocks(task, mine), reached = reached(task, on: people)
            // On a manually scheduled task each has as long as their work takes, whatever its dates leave them (H-303 Task 30, H-305 Task 20).
            let own = task.isManual ? working.map { Scheduler.assignmentSpan($0) ?? 0 } : []
            for (row, assignment) in working.enumerated() {
                byAssignment[assignment.uid] = WorkProgress(assignment, of: task, on: clocks.clock(of: assignment, on: task).counting(task), people: people, reached: reached,
                                                            length: task.isManual ? own[row] : nil)
            }
            guard working.count < mine.count || mine.isEmpty && !task.isSummary else { continue }
            // What a longer duration has of a wait in it is only seen where its people's work is. One with other dates than its duration
            // asks for has none (H-496 Task 15).
            var goesOn: WallTime?
            if let reached, task.takesWaitsIn, clocks.own(task).workingMinutes(from: task.start, to: task.finish) == task.duration.minutes {
                if working.isEmpty { linked = linked ?? floors(project) } else { goesOn = working.compactMap { byAssignment[$0.uid].flatMap { $0.waits ? $0.resume : nil } }.min() }
                goesOn = (goesOn ?? linked?[task.uid]).flatMap { $0 > reached && $0 < task.finish ? $0 : nil }
            }
            // Material goes by the time of those working on the task, and waits with them (H-119 Task 6, H-604 Task 10). So does money by itself.
            let joint = clocks.joint(working, on: task).counting(task), hasOthers = mine.contains { types[$0.resourceUID] != .cost }
            for assignment in mine where !clocks.isScheduled(assignment, of: task) {
                let type = types[assignment.resourceUID] ?? .work
                let isAside = type == .cost && (task.isSummary ? assignment.costAmount > 0 : hasOthers)
                byAssignment[assignment.uid] = isAside ? WorkProgress(spending: assignment, of: task, on: clocks.own(task).counting(task), people: people)
                    : WorkProgress(assignment, type, of: task, on: joint, people: people, reached: reached, length: own.max(), goesOn: goesOn)
            }
            if mine.isEmpty { byTask[task.uid] = WorkProgress(task, on: joint, reached: reached, goesOn: goesOn) }
        }
        return (byAssignment, byTask)
    }

    /// When a task under way has done what it has: its time done, in time in which anyone on it works, with the stops before.
    private static func reached(_ task: PlanTask, on people: [WorkingTime]) -> WallTime? {
        guard task.percentComplete > 0, !task.isFinished else { return nil }
        let done = task.doneMinutes, time = done + task.splits.reduce(0) { $0 + ($1.offset < done ? $1.length : 0) }
        return ClockFactory.time(time, after: task.start, on: people)
    }

    /// Where their links let the tasks go on that take a wait into their duration, by UID (SPEC 6.5). In a plan scheduled from its finish
    /// they don't say: there what follows a task places it (H-096 Task 3, H-545 Task 10).
    private static func floors(_ project: Project) -> [Int: WallTime] {
        guard project.splitsInProgressTasks, project.scheduleFromStart else { return [:] }
        let run = SchedulingRun(project: project)
        var out: [Int: WallTime] = [:]
        for index in project.tasks.indices where project.tasks[index].takesWaitsIn && project.tasks[index].percentComplete > 0 { out[project.tasks[index].uid] = run.floorsBefore(of: index).start }
        return out
    }

    /// Someone's, or that of material or money. `length` is how long it takes where its dates don't say, and `goesOn` when what is left
    /// of a longer duration does.
    private init(_ assignment: Assignment, _ type: ResourceType = .work, of task: PlanTask, on clock: WorkingTime, people: [WorkingTime], reached: WallTime?, length own: Int?,
                 goesOn: WallTime? = nil) {
        var idle = ClockFactory.stops(of: task, from: task.start, on: people)
        if let reached, let goesOn { idle.append((reached, goesOn)) }
        let profile = WorkProfile(clock: clock, start: assignment.start, finish: assignment.finish, shape: assignment.shape, stops: idle)
        // Someone with nothing to do on a task that lasts has no time on it either (H-301 Task 24), nor has a material that isn't used.
        let isMoney = type == .cost, isNothing = assignment.work == 0 && !isMoney
        let length = isNothing ? 0 : own.flatMap { $0 > 0 ? $0 : nil } ?? (profile.length > 0 ? profile.length : task.duration.minutes)
        self.init(from: assignment.start, to: assignment.finish, on: clock,
                  work: isMoney ? WorkProgress.work(of: assignment, over: length) : max(0, assignment.exactWork(of: type) - Double(assignment.overtimeWork)),
                  shape: isMoney ? WorkContour.flat.shape : assignment.shape, length: length,
                  done: isNothing ? 0 : task.isFinished ? length : reached.map(profile.position) ?? 0, stops: WorkProgress.stops(in: profile, of: task, on: people))
    }

    /// Money's that is aside. What its task has done leaves it as it is: it has done as much as is spent of it. It takes the task's duration in
    /// the task's own working time, and stops with the task, but doesn't wait with what is left of it (docs/MPP.md 4.3).
    private init(spending assignment: Assignment, of task: PlanTask, on clock: WorkingTime, people: [WorkingTime]) {
        let splits = task.splits.filter { $0.length > 0 }.sorted { $0.offset < $1.offset }, reached = task.percentComplete > 0 ? task.doneMinutes : nil
        let stops = zip(splits, ClockFactory.stops(of: splits, from: task.start, on: people)).filter { $0.0.offset != reached }.map(\.1)
        let finish = stops.reduce(clock.addWorking(task.start, task.duration.minutes)) { finish, stop in
            stop.from < finish ? clock.addWorking(finish, clock.workingMinutes(from: stop.from, to: stop.to)) : finish
        }
        let profile = WorkProfile(clock: clock, start: task.start, finish: finish, shape: WorkContour.flat.shape, stops: stops)
        let share = assignment.costAmount > 0 ? min(1, max(0, assignment.actualCost / assignment.costAmount)) : 0
        self.init(from: task.start, to: finish, on: clock, work: WorkProgress.work(of: assignment, over: profile.length), shape: WorkContour.flat.shape,
                  length: profile.length, done: Int(rounding: share * Double(profile.length)), stops: WorkProgress.stops(in: profile, of: task, on: people))
        isAside = true
        dates = (task.start, finish)
        span = max(span, clock.workingMinutes(from: task.start, to: task.finish))
    }

    /// The work Project gives money, in minutes: 0.006 for each unit of currency, and without an amount 0.0006 for each minute.
    private static func work(of assignment: Assignment, over length: Int) -> Double {
        assignment.costAmount > 0 ? assignment.costAmount * 0.006 : Double(length) * 0.0006
    }

    /// The stops, by the work time before each, and how much of them levelling made.
    private static func stops(in profile: WorkProfile, of task: PlanTask, on people: [WorkingTime]) -> [Stop] {
        var stops: [Stop] = [], gone = 0
        let levelled = ClockFactory.levelingStops(of: task, from: task.start, on: people).map { (from: profile.clockTime($0.from), to: profile.clockTime($0.to)) }
        for gap in profile.gaps {
            stops.append((gap.from - gone, gap.to - gap.from, levelled.reduce(0) { $0 + max(0, min(gap.to, $1.to) - max(gap.from, $1.from)) }))
            gone += gap.to - gap.from
        }
        return stops
    }

    /// A task's nobody is on: it does its duration.
    private init(_ task: PlanTask, on clock: WorkingTime, reached: WallTime?, goesOn: WallTime?) {
        var length = task.duration.minutes
        let done = task.isFinished ? length : reached == nil ? 0 : task.doneMinutes
        var stops: [Stop] = task.splits.sorted { $0.offset < $1.offset }.map { ($0.offset, $0.length, $0.levelingLength) }
        if let reached, let goesOn {
            let wait = min(length - done, clock.workingMinutes(from: reached, to: goesOn))
            length -= wait
            stops.append((done, wait, 0))
        }
        self.init(from: task.start, to: task.finish, on: clock, work: Double(length), shape: WorkContour.flat.shape, length: length, done: done, stops: stops)
        // One that starts on a day off begins on the next working day (H-309 Task 4).
        if done == 0, !waits, !task.isManual, length > 0 {
            stop = clock.nextWorkingStart(task.start)
            resume = stop
        }
    }

    private typealias Stop = (at: Int, length: Int, leveling: Int)

    /// `length`: how long the work takes without the stops, and `done` how much of that is done.
    private init(from start: WallTime, to finish: WallTime, on clock: WorkingTime, work: Double, shape: WorkShape, length: Int, done: Int, stops: [Stop]) {
        self.clock = clock
        stop = start
        resume = start
        span = stops.reduce(length) { $0 + $1.length }
        // Where the task stops while others have work, someone's own stop is longer than the task's: levelling made all of it.
        let levelled = shape.idle(at: stops.filter { $0.leveling > 0 }.map(\.at), of: length)
        func steps(from: Int, to: Int) -> [WorkSpread.Step] {
            guard to > from, length > 0 else { return [] }
            let inside = stops.filter { $0.at > from && $0.at < to }
            let edges = Array(Set(shape.ends.map { $0 * Double(length) }.filter { $0 > Double(from) && $0 < Double(to) } + inside.map { Double($0.at) } + [Double(to)])).sorted()
            var out: [WorkSpread.Step] = [], reached = Double(from)
            func add(_ step: WorkSpread.Step) {
                guard step.minutes > 0 else { return }
                if let last = out.last, last.isLeveling == step.isLeveling, last.work > 0 ? abs(last.work / last.minutes - step.work / step.minutes) < 1e-9 : step.work == 0 {
                    out[out.count - 1].minutes += step.minutes
                    out[out.count - 1].work += step.work
                } else {
                    out.append(step)
                }
            }
            for edge in edges where edge - reached > 1e-6 {
                add(WorkSpread.Step(minutes: edge - reached, work: (shape.done(at: edge / Double(length)) - shape.done(at: reached / Double(length))) * work,
                                    isLeveling: levelled.contains { $0.from <= reached + 1e-6 && edge <= $0.to + 1e-6 }))
                // What was there before levelling comes first, as Project has it (twice U-08).
                for gap in inside where Double(gap.at) == edge {
                    add(WorkSpread.Step(minutes: Double(gap.length - gap.leveling), work: 0))
                    add(WorkSpread.Step(minutes: Double(gap.leveling), work: 0, isLeveling: true))
                }
                reached = edge
            }
            return out
        }
        spread = WorkSpread(done: steps(from: 0, to: done), left: steps(from: done, to: length))
        guard done > 0 else {
            // Nothing is done, and it goes on later (H-264 Task 6).
            guard let wait = stops.first(where: { $0.at == 0 }) else { return }
            resume = clock.nextWorkingStart(clock.addWorking(start, wait.length))
            waits = true
            return
        }
        defer {
            let day = clock.nextWorkingStart(start).dayIndex
            firstHours = clock.schedule(onDay: day).intervals.compactMap { hours in
                let from = max(start, WallTime(day: day, minuteOfDay: hours.start)), to = min(stop, WallTime(day: day, minuteOfDay: hours.end))
                return from < to ? (from, to) : nil
            }
        }
        if done >= length {
            stop = max(finish, start)
            resume = stop
            return
        }
        let before = stops.filter { $0.at < done }.reduce(done) { $0 + $1.length }, wait = stops.first { $0.at == done }
        stop = clock.addWorking(start, before)
        // Work that goes on later does so from `resume`, never after a step with nothing in it (G-009).
        var later = wait?.length ?? 0
        if spread.left.count > 1, spread.left[0].work == 0 { later += Int(rounding: spread.left.removeFirst().minutes) }
        resume = clock.nextWorkingStart(clock.addWorking(start, before + later))
        waits = later > 0
        if resume > stop { spread.resumes = resume }
        spread.isRestLeveled = wait.map { $0.leveling > 0 } ?? false
    }

    /// The work by the day, as Project's XML has it: what is done from `start` on, and then what is left from where it goes on.
    /// A stop begins and ends a piece, or the day would hide it.
    func days(from start: WallTime) -> [(piece: TimephasedWork.Piece, isDone: Bool)] {
        var out: [(piece: TimephasedWork.Piece, isDone: Bool)] = []
        func add(_ steps: [WorkSpread.Step], from start: WallTime, isDone: Bool) {
            var ends: [(time: Double, work: Double)] = [(0, 0)], edges: [WallTime] = []
            for step in steps {
                let last = ends[ends.count - 1]
                ends.append((last.time + step.minutes, last.work + step.work))
                if step.work == 0 { edges += [last.time, last.time + step.minutes].map { clock.nextWorkingStart(clock.addWorking(start, Int(rounding: $0))) } }
            }
            /// The work done after this much time.
            func done(at time: Double) -> Double {
                guard let next = ends.firstIndex(where: { $0.time >= time }), next > 0 else { return time <= 0 ? 0 : ends[ends.count - 1].work }
                let before = ends[next - 1], length = ends[next].time - before.time
                return length > 0 ? before.work + (ends[next].work - before.work) * (time - before.time) / length : ends[next].work
            }
            let length = Int(rounding: ends[ends.count - 1].time), finish = clock.addWorking(start, length)
            var from = start, time = 0, worked = 0.0
            while from < finish && out.count < 4000 {
                // A day at a time, longer over days off, as Project writes them.
                var to = from.adding(days: 1)
                while to < finish && clock.workingMinutes(from: to, to: to.adding(days: 1)) == 0 { to = to.adding(days: 1) }
                to = min(to, finish)
                if let edge = edges.first(where: { $0 > from && $0 < to }) { to = edge }
                time += clock.workingMinutes(from: from, to: to)
                let all = to == finish ? ends[ends.count - 1].work : done(at: Double(time))
                out.append((TimephasedWork.Piece(start: from, finish: to, work: all - worked), isDone))
                worked = all
                from = to
            }
        }
        add(spread.done, from: start, isDone: true)
        add(spread.left, from: spread.done.isEmpty && !waits ? start : resume, isDone: false)
        return out
    }

    /// An amount of money by the day, for Project to read back. It takes the amount from the pieces of the first 24 hours, what is spent from
    /// those that are done, and when it is spent from the first and the last that aren't empty. What is left before a piece that is done is lost
    /// (CONFORMANCE 3.33). So all of it is in the first day, what is spent in front, and next to nothing in each of the others.
    ///
    /// Money by itself tells Project how far its task is too. That is right with what is spent as long as the first day isn't done. After that
    /// all of it counts as spent there: that, or a task that isn't as far as it is.
    func days(from start: WallTime, ofAmount amount: Int, spent: Int) -> [(piece: TimephasedWork.Piece, isDone: Bool)] {
        let days = self.days(from: start), least = TimephasedWork.leastAmount
        guard let last = days.last?.piece.finish, last > start else { return [] }
        let first = clock.nextWorkingStart(start), end = min(first.adding(days: 1), max(last, first.adding(minutes: 1)))
        let length = clock.workingMinutes(from: first, to: end), reached = days.last(where: \.isDone)?.piece.finish ?? first
        let spent = !isAside && reached >= end ? amount : spent, share = amount > 0 ? min(1, Double(spent) / Double(amount)) : 0
        // However little is spent or left, it takes a minute of the day.
        let part = isAside ? Int(rounding: share * Double(length)) : clock.workingMinutes(from: first, to: min(reached, end))
        let done = isAside && spent >= amount || !isAside && reached >= end ? length : spent > 0 || part > 0 ? min(length - 1, max(1, part)) : 0
        var out: [(piece: TimephasedWork.Piece, isDone: Bool)] = []
        if done > 0 { out.append((TimephasedWork.Piece(start: first, finish: done < length ? clock.addWorking(first, done) : end, work: Double(max(spent, isAside ? 0 : least))), true)) }
        if done < length { out.append((TimephasedWork.Piece(start: done > 0 ? clock.nextWorkingStart(clock.addWorking(first, done)) : first, finish: end, work: Double(max(amount - spent, least))), false)) }
        for (piece, isDone) in days where piece.finish > end {
            out.append((TimephasedWork.Piece(start: max(piece.start, end), finish: piece.finish, work: piece.work > 0 ? Double(least) : 0), isAside ? spent >= amount && spread.left.isEmpty : isDone))
        }
        return out
    }

    /// The tasks under way whose rest goes on later than their links ask for too, by UID: levelling moved it, or someone chose when.
    /// Project has to be told (docs/MPP.md 4.3), or it lets the rest go on as soon as it can. A manually scheduled fixed duration
    /// keeps its stop without that (twice H-143 Task 33).
    package static func resumingByDate(_ project: Project, _ progress: (assignments: [Int: WorkProgress], unassigned: [Int: WorkProgress])) -> Set<Int> {
        var waiting: [Int: [(assignment: Assignment, progress: WorkProgress)]] = [:]
        for assignment in project.assignments {
            if let own = progress.assignments[assignment.uid], own.waits { waiting[assignment.taskUID, default: []].append((assignment, own)) }
        }
        let late = project.tasks.indices.filter { index in
            let task = project.tasks[index]
            return !task.isSummary && task.percentComplete > 0 && !(task.isManual && task.type == .fixedDuration) && (waiting[task.uid] != nil || progress.unassigned[task.uid]?.waits == true)
        }
        guard !late.isEmpty else { return [] }
        var copy = project
        let run = Scheduler.scheduled(&copy)
        return Set(late.filter { index in
            let task = project.tasks[index], floors = run.floorsBefore(of: index)
            if task.isManual { return true }
            // As late as possible is no date: when others move, so does what is left (twice H-556 Task 29).
            if task.constraint.kind == .asLateAsPossible && project.scheduleFromStart { return false }
            guard run.lastsLonger(index) else {
                let done = run.done(index), had = task.splits.reduce(0) { $0 + ($1.offset == done ? $1.length : 0) }
                return run.wait(of: index, from: task.actualStart ?? task.start, had: had, floor: floors.start, finishFloor: floors.finish) + 1 < had
            }
            // A longer duration has the wait of its people in it already.
            guard let floor = floors.start else { return true }
            return waiting[task.uid]?.contains { run.clocks.clock(of: $0.assignment, on: task).workingMinutes(from: floor, to: $0.progress.resume) > 0 } ?? false
        }.map { project.tasks[$0].uid })
    }
}

extension Assignment {
    /// Its work in minutes. A material has an hour for each unit, and as much of one as is used: 19.8 for a third of a load given as 0.33.
    package func exactWork(of type: ResourceType) -> Double {
        type == .material && abs(units * 60 - Double(work)) <= 0.5 ? units * 60 : Double(work)
    }
}

extension PlanTask {
    /// Whether, under way, it takes a wait for its links into its duration (SPEC 6.5), and what is left of it then waits.
    fileprivate var takesWaitsIn: Bool { (type == .fixedDuration || duration.isElapsed) && !isManual && splits.isEmpty && constraint.kind != .finishNoLaterThan }

    /// Whether it has started, done nothing, and waits: a milestone under way that became longer (SPEC 6.5).
    var waitsAtStart: Bool { percentComplete == 0 && actualStart != nil && actualFinish == nil && splits.contains { $0.offset == 0 && $0.length > 0 } }

    /// How much of the fixed cost has been spent, by its accrual (SPEC 5.6).
    package var spentFixedCost: Double { SchedulingRun.actualFixedCost(self) }
}

/// Work by the day, which is how Project's files hold splits and work spread by hand
/// (SPEC 6.14, 6.15). An assignment's `WorkContour` is then 8 (all 16 split plans in the
/// answer key), or 0 where the work only stops.
enum TimephasedWork {
    /// A stretch of an assignment's time and the minutes of work in it.
    struct Piece {
        var start: WallTime
        var finish: WallTime
        var work: Double
        /// Whether it is behind them.
        var isDone = false
        /// Whether levelling made it, for a stop.
        var isLeveling = false
    }

    /// The pieces in an assignment's element: work done (type 2) and still to do (type 1),
    /// less the overtime in it (type 3), which takes none of the calendar's time (O-005).
    static func pieces(_ node: XMLItem) -> [Piece] {
        var out: [Piece] = []
        var overtime: [Int: Double] = [:]
        for item in node.children where item.name == "TimephasedData" {
            guard let type = item.int("Type"), (1...3).contains(type), let start = item.date("Start"),
                  let finish = item.date("Finish"), finish > start,
                  let work = item.string("Value").flatMap(XSDDuration.exactMinutes) else { continue }
            if type == 3 { overtime[start.minutes, default: 0] += work } else { out.append(Piece(start: start, finish: finish, work: work, isDone: type == 2)) }
        }
        for index in out.indices {
            if let extra = overtime[out[index].start.minutes] { out[index].work -= extra }
            out[index].work = max(0, out[index].work)
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Whether the pieces may say more than the contour does. Most assignments' don't.
    static func isShaped(_ node: XMLItem, _ pieces: [Piece]) -> Bool {
        guard pieces.count > 1 else { return false }
        return node.int("WorkContour") ?? 0 > 7 || pieces.dropLast().contains { $0.work == 0 }
            || zip(pieces, pieces.dropFirst()).contains { $1.start > $0.finish }
    }

    /// Turns the pieces into the tasks' splits and the assignments' own shapes. `pieces` are
    /// by assignment; `unassigned`, by task, are those Project keeps for a task nobody is on.
    static func apply(_ pieces: [Int: [Piece]], unassigned: [Int: [Piece]], to project: inout Project) {
        guard !pieces.isEmpty || !unassigned.isEmpty else { return }
        let clocks = ClockFactory(project: project)
        var rows: [Int: [Int]] = [:]
        for row in project.assignments.indices { rows[project.assignments[row].taskUID, default: []].append(row) }
        for index in project.tasks.indices {
            let task = project.tasks[index]
            let own = (rows[task.uid] ?? []).filter { clocks.isScheduled(project.assignments[$0], of: task) }
            let base = clocks.own(task).counting(task)
            // Those on a task that goes by its own calendar stop when it does.
            if own.isEmpty, let list = unassigned[task.uid] ?? (rows[task.uid] ?? []).compactMap({ pieces[project.assignments[$0].uid] }).max(by: { $0.last!.finish < $1.last!.finish }) {
                var gone = 0, splits: [TaskSplit] = []
                for stop in idle(list, from: task.start, on: base) where stop.from > task.start && stop.to < task.finish {
                    let length = base.workingMinutes(from: stop.from, to: stop.to)
                    splits.append(TaskSplit(offset: base.workingMinutes(from: task.start, to: stop.from) - gone, length: length, levelingLength: leveling(list, in: stop, on: [base])))
                    gone += length
                }
                if hasRoom(task, for: splits, on: [base]) { project.tasks[index].splits = splits }
                continue
            }
            guard own.contains(where: { pieces[project.assignments[$0].uid] != nil }) else { continue }
            var stops: [(from: WallTime, to: WallTime)]? = nil
            for row in own {
                let assignment = project.assignments[row]
                let mine = idle(pieces[assignment.uid] ?? [], from: assignment.start, on: clocks.clock(for: assignment, of: task).counting(task))
                    + [(WallTime(minutes: Int.min / 4), assignment.start), (assignment.finish, WallTime(minutes: Int.max / 4))]
                stops = stops.map { common($0, mine) } ?? mine
            }
            // What stops everyone, between the task's first and last work, splits the task.
            let start = own.map { project.assignments[$0].start }.min() ?? task.start
            let finish = own.map { project.assignments[$0].finish }.max() ?? task.finish
            let people = clocks.splitClocks(task, own.map { project.assignments[$0] })
            var splits: [TaskSplit] = []
            var stopped: [(from: WallTime, to: WallTime)] = []
            var gone = 0
            for stop in (stops ?? []).sorted(by: { $0.from < $1.from }) where stop.from > start && stop.to < finish {
                let length = ClockFactory.minutes(from: stop.from, to: stop.to, on: people)
                // Between one assignment's end and another's start the task waits; it is not split (V-002).
                guard length > 0, own.contains(where: {
                    project.assignments[$0].start < stop.from && project.assignments[$0].finish > stop.to
                }) else { continue }
                // From the task's start, as they are placed again, though its people may all start later.
                splits.append(TaskSplit(offset: ClockFactory.minutes(from: task.start, to: stop.from, on: people) - gone, length: length,
                                        levelingLength: own.reduce(0) { max($0, leveling(pieces[project.assignments[$1].uid] ?? [], in: stop, on: people)) }))
                stopped.append(stop)
                gone += length
            }
            if hasRoom(task, for: splits, on: [base] + own.map({ clocks.clock(for: project.assignments[$0], of: task).counting(task) })) {
                project.tasks[index].splits = splits
            } else {
                stopped = []
            }
            for row in own {
                let assignment = project.assignments[row]
                guard let list = pieces[assignment.uid] else { continue }
                project.assignments[row].customShape = shape(list, assignment, without: stopped,
                                                             on: clocks.clock(for: assignment, of: task).counting(task), isManual: task.isManual)
            }
        }
    }

    /// Stops the tasks that have started, done nothing and wait at their start until these dates, by UID (SPEC 6.5). Their dates have the wait in them.
    static func wait(until resumes: [Int: WallTime], in project: inout Project) {
        guard !resumes.isEmpty else { return }
        let clocks = ClockFactory(project: project), assigned = Dictionary(grouping: project.assignments, by: \.taskUID)
        for index in project.tasks.indices {
            let task = project.tasks[index]
            guard let resume = resumes[task.uid] else { continue }
            let people = clocks.splitClocks(task, assigned[task.uid] ?? [])
            let wait = TaskSplit(offset: 0, length: ClockFactory.minutes(from: task.start, to: resume, on: people))
            if wait.length > 0, hasRoom(task, for: [wait] + task.splits, on: people) { project.tasks[index].splits.insert(wait, at: 0) }
        }
    }

    /// Whether the task's dates are as far apart as its duration and the stops need. Where they
    /// aren't, the stops are part of the duration: work spread by hand with nothing on some days.
    private static func hasRoom(_ task: PlanTask, for splits: [TaskSplit], on clocks: [WorkingTime]) -> Bool {
        let stopped = splits.reduce(0) { $0 + $1.length }
        guard stopped > 0 else { return true }
        return clocks.contains { $0.workingMinutes(from: task.start, to: task.finish) - task.duration.minutes > stopped / 2 }
    }

    /// Working time between the first and last piece when nothing is done.
    private static func idle(_ pieces: [Piece], from start: WallTime, on clock: WorkingTime) -> [(from: WallTime, to: WallTime)] {
        var out: [(from: WallTime, to: WallTime)] = []
        var reached = start, done: WallTime?
        func add(_ from: WallTime, _ to: WallTime) {
            guard to > from else { return }
            // A stop lasts until the work goes on, over their days off too: others may have time then (H-405 Task 6). The one that what is
            // left of a task waits in begins right after what is done in the same way (H-082 Task 13).
            if let last = out.last, clock.workingMinutes(from: last.to, to: from) == 0 { out[out.count - 1].to = to }
            else if clock.workingMinutes(from: from, to: to) > 0 { out.append((done.flatMap { clock.workingMinutes(from: $0, to: from) == 0 ? $0 : nil } ?? from, to)) }
        }
        for piece in pieces {
            add(reached, piece.start)
            if piece.work == 0 { add(piece.start, piece.finish) } else if piece.isDone { done = piece.finish }
            reached = max(reached, piece.finish)
        }
        return out
    }

    /// How much of a stop levelling made, by one assignment's pieces.
    private static func leveling(_ pieces: [Piece], in stop: (from: WallTime, to: WallTime), on clocks: [WorkingTime]) -> Int {
        pieces.reduce(0) { sum, piece in
            guard piece.isLeveling, piece.start < stop.to, piece.finish > stop.from else { return sum }
            return sum + ClockFactory.minutes(from: max(piece.start, stop.from), to: min(piece.finish, stop.to), on: clocks)
        }
    }

    /// The stretches in both lists.
    private static func common(_ a: [(from: WallTime, to: WallTime)], _ b: [(from: WallTime, to: WallTime)]) -> [(from: WallTime, to: WallTime)] {
        var out: [(from: WallTime, to: WallTime)] = []
        for one in a {
            for two in b {
                let from = max(one.from, two.from), to = min(one.to, two.to)
                if to > from { out.append((from, to)) }
            }
        }
        return out
    }

    /// The assignment's shape with the task's stops taken out; nil when that is level work.
    private static func shape(_ pieces: [Piece], _ assignment: Assignment, without stops: [(from: WallTime, to: WallTime)],
                              on clock: WorkingTime, isManual: Bool) -> WorkShape? {
        guard assignment.units > 0 else { return nil }
        var steps: [(length: Double, share: Double)] = []
        func add(_ length: Int, _ work: Double) {
            guard length > 0 else { return }
            let share = work / (Double(length) * assignment.units)
            if let last = steps.last, abs(last.share - share) < 0.002 {
                steps[steps.count - 1].length += Double(length)
            } else {
                steps.append((Double(length), share))
            }
        }
        /// Working minutes of a stretch outside the stops.
        func length(_ from: WallTime, _ to: WallTime) -> Int {
            stops.reduce(clock.workingMinutes(from: from, to: to)) { rest, stop in
                let low = max(from, stop.from), high = min(to, stop.to)
                return high > low ? rest - clock.workingMinutes(from: low, to: high) : rest
            }
        }
        var reached = assignment.start
        for piece in pieces {
            if piece.start > reached { add(length(reached, piece.start), 0) }
            // On a manually scheduled task the work may go on after the finish (H-762 Task 15).
            add(length(max(piece.start, assignment.start), isManual ? piece.finish : min(piece.finish, max(assignment.finish, piece.start))), piece.work)
            reached = max(reached, piece.finish)
        }
        if steps.count <= 1 { return nil }
        // Rounded to whole minutes a day, level work still looks a little uneven.
        let average = steps.reduce(0) { $0 + $1.length * $1.share } / steps.reduce(0) { $0 + $1.length }
        if steps.allSatisfy({ abs($0.share - average) * $0.length * assignment.units <= 1 }) { return nil }
        return WorkShape(shares: steps)
    }

    // MARK: Writing

    /// How many parts of a second the work of money is written in, how many of them a unit of money has (an hour for every 10,000), and what each
    /// day after the first has.
    static let amountParts = 10_000, partsPerUnit = 3_600.0, leastAmount = 36

    /// The elements for an assignment: what is done, with its overtime apart as well, and what is left without its overtime.
    static func elements(_ progress: WorkProgress, of uid: Int, from start: WallTime, _ amounts: WorkAmounts) -> [XMLItem] {
        let days = progress.days(from: start)
        let worked = days.filter(\.isDone).map(\.piece), left = days.filter { !$0.isDone }.map(\.piece)
        /// These together have so much of a type: what each is rounded by goes to the next.
        func elements(_ type: Int, _ pieces: [Piece], _ thousandths: Double) -> [XMLItem] {
            let all = pieces.reduce(0) { $0 + $1.work }, scale = all > 0 ? thousandths / 1000 / all : 0
            var gone = 0.0, written = 0
            return pieces.map { piece in
                gone += piece.work * scale
                let next = Int(rounding: gone * 6000)
                defer { written = next }
                return element(type, of: uid, piece, XSDDuration.text(exactMinutes: Double(next - written) / 6000))
            }
        }
        return elements(2, worked, amounts.worked) + (amounts.overtimeWorked > 0 ? elements(3, worked, amounts.overtimeWorked) : [])
            + elements(1, left, amounts.work - amounts.worked - (amounts.overtime - amounts.overtimeWorked))
    }

    /// The elements for money, and what they add up to. Project drops an amount of which nothing is spent. On a task that has begun a cent of it
    /// therefore counts as spent. On one that hasn't nothing helps, so there are none.
    static func elements(ofAmount amount: Double, spent: Double, hasBegun: Bool, _ progress: WorkProgress, of uid: Int, from start: WallTime) -> (elements: [XMLItem], done: String, left: String, all: String) {
        let whole = Int(rounding: amount * partsPerUnit), gone = max(Int(rounding: min(amount, max(0, spent)) * partsPerUnit), hasBegun ? min(whole, leastAmount) : 0)
        func text(_ parts: Double) -> String { XSDDuration.text(exactMinutes: parts / Double(60 * amountParts), parts: amountParts) }
        if gone == 0 && progress.spread.done.isEmpty {
            let all = text(Double(max(whole, leastAmount)))
            return ([], text(0), all, all)
        }
        let days = progress.days(from: start, ofAmount: whole, spent: gone)
        let done = days.reduce(0) { $0 + ($1.isDone ? $1.piece.work : 0) }, all = days.reduce(0) { $0 + $1.piece.work }
        return (days.map { element($0.isDone ? 2 : 1, of: uid, $0.piece, text($0.piece.work)) }, text(done), text(all - done), text(all))
    }

    private static func element(_ type: Int, of uid: Int, _ piece: Piece, _ value: String) -> XMLItem {
        XMLItem("TimephasedData", children: [
            XMLItem.leaf("Type", type), XMLItem.leaf("UID", uid), XMLItem.leaf("Start", piece.start), XMLItem.leaf("Finish", piece.finish),
            XMLItem.leaf("Unit", 1), XMLItem.leaf("Value", value),
        ])
    }
}
