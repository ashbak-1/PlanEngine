// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// One person's day while it is worked out (SPEC 7.1): what of each assignment can move, and where it stands by now.
struct LevellingDay {
    /// An assignment on the day.
    struct Slot {
        let row: Int, task: Int, booking: Booking, units: Double, clock: WorkingTime, base: WorkingTime
        /// The parts of the day by the task's own calendar, where that has a shorter day than the person's, and whether the person could work in the break after one.
        let parts: [(from: WallTime, to: WallTime, isBreak: Bool)], isShort: Bool
        var canMove: Bool
        /// Whether levelling leaves it where it is, and whether it is finished.
        let isFixed: Bool, isFinished: Bool
        /// Whether it may be stopped part way, whether it may only be stopped, and when anyone starts work on what can move.
        let splits: Bool, onlyStops: Bool, begins: WallTime
        /// The first moment on the day at which what can move works, or could.
        var first: WallTime
        /// For a task under way: where its done part ends, and where the rest starts.
        let doneEnd: WallTime?, rest: WallTime?
        /// Working time of what can move, by the person and of the whole task.
        var left: Int, taskLeft: Int
        var start: WallTime, finish: WallTime, taskStart: WallTime, taskFinish: WallTime
        /// How often its task has moved.
        var count: Int
        /// Whether it is no longer where it was, and whether it has left its place and has none yet.
        var isMoved = false, isOut = false
        /// Whether it had to leave a place on this day, when it had to last, how much it did there from then on, and where it went on.
        var hadTurn = false, thrownAt: WallTime, was = 0.0, landing: WallTime? = nil
        /// Whether it last had to leave the very moment at which it had gone on.
        var isAgain = false
        /// What it does before its stops, and the stops: from when and until when, and whether nothing of it comes before.
        var laid: [(from: WallTime, to: WallTime, isMoved: Bool)] = [], stops: [(from: WallTime, to: WallTime, isWhole: Bool)] = []

        /// Whether it may leave the day from `e` on: one that has to start on a date may only be stopped.
        func canLeave(_ e: WallTime) -> Bool { canMove && (!onlyStops || begins < e) }

        /// Work that can move, between two moments.
        func moving(from: WallTime, to: WallTime) -> Double {
            if isOut { return 0 }
            let low = max(from, start), high = min(to, finish)
            guard high > low else { return 0 }
            return isMoved ? units * Double(clock.workingMinutes(from: low, to: high)) : booking.work(from: low, to: high)
        }

        /// All its work between two moments.
        func work(from: WallTime, to: WallTime) -> Double {
            var sum = moving(from: from, to: to)
            for part in laid where part.to > from && part.from < to {
                let low = max(from, part.from), high = min(to, part.to)
                sum += part.isMoved ? units * Double(clock.workingMinutes(from: low, to: high)) : booking.work(from: low, to: high)
            }
            if let doneEnd { sum += booking.work(from: from, to: min(to, doneEnd)) }
            return sum
        }

        func isAtWork(_ x: WallTime) -> Bool {
            if let doneEnd, booking.start <= x, x < doneEnd { return true }
            guard !isOut && start <= x && x < finish && !(!isMoved && isInGap(x)) || laid.contains(where: { $0.from <= x && x < $0.to }) else { return false }
            return !isShort || parts.contains { $0.from <= x && x < $0.to }
        }

        /// Whether it stops at `x` since before this day was worked out.
        private func isInGap(_ x: WallTime) -> Bool { booking.profile.map { !$0.gaps.isEmpty && $0.nextWork(x) > x } ?? false }

        /// Where it stops and goes on between two moments since before this day was worked out.
        func gaps(_ lo: WallTime, _ hi: WallTime) -> [(from: WallTime, to: WallTime)] {
            guard !isMoved, !isOut, let profile = booking.profile else { return [] }
            return profile.gaps.compactMap { gap in
                let from = clock.addWorking(booking.start, gap.from), to = clock.nextWorkingStart(clock.addWorking(booking.start, gap.to))
                return to > lo && from < hi && to > start && from < finish ? (from, to) : nil
            }
        }

        /// Takes it off the day from `e` on; one that may be stopped keeps what it does before that.
        mutating func leave(_ e: WallTime, from lo: WallTime, to hi: WallTime) {
            let isStopped = splits && start < e
            was = moving(from: isStopped ? e : lo, to: hi)
            isAgain = landing == e
            thrownAt = e; isOut = true; hadTurn = true; count += 1; landing = nil
            guard isStopped else {
                if stops.isEmpty { stops.append((start, start, !splits || begins >= start)) }
                return
            }
            let end = clock.previousWorkingEnd(e), next = isMoved ? clock.nextWorkingStart(e) : booking.profile?.nextWork(e) ?? clock.nextWorkingStart(e)
            if end > start { laid.append((start, end, isMoved)) }
            left -= clock.workingMinutes(from: start, to: next)
            taskLeft -= base.workingMinutes(from: taskStart, to: next)
            stops.append((next, next, false))
            start = next
            taskStart = next
            first = max(first, e)
        }

        /// Moves it from where it stands, for what goes on there.
        mutating func giveWay(to at: WallTime) {
            if stops.isEmpty { stops.append((start, start, true)) }
            put(at)
            hadTurn = true; count += 1; landing = start
        }

        /// What is left of it goes on at a moment.
        mutating func put(_ at: WallTime) {
            start = clock.nextWorkingStart(at)
            finish = clock.addWorking(start, max(0, left))
            taskStart = start
            taskFinish = base.addWorking(base.nextWorkingStart(start), max(0, taskLeft))
            stops[stops.count - 1].to = start
            isMoved = true
            isOut = false
        }
    }

    var slots: [Slot] = []
    /// Whether a step is being carried out: then the plan counts and not the day.
    var isAside = false
    /// The day, and when the person starts and stops on it.
    var lo = WallTime(day: 0), hi = WallTime(day: 0), open = WallTime(day: 0), close = WallTime(day: 0)
    /// The last moment work ended at which one that had to leave went on.
    var event = WallTime(day: 0)
    /// The moment at which levelling begins, where that is part way through the day (TR-017 Task 37).
    var begin: WallTime? = nil
    /// The moment at which levelling ends, where that is on the day: nothing from then on is looked at, and the day is gone through once.
    var cut: WallTime? = nil
    var units = 1.0, capacity = 0.0
    var clock: WorkingTime! = nil

    /// The units they may have at work at once: none on a day off.
    var limit: Double { capacity < 0.5 ? 0 : units }

    func room(_ from: WallTime, _ to: WallTime) -> Double { from < to ? units * Double(clock.workingMinutes(from: from, to: to)) : 0 }
    func work(_ from: WallTime, _ to: WallTime) -> Double {
        var sum = 0.0
        for i in slots.indices { sum += slots[i].work(from: from, to: to) }
        return sum
    }

    /// Whether the day's work, with that of those that have left their place and have none yet, is more than a number.
    func wants(over limit: Double) -> Bool {
        var sum = 0.0, out = 0.0
        for i in slots.indices { sum += slots[i].work(from: lo, to: hi); if sum > limit { return true } }
        for i in slots.indices where slots[i].isOut { out += slots[i].was; if sum + out > limit { return true } }
        return false
    }

    /// Whether there is more to do from a moment to the day's end than there is time.
    func isTight(_ x: WallTime) -> Bool {
        let limit = room(x, hi) + 0.5
        var sum = 0.0
        for i in slots.indices { sum += slots[i].work(from: x, to: hi); if sum > limit { return true } }
        return false
    }

    /// Whether there is too much to do at a moment: too many units, on the day and in the rest of it.
    func isOver(_ x: WallTime) -> Bool { hasUnits(over: limit + 0.000_5, at: x) && wants(over: capacity + 0.5) && isTight(x) }

    private func hasUnits(over limit: Double, at x: WallTime) -> Bool {
        var sum = 0.0
        for i in slots.indices where slots[i].isAtWork(x) { sum += slots[i].units; if sum > limit { return true } }
        return false
    }

    /// The next moment at which there gets to be too much to do.
    func clash(_ from: WallTime, after: Bool) -> WallTime? {
        let marks = marks(), most = limit + 0.000_5
        // Where levelling begins part way through the day, the day is left as it is unless there is too much to do from then on.
        if let begin, !hasUnits(over: most, at: begin), !marks.contains(where: { $0 > begin && hasUnits(over: most, at: $0) }) { return nil }
        var wasOver = false, last: WallTime? = nil
        for x in marks where x != last {
            last = x
            if let cut, x >= cut { return nil }
            let isOver = hasUnits(over: most, at: x)
            if isOver, !wasOver, after ? x > from : x >= from, self.isOver(x),
               x >= event || slots.indices.contains(where: { slots[$0].start == x && !slots[$0].isOut && !slots[$0].hadTurn }) { return x }
            wasOver = isOver
        }
        return nil
    }

    /// The moments at which someone starts or stops.
    private func marks() -> [WallTime] {
        var out = [open]
        func add(_ x: WallTime) { if x > open && x < close { out.append(x) } }
        func add(_ from: WallTime, _ to: WallTime, _ i: Int) {
            guard from < hi && to > lo else { return }
            add(from); add(to)
            for part in slots[i].parts {
                if from < part.from && part.from < to { add(part.from) }
                if from < part.to && part.to < to { add(part.to) }
            }
        }
        for i in slots.indices {
            if let end = slots[i].doneEnd, end > lo { add(slots[i].booking.start); add(end) }
            for piece in slots[i].laid { add(piece.from, piece.to, i) }
            if !slots[i].isOut { add(slots[i].start, slots[i].finish, i) }
            for gap in slots[i].gaps(lo, hi) { add(gap.from); add(gap.to) }
        }
        out.sort()
        return out
    }

    /// When the work of the others ends on the day; `isBreak` when one only has a break in its own calendar.
    func ends(besides mine: Int) -> [(at: WallTime, isBreak: Bool)] {
        var out: [WallTime: Bool] = [:]
        for i in slots.indices where i != mine && !slots[i].isFinished {
            // Nothing of it is on the day any more.
            if slots[i].isOut || slots[i].start >= hi, slots[i].laid.isEmpty, slots[i].doneEnd == nil { continue }
            let slot = slots[i]
            for piece in slot.laid where piece.to > lo {
                for part in slot.parts where part.to < piece.to && part.to > piece.from { out[part.to] = (out[part.to] ?? true) && part.isBreak }
                if piece.to <= hi { out[piece.to] = false }
            }
            for gap in slot.gaps(lo, hi) where gap.from > lo { out[gap.from] = false }
            // What is done of one gives such a moment only when the rest has already gone on later.
            if let end = slot.doneEnd, let rest = slot.rest, end > lo, end < hi, rest > slot.clock.nextWorkingStart(end) { out[end] = false }
            guard !slot.isOut, slot.start < hi, slot.finish > lo else { continue }
            for part in slot.parts where part.to < slot.finish && (slot.laid.isEmpty && !slot.isMoved || part.to > slot.start) && slot.rest.map({ part.to > $0 }) ?? true {
                out[part.to] = (out[part.to] ?? true) && part.isBreak
            }
            if slot.finish <= hi { out[slot.finish] = false }
        }
        return out.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }
}

/// Working out a day.
extension LevellingRun {
    /// Works out a person's day with splitting off, each step a move of its own that can be refused. Returns the first day anything moved from.
    mutating func workOutDay(_ person: Int, _ day: Int, on first: [Int], units: Double) -> Int? {
        /// How things stood before some had to leave a moment.
        struct Mark { var look: LevellingDay, from: WallTime, after: Bool, undos: Int, thrown: [Int] }
        var on = first, reach: Int? = nil, from = WallTime(day: day), after = false, marks: [Mark] = [], hasRefused = false
        undos = []
        takeUp(setUp(person, day, on: on, units: units))
        for _ in 0..<(80 + 10 * look.slots.count) {
            var refused: Int? = nil, back = 0
            if let e = look.clash(from, after: after) {
                let isFresh = look.event == look.lo || e < look.event
                marks.append(Mark(look: look, from: from, after: after, undos: undos.count, thrown: []))
                back = marks.count - 1
                let (gone, shifted) = throwOff(e, day, isFresh: isFresh)
                marks[back].thrown = (gone + shifted).map { look.slots[$0].row }
                from = e; after = true
                if gone.isEmpty && shifted.isEmpty { continue }
                var landed: WallTime? = nil
                for v in shifted + ranked(gone, day, placing: true) {
                    if look.slots[v].isOut {
                        guard let at = land(v, from: e, strict: !isFresh) else { continue }
                        landed = max(landed ?? at, at)
                    }
                    guard let moved = step(v, day, beside: on) else { refused = look.slots[v].row; break }
                    reach = min(reach ?? day, moved)
                }
                if refused == nil {
                    if let landed { look.event = landed }
                    // Once the one that went on has left the day again, the day is as new.
                    else if !look.slots.contains(where: { $0.hadTurn && !$0.isOut && ($0.landing.map { $0 >= look.lo && $0 < look.hi } ?? false) }) { look.event = look.lo }
                    // What followed those that moved may have come to the day, or left it.
                    if landed != nil || !shifted.isEmpty { on = refresh(person, day, isAll: reach! < day) }
                }
            } else {
                // Those that found no place on the day go to another.
                let out = ranked(look.slots.indices.filter { look.slots[$0].isOut }, day, placing: true)
                for v in out { leave(v) }
                for v in ranked(out, day, placing: true) {
                    guard let moved = step(v, day, beside: on) else { refused = look.slots[v].row; break }
                    reach = min(reach ?? day, moved)
                }
                if let refused { back = marks.lastIndex { $0.thrown.contains(refused) } ?? 0 } else {
                    for i in out { look.slots[i].isOut = false }
                    // One that could not leave its place may once others have moved.
                    let again = hasRefused && !undos.isEmpty ? stays.filter { $0.person == person && $0.day == day && !retried.contains($0) } : []
                    if again.isEmpty { break }
                    stays.subtract(again); retried.formUnion(again)
                    on = refresh(person, day, isAll: true)
                    for i in look.slots.indices where again.contains(where: { $0.task == look.slots[i].task }) { look.slots[i].canMove = canMove(look.slots[i], day) }
                    from = look.lo; after = false; marks = []; hasRefused = false
                }
            }
            if let refused {
                // Back to where it had to leave, now without it.
                hasRefused = true
                let mark = marks[back]
                while undos.count > mark.undos { putBack(undos.removeLast()) }
                stays.insert(Stay(task: taskOf[refused], person: person, day: day))
                takeUp(mark.look); from = mark.from; after = mark.after
                marks.removeSubrange(back...)
                if let i = look.slots.firstIndex(where: { $0.row == refused }) { look.slots[i].canMove = false }
                on = look.slots.map(\.row)
            }
        }
        putDown()
        let now = atWork(person, day, isAll: reach.map { $0 < day } ?? false)
        left[person] = (day, Dictionary(uniqueKeysWithValues: now.map { ($0, bookings[$0]!.work(onDay: day)) }))
        return undos.isEmpty ? nil : reach ?? day
    }

    /// Works out a person's day as a whole with splitting on, and then stops or moves what has to leave its place. Returns the first day anything moved from.
    mutating func workOutDayStopping(_ person: Int, _ day: Int, on: [Int], units: Double) -> Int? {
        while true {
            takeUp(setUp(person, day, on: on, units: units))
            goThroughDay(day)
            let order = ranked(look.slots.indices.filter { look.slots[$0].stops.contains { $0.to > $0.from } }, day, placing: true)
            let slots = look.slots
            putDown()
            undos = []
            var first: Int? = nil, isStuck = false
            for slot in order.map({ slots[$0] }) where !isStuck {
                for stop in slot.stops where stop.to > stop.from {
                    bringUpToDate(slot.task)
                    let start = bookings[slot.row]!.start, item = project.tasks[slot.task]
                    var from: Int? = nil
                    if stop.isWhole {
                        let now = restStart(slot.task) ?? start
                        if now >= stop.to { break }
                        from = place(slot.task, slot.row, Move(from: max(now, slot.first), to: stop.to, splits: false), beside: on, day)
                    } else {
                        if start > stop.from { break }
                        from = place(slot.task, slot.row, Move(from: stop.from, to: stop.to, splits: true), beside: on, day)
                        if from == nil, !options.onlyWithinSlack, item.actualStart == nil, item.constraint.kind != .mustFinishOn, item.constraint.kind != .finishNoEarlierThan {
                            // Stopping one its links have finish on a date does not help: all of it moves (H-224 Task 29).
                            from = place(slot.task, slot.row, Move(from: stop.from, to: stop.to, splits: false), beside: on, day)
                        }
                    }
                    guard let from else {
                        stays.insert(Stay(task: slot.task, person: person, day: day))
                        isStuck = true
                        break
                    }
                    first = min(first ?? day, from)
                }
            }
            if isStuck { if first != nil { return first } else { continue } }
            left[person] = (day, Dictionary(uniqueKeysWithValues: slots.compactMap { slot in
                let work = slot.work(from: WallTime(day: day), to: WallTime(day: day + 1))
                return work > 0.01 ? (slot.row, work) : nil
            }))
            return first
        }
    }

    /// With splitting on, finds where everything on the day goes on.
    private mutating func goThroughDay(_ day: Int) {
        var from = look.lo, after = false
        for _ in 0..<(40 + 4 * look.slots.count) {
            guard let e = look.clash(from, after: after) else { break }
            let isFresh = look.event == look.lo || e < look.event
            let gone = throwOff(e, day, isFresh: isFresh).gone
            from = e; after = true
            let landed = ranked(gone, day, placing: true).compactMap { land($0, from: e, strict: !isFresh) }
            if let last = landed.max() { look.event = last }
        }
        for v in ranked(look.slots.indices.filter { look.slots[$0].isOut }, day, placing: true) { leave(v) }
    }

    // MARK: The day as it stands

    /// Takes a day in hand, and notes where each task is on it.
    private mutating func takeUp(_ day: LevellingDay) {
        putDown()
        look = day
        for i in look.slots.indices.reversed() { places[look.slots[i].task] = i }
    }

    /// Leaves the day.
    private mutating func putDown() {
        for i in look.slots.indices { places[look.slots[i].task] = -1 }
        look.slots = []
    }

    /// Where a task is on the day in hand.
    func place(of task: Int) -> Int? { look.isAside || places[task] < 0 ? nil : places[task] }

    /// While a step is carried out: whether a task has had to move on the day.
    func hasTurned(_ task: Int) -> Bool { look.isAside && look.slots.indices.contains { look.slots[$0].task == task && look.slots[$0].hadTurn } }

    /// When a task could first work on the day.
    func dayStart(_ task: Int) -> WallTime { place(of: task).map { look.slots[$0].clock.nextWorkingStart(look.lo) } ?? look.lo }

    private func setUp(_ person: Int, _ day: Int, on: [Int], units: Double) -> LevellingDay {
        let clock = schedule.clocks.calendar(project.resources[person].calendarUID), hours = clock.schedule(onDay: day).intervals
        var look = LevellingDay()
        look.lo = WallTime(day: day); look.hi = WallTime(day: day + 1); look.event = look.lo
        look.open = hours.first.map { WallTime(day: day, minuteOfDay: $0.start) } ?? look.lo
        look.close = hours.last.map { WallTime(day: day, minuteOfDay: $0.end) } ?? look.hi
        look.begin = options.from.flatMap { $0 > look.open ? $0 : nil }
        look.cut = options.to.flatMap { $0 < look.hi ? $0 : nil }
        look.units = units; look.capacity = units * Double(clock.minutes(onDay: day)); look.clock = clock
        look.slots = on.map { slot($0, person, day) }
        return look
    }

    private func slot(_ row: Int, _ person: Int, _ day: Int) -> LevellingDay.Slot {
        let booking = bookings[row]!, clock = booking.clock, task = taskOf[row], lo = WallTime(day: day)
        let rest = restStart(task).map { clock.nextWorkingStart(max($0, booking.start)) }
        let start = rest ?? booking.start, base = schedule.taskClock[task].base
        var first = max(start, clock.nextWorkingStart(lo))
        if let profile = booking.profile { first = profile.nextWork(first) }
        let isShort = hasShortDay(row, person)
        var parts: [(from: WallTime, to: WallTime, isBreak: Bool)] = []
        if isShort {
            let theirs = schedule.clocks.calendar(project.resources[person].calendarUID)
            for part in schedule.clocks.calendar(project.tasks[task].calendarUID!).schedule(onDay: day).intervals {
                let from = WallTime(day: day, minuteOfDay: part.start)
                if let last = parts.last { parts[parts.count - 1].isBreak = theirs.workingMinutes(from: last.to, to: from) > 0 }
                parts.append((from, WallTime(day: day, minuteOfDay: part.end), false))
            }
        }
        let taskStart = rest ?? schedule.earlyStart[task], taskFinish = schedule.earlyFinish[task]
        var slot = LevellingDay.Slot(
            row: row, task: task, booking: booking, units: booking.units * (booking.profile?.shape.average ?? 1), clock: clock, base: base,
            parts: parts, isShort: isShort, canMove: false, isFixed: fixed[task], isFinished: schedule.facts[task].isFinished,
            splits: splits(task), onlyStops: onlyStops[task] && rest == nil,
            begins: rest ?? rowsOf[task].compactMap { lengths[$0] > 0 ? bookings[$0]!.start : nil }.min() ?? booking.start, first: first,
            doneEnd: rest == nil ? nil : doneEnd(task), rest: rest,
            left: clock.workingMinutes(from: start, to: booking.finish), taskLeft: base.workingMinutes(from: taskStart, to: taskFinish),
            start: start, finish: booking.finish, taskStart: taskStart, taskFinish: taskFinish, count: moves[task] - (leftDayOff.contains(task) ? 1 : 0), thrownAt: lo)
        slot.canMove = moves[task] < mostMoves(person) && !stays.contains(Stay(task: task, person: person, day: day)) && canMove(slot, day)
        return slot
    }

    /// Whether a task may move away from the day: what is done of it stays where it is.
    private func canMove(_ slot: LevellingDay.Slot, _ day: Int) -> Bool {
        !slot.isFixed && (slot.rest.map { slot.booking.finish > $0 && $0 < WallTime(day: day + 1) } ?? (!onlyStops[slot.task] || options.splitsTasks))
    }

    /// Whether a task's own calendar leaves out some of the person's time.
    private func hasShortDay(_ row: Int, _ person: Int) -> Bool {
        guard project.tasks[taskOf[row]].calendarUID != nil, !project.tasks[taskOf[row]].ignoresResourceCalendars else { return false }
        let theirs = schedule.clocks.calendar(project.resources[person].calendarUID), clock = bookings[row]!.clock
        let first = bookings[row]!.start.dayIndex
        return (first..<first + 7).contains { clock.schedule(onDay: $0).workingMinutes != theirs.schedule(onDay: $0).workingMinutes }
    }

    /// Looks at the day anew after a move, and remembers what went on that day. Returns who is at work on it.
    private mutating func refresh(_ person: Int, _ day: Int, isAll: Bool) -> [Int] {
        let old = Dictionary(look.slots.map { ($0.row, $0) }, uniquingKeysWith: { first, _ in first }), on = atWork(person, day, isAll: isAll)
        let slots = on.map { slot($0, person, day) }
        putDown()
        look.slots = slots
        takeUp(look)
        for i in look.slots.indices {
            guard let was = old[look.slots[i].row] else { continue }
            if was.isOut, was.booking.start == look.slots[i].booking.start { look.slots[i] = was; continue }
            look.slots[i].hadTurn = was.hadTurn; look.slots[i].landing = was.landing
            look.slots[i].thrownAt = was.thrownAt; look.slots[i].isAgain = was.isAgain
            if !was.canMove { look.slots[i].canMove = false }
        }
        return on
    }

    /// Slots, the best first.
    private func ranked(_ which: [Int], _ day: Int, placing: Bool = false) -> [Int] {
        guard which.count > 1 else { return which }
        if placing, options.order != .idOnly, !which.contains(where: { isFollowed[look.slots[$0].task] }) {
            // Where nothing follows any of them, one order holds for all.
            let keys = which.map { place(among: look.slots[$0].task) }
            return which.indices.sorted { keys[$0].group != keys[$1].group ? keys[$0].group < keys[$1].group : keys[$0].tie < keys[$1].tie }.map { which[$0] }
        }
        var out: [Int] = []
        let keys = which.map { (start: look.slots[$0].taskStart, first: ranks[look.slots[$0].task].firstStart, task: look.slots[$0].task) }
        for next in keys.indices.sorted(by: { (keys[$0].start, keys[$0].first, keys[$0].task) < (keys[$1].start, keys[$1].first, keys[$1].task) }) {
            var at = out.count
            while at > 0, goesFirst(keys[next].task, look.slots[out[at - 1]].task, onDay: day, placing: placing) { at -= 1 }
            out.insert(which[next], at: at)
        }
        return out
    }

    /// The one that gives way. Going first is no order: where three beat each other in turn, going through them by ID finds the one Project moves.
    private func worst(_ which: [Int], _ day: Int) -> Int? {
        var loser: Int? = nil
        for next in which.sorted(by: { look.slots[$0].task < look.slots[$1].task }) {
            if let last = loser, !goesFirst(look.slots[last].task, look.slots[next].task, onDay: day) { continue }
            loser = next
        }
        return loser
    }

    // MARK: Who leaves a moment

    /// Takes those off the day that have to leave a moment on it, the worst first, until there is no longer too much to do.
    /// `isFresh` is before anyone has gone on that day: later on only those that come after that, or have had to move before, give way,
    /// unless one of those is let go for them (`shifted`).
    private mutating func throwOff(_ e: WallTime, _ day: Int, isFresh: Bool) -> (gone: [Int], shifted: [Int]) {
        var gone: [Int] = [], shifted: [Int] = [], isFreed = false
        // Those that may leave, by ID, and the ones that gave way in turn while going through them. Once the last of those has left, that goes on after it.
        var line = look.slots.indices.filter { mayLeave($0, e) }.sorted { look.slots[$0].task < look.slots[$1].task }, losers: [Int] = [], next = 0
        /// The one of all of them that gives way.
        func last() -> Int? {
            while next < line.count {
                if !look.slots[line[next]].isOut, losers.last.map({ goesFirst(look.slots[line[$0]].task, look.slots[line[next]].task, onDay: day) }) ?? true { losers.append(next) }
                next += 1
            }
            return losers.last.map { line[$0] }
        }
        func go(_ v: Int) {
            gone.append(v)
            look.slots[v].leave(e, from: look.lo, to: look.hi)
            if let at = losers.last, line[at] == v { next = losers.removeLast() + 1 } else { losers = []; next = 0 }
        }
        // Tasks that can't move and are at work then, where one that may leave goes before them.
        let isPlain = !look.slots.indices.contains { i in holds(i, e) && predecessors[look.slots[i].task].contains { place(of: $0) != nil } }
        while true {
            guard look.isOver(e) else {
                // With splitting on, the next goes too as long as there is too much to do from there on.
                guard options.splitsTasks, !gone.isEmpty, look.isTight(e), let v = last() else { break }
                go(v)
                continue
            }
            let due = line.filter { !look.slots[$0].isOut && (isPlain || !isOnlyOverFollowers($0, e)) }
            guard !due.isEmpty else { break }
            // Someone's only task that day has nothing to give way to, unless it is a day off (H-026 Task 30).
            if due.count == 1, look.limit > 0, !look.slots.indices.contains(where: { $0 != due[0] && look.slots[$0].work(from: e, to: look.hi) > 0 }) { break }
            var v: Int
            if isFresh {
                v = (isPlain ? last() : worst(due, day))!
            } else {
                var all = due.filter { look.slots[$0].hadTurn || look.slots[$0].start >= look.event }
                if options.order != .idOnly, let last = all.map({ ranks[look.slots[$0].task].group }).max(by: <) {
                    // Priority, people and work under way count before who came later.
                    all.removeAll { ranks[look.slots[$0].task].group != last }
                }
                let later = options.splitsTasks ? [] : all.filter { !look.slots[$0].hadTurn }
                guard let pick = worst(later.isEmpty ? all : later, day) else { break }
                if due.filter({ look.slots[$0].hadTurn && look.slots[$0].landing == e }) == [pick] {
                    // One that has just gone on there stays: when another had to leave for it, one from before gives way in its place.
                    let before = due.filter { !look.slots[$0].hadTurn && look.slots[$0].start < look.event && look.slots[$0].isAtWork(e) }
                    if isFreed, let last = worst(before, day) {
                        look.slots[last].giveWay(to: e)
                        shifted.append(last)
                        line.removeAll { $0 == last && !mayLeave(last, e) }
                        losers = []; next = 0
                        continue
                    }
                    if e == look.event || e == look.clock.nextWorkingStart(look.event) { break }
                }
                v = pick
                isFreed = isFreed || !look.slots[v].hadTurn
            }
            go(v)
            if look.cut != nil { break }
        }
        return (gone, shifted)
    }

    private func mayLeave(_ v: Int, _ e: WallTime) -> Bool { look.slots[v].canLeave(e) && look.slots[v].moving(from: e, to: look.hi) > 0 }

    /// Whether it can't move and is at work at a moment.
    private func holds(_ v: Int, _ e: WallTime) -> Bool {
        look.slots[v].isFixed && !look.slots[v].isOut && look.slots[v].rest == nil && look.slots[v].isAtWork(e)
    }

    /// Whether there is only too much to do because of tasks that can't move and wait for this one: it doesn't go for those.
    private func isOnlyOverFollowers(_ v: Int, _ e: WallTime) -> Bool {
        let mine = look.slots[v].task, those = look.slots.indices.filter { holds($0, e) && predecessors[look.slots[$0].task].contains(mine) }
        guard !those.isEmpty else { return false }
        var rest = look
        for i in those.reversed() { rest.slots.remove(at: i) }
        return !rest.isOver(e)
    }

    // MARK: Where they go on

    /// One goes on when another's work ends that day, if there is room. Returns that moment.
    private mutating func land(_ v: Int, from: WallTime, strict: Bool) -> WallTime? {
        let slot = look.slots[v]
        if !options.splitsTasks, slot.start < from, let at = beside(v, from) { return at }
        // One that was at work before goes on after that moment, unless it may beside those that begin there.
        for end in look.ends(besides: v) where strict || !options.splitsTasks && slot.start < from ? end.at > from : end.at >= from {
            if let cut = look.cut, end.at >= cut { break }
            let at = slot.clock.nextWorkingStart(max(end.at, slot.first))
            if at >= look.hi { break }
            // Not back at the moment it has just had to leave.
            if options.splitsTasks, at <= slot.start, end.at == from { continue }
            look.slots[v].put(at)
            // In a break of a task with a shorter day it goes on whatever there is to do.
            if end.isBreak || (options.splitsTasks ? hasRoomStopping(slot, at) : hasRoom(v, at)) || hasRoomWithoutLate(slot, at) {
                look.slots[v].landing = at
                placed[slot.task] = (look.lo.dayIndex, at)
                if slot.isAgain, slot.thrownAt < at { keepPiece(v, from: slot.thrownAt, to: at) }
                return end.at
            }
            look.slots[v].isOut = true
        }
        look.slots[v] = slot
        return nil
    }

    /// One that was at work before goes on at that very moment where only tasks levelling can't move are at work from there on,
    /// one of them begins there, and the day's work then fits.
    private mutating func beside(_ v: Int, _ from: WallTime) -> WallTime? {
        let slot = look.slots[v], at = slot.clock.nextWorkingStart(max(from, slot.first))
        guard at < look.hi, at <= from else { return nil }
        look.slots[v].put(at)
        let there = look.slots.indices.filter { $0 != v && look.slots[$0].work(from: at, to: look.hi) > 0 }
        if there.allSatisfy({ look.slots[$0].isFixed }), there.contains(where: { look.slots[$0].start == at }), look.work(look.lo, look.hi) <= look.capacity + 0.5 {
            look.slots[v].landing = at
            return at
        }
        look.slots[v] = slot
        return nil
    }

    /// Whether there is room for one that has just been put at a moment: in the rest of the day, or on the day as a whole.
    /// Those that would give way to it there do not count.
    private func hasRoom(_ v: Int, _ at: WallTime) -> Bool {
        if !look.isTight(at) || look.work(look.lo, look.hi) <= look.capacity + 0.5 { return true }
        let mine = look.slots[v].task, worse = look.slots.indices.filter {
            $0 != v && look.slots[$0].canMove && !look.slots[$0].isOut && !goesFirst(look.slots[$0].task, mine, onDay: look.lo.dayIndex)
        }
        return look.work(at, look.hi) - worse.reduce(0) { $0 + look.slots[$1].work(from: at, to: look.hi) } <= look.room(at, look.hi) + 0.5
    }

    /// With splitting on there must not be too much to do at that moment. Back where it was, nor may there be too many units at work there,
    /// those of tasks with a shorter day left out, unless it had already gone on there that day.
    private func hasRoomStopping(_ slot: LevellingDay.Slot, _ at: WallTime) -> Bool {
        if look.isOver(at) { return false }
        guard at <= slot.start, !(placed[slot.task].map { $0.day == look.lo.dayIndex && $0.at == at } ?? false) else { return true }
        let units = look.slots.indices.reduce(0) { $0 + (!look.slots[$1].isShort && look.slots[$1].isAtWork(at) ? look.slots[$1].units : 0) }
        return units <= look.limit + 0.000_5 || !look.wants(over: look.capacity + 0.5)
    }

    /// For what is left of a task under way, tasks as late as possible that begin after it do not count.
    private func hasRoomWithoutLate(_ slot: LevellingDay.Slot, _ at: WallTime) -> Bool {
        guard slot.rest != nil else { return false }
        let late = look.slots.filter { project.tasks[$0.task].constraint.kind == .asLateAsPossible && $0.rest == nil && $0.start >= at }
        return !late.isEmpty && look.work(at, look.hi) - late.reduce(0) { $0 + $1.work(from: at, to: look.hi) } <= look.room(at, look.hi) + 0.5
    }

    /// One that has to leave the moment where it had just gone on does as much there as the others have until it goes on again:
    /// an odd piece Project leaves (TR-118, TR-112 P4).
    private mutating func keepPiece(_ v: Int, from: WallTime, to at: WallTime) {
        let slot = look.slots[v]
        let over = look.work(from, look.hi) - slot.work(from: from, to: look.hi) + slot.was - look.room(from, look.hi)
        let minutes = Int((over / slot.units).rounded())
        guard slot.splits, minutes > 0, minutes < slot.left else { return }
        let end = slot.clock.addWorking(from, minutes)
        guard end <= at else { return }
        look.slots[v].laid.append((from, end, true))
        look.slots[v].left -= minutes
        look.slots[v].taskLeft -= minutes
        look.slots[v].stops[slot.stops.count - 1].to = from
        look.slots[v].stops.append((end, end, false))
        look.slots[v].put(at)
    }

    /// Finds another day for one that found no place on this one.
    private mutating func leave(_ v: Int) {
        // Where levelling ends on the day, it waits at the start of the next one.
        guard look.cut == nil else { look.slots[v].put(look.hi); return }
        let slot = look.slots[v], ends = look.ends(besides: v)
        // The next moment another's work ends falls past its own day.
        if ends.contains(where: { $0.at >= slot.thrownAt && slot.clock.nextWorkingStart(max($0.at, slot.first)) >= look.hi }) { look.slots[v].put(look.hi); return }
        let others = look.slots.indices.filter { $0 != v && look.slots[$0].work(from: look.lo, to: look.hi) > 0 }
        /// The room the others leave from a moment on.
        func room(_ from: WallTime) -> Double { look.room(from, look.hi) - others.reduce(0) { $0 + look.slots[$1].work(from: from, to: look.hi) } }
        // It goes on after the moment it had to leave. With splitting off, one that was at work before goes by its first work of the day when there
        // is no room from that moment on (TR-033 P1), or when what is left of another that was at work there has to leave as well (TR-035 P8, TR-038 P7).
        let isWhole = !options.splitsTasks && slot.first < slot.thrownAt
            && (room(slot.thrownAt) <= 0.5 || look.slots.indices.contains { look.slots[$0].isOut && look.slots[$0].task != slot.task && look.slots[$0].doneEnd.map { $0 > look.lo } ?? false })
        let begin = isWhole ? slot.first : slot.thrownAt
        var x = slot.clock.nextWorkingStart(max(ends.last?.at ?? look.lo, slot.first, begin))
        let free = x < look.hi ? min(room(x), room(begin)) : 0
        for finish in laterFinishes(v, others, hasRoom: free > 0.5) where options.to.map({ finish < $0 }) ?? true {
            let at = slot.clock.nextWorkingStart(max(finish, slot.first)), end = WallTime(day: at.dayIndex + 1)
            look.slots[v].put(at)
            // Tasks with a shorter day don't count there.
            let work = (others.filter { !look.slots[$0].isShort } + [v]).reduce(0) { $0 + look.slots[$1].work(from: at, to: end) }
            if work <= look.room(at, end) + 0.5 { return }
            look.slots[v].isOut = true
        }
        if x < look.hi, free > 0.5 {
            // It starts so late that what it does fills the room, but not back where it was.
            let mine = slot.units * Double(slot.clock.workingMinutes(from: x, to: look.hi))
            if mine > free + 0.5 { x = slot.clock.addWorking(x, Int(((mine - free) / slot.units).rounded())) }
            let at = slot.clock.nextWorkingStart(x)
            if at > slot.stops.first?.from ?? look.lo, at < look.hi, !isWhole || at < slot.thrownAt {
                look.slots[v].put(x)
                return
            }
        }
        look.slots[v].put(look.hi)
    }

    /// The finishes on later days at which one that found no place on this one may go on: of the others that have work on it that can move.
    private func laterFinishes(_ v: Int, _ others: [Int], hasRoom: Bool) -> [WallTime] {
        let slot = look.slots[v]
        // Those that go on after the day are the only ones to wait for.
        guard others.contains(where: { !look.slots[$0].isOut && look.slots[$0].finish > look.hi }) else { return [] }
        var rivals = others.map { look.slots[$0] }
        if options.splitsTasks {
            // None on a day filled by work that cannot move.
            if rivals.reduce(0, { $0 + $1.work(from: look.lo, to: look.hi) - $1.moving(from: look.lo, to: look.hi) }) >= look.capacity - 0.5 { return [] }
        } else {
            if !hasRoom, rivals.contains(where: { $0.isShort && !$0.isOut && $0.finish > look.hi }) {
                // Beside one with a shorter day that goes on, only of those that hold their place.
                rivals.removeAll { !($0.isFixed || $0.rest != nil && !$0.isShort) }
            }
            if slot.rest != nil {
                // What is left of one under way doesn't wait for those that go behind it, in ID order for none that isn't under way
                // either on the day its progress has got to (PL-17, PL-89).
                let isBegun = options.order == .idOnly && slot.doneEnd.map { $0 > look.lo } ?? false
                rivals.removeAll { isBegun && $0.rest == nil || !$0.isFixed && !goesFirst($0.task, slot.task, onDay: look.lo.dayIndex) }
            }
        }
        return Set(rivals.filter { slot in
            !slot.isFinished && !slot.isOut && slot.finish > look.hi && (slot.moving(from: look.lo, to: look.hi) > 0 || slot.laid.contains { $0.to > look.lo })
        }.map(\.finish)).sorted()
    }

    /// Carries out a step of the day being worked out. Returns the first day anything can have moved from, or nil when it may not.
    private mutating func step(_ v: Int, _ day: Int, beside on: [Int]) -> Int? {
        let slot = look.slots[v]
        look.isAside = true
        defer { look.isAside = false }
        bringUpToDate(slot.task)
        let now = restStart(slot.task) ?? bookings[slot.row]!.start
        // What is left of a task under way may not go back where it was at the day's first step.
        guard slot.start > now else { return slot.rest != nil && undos.isEmpty && slot.landing != nil ? nil : day }
        return place(slot.task, slot.row, Move(from: max(now, slot.first), to: slot.start, splits: false), beside: on, day)
    }
}
