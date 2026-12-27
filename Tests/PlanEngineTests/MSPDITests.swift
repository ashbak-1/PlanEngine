// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

final class MSPDIReaderTests: XCTestCase {
    func read(_ xml: String) throws -> MSPDIReader.Result {
        try MSPDIReader.read(Data(xml.utf8))
    }

    func testReadsTheFixture() throws {
        let result = try read(fixtureXML)
        let p = result.project
        XCTAssertEqual(p.name, "Fixture.xml")
        XCTAssertEqual(p.title, "Office move")
        XCTAssertEqual(p.startDate, at(2, 8))
        XCTAssertEqual(p.passThrough.map(\.node.name), ["Company", "ExtendedAttributes"])

        XCTAssertEqual(p.calendars.count, 2)
        let standard = p.calendar(uid: 1)!
        XCTAssertEqual(standard.week[.monday], .standard)
        XCTAssertEqual(standard.week[.sunday], .nonWorking)
        XCTAssertEqual(standard.exceptions.count, 2)
        XCTAssertEqual(standard.exceptions[0].name, "Labour Day")
        XCTAssertEqual(standard.exceptions[0].recurrence, .everyDay)
        XCTAssertEqual(standard.exceptions[1].recurrence, .yearlyOnDay(month: 12, day: 25))
        XCTAssertEqual(p.calendar(uid: 2)?.baseCalendarUID, 1)
        XCTAssertEqual(p.calendar(uid: 2)?.week[.friday], .nonWorking)

        XCTAssertEqual(p.tasks.map(\.uid), [1, 2, 3, 5, 6], "the project summary and the blank row are left out")
        XCTAssertEqual(p.tasks.map(\.outlineLevel), [1, 2, 2, 1, 1])
        XCTAssertTrue(p.t(1).isSummary)

        let survey = p.t(2)
        XCTAssertEqual(survey.name, "Survey & measure")
        XCTAssertEqual(survey.duration, PlanDuration(minutes: 960, unit: .days))
        XCTAssertEqual(survey.percentComplete, 50)
        XCTAssertEqual(survey.actualStart, at(2, 8))
        XCTAssertNil(survey.calendarUID)
        XCTAssertEqual(survey.notes, "Bring the laser measure.")
        XCTAssertEqual(survey.baselines[0]?.finish, at(3, 17))
        XCTAssertEqual(survey.baselines[0]?.work, 960)
        XCTAssertEqual(survey.baselines[0]?.cost, 1200)
        XCTAssertTrue(survey.isActive)
        XCTAssertEqual(survey.passThrough.map(\.node.name), [], "Cost is dropped; custom field values are read (SPEC 5.12)")
        XCTAssertFalse(survey.customValues.isEmpty, "the custom field value is kept")

        let floor = p.t(3)
        XCTAssertTrue(floor.duration.isEstimated)
        XCTAssertEqual(floor.duration.minutes, 1440)
        XCTAssertEqual(floor.predecessors.count, 1)
        XCTAssertEqual(floor.predecessors[0].lag, PlanDuration(minutes: 480, unit: .days))
        XCTAssertEqual(floor.predecessors[0].passThrough.map(\.node.name), ["CrossProject"])

        let signOff = p.t(5)
        XCTAssertTrue(signOff.isMilestone)
        XCTAssertEqual(signOff.constraint, Constraint(.startNoEarlierThan, date: at(12, 8)))
        XCTAssertEqual(signOff.deadline, at(13, 17))
        XCTAssertEqual(signOff.predecessors.map(\.predecessorUID), [1], "the link to a missing task is left out")

        let move = p.t(6)
        XCTAssertEqual(move.predecessors[0].type, .startToStart)
        XCTAssertEqual(move.predecessors[0].percentLag, PercentLag(linkLag: 500, format: 19))

        XCTAssertEqual(p.resources.map(\.name), ["Pat", "Boxes", "Travel"])
        XCTAssertEqual(p.resources.map(\.type), [.work, .material, .cost])
        XCTAssertEqual(p.resources[0].calendarUID, 2)
        XCTAssertEqual(p.resources[0].email, "pat@example.com")
        XCTAssertEqual(p.resources[1].materialLabel, "box")
        XCTAssertTrue(p.resources[0].passThrough.isEmpty, "calculated Work is dropped")

        XCTAssertEqual(p.assignments.count, 1)
        XCTAssertEqual(p.assignments[0].units, 0.5)
        XCTAssertEqual(p.assignments[0].work, 480)

        let warnings = result.warnings.map(\.message).joined(separator: "\n")
        XCTAssertTrue(warnings.contains("blank row"), warnings)
        XCTAssertTrue(warnings.contains("missing task"), warnings)
        XCTAssertTrue(warnings.contains("Assignments"), warnings)
    }

    func testSchedulesTheFixture() throws {
        var p = try read(fixtureXML).project
        p.reschedule()
        XCTAssertEqual(p.t(2).start, at(2, 8))
        XCTAssertEqual(p.t(2).finish, at(3, 17))
        XCTAssertEqual(p.t(3).start, at(5, 8), "one day of lag after Tuesday")
        XCTAssertEqual(p.t(3).finish, at(10, 17), "Labour Day on Monday is skipped")
        XCTAssertEqual(p.t(1).start, at(2, 8))
        XCTAssertEqual(p.t(1).finish, at(10, 17))
        XCTAssertEqual(p.t(5).start, at(12, 8), "Start No Earlier Than wins over the link")
        XCTAssertEqual(p.t(6).start, at(12, 8))
        XCTAssertEqual(p.t(6).finish, at(13, 17))
        XCTAssertEqual(p.finishDate, at(13, 17))
        XCTAssertEqual(p.t(2).work, 480)
        XCTAssertEqual(p.t(1).actualStart, at(2, 8))
    }

    func testErrors() {
        XCTAssertThrowsError(try read("this is not XML")) { error in
            guard let failure = error as? MSPDIError, case .notWellFormed = failure else {
                return XCTFail("\(error)")
            }
        }
        XCTAssertThrowsError(try read("<Workbook/>")) { error in
            XCTAssertEqual(error as? MSPDIError, .notAProjectFile)
        }
    }

    func testMinimalFileGetsACalendarAndAStartDate() throws {
        let result = try read("""
        <Project><Tasks><Task><UID>1</UID><Name>Only</Name><Start>2026-03-04T08:00:00</Start>\
        <Duration>PT8H0M0S</Duration></Task></Tasks></Project>
        """)
        XCTAssertEqual(result.project.startDate, at(4, 8))
        XCTAssertEqual(result.project.calendars.count, 1)
        XCTAssertEqual(result.project.calendars[0].name, "Standard")
        XCTAssertFalse(result.warnings.isEmpty)
    }

    func testDuplicateUIDsAreLeftOut() throws {
        let result = try read("""
        <Project><StartDate>2026-03-02T08:00:00</StartDate><Tasks>\
        <Task><UID>1</UID><ID>1</ID><Name>First</Name></Task>\
        <Task><UID>1</UID><ID>2</ID><Name>Copy</Name></Task>\
        </Tasks></Project>
        """)
        XCTAssertEqual(result.project.tasks.map(\.name), ["First"])
        XCTAssertTrue(result.warnings.contains { $0.message.contains("same UID") })
    }

    func testOutlineLevelsAreRepaired() throws {
        let result = try read("""
        <Project><StartDate>2026-03-02T08:00:00</StartDate><Tasks>\
        <Task><UID>1</UID><ID>1</ID><OutlineLevel>1</OutlineLevel></Task>\
        <Task><UID>2</UID><ID>2</ID><OutlineLevel>3</OutlineLevel></Task>\
        </Tasks></Project>
        """)
        XCTAssertEqual(result.project.tasks.map(\.outlineLevel), [1, 2])
    }
}

final class MSPDIWriterTests: XCTestCase {
    func testRoundTrip() throws {
        var first = try MSPDIReader.read(Data(fixtureXML.utf8)).project
        first.reschedule()
        let xml = MSPDIWriter.xml(first)
        var second = try MSPDIReader.read(Data(xml.utf8)).project
        second.reschedule()

        XCTAssertEqual(second.name, first.name)
        XCTAssertEqual(second.passThrough, first.passThrough)
        XCTAssertEqual(second.calendars, first.calendars)
        XCTAssertEqual(second.resources, first.resources)
        XCTAssertEqual(second.assignments, first.assignments)
        XCTAssertEqual(second.tasks.count, first.tasks.count)
        for (a, b) in zip(first.tasks, second.tasks) {
            XCTAssertEqual(b.predecessors, a.predecessors, a.name)
            XCTAssertEqual(b.baselines, a.baselines, a.name)
            XCTAssertEqual(b.passThrough, a.passThrough, a.name)
            XCTAssertEqual(b.duration, a.duration, a.name)
            XCTAssertEqual(b.start, a.start, a.name)
            XCTAssertEqual(b.finish, a.finish, a.name)
            XCTAssertEqual(b, a, a.name)
        }
        XCTAssertEqual(second, first)
    }

    func testOutputShape() throws {
        var p = try MSPDIReader.read(Data(fixtureXML.utf8)).project
        p.reschedule()
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Project xmlns=\"http://schemas.microsoft.com/project\">"))
        XCTAssertTrue(xml.contains("<Name>Survey &amp; measure</Name>"))
        XCTAssertTrue(xml.contains("<LinkLag>500</LinkLag>"), "the percentage lag is written back unchanged")
        XCTAssertEqual(xml.components(separatedBy: "<ResourceUID>-65535</ResourceUID>").count - 1, p.tasks.filter { task in !task.isSummary && !p.assignments.contains { $0.taskUID == task.uid } }.count)

        // Inside the Survey task, elements follow the schema's order and kept elements sit where they were.
        let tasksStart = xml.range(of: "<Tasks>")!.upperBound
        let start = xml[tasksStart...].range(of: "<UID>2</UID>")!.lowerBound
        let end = xml[start...].range(of: "</Task>")!.lowerBound
        let survey = String(xml[start..<end])
        func position(_ text: String) -> Int {
            guard let range = survey.range(of: text) else { return -1 }
            return survey.distance(from: survey.startIndex, to: range.lowerBound)
        }
        XCTAssertLessThan(position("<Name>"), position("<Type>"))
        XCTAssertEqual(position("<Active>"), -1, "Active is written only for an inactive task (SPEC 4.4)")
        XCTAssertLessThan(position("<Notes>"), position("<ExtendedAttribute>"))
        XCTAssertLessThan(position("<ExtendedAttribute>"), position("<Baseline>"))
        XCTAssertEqual(position("<WBS>"), -1)
        XCTAssertGreaterThan(position("<ActualStart>"), 0)
        XCTAssertTrue(survey.contains("<Cost>0</Cost>"), "cost is recalculated; the fixture has no rates")
    }

    func testEscapingAndANewPlan() throws {
        var p = Project.blank(today: at(4, 10), name: "Fit-out <stage 2> & \"more\"")
        let a = p.addTask(name: "Paint & <prime>")
        p.addTask(name: "Floors", after: a)
        p.calendars[0].exceptions = [CalendarException(name: "RDO", firstDay: at(13, 0).dayIndex, lastDay: at(30, 0, month: 6).dayIndex,
                                                       recurrence: .weekly(every: 2, days: [.friday]))]
        p.reschedule()
        let back = try MSPDIReader.read(MSPDIWriter.data(p)).project
        XCTAssertEqual(back.name, p.name)
        XCTAssertEqual(back.tasks.map(\.name), ["Paint & <prime>", "Floors"])
        XCTAssertEqual(back.calendars[0].exceptions, p.calendars[0].exceptions)
    }
}
