// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

final class WallTimeTests: XCTestCase {
    func testEpochAndWeekdays() {
        XCTAssertEqual(WallTime(year: 1970, month: 1, day: 1).dayIndex, 0)
        XCTAssertEqual(WallTime(year: 1970, month: 1, day: 1).weekday, .thursday)
        XCTAssertEqual(WallTime(year: 2026, month: 3, day: 2).dayIndex, 20514)
        XCTAssertEqual(WallTime(year: 2026, month: 3, day: 2).weekday, .monday)
        XCTAssertEqual(WallTime(year: 2026, month: 12, day: 25).weekday, .friday)
        XCTAssertEqual(WallTime(year: 1969, month: 12, day: 31).dayIndex, -1)
        XCTAssertEqual(WallTime(year: 1969, month: 12, day: 31).weekday, .wednesday)
    }

    func testCivilRoundTrip() {
        for day in stride(from: -400_000, through: 400_000, by: 997) {
            let date = WallTime.civil(fromDay: day)
            XCTAssertEqual(WallTime.dayIndex(year: date.year, month: date.month, day: date.day), day)
        }
        XCTAssertEqual(WallTime.daysInMonth(year: 2028, month: 2), 29)
        XCTAssertEqual(WallTime.daysInMonth(year: 2100, month: 2), 28)
        XCTAssertEqual(WallTime.daysInMonth(year: 2000, month: 2), 29)
    }

    func testISOText() {
        let time = WallTime(year: 2026, month: 3, day: 2, hour: 8, minute: 30)
        XCTAssertEqual(time.iso8601, "2026-03-02T08:30:00")
        XCTAssertEqual(WallTime(iso8601: "2026-03-02T08:30:00"), time)
        XCTAssertEqual(WallTime(iso8601: "2026-03-02T08:30:45.123+10:00"), time)
        XCTAssertEqual(WallTime(iso8601: "2026-03-02T08:30Z"), time)
        XCTAssertEqual(WallTime(iso8601: "2026-03-02"), WallTime(year: 2026, month: 3, day: 2))
        XCTAssertEqual(WallTime(iso8601: " 2026-03-02T08:30:00"), time)
        XCTAssertNil(WallTime(iso8601: "2026-02-30T08:00:00"))
        XCTAssertNil(WallTime(iso8601: "2026-13-01"))
        XCTAssertNil(WallTime(iso8601: "yesterday"))
        XCTAssertEqual(time.dateTimeText, "2026-03-02 08:30")
    }

    func testTimeOfDay() {
        XCTAssertEqual(WallTime.minutesOfDay("08:30:00"), 510)
        XCTAssertEqual(WallTime.minutesOfDay("24:00:00"), 1440)
        XCTAssertEqual(WallTime.minutesOfDay("00:00:00"), 0)
        XCTAssertNil(WallTime.minutesOfDay("8"))
        XCTAssertEqual(WallTime.timeOfDayText(1020), "17:00:00")
    }

    func testUTCBridge() {
        let time = at(2, 8)
        XCTAssertEqual(WallTime(utcDate: time.utcDate), time)
    }
}

final class DurationTests: XCTestCase {
    let sizes = UnitSizes()

    func testParse() {
        XCTAssertEqual(PlanDuration.parse("5d", sizes: sizes), PlanDuration(minutes: 2400, unit: .days))
        XCTAssertEqual(PlanDuration.parse("5", sizes: sizes), PlanDuration(minutes: 2400, unit: .days))
        XCTAssertEqual(PlanDuration.parse("2.5 hrs", sizes: sizes), PlanDuration(minutes: 150, unit: .hours))
        XCTAssertEqual(PlanDuration.parse("1w", sizes: sizes), PlanDuration(minutes: 2400, unit: .weeks))
        XCTAssertEqual(PlanDuration.parse("1mo", sizes: sizes), PlanDuration(minutes: 9600, unit: .months))
        XCTAssertEqual(PlanDuration.parse("30m", sizes: sizes), PlanDuration(minutes: 30, unit: .minutes))
        XCTAssertEqual(PlanDuration.parse("3ed", sizes: sizes), PlanDuration(minutes: 4320, unit: .days, isElapsed: true))
        XCTAssertEqual(PlanDuration.parse("2 days?", sizes: sizes), PlanDuration(minutes: 960, unit: .days, isEstimated: true))
        XCTAssertEqual(PlanDuration.parse("-1d", sizes: sizes), PlanDuration(minutes: -480, unit: .days))
        XCTAssertEqual(PlanDuration.parse("1,5d", sizes: sizes)?.minutes, 720)
        XCTAssertNil(PlanDuration.parse("soon", sizes: sizes))
        XCTAssertNil(PlanDuration.parse("5 parsecs", sizes: sizes))
    }

    func testFormat() {
        XCTAssertEqual(PlanDuration(minutes: 2400, unit: .days).formatted(sizes), "5 days")
        XCTAssertEqual(PlanDuration(minutes: 480, unit: .days).formatted(sizes), "1 day")
        XCTAssertEqual(PlanDuration(minutes: 480, unit: .days, isEstimated: true).formatted(sizes), "1 day?")
        XCTAssertEqual(PlanDuration(minutes: 150, unit: .hours).formatted(sizes), "2.5 hrs")
        XCTAssertEqual(PlanDuration(minutes: 4320, unit: .days, isElapsed: true).formatted(sizes), "3 edays")
        XCTAssertEqual(PlanDuration(minutes: 160, unit: .days).formatted(sizes), "0.33 days")
        XCTAssertEqual(PlanDuration(minutes: 960, unit: .days).compact(sizes), "2d")
        XCTAssertEqual(PlanDuration(minutes: -480, unit: .days).compact(sizes), "-1d")
    }

    func testFormatCodes() {
        XCTAssertEqual(DurationFormatCode(code: 7), DurationFormatCode(unit: .days, isElapsed: false, isEstimated: false))
        XCTAssertEqual(DurationFormatCode(code: 39), DurationFormatCode(unit: .days, isElapsed: false, isEstimated: true))
        XCTAssertEqual(DurationFormatCode(code: 8), DurationFormatCode(unit: .days, isElapsed: true, isEstimated: false))
        XCTAssertEqual(DurationFormatCode(code: 21).unit, .days)
        XCTAssertTrue(DurationFormatCode(code: 19).isPercent)
        XCTAssertTrue(DurationFormatCode(code: 52).isPercent)
        for unit in TimeUnit.allCases {
            for elapsed in [false, true] {
                for estimated in [false, true] {
                    let format = DurationFormatCode(unit: unit, isElapsed: elapsed, isEstimated: estimated)
                    XCTAssertEqual(DurationFormatCode(code: format.code), format)
                }
            }
        }
    }

    func testXSDDuration() {
        XCTAssertEqual(XSDDuration.minutes("PT40H0M0S"), 2400)
        XCTAssertEqual(XSDDuration.minutes("P1DT2H"), 1560)
        XCTAssertEqual(XSDDuration.minutes("PT0.5H"), 30)
        XCTAssertEqual(XSDDuration.minutes("-PT8H0M0S"), -480)
        XCTAssertEqual(XSDDuration.minutes("PT7H30M30S"), 451)
        XCTAssertNil(XSDDuration.minutes("40 hours"))
        XCTAssertNil(XSDDuration.minutes("PT"))
        XCTAssertEqual(XSDDuration.text(minutes: 2400), "PT40H0M0S")
        XCTAssertEqual(XSDDuration.text(minutes: 90), "PT1H30M0S")
    }
}
