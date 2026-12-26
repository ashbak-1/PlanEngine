// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// Who goes first (SPEC 7.1): which of two tasks that want the same time keeps it.
extension LevellingRun {
    /// What a task has for Project's order whatever the day. `group` is compared first, the smaller goes first:
    /// priority, then number of people, manual, under way; in ID order only whether it has a date to hold.
    struct Rank { var group: (Int, Int), firstStart: WallTime, lateStart: WallTime, priority: Int }

    func rank(_ task: Int) -> Rank {
        let item = project.tasks[task]
        // What is left of a task under way holds its place (PL-08, PL-18, PL-90).
        var group = (options.order == .priorityStandard ? -item.priority : 0, (item.isManual ? 0 : 2) + (item.actualStart != nil ? 0 : 1) - 4 * rowsOf[task].count)
        if options.order == .idOnly {
            switch item.constraint.kind {
            case .startNoLaterThan, .finishNoLaterThan, .mustStartOn, .mustFinishOn: group = (0, 0)
            default: group = (1, 0)
            }
        }
        return Rank(group: group, firstStart: item.start, lateStart: item.lateStart, priority: item.priority)
    }

    /// Whether a task goes before another on a day, as both stand by then: `placing` when those that had to leave a moment
    /// are given their new places, in place of when it is found who has to.
    func goesFirst(_ a: Int, _ b: Int, onDay day: Int, placing: Bool = false) -> Bool {
        if !placing {
            // One's own predecessor goes before it, whatever else, unless it is under way already.
            if predecessors[b].contains(a), !isUnderWay(b) { return true }
            if predecessors[a].contains(b), !isUnderWay(a) { return false }
        }
        if options.order == .idOnly { return options.splitsTasks ? goesFirstByIDStopping(a, b, placing: placing) : goesFirstByID(a, b, onDay: day, placing: placing) }
        let one = ranks[a], two = ranks[b]
        if one.group != two.group { return one.group < two.group }
        if !options.splitsTasks, !placing, let first = holdsAgainstMoved(a, b) ?? isAheadOnceMoved(a, of: b) { return first }
        let startA = standing(a), startB = standing(b)
        if !isFollowed[a], !isFollowed[b] {
            // Where nothing follows either, one that has not moved goes first; of two that have, the one that
            // starts first now, then the one that did before levelling (PL-74 to 78, PL-82).
            let moved = placing || movesNow(a) > 0, other = placing || movesNow(b) > 0
            if moved != other { return other }
            if moved { return tie(startA, a) < tie(startB, b) }
        }
        // The one that would have less slack left after going behind the other goes first (all 84 pairs of PL-51, PL-63, PL-95 and PL-97).
        let slackA = slackLeft(a, from: startA, behind: b), slackB = slackLeft(b, from: startB, behind: a)
        return slackA != slackB ? slackA < slackB : tie(startA, a) < tie(startB, b)
    }

    /// What decides between tasks nothing follows that are given their new places.
    func place(among task: Int) -> (group: (Int, Int), tie: (WallTime, WallTime, Int, WallTime, Int)) { (ranks[task].group, tie(standing(task), task)) }

    // MARK: ID order

    /// In ID order with splitting off, what began on an earlier day goes on, whatever is higher up the list or has a date (PL-17, PL-88),
    /// but not against one that has not moved and begins that day.
    private func goesFirstByID(_ a: Int, _ b: Int, onDay day: Int, placing: Bool) -> Bool {
        if !placing, let first = holdsAgainstMoved(a, b) ?? isAheadOnceMoved(a, of: b) { return first }
        let isHeld = holdsPlace(a, day)
        if isHeld != holdsPlace(b, day) {
            let held = isHeld ? a : b, other = isHeld ? b : a
            let begins = movesNow(other) == 0 && !isUnderWay(other) && startNow(other).dayIndex == day && startNow(held).dayIndex < day
            if placing || !begins { return isHeld }
        }
        return datedFirst(a, b, placing: placing) ?? (a < b)
    }

    /// In ID order with splitting on. Of two that have moved, the one whose part at work began first goes on, unless its priority is lower.
    private func goesFirstByIDStopping(_ a: Int, _ b: Int, placing: Bool) -> Bool {
        if let first = datedFirst(a, b, placing: placing) { return first }
        if !placing, let first = isAheadOnceMoved(a, of: b), ranks[first ? a : b].priority >= ranks[first ? b : a].priority { return first }
        return a < b
    }

    /// In ID order, one with a date to hold goes before one without, and of two such one that must start or finish on its date
    /// before one that must only not finish later.
    private func datedFirst(_ a: Int, _ b: Int, placing: Bool) -> Bool? {
        let one = ranks[a].group, two = ranks[b].group
        if one == two {
            guard one.0 == 0, !placing else { return nil }
            func isMust(_ task: Int) -> Bool { [.mustStartOn, .mustFinishOn].contains(project.tasks[task].constraint.kind) }
            func byFinish(_ task: Int) -> Bool { project.tasks[task].constraint.kind == .finishNoLaterThan }
            return isMust(a) && byFinish(b) || isMust(b) && byFinish(a) ? isMust(a) : nil
        }
        let dated = one < two ? a : b, other = dated == a ? b : a
        if !placing {
            if options.splitsTasks {
                // Not one that is worth more and whose part at work begins later.
                if ranks[dated].priority > ranks[other].priority, !isUnderWay(dated), partStart(other) < partStart(dated) { return nil }
            } else if movesNow(other) > 0, startNow(other) < startNow(dated) {
                return nil
            }
        }
        return dated == a
    }

    /// Whether what is left of a task under way holds its place: not on the day its progress has got to (PL-89).
    private func holdsPlace(_ task: Int, _ day: Int) -> Bool {
        guard let actual = schedule.facts[task].actualStart, actual.dayIndex < day else { return false }
        return doneEnd(task, next: true).map { $0.dayIndex < day } ?? true
    }

    // MARK: Tasks that have moved

    /// Of two tasks one of which has moved, the one still in its first place goes on if it starts earlier.
    private func holdsAgainstMoved(_ a: Int, _ b: Int) -> Bool? {
        guard (movesNow(a) > 0) != (movesNow(b) > 0), !isUnderWay(a), !isUnderWay(b) else { return nil }
        let first = movesNow(a) > 0 ? b : a
        return startNow(first) < startNow(first == a ? b : a) ? first == a : nil
    }

    /// Of two tasks that have both moved, neither of them under way, the one that starts first goes on (H-224 Tasks 20 and 29, H-300, H-134).
    private func isAheadOnceMoved(_ a: Int, of b: Int) -> Bool? {
        guard movesNow(a) > 0, movesNow(b) > 0, !isUnderWay(a), !isUnderWay(b) else { return nil }
        let first = partStart(a), second = partStart(b)
        return first != second ? first < second : nil
    }

    /// When the part of a task begins that is at work on the day: with splitting on, where it last went on after a stop.
    private func partStart(_ task: Int) -> WallTime {
        guard options.splitsTasks, let i = place(of: task), !look.slots[i].isMoved, let gaps = look.slots[i].booking.profile?.gaps, !gaps.isEmpty else {
            return inRange(startNow(task))
        }
        let slot = look.slots[i]
        var start = slot.taskStart
        for gap in gaps {
            let on = slot.clock.nextWorkingStart(slot.clock.addWorking(slot.booking.start, gap.to))
            if on > start, on < look.hi { start = on }
        }
        return inRange(start)
    }

    /// Where only a range of dates is levelled, what began before its first day counts as beginning there (H-146 from 17 April).
    private func inRange(_ start: WallTime) -> WallTime { options.from.map { max(start, WallTime(day: $0.dayIndex)) } ?? start }

    // MARK: Where a task stands on the day being worked out

    private func isUnderWay(_ task: Int) -> Bool { project.tasks[task].actualStart != nil }
    private func startNow(_ task: Int) -> WallTime { place(of: task).map { look.slots[$0].taskStart } ?? schedule.earlyStart[task] }
    private func finishNow(_ task: Int) -> WallTime { place(of: task).map { look.slots[$0].taskFinish } ?? schedule.earlyFinish[task] }
    /// How often it has moved. Leaving a day off is no move.
    private func movesNow(_ task: Int) -> Int { place(of: task).map { look.slots[$0].count } ?? moves[task] - (leftDayOff.contains(task) ? 1 : 0) }
    /// Where its slack is counted from: with splitting on, its start on the day, as what comes before that stays.
    private func standing(_ task: Int) -> WallTime { options.splitsTasks ? max(startNow(task), dayStart(task)) : startNow(task) }

    /// The slack a task would have left if it only went on when another finishes, as both stand now. The wait counts in the time of the
    /// task waited for.
    private func slackLeft(_ task: Int, from start: WallTime, behind other: Int) -> Int {
        let item = project.tasks[task], finish = finishNow(task)
        return item.totalSlack - (finish > item.finish ? schedule.taskClock[task].base.workingMinutes(from: item.finish, to: finish) : 0)
            - schedule.taskClock[other].base.workingMinutes(from: start, to: finishNow(other))
    }

    /// What decides between two that would have the same slack left.
    private func tie(_ start: WallTime, _ task: Int) -> (WallTime, WallTime, Int, WallTime, Int) {
        (start, ranks[task].firstStart, -ranks[task].priority, ranks[task].lateStart, task)
    }
}
