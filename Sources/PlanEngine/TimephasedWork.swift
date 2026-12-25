// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// How an assignment's work is spread, in steps of working time: how `.mpp` files hold
/// splits and work spread by hand (SPEC 6.14, 6.15).
public struct WorkSpread: Hashable, Sendable {
    /// Working minutes, and the minutes of work in them; none is a stop.
    public struct Step: Hashable, Sendable {
        public var minutes: Double
        public var work: Double

        public init(minutes: Double, work: Double) {
            self.minutes = minutes
            self.work = work
        }
    }

    /// From the assignment's start.
    public var done: [Step]
    /// From `resumes`, or straight after what is done.
    public var left: [Step]
    public var resumes: WallTime?

    public init(done: [Step] = [], left: [Step] = [], resumes: WallTime? = nil) {
        self.done = done
        self.left = left
        self.resumes = resumes
    }

    /// Whether the work stops on the way.
    public var hasStops: Bool { (done + left).dropLast().contains { $0.work == 0 } || (!done.isEmpty && !left.isEmpty && resumes != nil) }

    /// Turns the spreads into the tasks' splits and the assignments' own shapes. `spreads` are
    /// by assignment; `unassigned`, by task, are those kept for a task nobody is on.
    public static func apply(_ spreads: [Int: WorkSpread], unassigned: [Int: WorkSpread], to project: inout Project) {
        let clocks = ClockFactory(project: project), lookup = Lookup(project)
        func pieces(_ spread: WorkSpread, from start: WallTime, on clock: WorkingTime) -> [TimephasedWork.Piece] {
            var out: [TimephasedWork.Piece] = []
            func add(_ steps: [Step], from start: WallTime) {
                var time = 0.0, from = start
                for step in steps {
                    time += step.minutes
                    let to = clock.addWorking(start, Int(rounding: time))
                    // A stop begins where work would have gone on, not the evening before, as in Project's XML.
                    if step.work == 0 { from = clock.nextWorkingStart(from) }
                    if to > from { out.append(TimephasedWork.Piece(start: from, finish: to, work: step.work)) }
                    from = max(from, to)
                }
            }
            add(spread.done, from: start)
            let reached = out.last?.finish ?? start
            add(spread.left, from: max(reached, spread.resumes ?? reached))
            return out
        }
        var byAssignment: [Int: [TimephasedWork.Piece]] = [:], byTask: [Int: [TimephasedWork.Piece]] = [:]
        for assignment in project.assignments {
            guard let spread = spreads[assignment.uid], let task = lookup.task(assignment.taskUID),
                  clocks.isScheduled(assignment, of: task) else { continue }
            byAssignment[assignment.uid] = pieces(spread, from: assignment.start, on: clocks.clock(for: assignment, of: task))
        }
        for (uid, spread) in unassigned {
            guard let task = lookup.task(uid) else { continue }
            byTask[uid] = pieces(spread, from: task.start, on: task.duration.isElapsed ? clocks.elapsed : clocks.base(task))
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
    /// Where work has got to: the start when there is no progress.
    package var stop: WallTime
    /// Where the rest carries on.
    package var resume: WallTime
    /// When it was worked on during the first day.
    package var firstHours: [(from: WallTime, to: WallTime)] = []

    /// Each assignment's by UID, and by task for the tasks nobody is assigned to.
    package static func of(_ project: Project) -> (assignments: [Int: WorkProgress], unassigned: [Int: WorkProgress]) {
        let clocks = ClockFactory(project: project), lookup = Lookup(project)
        var byAssignment: [Int: WorkProgress] = [:], byTask: [Int: WorkProgress] = [:]
        let assigned = Dictionary(grouping: project.assignments, by: \.taskUID)
        for assignment in project.assignments {
            guard let task = lookup.task(assignment.taskUID) else { continue }
            let clock = clocks.isScheduled(assignment, of: task) ? clocks.clock(for: assignment, of: task)
                : task.duration.isElapsed ? clocks.elapsed : clocks.base(task)
            byAssignment[assignment.uid] = WorkProgress(assignment, of: task, on: clock, base: clocks.base(task), people: clocks.splitClocks(task, assigned[task.uid] ?? []))
        }
        for task in project.tasks where !task.isSummary && assigned[task.uid] == nil {
            var assignment = Assignment(uid: 0, taskUID: task.uid, resourceUID: 0, work: task.duration.minutes)
            assignment.start = task.start
            assignment.finish = task.finish
            let base = clocks.base(task)
            byTask[task.uid] = WorkProgress(assignment, of: task, on: task.duration.isElapsed ? clocks.elapsed : base, base: base, people: clocks.splitClocks(task, []))
        }
        return (byAssignment, byTask)
    }

    private init(_ assignment: Assignment, of task: PlanTask, on clock: WorkingTime, base: WorkingTime, people: [WorkingTime]) {
        let profile = WorkProfile(clock: clock, start: assignment.start, finish: assignment.finish, shape: assignment.shape,
                                  stops: ClockFactory.stops(of: task, from: task.start, on: people))
        let length = profile.length > 0 ? profile.length : task.duration.minutes
        let work = Double(max(0, assignment.work - assignment.overtimeWork))
        stop = assignment.start
        resume = assignment.start
        // An assignment that lasts as long as its task has got as far as the task has. Another
        // has done what falls before that point (R-006).
        var done = 0
        if task.isFinished {
            done = length
        } else if task.percentComplete > 0 {
            let share = Double(task.percentComplete) / 100
            done = assignment.start == task.start && assignment.finish == task.finish ? Int(rounding: share * Double(length))
                : min(length, profile.position(base.addWorking(task.start, Int(rounding: share * Double(SchedulingRun.span(task))))))
        }
        // The stops, by the work time before each.
        var stops: [(at: Int, length: Int)] = [], gone = 0
        for gap in profile.gaps {
            if gap.from - gone > 0 && gap.from - gone < length { stops.append((gap.from - gone, gap.to - gap.from)) }
            gone += gap.to - gap.from
        }
        func steps(from: Int, to: Int) -> [WorkSpread.Step] {
            guard to > from, length > 0 else { return [] }
            var edges = assignment.shape.ends.map { $0 * Double(length) }.filter { $0 > Double(from) && $0 < Double(to) }
            let inside = stops.filter { $0.at > from && $0.at < to }
            edges = Array(Set(edges + inside.map { Double($0.at) } + [Double(to)])).sorted()
            var out: [WorkSpread.Step] = [], reached = Double(from)
            for edge in edges where edge - reached > 1e-6 {
                let share = assignment.shape.done(at: edge / Double(length)) - assignment.shape.done(at: reached / Double(length))
                let step = WorkSpread.Step(minutes: edge - reached, work: share * work)
                if let last = out.last, last.work > 0, abs(last.work / last.minutes - step.work / step.minutes) < 1e-9 {
                    out[out.count - 1].minutes += step.minutes
                    out[out.count - 1].work += step.work
                } else {
                    out.append(step)
                }
                if let gap = inside.first(where: { Double($0.at) == edge }) { out.append(WorkSpread.Step(minutes: Double(gap.length), work: 0)) }
                reached = edge
            }
            return out
        }
        spread = WorkSpread(done: steps(from: 0, to: done), left: steps(from: done, to: length))
        guard done > 0 else { return }
        defer {
            let day = clock.nextWorkingStart(assignment.start).dayIndex
            firstHours = clock.schedule(onDay: day).intervals.compactMap { hours in
                let from = max(assignment.start, WallTime(day: day, minuteOfDay: hours.start)), to = min(stop, WallTime(day: day, minuteOfDay: hours.end))
                return from < to ? (from, to) : nil
            }
        }
        if done >= length {
            stop = max(assignment.finish, assignment.start)
            resume = stop
            return
        }
        let before = stops.filter { $0.at < done }.reduce(done) { $0 + $1.length }
        stop = clock.addWorking(assignment.start, before)
        resume = clock.nextWorkingStart(clock.addWorking(assignment.start, before + (stops.first { $0.at == done }?.length ?? 0)))
        if resume > stop { spread.resumes = resume }
    }
}

extension PlanTask {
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
            if type == 3 { overtime[start.minutes, default: 0] += work } else { out.append(Piece(start: start, finish: finish, work: work)) }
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
            let base = task.duration.isElapsed ? clocks.elapsed : clocks.base(task)
            if own.isEmpty, let list = unassigned[task.uid] {
                var gone = 0, splits: [TaskSplit] = []
                for stop in idle(list, from: task.start, on: base) where stop.from > task.start && stop.to < task.finish {
                    let length = base.workingMinutes(from: stop.from, to: stop.to)
                    splits.append(TaskSplit(offset: base.workingMinutes(from: task.start, to: stop.from) - gone, length: length))
                    gone += length
                }
                if hasRoom(task, for: splits, on: [base]) { project.tasks[index].splits = splits }
                continue
            }
            guard own.contains(where: { pieces[project.assignments[$0].uid] != nil }) else { continue }
            var stops: [(from: WallTime, to: WallTime)]? = nil
            for row in own {
                let assignment = project.assignments[row]
                let mine = idle(pieces[assignment.uid] ?? [], from: assignment.start, on: clocks.clock(for: assignment, of: task))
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
                splits.append(TaskSplit(offset: ClockFactory.minutes(from: task.start, to: stop.from, on: people) - gone, length: length))
                stopped.append(stop)
                gone += length
            }
            if hasRoom(task, for: splits, on: [base] + own.map({ clocks.clock(for: project.assignments[$0], of: task) })) {
                project.tasks[index].splits = splits
            } else {
                stopped = []
            }
            for row in own {
                let assignment = project.assignments[row]
                guard let list = pieces[assignment.uid] else { continue }
                project.assignments[row].customShape = shape(list, assignment, without: stopped,
                                                             on: clocks.clock(for: assignment, of: task))
            }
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
        var reached = start
        func add(_ from: WallTime, _ to: WallTime) {
            guard to > from else { return }
            // A stop lasts until the work goes on, over their days off too: others may have time then (H-405 Task 6).
            if let last = out.last, clock.workingMinutes(from: last.to, to: from) == 0 { out[out.count - 1].to = to }
            else if clock.workingMinutes(from: from, to: to) > 0 { out.append((from, to)) }
        }
        for piece in pieces {
            add(reached, piece.start)
            if piece.work == 0 { add(piece.start, piece.finish) }
            reached = max(reached, piece.finish)
        }
        return out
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
                              on clock: WorkingTime) -> WorkShape? {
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
            add(length(max(piece.start, assignment.start), min(piece.finish, max(assignment.finish, piece.start))), piece.work)
            reached = max(reached, piece.finish)
        }
        if steps.count <= 1 { return nil }
        // Rounded to whole minutes a day, level work still looks a little uneven.
        let average = steps.reduce(0) { $0 + $1.length * $1.share } / steps.reduce(0) { $0 + $1.length }
        if steps.allSatisfy({ abs($0.share - average) * $0.length * assignment.units <= 1 }) { return nil }
        return WorkShape(shares: steps)
    }

    // MARK: Writing

    /// The elements for an assignment whose work a contour does not describe.
    /// `others`: everyone on the task.
    static func elements(_ assignment: Assignment, of task: PlanTask, clocks: ClockFactory, others: @autoclosure () -> [Assignment]) -> [XMLItem] {
        guard assignment.customShape != nil || !task.splits.isEmpty, assignment.finish > assignment.start,
              clocks.isScheduled(assignment, of: task) else { return [] }
        return elements(assignment, of: task, on: clocks.clock(for: assignment, of: task), people: task.splits.isEmpty ? [] : clocks.splitClocks(task, others()))
    }

    /// The assignment with no resource that Project keeps for a task nobody is on; only
    /// written where the task is split.
    static func unassigned(_ task: PlanTask, uid: Int, clocks: ClockFactory) -> XMLItem? {
        guard !task.splits.isEmpty, !task.isSummary, task.finish > task.start else { return nil }
        var assignment = Assignment(uid: uid, taskUID: task.uid, resourceUID: -65535, work: task.duration.minutes)
        assignment.start = task.start
        assignment.finish = task.finish
        let spread = elements(assignment, of: task, on: task.duration.isElapsed ? clocks.elapsed : clocks.base(task), people: clocks.splitClocks(task, []))
        return XMLItem("Assignment", children: [
            XMLItem.leaf("UID", uid), XMLItem.leaf("TaskUID", task.uid), XMLItem.leaf("ResourceUID", -65535),
            XMLItem.leaf("Finish", task.finish), XMLItem.leaf("Start", task.start), XMLItem.leaf("Units", 1),
            XMLItem.leaf("Work", XSDDuration.text(minutes: task.duration.minutes)), XMLItem.leaf("WorkContour", 8),
        ] + spread)
    }

    private static func elements(_ assignment: Assignment, of task: PlanTask, on clock: WorkingTime, people: [WorkingTime]) -> [XMLItem] {
        let profile = WorkProfile(clock: clock, start: assignment.start, finish: assignment.finish, shape: assignment.shape,
                                  stops: task.splits.isEmpty ? [] : ClockFactory.stops(of: task, from: task.start, on: people))
        guard profile.length > 0 else { return [] }
        var out: [XMLItem] = []
        var from = assignment.start
        var done = 0.0
        // A stop in the middle of a day starts and ends a piece, or the day would hide it.
        let edges = profile.gaps.flatMap { [clock.addWorking(assignment.start, $0.from), clock.addWorking(assignment.start, $0.to)] }
        while from < assignment.finish && out.count < 4000 {
            // A day at a time from the start, longer over days off, as Project writes them.
            var to = from.adding(days: 1)
            while to < assignment.finish && clock.workingMinutes(from: to, to: to.adding(days: 1)) == 0 { to = to.adding(days: 1) }
            to = min(to, assignment.finish)
            if let edge = edges.first(where: { $0 > from && $0 < to }) { to = edge }
            let all = profile.done(Double(profile.position(to)))
            let seconds = Int(rounding: (all - done) * Double(assignment.work) * 60)
            out.append(XMLItem("TimephasedData", children: [
                XMLItem.leaf("Type", 1), XMLItem.leaf("UID", assignment.uid), XMLItem.leaf("Start", from), XMLItem.leaf("Finish", to),
                XMLItem.leaf("Unit", 1),
                XMLItem.leaf("Value", "PT\(seconds / 3600)H\(seconds / 60 % 60)M\(seconds % 60)S"),
            ]))
            done = all
            from = to
        }
        return out
    }
}
