// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Phase 4 (rate tables, dated rates, overtime) and phase 5 (contours, splits,
/// availability), SPEC 5.10, 5.11, 6.13, 6.14 and 6.15. The figures are Project 16's
/// (run 2: O-002, C-003, C-001).
final class PhaseFourFiveTests: XCTestCase {
    func testContourShapes() {
        XCTAssertEqual(WorkContour.flat.average, 1, accuracy: 1e-9)
        XCTAssertEqual(WorkContour.earlyPeak.average, 0.5, accuracy: 1e-9, "C-003: 10 days became 20")
        XCTAssertEqual(WorkContour.backLoaded.average, 0.6, accuracy: 1e-9, "C-010: 40h took 66h40")
        XCTAssertEqual(WorkContour.turtle.average, 0.7, accuracy: 1e-9, "C-005: 20h at 50% took 57.14h")
        XCTAssertEqual(WorkContour.earlyPeak.done(at: 0.1), 0.05, accuracy: 1e-9, "first tenth at 25%")
        XCTAssertEqual(WorkContour.bell.done(at: 1), 1, accuracy: 1e-9)
        XCTAssertEqual(WorkContour.doublePeak.shape.peak(from: 0.1, to: 0.2), 0.5, accuracy: 1e-9)
    }

    /// O-002: table E changes from $120/$190 to $170/$240 on Wednesday 08:00; 4h of a
    /// 40h assignment is overtime; $25 per use; 50% complete.
    func testDatedRatesAndOvertime() {
        var job = 0, pat = 0
        var p = plan { p in
            job = p.add("Job", 5)
            pat = p.addResource(name: "Pat")
        }
        var details = p.resource(uid: pat)!
        details.standardRate = 80
        details.costPerUse = 25
        details.rates = [
            RateEntry(table: 4, to: at(4, 8), standardRate: 120, overtimeRate: 190, costPerUse: 25),
            RateEntry(table: 4, from: at(4, 8), standardRate: 170, overtimeRate: 240, costPerUse: 25),
        ]
        p.updateResource(details)
        let row = p.assign(resource: pat, to: job)!
        p.setCostRateTable(row, 4)
        p.setOvertimeWork(row, minutes: 240)
        XCTAssertEqual(p.t(job).duration.minutes, 36 * 60, "overtime shortens a fixed-units task")
        XCTAssertEqual(p.t(job).finish, at(6, 12))
        XCTAssertEqual(p.t(job).cost, 6216.11, accuracy: 0.01)
        _ = p.setPercentComplete(job, 50)
        XCTAssertEqual(p.t(job).actualCost, 2676.11, accuracy: 0.01)
        XCTAssertEqual(p.t(job).work, 40 * 60, "overtime is part of the work")
    }

    /// C-003 without its side job: an early-peak contour doubles the duration.
    func testContourStretchesTheTask() {
        var job = 0
        var p = plan { p in job = p.add("Job", 10) }
        let pat = p.addResource(name: "Pat")
        let row = p.assign(resource: pat, to: job)!
        p.setWorkContour(row, .earlyPeak)
        XCTAssertEqual(p.t(job).duration.minutes, 160 * 60)
        XCTAssertEqual(p.t(job).finish, at(27, 17))
        XCTAssertEqual(p.t(job).work, 80 * 60)
        XCTAssertEqual(p.resource(uid: pat)!.peakUnits, 1, accuracy: 1e-9)
    }

    /// C-001: a two-day split moves the finish two days; the duration stays.
    func testSplitMovesTheFinish() {
        var job = 0
        var p = plan { p in job = p.add("Job", 5) }
        p.splitTask(job, from: at(4, 8), to: at(6, 8))
        XCTAssertEqual(p.t(job).duration.minutes, 40 * 60)
        XCTAssertEqual(p.t(job).finish, at(10, 17))
        XCTAssertEqual(p.t(job).splits, [TaskSplit(offset: 16 * 60, length: 16 * 60)])
    }

    func testRatesAndContourRoundTrip() throws {
        var job = 0
        var p = plan { p in job = p.add("Job", 5) }
        let pat = p.addResource(name: "Pat")
        var details = p.resource(uid: pat)!
        details.standardRate = 50
        details.rates = [RateEntry(table: 1, from: at(4, 8), standardRate: 70, overtimeRate: 90)]
        details.availability = [AvailabilityPeriod(from: at(4, 0), to: at(5, 0), units: 0)]
        p.updateResource(details)
        let row = p.assign(resource: pat, to: job)!
        p.setWorkContour(row, .bell)
        p.setCostRateTable(row, 1)
        p.setOvertimeWork(row, minutes: 120)
        let xml = MSPDIWriter.xml(p)
        var back = try MSPDIReader.read(Data(xml.utf8)).project
        back.reschedule()
        XCTAssertEqual(back.resource(uid: pat)?.rates.filter { $0.table == 1 }, details.rates)
        XCTAssertEqual(back.resource(uid: pat)?.availability, details.availability)
        XCTAssertEqual(back.assignments.first?.contour, .bell)
        XCTAssertEqual(back.assignments.first?.costRateTable, 1)
        XCTAssertEqual(back.assignments.first?.overtimeWork, 120)
        XCTAssertEqual(back.t(job).duration, p.t(job).duration)
        XCTAssertEqual(back.t(job).cost, p.t(job).cost, accuracy: 0.01)
    }
}
