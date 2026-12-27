// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Earned value (SPEC 5.9). Plans start Monday 2 March 2026 on the Standard calendar.
final class EarnedValueTests: XCTestCase {
    /// A: 5 days, Pat at $100/h, so $4,000 over 40 hours. Baseline 0 saved.
    func fiveDayTask(perUse: Double = 0) -> (Project, Int, Int) {
        var a = 0
        var p = plan { p in a = p.add("A", 5) }
        let pat = p.addResource(name: "Pat")
        var details = p.resource(uid: pat)!
        details.standardRate = 100
        details.costPerUse = perUse
        p.updateResource(details)
        p.assign(resource: pat, to: a)
        p.setBaseline(0)
        return (p, a, pat)
    }

    func testPlannedEarnedAndActualAtTheStatusDate() {
        var (p, a, pat) = fiveDayTask()
        XCTAssertEqual(p.t(a).baselines[0]?.cost ?? 0, 4000, accuracy: 0.001)
        p.setPercentComplete(a, 40)
        p.setStatusDate(at(4, 17))
        let ev = p.t(a).earnedValue
        XCTAssertEqual(ev.bac, 4000, accuracy: 0.001)
        XCTAssertEqual(ev.bcws, 2400, accuracy: 0.001, "24 of 40 baseline hours by Wednesday evening")
        XCTAssertEqual(ev.bcwp, 1600, accuracy: 0.001, "40% of the budget")
        XCTAssertEqual(ev.acwp, 1600, accuracy: 0.001, "progress reached Tuesday evening, before the status date")
        XCTAssertEqual(ev.sv, -800, accuracy: 0.001)
        XCTAssertEqual(ev.cv, 0, accuracy: 0.001)
        XCTAssertEqual(ev.spi, 1600.0 / 2400.0, accuracy: 0.000_1)
        XCTAssertEqual(ev.cpi, 1, accuracy: 0.000_1)
        XCTAssertEqual(ev.eac, 4000, accuracy: 0.001)
        XCTAssertEqual(ev.vac, 0, accuracy: 0.001)
        XCTAssertEqual(ev.tcpi, 1, accuracy: 0.000_1)

        XCTAssertEqual(p.resource(uid: pat)!.earnedValue.bcws, 2400, accuracy: 0.001, "the resource adds up its assignments")
        XCTAssertEqual(p.earnedValue.bcwp, 1600, accuracy: 0.001, "the plan adds up its top-level tasks")
    }

    /// Conformance/formulas, plan 2: until something is performed, a task's estimate is what it costs now, and an assignment's its budget.
    func testEstimateBeforeAnythingIsPerformed() {
        var (p, a, pat) = fiveDayTask()
        var dearer = p.resource(uid: pat)!
        dearer.standardRate = 110
        p.updateResource(dearer)
        p.setStatusDate(at(4, 17))
        let task = p.t(a), assignment = p.assignments[0]
        XCTAssertEqual(task.cost, 4400, accuracy: 0.001)
        XCTAssertEqual(task.earnedValue.eac(costing: task.cost), 4400, accuracy: 0.001)
        XCTAssertEqual(task.earnedValue.vac(costing: task.cost), -400, accuracy: 0.001)
        XCTAssertEqual(assignment.earnedValue.eac, 4000, accuracy: 0.001)
        XCTAssertEqual(assignment.earnedValue.vac, 0, accuracy: 0.001)
        // From then on both follow the performance so far.
        p.setPercentComplete(a, 40)
        let begun = p.t(a)
        XCTAssertEqual(begun.earnedValue.cpi, 1600.0 / 1760, accuracy: 0.000_1)
        XCTAssertEqual(begun.earnedValue.eac(costing: begun.cost), 4400, accuracy: 0.001)
        XCTAssertEqual(begun.earnedValue.eac(costing: 1), begun.earnedValue.eac)
    }

    /// CONFORMANCE.md 3.31: the task counts what a cost resource was to cost, but the assignment and the resource show nothing.
    func testACostResourceHasNoEarnedValueOfItsOwn() {
        var (p, a, pat) = fiveDayTask()
        let fees = p.addResource(name: "Fees", type: .cost)
        p.assign(resource: fees, to: a)
        p.assignments[1].costAmount = 500
        p.reschedule()
        p.setBaseline(0)
        p.setPercentComplete(a, 40)
        p.setStatusDate(at(4, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcws, 2700, accuracy: 0.001)
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 1800, accuracy: 0.001)
        XCTAssertEqual(p.assignments[1].earnedValue, EarnedValue(bac: 500))
        XCTAssertEqual(p.resource(uid: fees)!.earnedValue, EarnedValue(bac: 500))
        XCTAssertEqual(p.resource(uid: pat)!.earnedValue.bcws, 2400, accuracy: 0.001)
    }

    func testStatusDateBeforeAndAfterTheWork() {
        var (p, a, _) = fiveDayTask()
        p.setStatusDate(at(27, 17, month: 2))
        XCTAssertEqual(p.t(a).earnedValue.bcws, 0, accuracy: 0.001)
        p.setStatusDate(at(31, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcws, 4000, accuracy: 0.001)
        XCTAssertEqual(p.t(a).earnedValue.acwp, 0, accuracy: 0.001, "nothing done yet")
    }

    func testPhysicalPercentComplete() {
        var (p, a, _) = fiveDayTask()
        p.setPercentComplete(a, 20)
        p.setPhysicalPercentComplete(a, 60)
        p.setStatusDate(at(6, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 800, accuracy: 0.001, "% complete by default")
        p.setEarnedValueMethod(a, .physicalPercentComplete)
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 2400, accuracy: 0.001)
    }

    func testPerUseCostIsPlannedAndChargedAtTheStart() {
        var (p, a, _) = fiveDayTask(perUse: 20)
        XCTAssertEqual(p.t(a).cost, 4020, accuracy: 0.001)
        p.setStatusDate(at(2, 8))
        XCTAssertEqual(p.t(a).earnedValue.bcws, 20, accuracy: 0.001)
        p.setPercentComplete(a, 10)
        XCTAssertEqual(p.t(a).actualCost, 420, accuracy: 0.001, "the per-use cost in full, 10% of the rest")
        p.setStatusDate(at(6, 17))
        XCTAssertEqual(p.t(a).earnedValue.acwp, 420, accuracy: 0.001)
    }

    func testFixedCostAccruedAtTheEnd() {
        var a = 0
        var p = plan { p in
            a = p.add("A", 5)
            p.edit(a) {
                $0.fixedCost = 1000
                $0.fixedCostAccrual = .end
            }
        }
        p.setBaseline(0)
        p.setStatusDate(at(5, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcws, 0, accuracy: 0.001)
        p.setStatusDate(at(6, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcws, 1000, accuracy: 0.001)
    }

    func testSummaryAddsUpItsSubtasks() {
        var s = 0, a = 0, b = 0
        var p = plan { p in
            s = p.add("Phase", 1)
            a = p.add("A", 2, level: 2)
            b = p.add("B", 2, level: 2, after: [a])
            p.edit(a) { $0.fixedCost = 200 }
            p.edit(b) { $0.fixedCost = 400 }
        }
        p.setBaseline(0)
        p.setPercentComplete(a, 100)
        p.setStatusDate(at(3, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcws, 200, accuracy: 0.001)
        XCTAssertEqual(p.t(s).earnedValue.bcws, 200, accuracy: 0.001)
        XCTAssertEqual(p.t(s).earnedValue.bcwp, 200, accuracy: 0.001)
        XCTAssertEqual(p.t(s).earnedValue.bac, 600, accuracy: 0.001)
        XCTAssertEqual(p.earnedValue.bac, 600, accuracy: 0.001)
        XCTAssertEqual(p.t(b).earnedValue.bcws, 0, accuracy: 0.001)
    }

    func testTheEarnedValueBaselineIsChosen() {
        var (p, a, _) = fiveDayTask()
        p.clearBaseline(0)
        p.setBaseline(1)
        p.setStatusDate(at(31, 17))
        XCTAssertEqual(p.t(a).earnedValue.bac, 0, accuracy: 0.001, "baseline 0 is empty")
        p.setEarnedValueBaseline(1)
        XCTAssertEqual(p.t(a).earnedValue.bac, 4000, accuracy: 0.001)
        XCTAssertEqual(p.t(a).earnedValue.bcws, 4000, accuracy: 0.001)
    }

    func testEarnedValueRoundTrips() throws {
        var (p, a, pat) = fiveDayTask()
        p.setPercentComplete(a, 40)
        p.setPhysicalPercentComplete(a, 50)
        p.setEarnedValueMethod(a, .physicalPercentComplete)
        p.setStatusDate(at(4, 17))
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.contains("<BCWS>240000</BCWS>") || xml.contains("<BCWS>240000.0</BCWS>"),
                      "money in cents")
        var back = try MSPDIReader.read(Data(xml.utf8)).project
        back.reschedule()
        XCTAssertEqual(back.t(a).earnedValueMethod, .physicalPercentComplete)
        XCTAssertEqual(back.t(a).physicalPercentComplete, 50)
        XCTAssertEqual(back.statusDate, at(4, 17))
        XCTAssertEqual(back.assignments.first?.baselines[0]?.cost ?? 0, 4000, accuracy: 0.001)
        XCTAssertEqual(back.t(a).earnedValue.bcwp, p.t(a).earnedValue.bcwp, accuracy: 0.001)
        XCTAssertEqual(back.resource(uid: pat)!.earnedValue.bcws, 2400, accuracy: 0.001)
    }

    // Project run 2, family E (SPEC 5.9).

    /// E-011: 100% of a 7-day task measured after 3 days earned 3/7 of its baseline.
    func testOnlyProgressMadeByTheStatusDateIsEarned() {
        var (p, a, _) = fiveDayTask()
        p.setPercentComplete(a, 100)
        p.setStatusDate(at(3, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 1600, accuracy: 0.001, "2 of the 5 days done by Tuesday evening")
        XCTAssertEqual(p.assignments.first!.earnedValue.bcwp, 1600, accuracy: 0.001)
        XCTAssertEqual(p.t(a).earnedValue.acwp, 1600, accuracy: 0.001)
        p.setStatusDate(at(6, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 4000, accuracy: 0.001)
    }

    /// E-005: with % complete nothing is earned before the task's actual start.
    /// Run 2f (E-009, E-017): physical % complete earns its share of the budget
    /// whatever the status date, even on a task not started.
    func testNothingIsEarnedBeforeTheActualStart() {
        var (p, a, _) = fiveDayTask()
        p.setPercentComplete(a, 100)
        p.setPhysicalPercentComplete(a, 60)
        p.setStatusDate(at(27, 17, month: 2))
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 0, accuracy: 0.001)
        p.setEarnedValueMethod(a, .physicalPercentComplete)
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 2400, accuracy: 0.001, "E-009: status date before the start")
        p.setPercentComplete(a, 0)
        p.setStatusDate(at(31, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 2400, accuracy: 0.001, "E-017: not started")
    }

    /// E-009: a per-use cost is not earned up front with physical % complete.
    func testPhysicalPercentCompleteEarnsAFlatShare() {
        var (p, a, _) = fiveDayTask(perUse: 20)
        p.setPhysicalPercentComplete(a, 60)
        p.setEarnedValueMethod(a, .physicalPercentComplete)
        p.setStatusDate(at(6, 17))
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 2412, accuracy: 0.001, "60% of 4,020")
    }

    func fixedCostTask(_ accrual: CostAccrual) -> (Project, Int) {
        var a = 0
        var p = plan { p in
            a = p.add("A", 5)
            p.edit(a) {
                $0.fixedCost = 1000
                $0.fixedCostAccrual = accrual
            }
        }
        p.setBaseline(0)
        p.setStatusDate(at(31, 17))
        return (p, a)
    }

    /// E-002: a fixed cost charged at the start is all earned and all spent once the
    /// task has started; E-019: a prorated one in proportion; E-007: one charged at
    /// the end, neither until the task finishes.
    func testFixedCostIsEarnedAndSpentByItsAccrual() {
        var (p, a) = fixedCostTask(.start)
        p.setPercentComplete(a, 30)
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 1000, accuracy: 0.001)
        XCTAssertEqual(p.t(a).actualCost, 1000, accuracy: 0.001)

        (p, a) = fixedCostTask(.prorated)
        p.setPercentComplete(a, 30)
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 300, accuracy: 0.001)
        XCTAssertEqual(p.t(a).actualCost, 300, accuracy: 0.001)

        (p, a) = fixedCostTask(.end)
        p.setPercentComplete(a, 30)
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 0, accuracy: 0.001)
        XCTAssertEqual(p.t(a).actualCost, 0, accuracy: 0.001)
        p.setPercentComplete(a, 100)
        XCTAssertEqual(p.t(a).earnedValue.bcwp, 1000, accuracy: 0.001)
        XCTAssertEqual(p.t(a).actualCost, 1000, accuracy: 0.001)
    }

    /// Project writes FixedCostAccrual 1 start, 2 end, 3 prorated (its PjAccrueAt
    /// values): all 21 E results fit that and not Microsoft's element page.
    func testFixedCostAccrualCodes() throws {
        var p = try MSPDIReader.read(Data("""
        <Project><StartDate>2026-03-02T08:00:00</StartDate><Tasks>\
        <Task><UID>1</UID><ID>1</ID><Name>A</Name><Duration>PT8H0M0S</Duration><FixedCostAccrual>2</FixedCostAccrual></Task>\
        <Task><UID>2</UID><ID>2</ID><Name>B</Name><Duration>PT8H0M0S</Duration><FixedCostAccrual>3</FixedCostAccrual></Task>\
        <Task><UID>3</UID><ID>3</ID><Name>C</Name><Duration>PT8H0M0S</Duration><FixedCostAccrual>1</FixedCostAccrual></Task>\
        </Tasks></Project>
        """.utf8)).project
        XCTAssertEqual(p.t(1).fixedCostAccrual, .end)
        XCTAssertEqual(p.t(2).fixedCostAccrual, .prorated)
        XCTAssertEqual(p.t(3).fixedCostAccrual, .start)
        p.reschedule()
        let xml = MSPDIWriter.xml(p)
        XCTAssertTrue(xml.contains("<Name>A</Name>"))
        let a = xml.components(separatedBy: "<Name>A</Name>")[1].components(separatedBy: "</Task>")[0]
        XCTAssertTrue(a.contains("<FixedCostAccrual>2</FixedCostAccrual>"), "end is written as 2")
    }
}
