// PlanKit: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanKit

/// Rules Microsoft Project showed in conformance run 2 (docs/CONFORMANCE.md, 3.7).
final class RunTwoTests: XCTestCase {
    func testProgressOnAnInactiveTaskIsRefused() {
        var a = 0
        var p = plan { p in a = p.add("A", 3) }
        p.edit(a) { $0.isActive = false }
        XCTAssertFalse(p.setPercentComplete(a, 50), "Project: \"The argument value is not valid\" (K-005, K-011, K-013)")
        XCTAssertEqual(p.t(a).percentComplete, 0)
        XCTAssertNil(p.t(a).actualStart)
        p.edit(a) { $0.isActive = true }
        XCTAssertTrue(p.setPercentComplete(a, 50))
        XCTAssertEqual(p.t(a).percentComplete, 50)
    }

    func testProgressOnASummaryIsRefused() {
        var phase = 0
        var p = plan { p in
            phase = p.add("Phase", 1)
            p.add("Step", 2, level: 2)
        }
        XCTAssertFalse(p.setPercentComplete(phase, 50))
    }

    func testInactiveRoundTrips() throws {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 3)
            b = p.add("B", 2)
        }
        p.edit(a) { $0.isActive = false }
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.contains("<Active>0</Active>"))
        XCTAssertEqual(xml.components(separatedBy: "<Active>").count - 1, 1, "only the inactive task says so")
        let name = try XCTUnwrap(xml.range(of: "<Name>A</Name>")), active = try XCTUnwrap(xml.range(of: "<Active>0</Active>"))
        XCTAssertLessThan(name.lowerBound, active.lowerBound, "Project writes Name, then Active")
        let back = try MSPDIReader.read(Data(xml.utf8)).project
        XCTAssertFalse(back.t(a).isActive)
        XCTAssertTrue(back.t(b).isActive)
    }

    func testPercentLagIsStoredAsThePercentage() {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("A", 3)
            b = p.add("B", 4, after: [a])
        }
        p.setPercentLag(from: a, to: b, percent: 50)
        XCTAssertEqual(p.t(b).predecessors.first?.percentLag, PercentLag(linkLag: 50, format: 19),
                       "Project wrote LinkLag 50, LagFormat 19 for FS+50% (K-009, K-016)")
        p.setPercentLag(from: a, to: b, percent: -25)
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.contains("<LinkLag>-25</LinkLag>"))
        XCTAssertTrue(xml.contains("<LagFormat>19</LagFormat>"))
    }

    /// Found by run 2: the reader never read FinishDate, so every plan scheduled from
    /// its finish was scheduled back from its start date (S-002: 2 March, not 24 April).
    func testPlanScheduledFromItsFinishKeepsTheFinishDate() throws {
        var a = 0
        var p = plan { p in a = p.add("A", 3) }
        p.scheduleFromStart = false
        p.finishDate = at(24, 17, month: 4)
        p.reschedule()
        let back = try MSPDIReader.read(Data(MSPDIWriter.xml(p).utf8))
        var q = back.project
        XCTAssertFalse(q.scheduleFromStart)
        XCTAssertEqual(q.finishDate, at(24, 17, month: 4))
        q.reschedule()
        XCTAssertEqual(q.finishDate, at(24, 17, month: 4), "the finish stays as entered")
        XCTAssertEqual(q.t(a).finish, at(24, 17, month: 4), "the only task ends at the plan's finish")
        XCTAssertEqual(q.startDate, at(22, 8, month: 4), "and the start is calculated back from it")
    }
}
