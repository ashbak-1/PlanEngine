// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// Taking levelling out of a plan, and levelling on from it (SPEC 7.1): a stop knows how much of it levelling made
/// (`TaskSplit.levelingLength`), so what was there before can come back.
extension Project {
    /// Clears the delays and stops of every task, or of those that have work for some of these people.
    mutating func clearLevelingDelays(of people: Set<Int>?) {
        let theirs = people.map { people in Set(assignments.lazy.filter { people.contains($0.resourceUID) }.map(\.taskUID)) }
        clearLevelingDelays { theirs?.contains($0) ?? true }
    }

    /// Clears what levelling did before it levels again. Where it levels a range of dates only, that is for the tasks that start in it:
    /// their stops that begin in it go, and they go back to where they started before, or to the range's first moment where that is later.
    /// All others keep their delays and stops, those in the range too (SPEC 7.1). From the finish it is the other way round:
    /// for those that finish in it, and no later than its last moment.
    mutating func clearLevelingDelays(for options: LevelingOptions) {
        guard options.from != nil || options.to != nil else { return clearLevelingDelays(of: options.people) }
        guard tasks.contains(where: { $0.levelingDelay.minutes != 0 || $0.splits.contains { $0.levelingLength > 0 } })
                || assignments.contains(where: { $0.levelingDelay != 0 }) else { return }
        Scheduler.schedule(&self)
        let theirs = options.people.map { people in Set(assignments.lazy.filter { people.contains($0.resourceUID) }.map(\.taskUID)) }
        let isForward = scheduleFromStart
        let those = Set(tasks.lazy.filter {
            !$0.isSummary && options.covers(isForward ? $0.start : $0.finish.adding(minutes: -1)) && theirs?.contains($0.uid) ?? true
        }.map(\.uid))
        guard !those.isEmpty else { return }
        let delayed = tasks.indices.filter { those.contains(tasks[$0].uid) && tasks[$0].levelingDelay.minutes != 0 && tasks[$0].actualStart == nil }
        clearLevelingDelays(where: { those.contains($0) }, stopsWhere: options.covers)
        guard let edge = isForward ? options.from : options.to, !delayed.isEmpty else { return }
        let manual = delayed.filter { tasks[$0].isManual && tasks[$0].manualStart.map { $0 < edge } ?? false }
        if !manual.isEmpty {
            let clocks = ClockFactory(project: self), rows = Dictionary(grouping: assignments.indices) { assignments[$0].taskUID }
            for index in manual {
                let people = (rows[tasks[index].uid] ?? []).map { assignments[$0] }, start = tasks[index].manualStart!
                let first = clocks.splitClocks(tasks[index], people).map { $0.nextWorkingStart(edge) }.min() ?? edge
                tasks[index].manualStart = first
                tasks[index].levelingDelay.minutes = first.minutes - start.minutes
            }
        }
        Scheduler.delay(&self, delayed.filter { !tasks[$0].isManual }, to: edge)
    }

    mutating func clearLevelingDelays(where isCleared: (Int) -> Bool, stopsWhere isGone: (WallTime) -> Bool = { _ in true }) {
        clearLevelingStops(where: isCleared, from: isGone)
        for index in tasks.indices where isCleared(tasks[index].uid) {
            // Levelling moved a manually scheduled task's own start. It finishes when its people are done from there (twice H-165 Task 8).
            if tasks[index].isManual, tasks[index].levelingDelay.minutes > 0, let start = tasks[index].manualStart {
                tasks[index].manualStart = start.adding(minutes: -tasks[index].levelingDelay.minutes)
                tasks[index].manualFinish = nil
            }
            tasks[index].levelingDelay = PlanDuration(minutes: 0, unit: .days, isElapsed: true)
        }
        for index in assignments.indices where isCleared(assignments[index].taskUID) { assignments[index].levelingDelay = 0 }
    }

    /// Takes away the stops levelling made, but not those that work has got past: they happened (twice U-12, U-13).
    /// `isGone` is asked for the moment each begins at once those before it are gone.
    private mutating func clearLevelingStops(where isCleared: (Int) -> Bool, from isGone: (WallTime) -> Bool) {
        let stopped = tasks.indices.filter { index in !tasks[index].isFinished && isCleared(tasks[index].uid) && tasks[index].splits.contains { $0.levelingLength > 0 } }
        guard !stopped.isEmpty else { return }
        let clocks = ClockFactory(project: self), rows = Dictionary(grouping: assignments.indices) { assignments[$0].taskUID }
        for index in stopped {
            let task = tasks[index], done = task.doneMinutes, mine = rows[task.uid] ?? []
            let own = clocks.splitClocks(task, mine.map { assignments[$0] })
            var left: [TaskSplit] = []
            for stop in task.splits.sorted(by: { $0.offset < $1.offset }) {
                guard stop.offset + 1 >= done, stop.levelingLength > 0,
                      ClockFactory.stops(of: left + [stop], from: task.start, on: own).last.map({ isGone($0.from) }) ?? true else { left.append(stop); continue }
                if stop.length > stop.levelingLength { left.append(TaskSplit(offset: stop.offset, length: stop.length - stop.levelingLength)) }
            }
            setStops(of: index, to: left, rows: mine, clocks: clocks)
        }
    }

    /// Gives a task other stops. Those on it then finish later or earlier by what that changes in their own time: how long fixed work
    /// lasts goes by their dates (SPEC 6.6).
    mutating func setStops(of index: Int, to stops: [TaskSplit], rows: [Int], clocks: ClockFactory) {
        let task = tasks[index]
        guard stops != task.splits else { return }
        let own = clocks.splitClocks(task, rows.map { assignments[$0] })
        let before = ClockFactory.stops(of: task.splits, from: task.start, on: own), after = ClockFactory.stops(of: stops, from: task.start, on: own)
        let shorter = zip(task.splits.filter { $0.length > 0 }.sorted { $0.offset < $1.offset }, before).filter { stop, _ in
            stop.length > stops.reduce(0) { $0 + ($1.offset == stop.offset ? $1.length : 0) }
        }.map(\.1)
        for row in rows where assignments[row].finish > assignments[row].start {
            let start = assignments[row].start, finish = assignments[row].finish, clock = clocks.clock(of: assignments[row], on: task).counting(task)
            func idle(_ stop: (from: WallTime, to: WallTime), until end: WallTime) -> Int {
                let from = max(stop.from, start), to = min(stop.to, end)
                return to > from ? clock.workingMinutes(from: from, to: to) : 0
            }
            var gone = before.reduce(0) { $0 + idle($1, until: finish) }
            // Someone who stopped for longer than the task did, as others had work then, goes on with it too (H-359 Task 5).
            if let shape = assignments[row].customShape {
                let profile = WorkProfile(clock: clock, start: start, finish: finish, shape: shape, stops: before)
                let waits = shape.idle(at: shorter.filter { $0.to > start && $0.from < finish }.map { profile.position($0.from) }, of: profile.length)
                if !waits.isEmpty {
                    assignments[row].customShape = shape.without(waits, of: profile.length)
                    gone += Int(rounding: waits.reduce(0) { $0 + $1.to - $1.from })
                }
            }
            var end = gone > 0 ? clock.addWorking(start, max(0, clock.workingMinutes(from: start, to: finish) - gone)) : finish
            for stop in after where stop.to > start && stop.from < end { end = clock.addWorking(end, idle(stop, until: stop.to)) }
            assignments[row].finish = end
        }
        tasks[index].splits = stops
        // A manually scheduled task finishes later or earlier by it too (twice U-09, U-16).
        if task.isManual { tasks[index].manualFinish = nil }
    }

    /// Levelling on from where the plan is: what is left of a task under way is then where it belongs, and
    /// clearing later on leaves it there. Stops further on in a task stay levelling's (twice U-04, U-13).
    mutating func keepRests() {
        for index in tasks.indices where !tasks[index].splits.isEmpty && tasks[index].percentComplete > 0 {
            let done = tasks[index].doneMinutes
            for stop in tasks[index].splits.indices where abs(tasks[index].splits[stop].offset - done) <= 1 { tasks[index].splits[stop].levelingLength = 0 }
        }
    }

    /// Where what is left of a fixed duration under way waits, the duration takes in the wait, as when its links ask for one
    /// (SPEC 6.5): it stays that long when levelling is cleared (twice H-229 Task 42). A manually scheduled task is stopped
    /// there for good instead (twice H-143 Task 33, H-762 Task 15).
    mutating func takeWaitsIntoDurations() {
        let waiting = tasks.indices.filter { tasks[$0].type == .fixedDuration && tasks[$0].percentComplete > 0 && tasks[$0].splits.contains { $0.levelingLength > 0 } }
        guard !waiting.isEmpty else { return }
        let clocks = ClockFactory(project: self), rows = Dictionary(grouping: assignments.indices) { assignments[$0].taskUID }
        for index in waiting {
            let task = tasks[index], done = task.doneMinutes, more = task.splits.reduce(0) { $0 + $1.levelingLength }
            guard !task.isManual else {
                for stop in task.splits.indices { tasks[index].splits[stop].levelingLength = 0 }
                continue
            }
            let mine = rows[task.uid] ?? [], own = clocks.splitClocks(task, mine.map { assignments[$0] })
            let stops = ClockFactory.stops(of: task, from: task.start, on: own), waits = ClockFactory.levelingStops(of: task, from: task.start, on: own)
            for row in mine where clocks.isScheduled(assignments[row], of: task) {
                let clock = clocks.clock(for: assignments[row], of: task), start = assignments[row].start, finish = assignments[row].finish
                let profile = WorkProfile(clock: clock, start: start, finish: finish, shape: assignments[row].shape, stops: stops)
                for wait in waits where wait.from > start && wait.to < finish {
                    let gap = clock.workingMinutes(from: wait.from, to: wait.to)
                    if let shape = assignments[row].shape.stopped(for: gap, after: profile.position(wait.from), of: profile.length) { assignments[row].customShape = shape }
                }
            }
            tasks[index].splits = task.splits.compactMap { $0.length > $0.levelingLength ? TaskSplit(offset: $0.offset, length: $0.length - $0.levelingLength) : nil }
            tasks[index].duration.minutes += more
            tasks[index].percentComplete = Int(rounding: Double(100 * done) / Double(tasks[index].duration.minutes))
            tasks[index].actualDuration = done
        }
    }
}

extension WorkShape {
    /// The times in which nothing is done that touch any of these moments, all in minutes of `length`.
    func idle(at moments: [Int], of length: Int) -> [(from: Double, to: Double)] {
        guard !moments.isEmpty, shares.contains(0) else { return [] }
        return zip(shares, zip([0] + ends, ends)).compactMap { share, step in
            let from = step.0 * Double(length), to = step.1 * Double(length)
            return share == 0 && moments.contains { Double($0) >= from - 1 && Double($0) <= to + 1 } ? (from, to) : nil
        }
    }

    /// The same work without those times; nil when it is level work then.
    func without(_ times: [(from: Double, to: Double)], of length: Int) -> WorkShape? {
        var steps: [(length: Double, share: Double)] = []
        for (share, step) in zip(shares, zip([0] + ends, ends)) {
            let from = step.0 * Double(length), time = step.1 * Double(length) - from
            if share == 0, times.contains(where: { abs($0.from - from) < 1e-6 }) { continue }
            if let last = steps.last, last.share == share { steps[steps.count - 1].length += time } else { steps.append((time, share)) }
        }
        return steps.count == 1 && abs(steps[0].share - 1) < 0.002 ? nil : WorkShape(shares: steps)
    }

    /// How long nothing is done after the first `before` of `length` minutes.
    func wait(after before: Int, of length: Int) -> Int {
        var from = 0.0
        for (end, share) in zip(ends, shares) {
            if share == 0, abs(from - Double(before)) <= 1 { return Int(rounding: end * Double(length) - from) }
            from = end * Double(length)
        }
        return 0
    }

    /// The same work over `length` minutes, with nothing done for `gap` minutes more after the first `before` of them; nil where that is no change.
    func stopped(for gap: Int, after before: Int, of length: Int) -> WorkShape? {
        guard gap > 0, before > 0, before < length else { return nil }
        let at = Double(before)
        var steps: [(length: Double, share: Double)] = [], from = 0.0
        func add(_ to: Double, _ share: Double) {
            if let last = steps.last, last.share == share { steps[steps.count - 1].length += to - from } else if to > from { steps.append((to - from, share)) }
            from = to
        }
        for (end, share) in zip(ends, shares) {
            let to = end * Double(length)
            if from <= at, at < to {
                add(at, share)
                if steps.last?.share == 0 { steps[steps.count - 1].length += Double(gap) } else { steps.append((Double(gap), 0)) }
            }
            add(to, share)
        }
        return WorkShape(shares: steps)
    }
}

extension PlanTask {
    /// The minutes of its duration that are done.
    var doneMinutes: Int { Int(rounding: doneShare * Double(duration.minutes)) }

    /// Gives it the stops levelling worked out, and marks what levelling added to those that were there.
    mutating func setLevelledStops(_ stops: [TaskSplit]) {
        var own: [Int: Int] = [:]
        for stop in splits { own[stop.offset, default: 0] += max(0, stop.length - stop.levelingLength) }
        splits = stops.map { stop in
            let before = min(stop.length, own[stop.offset] ?? 0)
            own[stop.offset] = (own[stop.offset] ?? 0) - before
            return TaskSplit(offset: stop.offset, length: stop.length, levelingLength: stop.length - before)
        }
    }
}
