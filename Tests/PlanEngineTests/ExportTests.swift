// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

final class CSVExportTests: XCTestCase {
    func testRowsQuotingAndLinks() {
        var a = 0, b = 0
        var p = plan { p in
            a = p.add("Plan, then build", 2)
            b = p.add("Check \"it\"", 1, after: [a], lag: .days(2))
        }
        let r = p.addResource(name: "Smith, J")
        p.assign(resource: r, to: a, units: 0.5)
        let lines = CSVExport.text(p).components(separatedBy: "\r\n")
        XCTAssertEqual(lines[0], "ID,Outline,Name,Duration,Start,Finish,% Complete,Predecessors,Resources,Cost,Baseline Start,Baseline Finish,Total Slack (days),Critical")
        XCTAssertEqual(lines[1], "1,1,\"Plan, then build\",2 days,2026-03-02 08:00,2026-03-03 17:00,0%,,\"Smith, J[50%]\",0.00,,,0,Yes")
        XCTAssertTrue(lines[2].hasPrefix("2,2,\"Check \"\"it\"\"\",1 day,"))
        XCTAssertTrue(lines[2].contains(",1FS+2d,"))
        XCTAssertEqual(lines.last, "")
        XCTAssertEqual(Array(CSVExport.data(p).prefix(3)), [0xEF, 0xBB, 0xBF])
        _ = b
    }

    func testLinkText() {
        let sizes = UnitSizes()
        XCTAssertEqual(CSVExport.linkText(row: 3, link: Dependency(predecessorUID: 1), sizes: sizes), "3")
        XCTAssertEqual(CSVExport.linkText(row: 4, link: Dependency(predecessorUID: 1, type: .startToStart), sizes: sizes), "4SS")
        XCTAssertEqual(CSVExport.linkText(row: 6, link: Dependency(predecessorUID: 1, type: .finishToFinish, lag: .days(-1)), sizes: sizes), "6FF-1d")
    }
}
