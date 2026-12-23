// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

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
                var gone = 0
                for stop in idle(list, from: task.start, on: base) where stop.from > task.start && stop.to < task.finish {
                    let length = base.workingMinutes(from: stop.from, to: stop.to)
                    project.tasks[index].splits.append(
                        TaskSplit(offset: base.workingMinutes(from: task.start, to: stop.from) - gone, length: length))
                    gone += length
                }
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
            var splits: [TaskSplit] = []
            var stopped: [(from: WallTime, to: WallTime)] = []
            var gone = 0
            for stop in (stops ?? []).sorted(by: { $0.from < $1.from }) where stop.from > start && stop.to < finish {
                let length = base.workingMinutes(from: stop.from, to: stop.to)
                // Between one assignment's end and another's start the task waits; it is not split (V-002).
                guard length > 0, own.contains(where: {
                    project.assignments[$0].start < stop.from && project.assignments[$0].finish > stop.to
                }) else { continue }
                splits.append(TaskSplit(offset: base.workingMinutes(from: start, to: stop.from) - gone, length: length))
                stopped.append(stop)
                gone += length
            }
            project.tasks[index].splits = splits
            for row in own {
                let assignment = project.assignments[row]
                guard let list = pieces[assignment.uid] else { continue }
                project.assignments[row].customShape = shape(list, assignment, without: stopped,
                                                             on: clocks.clock(for: assignment, of: task))
            }
        }
    }

    /// Working time between the first and last piece when nothing is done.
    private static func idle(_ pieces: [Piece], from start: WallTime, on clock: WorkingTime) -> [(from: WallTime, to: WallTime)] {
        var out: [(from: WallTime, to: WallTime)] = []
        var reached = start
        func add(_ from: WallTime, _ to: WallTime) {
            guard to > from, clock.workingMinutes(from: from, to: to) > 0 else { return }
            if let last = out.last, clock.workingMinutes(from: last.to, to: from) == 0 { out[out.count - 1].to = to } else { out.append((from, to)) }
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
    static func elements(_ assignment: Assignment, of task: PlanTask, clocks: ClockFactory) -> [XMLItem] {
        guard assignment.customShape != nil || !task.splits.isEmpty, assignment.finish > assignment.start,
              clocks.isScheduled(assignment, of: task) else { return [] }
        return elements(assignment, of: task, on: clocks.clock(for: assignment, of: task))
    }

    /// The assignment with no resource that Project keeps for a task nobody is on; only
    /// written where the task is split.
    static func unassigned(_ task: PlanTask, uid: Int, clocks: ClockFactory) -> XMLItem? {
        guard !task.splits.isEmpty, !task.isSummary, task.finish > task.start else { return nil }
        var assignment = Assignment(uid: uid, taskUID: task.uid, resourceUID: -65535, work: task.duration.minutes)
        assignment.start = task.start
        assignment.finish = task.finish
        let spread = elements(assignment, of: task, on: task.duration.isElapsed ? clocks.elapsed : clocks.base(task))
        return XMLItem("Assignment", children: [
            XMLItem.leaf("UID", uid), XMLItem.leaf("TaskUID", task.uid), XMLItem.leaf("ResourceUID", -65535),
            XMLItem.leaf("Finish", task.finish), XMLItem.leaf("Start", task.start), XMLItem.leaf("Units", 1),
            XMLItem.leaf("Work", XSDDuration.text(minutes: task.duration.minutes)), XMLItem.leaf("WorkContour", 8),
        ] + spread)
    }

    private static func elements(_ assignment: Assignment, of task: PlanTask, on clock: WorkingTime) -> [XMLItem] {
        let profile = WorkProfile(clock: clock, start: assignment.start, finish: assignment.finish, shape: assignment.shape, splits: task.splits)
        guard profile.length > 0 else { return [] }
        var out: [XMLItem] = []
        var from = assignment.start
        var done = 0.0
        while from < assignment.finish && out.count < 4000 {
            // A day at a time from the start, longer over days off, as Project writes them.
            var to = from.adding(days: 1)
            while to < assignment.finish && clock.workingMinutes(from: to, to: to.adding(days: 1)) == 0 { to = to.adding(days: 1) }
            to = min(to, assignment.finish)
            let all = profile.done(Double(profile.position(to)))
            let seconds = Int(((all - done) * Double(assignment.work) * 60).rounded())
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
