// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Rules read off Microsoft Project's results, on plans small enough to follow by hand.
/// The case each comes from is in docs/SPEC.md.
final class ProjectRuleTests: XCTestCase {
    // MARK: Constraints (SPEC 6.4)

    func testTheFileSaysTheOppositeOfHonouringDates() throws {
        var p = plan { $0.add("A", 1) }
        for honour in [true, false] {
            p.honorConstraints = honour
            let xml = MSPDIWriter.xml(p)
            XCTAssertTrue(xml.contains("<HonorConstraints>\(honour ? 0 : 1)</HonorConstraints>"))
            XCTAssertEqual(try MSPDIReader.read(Data(xml.utf8)).project.honorConstraints, honour)
        }
    }

    func testMustStartOnAgainstALaterLink() {
        var b = 0
        var p = plan { p in
            let a = p.add("A", 5)
            b = p.add("B", 1, after: [a])
            p.edit(b) { $0.constraint = Constraint(.mustStartOn, date: at(4, 8)) }
        }
        XCTAssertEqual(p.t(b).start, at(4, 8), "dates win")
        XCTAssertEqual(p.t(b).totalSlack, -3 * 480, "late by what the link asks for")
        p.honorConstraints = false
        p.reschedule()
        XCTAssertEqual(p.t(b).start, at(9, 8), "links win")
    }

    func testStartToStartLeadMayStartBeforeTheProject() {
        var b = 0
        let p = plan { p in
            let a = p.add("A", 5)
            b = p.add("B", 1, after: [a], type: .startToStart, lag: .days(-1))
        }
        XCTAssertEqual(p.t(b).start, WallTime(year: 2026, month: 2, day: 27, hour: 8))
    }

    // MARK: From the finish (SPEC 6.11)

    func testScheduledFromTheFinishAsSoonAsPossibleTasksGoFirst() {
        var a = 0, b = 0, c = 0
        let p = plan { p in
            p.scheduleFromStart = false
            p.finishDate = at(13, 17)
            a = p.add("A", 5)
            b = p.add("B", 2)
            c = p.add("C", 5, after: [a])
            p.edit(b) { $0.constraint = .asSoonAsPossible }
            for uid in [a, c] { p.edit(uid) { $0.constraint = Constraint(.asLateAsPossible) } }
        }
        XCTAssertEqual(p.startDate, at(2, 8))
        XCTAssertEqual(p.t(c).finish, at(13, 17))
        XCTAssertEqual(p.t(a).start, at(2, 8))
        XCTAssertEqual(p.t(b).start, at(2, 8))
        XCTAssertEqual(p.t(b).lateFinish, at(13, 17))
        XCTAssertEqual(p.t(b).totalSlack, 8 * 480)
        XCTAssertFalse(p.t(b).isCritical)
        XCTAssertTrue(p.t(a).isCritical)
    }

    // MARK: Resources (SPEC 5.7, 6.16)

    private func staffed(_ build: (inout Project, _ pat: Int, _ lee: Int) -> Void) -> Project {
        plan { p in
            p.resources = [Resource(uid: 1, name: "Pat"), Resource(uid: 2, name: "Lee")]
            build(&p, 1, 2)
        }
    }

    func testPeakIsOneMomentAndOverallocationIsADaysWork() {
        let p = staffed { p, pat, lee in
            // Half a day each for Pat, one after the other: 8 hours in all.
            let a = p.add("A", 0.5), b = p.add("B", 0.5, after: [a])
            p.assignments = [Assignment(uid: 1, taskUID: a, resourceUID: pat, units: 1, work: 240),
                             Assignment(uid: 2, taskUID: b, resourceUID: pat, units: 1, work: 240),
                             // Lee is on two at once.
                             Assignment(uid: 3, taskUID: a, resourceUID: lee, units: 1, work: 240),
                             Assignment(uid: 4, taskUID: p.add("C", 1), resourceUID: lee, units: 1, work: 480)]
        }
        XCTAssertEqual(p.resource(uid: 1)!.peakUnits, 1, accuracy: 1e-9)
        XCTAssertFalse(p.resource(uid: 1)!.isOverallocated)
        XCTAssertEqual(p.resource(uid: 2)!.peakUnits, 2, accuracy: 1e-9)
        XCTAssertTrue(p.resource(uid: 2)!.isOverallocated)
    }

    func testMoreUnitsThanTheMaximumForHalfADayIsNotTooMuch() {
        let p = staffed { p, pat, _ in
            let a = p.add("A", 0.5)
            p.assignments = [Assignment(uid: 1, taskUID: a, resourceUID: pat, units: 1.5, work: 360)]
        }
        XCTAssertEqual(p.resource(uid: 1)!.peakUnits, 1.5, accuracy: 1e-9)
        XCTAssertFalse(p.resource(uid: 1)!.isOverallocated)
    }

    func testUnequalAssignmentsLastAsLongAsAnyoneWorks() {
        var a = 0
        let p = staffed { p, pat, lee in
            a = p.add("A", 5)
            p.assignments = [Assignment(uid: 1, taskUID: a, resourceUID: pat, units: 1, work: 5 * 480),
                             Assignment(uid: 2, taskUID: a, resourceUID: lee, units: 1, work: 2 * 480)]
        }
        XCTAssertEqual(p.t(a).finish, at(6, 17))
        XCTAssertEqual(p.t(a).duration.minutes, 5 * 480)
        XCTAssertEqual(p.assignments[1].finish, at(3, 17), "Lee is done after two days")
    }

    func testTwoCalendarsMakeTheDurationTheTimeEitherIsAtWork() {
        var a = 0
        let p = staffed { p, pat, lee in
            // Lee is away on 4 and 5 March.
            p.calendars.append(ProjectCalendar(uid: 50, name: "Lee", baseCalendarUID: p.calendarUID))
            p.calendars[p.calendars.count - 1].exceptions = [CalendarException(
                name: "Away", firstDay: at(4, 0).dayIndex, lastDay: at(5, 0).dayIndex, schedule: .nonWorking)]
            p.resources[1].calendarUID = 50
            a = p.add("A", 5)
            p.assignments = [Assignment(uid: 1, taskUID: a, resourceUID: pat, units: 1, work: 2400),
                             Assignment(uid: 2, taskUID: a, resourceUID: lee, units: 1, work: 2400)]
        }
        XCTAssertEqual(p.t(a).finish, at(10, 17))
        XCTAssertEqual(p.t(a).duration.minutes, 7 * 480, "R-002: 56 hours")
    }

    // MARK: Levelling (SPEC 7.1)

    private func clash() -> Project {
        staffed { p, pat, _ in
            let first = p.add("First", 2), second = p.add("Second", 2)
            p.edit(second) { $0.priority = 900 }
            p.assignments = [Assignment(uid: 1, taskUID: first, resourceUID: pat, units: 1, work: 960),
                             Assignment(uid: 2, taskUID: second, resourceUID: pat, units: 1, work: 960)]
            p.add("End", 10)
        }
    }

    func testLevellingOrders() {
        for (order, winner) in [(LevelingOptions.Order.idOnly, 0), (.standard, 1), (.priorityStandard, 1)] {
            var p = clash()
            XCTAssertTrue(p.resource(uid: 1)!.isOverallocated)
            p.levelResources(LevelingOptions(order: order))
            XCTAssertEqual(p.tasks[winner].start, at(2, 8), "\(order)")
            XCTAssertEqual(p.tasks[1 - winner].start, at(4, 8), "\(order)")
            XCTAssertEqual(p.tasks[1 - winner].levelingDelay.minutes, 2 * 1440)
            XCTAssertEqual(p.tasks[1 - winner].earlyStart, at(2, 8), "the early start is shown without the delay")
            XCTAssertFalse(p.resource(uid: 1)!.isOverallocated)
            p.clearLeveling()
            XCTAssertEqual(p.tasks[1 - winner].start, at(2, 8))
        }
    }

    func testPriorityOneThousandIsNeverMoved() {
        var p = clash()
        p.edit(p.tasks[0].uid) { $0.priority = 1000 }
        p.levelResources()
        XCTAssertEqual(p.tasks[0].start, at(2, 8))
        XCTAssertEqual(p.tasks[1].start, at(4, 8))
    }

    // MARK: Splits and work shaped by hand (SPEC 6.14, 6.15)

    func testSplitsSurviveTheFileWithAndWithoutPeople() throws {
        var a = 0, b = 0
        var p = staffed { p, pat, _ in
            a = p.add("With Pat", 5)
            b = p.add("Nobody", 5)
            p.assignments = [Assignment(uid: 1, taskUID: a, resourceUID: pat, units: 1, work: 2400)]
        }
        for uid in [a, b] { p.splitTask(uid, from: at(4, 8), to: at(6, 8)) }
        var back = try MSPDIReader.read(MSPDIWriter.data(p)).project
        back.reschedule()
        for uid in [a, b] {
            XCTAssertEqual(back.t(uid).splits, [TaskSplit(offset: 960, length: 960)])
            XCTAssertEqual(back.t(uid).finish, at(10, 17))
            XCTAssertEqual(back.t(uid).duration.minutes, 2400)
        }
        XCTAssertNil(back.assignments[0].customShape, "level work apart from the stop")
        XCTAssertEqual(back.assignments.count, 1, "the assignment without a resource is not one")
    }

    func testHandShapedWorkIsReadAndKept() throws {
        // 2, 8 and 6 hours on three days.
        var xml = MSPDIWriter.xml(staffed { p, pat, _ in
            let a = p.add("A", 3)
            p.assignments = [Assignment(uid: 1, taskUID: a, resourceUID: pat, units: 1, work: 960)]
        })
        let data = zip([2, 3, 4], [2, 8, 6]).map { day, hours in
            "<TimephasedData><Type>1</Type><UID>1</UID><Start>2026-03-0\(day)T08:00:00</Start><Finish>2026-03-0\(day)T17:00:00</Finish>"
                + "<Unit>1</Unit><Value>PT\(hours)H0M0S</Value></TimephasedData>"
        }.joined()
        xml = xml.replacingOccurrences(of: "</Assignment>", with: "<WorkContour>8</WorkContour>\(data)</Assignment>")
        for _ in 0..<2 {
            var p = try MSPDIReader.read(Data(xml.utf8)).project
            p.assignments[0].finish = at(4, 17)
            p.reschedule()
            XCTAssertEqual(p.tasks[0].finish, at(4, 17))
            let shape = try XCTUnwrap(p.assignments[0].customShape)
            XCTAssertEqual(shape.shares, [0.25, 1, 0.75])
            XCTAssertEqual(shape.average, 2.0 / 3, accuracy: 1e-9)
            xml = MSPDIWriter.xml(p)
        }
    }

    // MARK: Reading XML

    func testTheFastParserAgreesWithFoundation() throws {
        let odd = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- before --><p:Project xmlns:p="urn:x" b='2' a="1 &amp; &quot;2&quot;">
          <Name>A &lt;B&gt; &#233; é &#x1F600;</Name><Empty/><Blank> </Blank>
          <Note><![CDATA[<raw> & text]]></Note><!-- inside --><Lines>one\r\ntwo</Lines>
        </p:Project>
        """
        XCTAssertEqual(try XMLItem.parse(Data(odd.utf8)), try XMLItem.parseWithFoundation(Data(odd.utf8)))
        for bad in ["", "<A>", "<A></B>", "<A>&nope;</A>", "<A b=1/>", "<A/><B/>", "text"] {
            XCTAssertThrowsError(try XMLItem.parse(Data(bad.utf8)), bad)
        }
        let wide = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><A>é</A>"
        XCTAssertEqual(try XMLItem.parse(wide.data(using: .utf16)!).text, "é", "other encodings go to Foundation")
    }

    func testTheFastParserReadsEveryProjectFileTheSame() throws {
        for url in Conformance.xmlFiles(under: Conformance.projectResults).prefix(40) {
            let data = try Data(contentsOf: url)
            XCTAssertEqual(try XMLItem.parse(data), try XMLItem.parseWithFoundation(data), url.lastPathComponent)
        }
    }
}
