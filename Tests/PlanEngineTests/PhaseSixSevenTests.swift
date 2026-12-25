// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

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
        // An occurrence on a Sunday moves to Monday.
        _ = p.insertRecurringTask(name: "Review", duration: PlanDuration(minutes: 240, unit: .hours),
                                  rule: .monthlyDay(every: 1, day: 15), from: at(2, 8), end: .after(occurrences: 1))
        XCTAssertEqual(p.tasks.first { $0.name == "Review 1" }?.start, at(16, 8))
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
