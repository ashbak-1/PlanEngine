// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Clearing levelling and levelling again, by what Project did with the same small plans (docs/SPEC.md, 7.1;
/// docs/CONFORMANCE.md, 3.28).
final class LevelledTwiceTests: XCTestCase {
    private var long = 0, short = 0, after = 0
    private let split = LevelingOptions(splitsTasks: true)

    /// Pat has Long, 8 days from Monday 2 March, and Short, 3 days from Tuesday 10 March, which goes first.
    /// After follows Long and is someone else's.
    private func pair(_ change: (inout Project) -> Void = { _ in }) -> Project {
        plan { p in
            let pat = p.addResource(name: "Pat"), lee = p.addResource(name: "Lee")
            long = p.add("Long", 8); short = p.add("Short", 3); after = p.add("After", 2, after: [long])
            p.edit(long) { $0.priority = 400 }
            p.edit(short) { $0.priority = 800; $0.constraint = Constraint(.startNoEarlierThan, date: at(10, 8)) }
            p.assign(resource: pat, to: long)
            p.assign(resource: pat, to: short)
            p.assign(resource: lee, to: after)
            p.reschedule()
            change(&p)
        }
    }
    private func dates(_ p: Project) -> [WallTime] { [long, short, after].flatMap { [p.t($0).start, p.t($0).finish] } }
    private func stops(_ p: Project) -> [TaskSplit] { p.t(long).splits.sorted { $0.offset < $1.offset } }

    /// Levels, checks where Long and After go, and that levelling again changes nothing. Returns the levelled plan.
    private func levelled(_ before: Project, _ options: LevelingOptions = LevelingOptions(splitsTasks: true), long: (WallTime, WallTime), after: (WallTime, WallTime),
                          _ message: String, line: UInt = #line) -> Project {
        var p = before
        p.levelResources(options)
        XCTAssertEqual(dates(p), [long.0, long.1, at(10, 8), at(12, 17), after.0, after.1], message, line: line)
        var again = p
        again.levelResources(options)
        XCTAssertEqual(again.tasks, p.tasks, "\(message), levelled again", line: line)
        var on = options
        on.clearsDelays = false
        again.levelResources(on)
        XCTAssertEqual(dates(again), dates(p), "\(message), levelled on", line: line)
        return p
    }

    private func cleared(_ p: Project) -> Project {
        var p = p
        p.clearLeveling()
        return p
    }

    /// twice U-01, U-10: the user's stop on Tuesday 3 March stays, levelling's goes.
    func testClearingTakesAwayWhatLevellingMade() {
        let before = pair { p in p.splitTask(self.long, from: at(3, 8), to: at(4, 8)) }
        XCTAssertEqual(before.t(long).finish, at(12, 17))
        let p = levelled(before, long: (at(2, 8), at(17, 17)), after: (at(18, 8), at(19, 17)), "U-01")
        XCTAssertEqual(stops(p), [TaskSplit(offset: 480, length: 480), TaskSplit(offset: 5 * 480, length: 3 * 480, levelingLength: 3 * 480)])
        XCTAssertEqual(cleared(p).tasks, before.tasks)
        // The user's stop comes after levelling.
        var later = levelled(pair(), long: (at(2, 8), at(16, 17)), after: (at(17, 8), at(18, 17)), "U-10")
        later.splitTask(long, from: at(4, 8), to: at(5, 8))
        XCTAssertEqual(later.t(long).finish, at(17, 17))
        XCTAssertEqual(stops(cleared(later)), [TaskSplit(offset: 2 * 480, length: 480)])
        XCTAssertEqual(cleared(later).t(long).finish, at(12, 17))
    }

    /// twice U-08: levelling makes the user's stop longer, and clearing makes it as long as it was.
    func testAStopIsAsLongAsItWasAgain() {
        let before = pair { p in p.splitTask(self.long, from: at(10, 8), to: at(11, 8)) }
        let p = levelled(before, long: (at(2, 8), at(16, 17)), after: (at(17, 8), at(18, 17)), "U-08")
        XCTAssertEqual(stops(p), [TaskSplit(offset: 6 * 480, length: 3 * 480, levelingLength: 2 * 480)])
        XCTAssertEqual(cleared(p).tasks, before.tasks)
    }

    /// twice U-04, U-13: what is left of a task under way goes back to where its work has got to. Levelled on from
    /// where it is, it is where it belongs, and clearing leaves it there.
    func testTheRestOfATaskGoesBack() {
        for (isStopped, long, after) in [(true, (at(2, 8), at(23, 17)), (at(24, 8), at(25, 17))), (false, (at(2, 8), at(20, 17)), (at(23, 8), at(24, 17)))] {
            let before = pair { p in
                p.setPercentComplete(self.long, 25)
                if isStopped { p.splitTask(self.long, from: at(5, 8), to: at(6, 8)) }
            }
            var p = levelled(before, LevelingOptions(), long: long, after: after, isStopped ? "U-04" : "U-13")
            XCTAssertEqual(cleared(p).tasks, before.tasks)
            p.levelResources(LevelingOptions(clearsDelays: false))
            XCTAssertEqual(dates(cleared(p)), dates(p))
        }
    }

    /// twice U-11, U-12, U-13: a stop goes as long as work hasn't got past it.
    func testAStopWorkHasPassedStays() {
        let stopped = levelled(pair(), long: (at(2, 8), at(16, 17)), after: (at(17, 8), at(18, 17)), "U-11")
        var p = stopped
        p.setPercentComplete(long, 25)
        XCTAssertEqual(cleared(p).t(long).finish, at(11, 17))
        p = stopped
        p.setPercentComplete(long, 90)
        XCTAssertEqual(cleared(p).t(long).finish, at(16, 17))
        XCTAssertEqual(cleared(p).t(after).start, at(17, 8))
        p = pair { p in p.setPercentComplete(self.long, 25) }
        p.levelResources(LevelingOptions())
        p.setPercentComplete(long, 50)
        XCTAssertEqual(cleared(p).t(long).finish, at(20, 17))
    }

    /// twice U-09, U-16: a manually scheduled task finishes as early as before.
    func testAManualTaskFinishesAsItDid() {
        for isStopped in [true, false] {
            let before = pair { p in
                p.setManual(self.long, true)
                if isStopped { p.splitTask(self.long, from: at(3, 8), to: at(4, 8)) }
            }
            var p = before
            p.levelResources(split)
            XCTAssertEqual(p.t(long).finish, isStopped ? at(17, 17) : at(16, 17))
            p.clearLeveling()
            XCTAssertEqual(dates(p), dates(before))
            XCTAssertEqual(p.t(long).splits, before.t(long).splits)
        }
    }

    /// twice H-229 Task 42: what is left of a fixed duration under way waits as well, but the duration takes in the wait, and stays
    /// that long when levelling is cleared. A manually scheduled one is stopped there for good (twice H-143 Task 33, H-762 Task 15).
    func testAFixedDurationUnderWayStaysAsLongAsLevellingMadeIt() {
        for isManual in [false, true] {
            let before = pair { p in
                p.edit(self.long) { $0.type = .fixedDuration }
                p.setPercentComplete(self.long, 25)
                if isManual { p.setManual(self.long, true) }
            }
            XCTAssertEqual(before.t(long).finish, at(11, 17))
            var p = before
            p.levelResources()
            for what in ["levelled", "cleared", "levelled again"] {
                XCTAssertEqual(p.t(long).finish, at(20, 17), what)
                XCTAssertEqual(p.t(long).duration.minutes, (isManual ? 8 : 15) * 480, what)
                XCTAssertEqual(p.t(long).percentComplete, isManual ? 25 : 13, what)
                XCTAssertEqual(stops(p), isManual ? [TaskSplit(offset: 2 * 480, length: 7 * 480)] : [], what)
                XCTAssertEqual(p.assignments[0].work, 8 * 480, what)
                if what == "levelled" { p.clearLeveling() } else { p.levelResources() }
            }
            // A stop instead can be taken away again.
            p = before
            p.levelResources(LevelingOptions(stopsFixedDurations: true))
            XCTAssertEqual(p.t(long).finish, at(20, 17))
            XCTAssertEqual(stops(p), [TaskSplit(offset: 2 * 480, length: 7 * 480, levelingLength: 7 * 480)])
            XCTAssertEqual(cleared(p).tasks, before.tasks)
        }
    }

    /// twice H-165 Task 8: levelling moved a manually scheduled task's own start, and it goes back. The day it starts on counts as
    /// a working day again (twice H-667 Task 10, H-1500 Task 16).
    func testAManualTaskGoesBackToItsOwnStart() {
        for start in [at(9, 8), at(7, 8)] {
            var paint = 0
            let before = pair { p in
                paint = p.add("Paint", 2)
                p.edit(paint) { $0.priority = 300; $0.isManual = true; $0.manualStart = start }
                p.assign(resource: p.resources[0].uid, to: paint)
            }
            XCTAssertEqual(before.t(paint).finish, start == at(7, 8) ? at(9, 17) : at(10, 17))
            var p = before
            p.levelResources()
            XCTAssertGreaterThan(p.t(paint).start, at(12, 17))
            p.clearLeveling()
            XCTAssertEqual(p.tasks, before.tasks)
        }
    }

    /// twice U-14: a task that got longer after it was levelled.
    func testALongerTaskLosesTheStopToo() {
        var p = levelled(pair(), long: (at(2, 8), at(16, 17)), after: (at(17, 8), at(18, 17)), "U-14")
        p.setDuration(long, .days(10, sizes: p.unitSizes))
        XCTAssertEqual(p.t(long).finish, at(18, 17))
        XCTAssertEqual(cleared(p).t(long).finish, at(13, 17))
        XCTAssertTrue(cleared(p).t(long).splits.isEmpty)
    }

    /// Only the stops of the people levelling is for are worked out again.
    func testOnlyTheChosenPeoplesStopsGo() {
        var p = pair()
        p.levelResources(split)
        let levelled = p, pat = p.resources[0].uid, lee = p.resources[1].uid
        p.levelResources(LevelingOptions(splitsTasks: true, people: [lee]))
        XCTAssertEqual(p.tasks, levelled.tasks)
        // Without Short in the way, nothing asks for the stop any more.
        p.edit(short) { $0.constraint = Constraint(.startNoEarlierThan, date: at(16, 8)) }
        p.levelResources(LevelingOptions(splitsTasks: true, people: [lee]))
        XCTAssertEqual(p.t(long).finish, at(16, 17))
        p.levelResources(LevelingOptions(splitsTasks: true, people: [pat]))
        XCTAssertEqual(p.t(long).finish, at(11, 17))
        XCTAssertTrue(p.t(long).splits.isEmpty)
    }

    /// Levelling can be taken out of some tasks only, and the dates worked out later, when an app has made its other changes too.
    func testLevellingGoesFromTheChosenTasksOnly() {
        var paint = 0
        let before = pair { p in
            paint = p.add("Paint", 2)
            p.edit(paint) { $0.priority = 300 }
            p.assign(resource: p.resources[0].uid, to: paint)
        }
        var levelled = before
        levelled.levelResources(split)
        XCTAssertEqual([levelled.t(long).finish, levelled.t(paint).start], [at(16, 17), at(17, 8)])
        var p = levelled
        p.clearLeveling(of: [paint])
        XCTAssertEqual([p.t(paint).start, p.t(paint).finish], [at(2, 8), at(3, 17)])
        XCTAssertEqual(p.t(paint).levelingDelay.minutes, 0)
        XCTAssertEqual(dates(p), dates(levelled))
        XCTAssertEqual(stops(p), stops(levelled))
        p.clearLeveling(of: [long], reschedules: false)
        XCTAssertEqual(stops(p), [])
        XCTAssertEqual(p.t(after).start, levelled.t(after).start)
        p.reschedule()
        XCTAssertEqual(p.tasks, before.tasks)
        XCTAssertEqual(p.assignments, before.assignments)
    }

    /// Several tasks can be stopped at once, and the people on them stop with them, also where how long the work lasts goes by their dates.
    func testStopsOfSeveralTasks() {
        for type in [TaskType.fixedUnits, .fixedWork] {
            let before = pair { p in p.edit(self.long) { $0.type = type } }
            var p = before
            p.setSplits([long: [TaskSplit(offset: 480, length: 480)], after: [TaskSplit(offset: 480, length: 960)]], reschedules: false)
            XCTAssertEqual(p.assignments.map(\.finish), [at(12, 17), at(12, 17), at(17, 17)])
            XCTAssertEqual(p.t(long).finish, at(11, 17))
            p.reschedule()
            XCTAssertEqual(dates(p), [at(2, 8), at(12, 17), at(10, 8), at(12, 17), at(13, 8), at(18, 17)])
            var other = before
            other.setSplits([long: p.t(long).splits, after: p.t(after).splits])
            XCTAssertEqual(other.tasks, p.tasks)
            p.setSplits([long: [], after: []])
            XCTAssertEqual(p.tasks, before.tasks)
            XCTAssertEqual(p.assignments, before.assignments)
        }
    }

    /// twice H-359 Task 5: while the task stopped, someone stopped for longer, as another had work in between. All of that goes.
    func testSomeoneWhoStoppedForLongerGoesOnToo() {
        var p = Project(name: "Two", startDate: at(2, 8))
        let ann = p.addResource(name: "Ann"), lee = p.addResource(name: "Lee"), job = p.add("Job", 3)
        p.assign(resource: ann, to: job)
        p.assign(resource: lee, to: job)
        p.assignments[0].work = 960
        p.assignments[0].customShape = WorkShape(shares: [(480, 1), (480, 0), (480, 1)])
        p.reschedule()
        p.setSplits([job: [TaskSplit(offset: 960, length: 480, levelingLength: 480)]])
        XCTAssertEqual(p.assignments.map(\.finish), [at(5, 17), at(5, 17)])
        p.clearLeveling()
        XCTAssertNil(p.assignments[0].customShape)
        XCTAssertEqual(p.assignments.map(\.finish), [at(3, 17), at(4, 17)])
        XCTAssertEqual(p.t(job).duration.minutes, 3 * 480)
    }

    /// H-264 Task 10: a link finishes Job at 07:00, before Ann starts. She does her work the day before, so Job starts then and lasts
    /// longer, and scheduling again doesn't make it longer still.
    func testAFixedDurationStartsEarlyEnoughForItsPeople() {
        var lead = 0, job = 0
        var p = plan { p in
            p.calendars.append(.twentyFourHours(uid: 50))
            lead = p.add("Lead", 1); job = p.add("Job", 0.375)
            p.add("Long", 20)
            p.edit(job) { $0.type = .fixedDuration; $0.calendarUID = 50 }
            p.assign(resource: p.addResource(name: "Ann"), to: job)
        }
        XCTAssertEqual(p.assignments[0].work, 180)
        p.edit(job) { $0.predecessors = [Dependency(predecessorUID: lead, type: .finishToFinish, lag: PlanDuration(minutes: 14 * 60, isElapsed: true))] }
        for _ in 0..<3 {
            p.reschedule()
            XCTAssertEqual([p.t(job).start, p.t(job).finish], [at(2, 14), at(3, 7)])
            XCTAssertEqual(p.t(job).duration.minutes, 17 * 60)
            XCTAssertEqual([p.assignments[0].start, p.assignments[0].finish], [at(2, 14), at(2, 17)])
        }
    }

    /// Project XML doesn't say which stops levelling made, so Project leaves them all, and so does PlanEngine.
    func testProjectXMLDoesNotSayWhoMadeAStop() throws {
        var p = pair()
        p.levelResources(split)
        var read = try MSPDIReader.read(MSPDIWriter.data(p)).project
        XCTAssertEqual(read.t(long).splits, [TaskSplit(offset: 6 * 480, length: 3 * 480)])
        read.clearLeveling()
        XCTAssertEqual(dates(read), dates(p))
    }
}
