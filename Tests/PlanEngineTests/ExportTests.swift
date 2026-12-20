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

final class GanttChartTests: XCTestCase {
    func makePlan() -> (Project, s: Int, a: Int, b: Int, c: Int) {
        var s = 0, a = 0, b = 0, c = 0
        let p = plan { p in
            s = p.add("S", 1)
            a = p.add("A", 2, level: 2)
            b = p.add("B", 1, level: 2, after: [a])
            c = p.add("C", 0, after: [b])
            p.edit(a) { $0.deadline = at(2, 17) }
        }
        return (p, s, a, b, c)
    }

    func testGeometry() {
        let (p, s, a, _, c) = makePlan()
        let chart = GanttChart(project: p)
        XCTAssertEqual(chart.origin, WallTime(year: 2026, month: 2, day: 23))
        XCTAssertEqual(chart.bars.count, 4)
        let barA = chart.bars[1]
        XCTAssertEqual(barA.id, a)
        XCTAssertEqual(barA.start, 7 + 8.0 / 24, accuracy: 0.0001)
        XCTAssertEqual(barA.end, 8 + 17.0 / 24, accuracy: 0.0001)
        XCTAssertTrue(barA.isLate)
        XCTAssertEqual(chart.bars[0].kind, .summary)
        XCTAssertEqual(chart.bars[3].kind, .milestone)
        XCTAssertEqual(chart.bars[3].start, chart.bars[3].end)
        XCTAssertEqual(chart.nonWorkingDays.first, 5.0..<7.0)
        XCTAssertEqual(chart.connectors.count, 2)
        XCTAssertEqual(chart.time(atX: chart.x(at(4, 10))), at(4, 10))
        XCTAssertEqual(chart.row(ofTask: c), 3)
        XCTAssertEqual(chart.task(atX: barA.start + 0.1, y: 25, rowHeight: 20), a)
        XCTAssertNil(chart.task(atX: barA.start - 1, y: 25, rowHeight: 20))
        XCTAssertEqual(chart.task(atX: chart.bars[3].start + 0.3, y: 65, rowHeight: 20), c)
        XCTAssertNil(chart.row(atY: 200, rowHeight: 20))
        _ = s
    }

    func testCollapsedSummaryTakesItsLinks() {
        let (p, s, _, _, c) = makePlan()
        let chart = GanttChart(project: p, collapsed: [s])
        XCTAssertEqual(chart.bars.map(\.id), [s, c])
        XCTAssertTrue(chart.bars[0].isCollapsed)
        XCTAssertEqual(chart.connectors.count, 1)
        XCTAssertEqual(chart.connectors[0].fromRow, 0)
        XCTAssertEqual(chart.connectors[0].toRow, 1)
    }

    func testBaselineBars() {
        var (p, _, a, _, _) = makePlan()
        p.setBaseline(0)
        let chart = GanttChart(project: p, baseline: 0)
        let bar = chart.bars[chart.row(ofTask: a)!]
        XCTAssertEqual(bar.baselineStart, bar.start)
        XCTAssertNil(GanttChart(project: p, baseline: nil).bars[1].baselineStart)
    }
}
