// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine

/// What a recurring task's occurrences are made from, as its summary task's row has it: what
/// Project's Recurring Task Information dialog shows (docs/MPP.md, 4.10).
enum RecurrenceBytes {
    static let length = 76
    private static let daily = 1, weekly = 4, monthly = 8, yearly = 16

    /// Nil for one that isn't known. In a file that is saved over it stays.
    static func read(_ bytes: Bytes) -> RecurringPattern? {
        guard bytes.count == length, let start = MPPDate.read(bytes, 4), let tenths = bytes.u32(12), let rule = rule(bytes) else { return nil }
        func number(_ offset: Int) -> Int { bytes.u16(offset) ?? 0 }
        let end: RecurrenceEnd
        if number(24) == 1 {
            guard let last = MPPDate.read(bytes, 8) else { return nil }
            end = .on(last)
        } else {
            guard number(18) > 0 else { return nil }
            end = .after(occurrences: number(18))
        }
        let unit = DurationFormatCode(code: number(16))
        let duration = PlanDuration(minutes: Int(rounding: Double(tenths) / 10), unit: unit.unit, isElapsed: unit.isElapsed, isEstimated: unit.isEstimated)
        return RecurringPattern(rule: rule, duration: duration, start: start, end: end)
    }

    private static func rule(_ bytes: Bytes) -> RecurrenceRule? {
        func number(_ offset: Int, _ range: ClosedRange<Int>) -> Int? { bytes.u16(offset).flatMap { range.contains($0) ? $0 : nil } }
        func weekday(_ offset: Int) -> Weekday? { bytes.u16(offset).flatMap { Weekday(rawValue: $0 + 1) } }
        let any = 1...Int(UInt16.max), ordinals = 1...5, isOn = 1
        switch bytes.u16(20) {
        case daily:
            guard let every = number(46, any) else { return nil }
            return bytes.u16(26) == isOn ? .workdays(every: every) : .daily(every: every)
        case weekly:
            let days = Weekday.allCases.filter { bytes.u16(26 + 2 * $0.rawValue) == isOn }
            guard let every = number(48, any), !days.isEmpty else { return nil }
            return .weekly(every: every, on: Set(days))
        case monthly where bytes.u16(42) == isOn:
            guard let every = number(54, any), let ordinal = number(50, ordinals), let weekday = weekday(52) else { return nil }
            return .monthlyWeekday(every: every, ordinal: ordinal, weekday: weekday)
        case monthly:
            guard let every = number(58, any), let day = number(56, 1...31) else { return nil }
            return .monthlyDay(every: every, day: day)
        case yearly where bytes.u16(44) == isOn:
            guard let date = MPPDate.read(bytes, 68)?.ymd else { return nil }
            return .yearlyDate(month: date.month, day: date.day)
        case yearly:
            guard let ordinal = number(60, ordinals), let weekday = weekday(62), let month = number(64, 1...12) else { return nil }
            return .yearlyWeekday(ordinal: ordinal, weekday: weekday, month: month)
        default:
            return nil
        }
    }

    /// `days` are those its occurrences are on. What only another kind of rule would go by is as the dialog begins with it.
    static func bytes(_ pattern: RecurringPattern, series: Int, days: [Int], finishTime: Int) -> [UInt8] {
        var out: [UInt8] = .zeros(length)
        func put(_ value: Int, at offset: Int) { out.put(.le16(min(max(value, 0), Int(UInt16.max))), at: offset) }
        put(series, at: 0)
        out.put(MPPDate.bytes(pattern.start), at: 4)
        out.put(.le32(pattern.duration.minutes * 10), at: 12)
        put(DurationFormatCode.of(pattern.duration).code, at: 16)
        // Of the last day and how many there are, one was given and the other goes by it.
        switch pattern.end {
        case let .after(count):
            put(Int(UInt16.max), at: 8)
            put(MPPDate.day(days.last ?? pattern.start.dayIndex), at: 10)
            put(count, at: 18)
        case let .on(last):
            out.put(MPPDate.bytes(WallTime(day: last.dayIndex, minuteOfDay: finishTime)), at: 8)
            put(days.count, at: 18)
            put(1, at: 24)
        }
        // Every one, the first Monday, January, and the day it starts on.
        for offset in [44, 46, 48, 50, 52, 54, 58, 60, 62, 64, 72] { put(1, at: offset) }
        put(pattern.start.ymd.day, at: 56)
        out.put(MPPDate.bytes(pattern.start), at: 68)
        switch pattern.rule {
        case let .daily(every):
            put(daily, at: 20)
            put(every, at: 46)
        case let .workdays(every):
            put(daily, at: 20)
            put(1, at: 26)
            put(every, at: 46)
        case let .weekly(every, weekdays):
            put(weekly, at: 20)
            for day in weekdays { put(1, at: 26 + 2 * day.rawValue) }
            put(every, at: 48)
        case let .monthlyDay(every, day):
            put(monthly, at: 20)
            put(day, at: 56)
            put(every, at: 58)
        case let .monthlyWeekday(every, ordinal, weekday):
            put(monthly, at: 20)
            put(1, at: 42)
            put(ordinal, at: 50)
            put(weekday.rawValue - 1, at: 52)
            put(every, at: 54)
        case let .yearlyDate(month, day):
            put(yearly, at: 20)
            // Of the date only the day and the month count. It is one of a leap year, which has every day.
            let year = pattern.start.ymd.year, date = WallTime.daysInMonth(year: year, month: month) >= day ? year : 2028
            out.put(MPPDate.bytes(WallTime(year: date, month: month, day: day, hour: 0, minute: pattern.start.minuteOfDay)), at: 68)
        case let .yearlyWeekday(ordinal, weekday, month):
            put(yearly, at: 20)
            put(0, at: 44)
            put(ordinal, at: 60)
            put(weekday.rawValue - 1, at: 62)
            put(month, at: 64)
        }
        return out
    }
}
