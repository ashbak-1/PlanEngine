// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Phase 6 (recurring tasks, SPEC 7.6) and phase 7 (formulas, SPEC 5.12).
final class PhaseSixSevenTests: XCTestCase {
    func testRecurrenceDates() {
        let first = at(2, 8).dayIndex
        func dates(_ rule: RecurrenceRule, _ end: RecurrenceEnd) -> [Int] {
            rule.days(from: first, end: end).map { WallTime(day: $0).ymd.month * 100 + WallTime(day: $0).ymd.day }
        }
        XCTAssertEqual(dates(.weekly(every: 1, on: [.monday, .wednesday]), .after(occurrences: 6)),
                       [302, 304, 309, 311, 316, 318])
        XCTAssertEqual(dates(.weekly(every: 1, on: [.friday]), .on(at(3, 0, month: 4))), [306, 313, 320, 327, 403])
        XCTAssertEqual(dates(.daily(every: 2), .after(occurrences: 5)), [302, 304, 306, 308, 310])
        XCTAssertEqual(dates(.monthlyDay(every: 1, day: 15), .after(occurrences: 4)), [315, 415, 515, 615])
        XCTAssertEqual(dates(.monthlyWeekday(every: 1, ordinal: 1, weekday: .monday), .after(occurrences: 3)),
                       [302, 406, 504])
    }

    /// The dates Project gave series made in its Recurring Task Information dialog, starting on Monday 4 January 2027.
    func testRecurrenceDatesAreAsInProject() {
        let calendar = ClockFactory(project: plan { _ in }).calendar(nil)
        func dates(_ rule: RecurrenceRule, _ end: RecurrenceEnd = .after(occurrences: 3), from day: Int = 4) -> [Int] {
            RecurringPattern(rule: rule, duration: .days(1), start: WallTime(year: 2027, month: 1, day: day, hour: 8), end: end).days(on: calendar).map {
                let (year, month, day) = WallTime(day: $0).ymd
                return (year - 2000) * 10_000 + month * 100 + day
            }
        }
        XCTAssertEqual(dates(.daily(every: 2)), [270104, 270106, 270108])
        XCTAssertEqual(dates(.workdays(every: 1), .after(occurrences: 6)), [270104, 270105, 270106, 270107, 270108, 270111])
        XCTAssertEqual(dates(.workdays(every: 3)), [270104, 270107, 270112])
        XCTAssertEqual(dates(.weekly(every: 2, on: [.tuesday, .thursday]), .after(occurrences: 4)), [270105, 270107, 270119, 270121])
        XCTAssertEqual(dates(.weekly(every: 1, on: [.saturday, .sunday]), .after(occurrences: 4)), [270109, 270110, 270116, 270117])
        XCTAssertEqual(dates(.weekly(every: 1, on: [.monday]), .on(WallTime(year: 2027, month: 2, day: 1))), [270104, 270111, 270118, 270125, 270201])
        XCTAssertEqual(dates(.weekly(every: 1, on: [.monday]), from: 19), [270125, 270201, 270208])
        XCTAssertEqual(dates(.monthlyDay(every: 1, day: 15)), [270115, 270215, 270315])
        XCTAssertEqual(dates(.monthlyDay(every: 2, day: 31)), [270131, 270331, 270531])
        XCTAssertEqual(dates(.monthlyWeekday(every: 1, ordinal: 1, weekday: .monday)), [270104, 270201, 270301])
        XCTAssertEqual(dates(.monthlyWeekday(every: 3, ordinal: 5, weekday: .friday)), [270129, 270430, 270730])
        XCTAssertEqual(dates(.yearlyDate(month: 3, day: 10), .after(occurrences: 2)), [270310, 280310])
        XCTAssertEqual(dates(.yearlyWeekday(ordinal: 2, weekday: .tuesday, month: 6), .after(occurrences: 2)), [270608, 280613])
        // Not from Project: a day most years don't have, a number of years only yearly tasks need, and no day at all.
        XCTAssertEqual(dates(.yearlyDate(month: 2, day: 29)), [270228, 280229, 290228])
        XCTAssertEqual(dates(.yearlyDate(month: 1, day: 4), .after(occurrences: 99)).last, 125 * 10_000 + 104)
        XCTAssertEqual(dates(.weekly(every: 1, on: [])), [])
    }

    func testRecurringTaskOccurrences() {
        var p = plan { p in p.add("Setup", 2) }
        let uid = p.insertRecurringTask(name: "Standup", duration: PlanDuration(minutes: 60, unit: .hours),
                                        rule: .weekly(every: 1, on: [.monday, .wednesday]), from: at(2, 8),
                                        end: .after(occurrences: 6))
        XCTAssertNotNil(uid)
        let summary = p.t(uid!)
        XCTAssertTrue(summary.isRecurring)
        XCTAssertTrue(summary.isSummary)
        let occurrences = p.tasks.filter { $0.name.hasPrefix("Standup ") }
        XCTAssertEqual(occurrences.map(\.name), (1...6).map { "Standup \($0)" })
        XCTAssertEqual(occurrences.last?.start, at(18, 8))
        XCTAssertEqual(summary.finish, at(18, 9))
        XCTAssertTrue(occurrences.allSatisfy { $0.isRecurring && $0.recurrence == nil })
        XCTAssertEqual(summary.recurrence, RecurringPattern(rule: .weekly(every: 1, on: [.monday, .wednesday]), duration: PlanDuration(minutes: 60, unit: .hours),
                                                            start: at(2, 8), end: .after(occurrences: 6)))
        // An occurrence on a Sunday is scheduled on Monday, and still not to start before Sunday.
        _ = p.insertRecurringTask(name: "Review", duration: PlanDuration(minutes: 240, unit: .hours),
                                  rule: .monthlyDay(every: 1, day: 15), from: at(2, 8), end: .after(occurrences: 1))
        let review = p.tasks.first { $0.name == "Review 1" }
        XCTAssertEqual(review?.start, at(16, 8))
        XCTAssertEqual(review?.constraint, Constraint(.startNoEarlierThan, date: at(15, 8)))
    }

    func testFormulas() throws {
        var alpha = 0
        let p = plan { p in
            alpha = p.add("Alpha", 3)
            p.edit(alpha) { $0.fixedCost = 300; $0.priority = 800 }
        }
        let calendar = ClockFactory(project: p).calendar(nil)
        let task = p.t(alpha)
        func eval(_ f: String) throws -> Formula.Value { try Formula.evaluate(f, task: task, in: p, calendar: calendar) }
        XCTAssertEqual(try eval("[Duration]/480"), .number(3))
        XCTAssertEqual(try eval("[Cost]*1.1").number, 330, accuracy: 1e-9)
        XCTAssertEqual(try eval(#"IIf([% Complete]=100,"Done",IIf([% Complete]>0,"Started","Not started"))"#), .text("Not started"))
        XCTAssertEqual(try eval("[Total Slack]<=0"), .bool(true))
        XCTAssertEqual(try eval("ProjDateAdd([Start],2400)"), .date(at(6, 17)))
        XCTAssertEqual(try eval("ProjDateDiff([Start],[Finish])/480"), .number(3))
        XCTAssertEqual(try eval(#"[Name] & " (" & Format([Duration]/480,"0.0") & "d)""#), .text("Alpha (3.0d)"))
        XCTAssertEqual(try eval(#"DateDiff("d",[Start],[Finish])"#), .number(2))
        XCTAssertEqual(try eval("Switch([Priority]>=700,3,[Priority]>=500,2,True,1)"), .number(3))
        XCTAssertEqual(try eval("UCase(Left([Name],3))"), .text("ALP"))
        XCTAssertEqual(try eval("[MSPJ188744967]/480"), .number(3), "saved formulas name fields by number")
        XCTAssertEqual(try eval("IIf([Duration]>0;[Cost]/([Duration]/480);0)"), .number(100), "; separates arguments too")
    }

    func testFormulaFieldIsCalculatedAndSaved() throws {
        var alpha = 0
        var p = plan { p in alpha = p.add("Alpha", 3) }
        p.customFields = [CustomField(fieldID: 188743767, name: "Number1", alias: "Days", formula: "[Duration]/480")]
        p.reschedule()
        XCTAssertEqual(p.t(alpha).customValues[188743767]?.value, "3")
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.contains("<FieldID>188743767</FieldID>"))
        let back = try MSPDIReader.read(Data(xml.utf8)).project
        XCTAssertEqual(back.t(alpha).customValues[188743767]?.value, "3")
    }
}

/// Phase 8: inserted projects (SPEC 7.7).
final class PhaseEightTests: XCTestCase {
    func testInsertProjectMergesPeopleByName() {
        var p = plan { p in p.add("Kickoff", 1) }
        var other = Project(name: "Sub", startDate: at(2, 8))
        let design = other.add("Design", 3)
        other.add("Build", 4, after: [design])
        let pat = other.addResource(name: "Pat")
        other.assign(resource: pat, to: design)
        other.reschedule()
        let mine = p.addResource(name: "Pat")
        p.assign(resource: mine, to: p.tasks[0].uid)
        let summary = p.insertProject(other)
        XCTAssertEqual(p.t(summary).name, "Sub")
        XCTAssertTrue(p.t(summary).isSummary)
        XCTAssertEqual(p.resources.count, 1, "one Pat")
        XCTAssertEqual(p.assignments.count, 2)
        let build = p.tasks.first { $0.name == "Build" }!
        XCTAssertEqual(build.outlineLevel, 2)
        XCTAssertEqual(build.start, at(5, 8), "its link came along")
        XCTAssertEqual(p.resources[0].peakUnits, 2, accuracy: 1e-9)
    }
}
