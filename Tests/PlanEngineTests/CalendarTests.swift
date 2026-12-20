// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

final class CalendarTests: XCTestCase {
    func testStandardWeek() {
        let time = WorkingTime(calendar: .standard())
        XCTAssertEqual(time.schedule(onDay: at(2, 0).dayIndex).workingMinutes, 480)
        XCTAssertFalse(time.isWorkingDay(at(7, 0).dayIndex))
        XCTAssertFalse(time.isWorkingDay(at(8, 0).dayIndex))
    }

    func testHolidayAndDerivedCalendar() {
        var base = ProjectCalendar.standard(uid: 1)
        base.exceptions = [.holiday("Labour Day", on: at(9, 0))]
        var person = ProjectCalendar(uid: 2, name: "Pat", baseCalendarUID: 1)
        person.week[.saturday] = DaySchedule([WorkInterval(9, 0, 13, 0)])
        person.week[.friday] = .nonWorking
        let time = WorkingTime(calendarUID: 2, calendars: [base, person])
        XCTAssertEqual(time.schedule(onDay: at(7, 0).dayIndex).workingMinutes, 240, "Saturday is the person's own")
        XCTAssertFalse(time.isWorkingDay(at(6, 0).dayIndex), "Friday is off for the person")
        XCTAssertEqual(time.schedule(onDay: at(3, 0).dayIndex), .standard, "Tuesday comes from the base")
        XCTAssertFalse(time.isWorkingDay(at(9, 0).dayIndex), "the base calendar's holiday applies")
    }

    func testWorkWeek() {
        var calendar = ProjectCalendar.standard(uid: 1)
        calendar.workWeeks = [WorkWeek(name: "Summer", firstDay: at(9, 0).dayIndex, lastDay: at(22, 0).dayIndex,
                                       days: [.friday: .nonWorking])]
        let time = WorkingTime(calendar: calendar)
        XCTAssertTrue(time.isWorkingDay(at(6, 0).dayIndex))
        XCTAssertFalse(time.isWorkingDay(at(13, 0).dayIndex))
        XCTAssertTrue(time.isWorkingDay(at(12, 0).dayIndex))
        XCTAssertTrue(time.isWorkingDay(at(27, 0).dayIndex))
    }

    func testRecurrences() {
        let start = at(2, 0).dayIndex
        let end = at(30, 0, month: 6).dayIndex
        let fortnightlyFriday = CalendarException(name: "RDO", firstDay: start, lastDay: end,
                                                  recurrence: .weekly(every: 2, days: [.friday]))
        XCTAssertTrue(fortnightlyFriday.matches(day: at(6, 0).dayIndex))
        XCTAssertFalse(fortnightlyFriday.matches(day: at(13, 0).dayIndex))
        XCTAssertTrue(fortnightlyFriday.matches(day: at(20, 0).dayIndex))

        let fifteenth = CalendarException(name: "Pay day", firstDay: start, lastDay: end,
                                          recurrence: .monthlyOnDay(every: 1, day: 15))
        XCTAssertTrue(fifteenth.matches(day: at(15, 0).dayIndex))
        XCTAssertTrue(fifteenth.matches(day: at(15, 0, month: 4).dayIndex))
        XCTAssertFalse(fifteenth.matches(day: at(16, 0).dayIndex))

        let lastFriday = CalendarException(name: "Close", firstDay: start, lastDay: end,
                                           recurrence: .monthlyByPosition(every: 1, position: 4, item: .friday))
        XCTAssertTrue(lastFriday.matches(day: at(27, 0).dayIndex))
        XCTAssertTrue(lastFriday.matches(day: at(24, 0, month: 4).dayIndex))
        XCTAssertFalse(lastFriday.matches(day: at(20, 0).dayIndex))

        let christmas = CalendarException(name: "Christmas", firstDay: start, lastDay: at(31, 0, month: 12).dayIndex + 1500,
                                          recurrence: .yearlyOnDay(month: 12, day: 25))
        XCTAssertTrue(christmas.matches(day: at(25, 0, month: 12).dayIndex))
        XCTAssertTrue(christmas.matches(day: WallTime(year: 2028, month: 12, day: 25).dayIndex))
        XCTAssertFalse(christmas.matches(day: at(24, 0, month: 12).dayIndex))

        let firstMondayJune = CalendarException(name: "King's Birthday", firstDay: start, lastDay: end,
                                                recurrence: .yearlyByPosition(month: 6, position: 0, item: .monday))
        XCTAssertTrue(firstMondayJune.matches(day: at(1, 0, month: 6).dayIndex))
        XCTAssertFalse(firstMondayJune.matches(day: at(8, 0, month: 6).dayIndex))

        let everyThirdDay = CalendarException(name: "Shift", firstDay: start, lastDay: start + 9,
                                              recurrence: .daily(every: 3))
        XCTAssertEqual(everyThirdDay.occurrenceCount, 4)
    }
}

final class WorkingTimeTests: XCTestCase {
    let time = WorkingTime(calendar: .standard())

    func testAddForward() {
        XCTAssertEqual(time.addWorking(at(2, 8), 480), at(2, 17), "a day ends at 17:00, not the next morning")
        XCTAssertEqual(time.addWorking(at(2, 8), 2400), at(6, 17))
        XCTAssertEqual(time.addWorking(at(6, 17), 60), at(9, 9))
        XCTAssertEqual(time.addWorking(at(2, 11), 120), at(2, 14))
        XCTAssertEqual(time.addWorking(at(7, 10), 60), at(9, 9), "from a weekend")
    }

    func testAddBackward() {
        XCTAssertEqual(time.addWorking(at(6, 17), -480), at(6, 8))
        XCTAssertEqual(time.addWorking(at(9, 8), -60), at(6, 16))
        XCTAssertEqual(time.addWorking(at(9, 8), -480), at(6, 8))
        XCTAssertEqual(time.addWorking(at(2, 14), -120), at(2, 11))
    }

    func testNextAndPrevious() {
        XCTAssertEqual(time.nextWorkingStart(at(2, 12)), at(2, 13))
        XCTAssertEqual(time.nextWorkingStart(at(2, 17)), at(3, 8))
        XCTAssertEqual(time.nextWorkingStart(at(7, 10)), at(9, 8))
        XCTAssertEqual(time.nextWorkingStart(at(2, 9)), at(2, 9))
        XCTAssertEqual(time.previousWorkingEnd(at(9, 8)), at(6, 17))
        XCTAssertEqual(time.previousWorkingEnd(at(2, 13)), at(2, 12))
        XCTAssertEqual(time.previousWorkingEnd(at(2, 9)), at(2, 9))
    }

    func testWorkingMinutes() {
        XCTAssertEqual(time.workingMinutes(from: at(2, 8), to: at(6, 17)), 2400)
        XCTAssertEqual(time.workingMinutes(from: at(6, 17), to: at(2, 8)), -2400)
        XCTAssertEqual(time.workingMinutes(from: at(6, 17), to: at(9, 8)), 0)
        XCTAssertEqual(time.workingMinutes(from: at(2, 11), to: at(2, 14)), 120)
    }

    func testElapsedClock() {
        let clock = WorkingTime.elapsed()
        XCTAssertEqual(clock.addWorking(at(6, 17), 1440), at(7, 17))
        XCTAssertEqual(clock.workingMinutes(from: at(2, 8), to: at(3, 8)), 1440)
    }

    func testCalendarWithoutWorkingTimeFallsBack() {
        let never = ProjectCalendar(uid: 9, name: "Never")
        let clock = WorkingTime(calendar: never)
        XCTAssertEqual(clock.addWorking(at(2, 8), 60), at(2, 9))
        XCTAssertTrue(clock.fellBackToElapsed)
    }
}
