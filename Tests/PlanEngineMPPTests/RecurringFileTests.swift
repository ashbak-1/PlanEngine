// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine
import XCTest
@testable import PlanEngineMPP

/// How recurring tasks are kept, in new files and in files that are saved over (docs/MPP.md, 4.10 and 5).
final class RecurringFileTests: XCTestCase {
    private let start = WallTime(year: 2027, month: 1, day: 4, hour: 8), hour = PlanDuration(minutes: 60, unit: .hours)

    /// A task, and under each name a series that starts on Monday 4 January 2027.
    private func plan(_ series: [(name: String, rule: RecurrenceRule, end: RecurrenceEnd)]) -> Project {
        var project = Project(name: "Meetings", startDate: start)
        project.tasks = [PlanTask(uid: 1, name: "Set up")]
        for (name, rule, end) in series { project.insertRecurringTask(name: name, duration: hour, rule: rule, from: start, end: end) }
        project.reschedule()
        return project
    }

    private func series(_ data: Data) throws -> [Int: Int] { try MadeUpFile.rows(data, .tasks).compactMapValues { $0.own[TaskField.series]?.u16(0) } }
    private func pattern(_ data: Data, _ uid: Int) throws -> [UInt8]? { try MadeUpFile.rows(data, .tasks)[uid]?.own[TaskField.recurrence]?.array }
    private func flagged(_ data: Data, _ field: Int) throws -> [Int] { try MadeUpFile.rows(data, .tasks).filter { $0.value.flag(field) == true }.keys.sorted() }

    // MARK: The pattern

    /// Every two weeks on Tuesdays and Thursdays, an hour each time, four times from 4 January 2027.
    func testAPatternIsLaidOutAsProjectDoes() {
        let bytes = RecurrenceBytes.bytes(RecurringPattern(rule: .weekly(every: 2, on: [.tuesday, .thursday]), duration: hour, start: start, end: .after(occurrences: 4)),
                                          series: 3, days: [5, 7, 19, 21].map { WallTime.dayIndex(year: 2027, month: 1, day: $0) }, finishTime: 1020)
        XCTAssertEqual((0..<38).map { Int(bytes[2 * $0]) | Int(bytes[2 * $0 + 1]) << 8 },
                       [3, 0, 4800, 15710, 65535, 15727, 600, 0, 5, 4, 4, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 1, 1, 2, 1, 1, 1, 4, 1, 1, 1, 1, 0, 4800, 15710, 1, 0])
        let until = RecurrenceBytes.bytes(RecurringPattern(rule: .monthlyWeekday(every: 1, ordinal: 1, weekday: .monday), duration: .days(2), start: start,
                                                           end: .on(WallTime(year: 2027, month: 2, day: 1))), series: 1, days: [20822, 20850], finishTime: 1020)
        XCTAssertEqual((0..<38).map { Int(until[2 * $0]) | Int(until[2 * $0 + 1]) << 8 },
                       [1, 0, 4800, 15710, 10200, 15738, 9600, 0, 7, 2, 8, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 4, 1, 1, 1, 1, 0, 4800, 15710, 1, 0])
    }

    func testEveryPatternComesBack() throws {
        let rules: [RecurrenceRule] = [
            .daily(every: 1), .daily(every: 99), .workdays(every: 1), .workdays(every: 3), .weekly(every: 12, on: Set(Weekday.allCases)), .weekly(every: 1, on: [.sunday]),
            .weekly(every: 1, on: [.saturday]), .monthlyDay(every: 2, day: 31), .monthlyWeekday(every: 3, ordinal: 5, weekday: .friday), .monthlyWeekday(every: 1, ordinal: 4, weekday: .sunday),
            .yearlyDate(month: 12, day: 31), .yearlyDate(month: 2, day: 29), .yearlyWeekday(ordinal: 2, weekday: .tuesday, month: 6), .yearlyWeekday(ordinal: 5, weekday: .sunday, month: 1),
        ]
        let durations = [hour, .days(2), PlanDuration(minutes: 1440, unit: .days, isElapsed: true), PlanDuration(minutes: 30, unit: .minutes), PlanDuration(minutes: 0, unit: .days)]
        for (index, rule) in rules.enumerated() {
            for end in [RecurrenceEnd.after(occurrences: 5), .on(WallTime(year: 2031, month: 5, day: 6, hour: 17))] {
                let own = RecurringPattern(rule: rule, duration: durations[index % durations.count], start: start, end: end)
                XCTAssertEqual(RecurrenceBytes.read(Bytes(RecurrenceBytes.bytes(own, series: 1, days: Array(20000..<20005), finishTime: 1020))), own, "\(rule)")
            }
        }
    }

    func testPatternsThatAreNotKnownAreNotRead() {
        let bytes = RecurrenceBytes.bytes(RecurringPattern(rule: .weekly(every: 2, on: [.monday]), duration: hour, start: start, end: .after(occurrences: 4)), series: 1, days: [1, 2, 3, 4], finishTime: 1020)
        XCTAssertNotNil(RecurrenceBytes.read(Bytes(bytes)))
        XCTAssertNil(RecurrenceBytes.read(Bytes(bytes + [0, 0])))
        XCTAssertNil(RecurrenceBytes.read(Bytes(Array(bytes.dropLast(2)))))
        XCTAssertNil(RecurrenceBytes.read(.empty))
        // Another kind, no weekday, every nought weeks, never, and no first day.
        for (offset, value) in [(20, 2), (30, 0), (48, 0), (18, 0), (6, 0)] {
            var other = bytes
            other.put(.le16(value), at: offset)
            XCTAssertNil(RecurrenceBytes.read(Bytes(other)), "\(offset)")
        }
    }

    // MARK: In a new file

    func testASeriesAndItsOccurrencesShareANumber() throws {
        let project = plan([("Standup", .workdays(every: 1), .after(occurrences: 2)), ("Review", .monthlyDay(every: 1, day: 15), .on(WallTime(year: 2027, month: 2, day: 20, hour: 17)))])
        let data = try MPPWriter.data(project, template: RoundTripTests.blank)
        XCTAssertEqual(project.tasks.map(\.name), ["Set up", "Standup", "Standup 1", "Standup 2", "Review", "Review 1", "Review 2"])
        XCTAssertEqual(try series(data), [2: 1, 3: 1, 4: 1, 5: 2, 6: 2, 7: 2])
        XCTAssertEqual(try flagged(data, TaskField.recurring), [2, 3, 4, 5, 6, 7])
        for field in TaskField.isSeries { XCTAssertEqual(try flagged(data, field), [2, 5]) }
        XCTAssertNil(try pattern(data, 3))
        let back = try MPPReader.read(data).project
        XCTAssertEqual(back.tasks.map(\.recurrence), project.tasks.map(\.recurrence))
        XCTAssertEqual(back.tasks.map(\.isRecurring), project.tasks.map(\.isRecurring))
        XCTAssertEqual(back.tasks[4].recurrence?.rule, .monthlyDay(every: 1, day: 15))
    }

    /// Project XML only says that a task is recurring.
    func testWithoutAPatternATaskIsOnlyMarked() throws {
        var project = plan([("Standup", .daily(every: 1), .after(occurrences: 2))])
        project.tasks[1].recurrence = nil
        let data = try MPPWriter.data(project, template: RoundTripTests.blank)
        XCTAssertEqual(try flagged(data, TaskField.recurring), [2, 3, 4])
        XCTAssertEqual(try series(data), [:])
        for field in TaskField.isSeries { XCTAssertEqual(try flagged(data, field), []) }
        XCTAssertEqual(try MPPReader.read(data).project.tasks.map(\.isRecurring), [false, true, true, true])
    }

    // MARK: Saving over a file

    /// A file whose series has another number, and leftovers in the places that mean nothing.
    private func file(_ project: Project, number: Int = 7) throws -> (file: MadeUpFile, pattern: [UInt8]) {
        var file = try MadeUpFile(project)
        var bytes = try XCTUnwrap(pattern(file.data, 2))
        bytes.put(.le16(number), at: 0)
        for offset in [2, 66, 74] { bytes.put([0xAB, 0xCD], at: offset) }
        try file.setOwn(.tasks, 2, TaskField.recurrence, bytes)
        for uid in [2, 3, 4] { try file.setOwn(.tasks, uid, TaskField.series, .le16(number)) }
        return (file, bytes)
    }

    func testASeriesStaysAsItIsInTheFile() throws {
        let project = plan([("Standup", .daily(every: 1), .after(occurrences: 2))]), (file, bytes) = try file(project)
        var changed = try MPPReader.read(file.data).project
        XCTAssertEqual(changed.tasks[1].recurrence, project.tasks[1].recurrence)
        changed.tasks[1].name = "Morning"
        changed.tasks[2].percentComplete = 50
        let data = try MPPWriter.data(changed, over: file.data, template: RoundTripTests.blank)
        XCTAssertEqual(try pattern(data, 2), bytes)
        XCTAssertEqual(try series(data), [2: 7, 3: 7, 4: 7])
        XCTAssertEqual(try MPPReader.read(data).project.tasks[1].name, "Morning")
    }

    func testAnotherRuleKeepsTheSeriesNumber() throws {
        let (file, bytes) = try file(plan([("Standup", .daily(every: 1), .after(occurrences: 2))]))
        var changed = try MPPReader.read(file.data).project
        changed.tasks[1].recurrence?.rule = .workdays(every: 2)
        // One more occurrence, and another series.
        var third = changed.tasks[3]
        third.uid = 9
        third.name = "Standup 3"
        changed.tasks.append(third)
        changed.insertRecurringTask(name: "Review", duration: hour, rule: .weekly(every: 1, on: [.friday]), from: start, end: .after(occurrences: 1))
        let data = try MPPWriter.data(changed, over: file.data, template: RoundTripTests.blank), now = try XCTUnwrap(pattern(data, 2))
        XCTAssertNotEqual(now, bytes)
        XCTAssertEqual(Array(now.prefix(2)), [7, 0])
        XCTAssertEqual(try series(data), [2: 7, 3: 7, 4: 7, 9: 7, 10: 8, 11: 8])
        XCTAssertEqual(try MPPReader.read(data).project.tasks.map(\.recurrence?.rule), [nil, .workdays(every: 2), nil, nil, nil, .weekly(every: 1, on: [.friday]), nil])
    }

    /// What isn't known stays, unless the plan says something of its own.
    func testAnUnknownPatternStays() throws {
        var (file, bytes) = try file(plan([("Standup", .daily(every: 1), .after(occurrences: 2))]))
        bytes.put(.le16(32), at: 20)
        try file.setOwn(.tasks, 2, TaskField.recurrence, bytes)
        var changed = try MPPReader.read(file.data).project
        XCTAssertTrue(changed.tasks[1].isRecurring)
        XCTAssertNil(changed.tasks[1].recurrence)
        changed.tasks[1].notes = "Every morning"
        var data = try MPPWriter.data(changed, over: file.data, template: RoundTripTests.blank)
        XCTAssertEqual(try pattern(data, 2), bytes)
        XCTAssertEqual(try flagged(data, TaskField.isSeries[0]), [2])
        changed.tasks[1].recurrence = RecurringPattern(rule: .weekly(every: 1, on: [.monday]), duration: hour, start: start, end: .after(occurrences: 2))
        data = try MPPWriter.data(changed, over: file.data, template: RoundTripTests.blank)
        XCTAssertEqual(try MPPReader.read(data).project.tasks[1].recurrence, changed.tasks[1].recurrence)
        // No longer a series at all.
        for index in 1...3 { changed.tasks[index].isRecurring = false }
        changed.tasks[1].recurrence = nil
        data = try MPPWriter.data(changed, over: file.data, template: RoundTripTests.blank)
        XCTAssertNil(try pattern(data, 2))
        XCTAssertEqual(try series(data), [:])
        XCTAssertEqual(try flagged(data, TaskField.isSeries[1]), [])
    }
}
