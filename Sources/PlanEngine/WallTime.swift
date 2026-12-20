// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation

/// Floor division: rounds toward negative infinity (Swift's `/` truncates toward zero).
@inline(__always) func floorDiv(_ a: Int, _ b: Int) -> Int {
    let q = a / b
    return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
}

/// Modulo with the sign of the divisor.
@inline(__always) func floorMod(_ a: Int, _ b: Int) -> Int {
    let r = a % b
    return (r != 0 && ((r < 0) != (b < 0))) ? r + b : r
}

/// Left-pads a non-negative number with zeros.
@inline(__always) func zeroPad(_ value: Int, _ width: Int) -> String {
    let text = String(value)
    return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
}

/// A day of the week, numbered as Project XML's `DayType` numbers them.
public enum Weekday: Int, CaseIterable, Sendable, Hashable {
    case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday

    public var shortName: String {
        ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][rawValue - 1]
    }

    public var name: String {
        ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][rawValue - 1]
    }

    /// The bit for this day in Project XML's `DaysOfWeek` mask.
    public var maskBit: Int { 1 << (rawValue - 1) }

    public var isWeekend: Bool { self == .saturday || self == .sunday }

    /// Monday first, as most work weeks are shown.
    public static let mondayFirst: [Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]
}

/// A date and time on the wall clock, to the minute, with no time zone.
///
/// Stored as whole minutes since 1970-01-01 00:00. Project XML dates carry no
/// time zone, so 08:00 means 08:00 wherever a plan is opened (SPEC 2.1).
public struct WallTime: Hashable, Comparable, Sendable, CustomStringConvertible {
    public var minutes: Int

    public init(minutes: Int) {
        self.minutes = minutes
    }

    public init(day: Int, minuteOfDay: Int = 0) {
        self.minutes = day * 1440 + minuteOfDay
    }

    public init(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0) {
        self.minutes = WallTime.dayIndex(year: year, month: month, day: day) * 1440 + hour * 60 + minute
    }

    /// Days since 1970-01-01.
    public var dayIndex: Int { floorDiv(minutes, 1440) }

    /// Minutes since midnight, 0 to 1439.
    public var minuteOfDay: Int { floorMod(minutes, 1440) }

    public var hour: Int { minuteOfDay / 60 }
    public var minute: Int { minuteOfDay % 60 }

    public var weekday: Weekday { WallTime.weekday(ofDay: dayIndex) }

    /// Year, month (1 to 12) and day of the month.
    public var ymd: (year: Int, month: Int, day: Int) { WallTime.civil(fromDay: dayIndex) }

    public var startOfDay: WallTime { WallTime(day: dayIndex) }

    public func adding(minutes delta: Int) -> WallTime { WallTime(minutes: minutes + delta) }
    public func adding(days delta: Int) -> WallTime { WallTime(minutes: minutes + delta * 1440) }

    public static func < (lhs: WallTime, rhs: WallTime) -> Bool { lhs.minutes < rhs.minutes }

    public var description: String { iso8601 }

    // MARK: Calendar arithmetic (Howard Hinnant's public-domain civil algorithms)

    /// 1970-01-01 was a Thursday.
    public static func weekday(ofDay day: Int) -> Weekday {
        Weekday(rawValue: floorMod(day + 4, 7) + 1)!
    }

    /// Days since 1970-01-01 for a proleptic Gregorian date.
    public static func dayIndex(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = floorDiv(y, 400)
        let yearOfEra = y - era * 400
        let shiftedMonth = (month + 9) % 12
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The date for a number of days since 1970-01-01.
    public static func civil(fromDay day: Int) -> (year: Int, month: Int, day: Int) {
        let z = day + 719_468
        let era = floorDiv(z, 146_097)
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let d = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let m = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        let y = yearOfEra + era * 400 + (m <= 2 ? 1 : 0)
        return (y, m, d)
    }

    public static func daysInMonth(year: Int, month: Int) -> Int {
        let first = dayIndex(year: year, month: month, day: 1)
        let next = month == 12 ? dayIndex(year: year + 1, month: 1, day: 1) : dayIndex(year: year, month: month + 1, day: 1)
        return next - first
    }

    // MARK: Text

    /// `yyyy-MM-ddTHH:mm:ss`, seconds always `00`.
    public var iso8601: String {
        let d = ymd
        return "\(zeroPad(d.year, 4))-\(zeroPad(d.month, 2))-\(zeroPad(d.day, 2))T\(zeroPad(hour, 2)):\(zeroPad(minute, 2)):00"
    }

    /// `yyyy-MM-dd HH:mm`, as the CSV export writes dates.
    public var dateTimeText: String {
        let d = ymd
        return "\(zeroPad(d.year, 4))-\(zeroPad(d.month, 2))-\(zeroPad(d.day, 2)) \(zeroPad(hour, 2)):\(zeroPad(minute, 2))"
    }

    /// `yyyy-MM-dd`.
    public var dateText: String {
        let d = ymd
        return "\(zeroPad(d.year, 4))-\(zeroPad(d.month, 2))-\(zeroPad(d.day, 2))"
    }

    /// Reads `yyyy-MM-dd`, `yyyy-MM-ddTHH:mm` or `yyyy-MM-ddTHH:mm:ss`, ignoring
    /// fractional seconds and any time-zone suffix.
    public init?(iso8601 text: String) {
        let bytes = Array(text.utf8.drop { $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 })
        func number(_ from: Int, _ length: Int) -> Int? {
            guard from >= 0, from + length <= bytes.count else { return nil }
            var value = 0
            for index in from..<(from + length) {
                let byte = bytes[index]
                guard byte >= 48 && byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard bytes.count >= 10, bytes[4] == 45, bytes[7] == 45,
              let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              (1...12).contains(month), day >= 1, day <= WallTime.daysInMonth(year: year, month: month)
        else { return nil }
        var hour = 0
        var minute = 0
        if bytes.count >= 16, bytes[10] == 84 || bytes[10] == 32 {
            guard let h = number(11, 2), bytes[13] == 58, let m = number(14, 2),
                  (0...24).contains(h), (0...59).contains(m), !(h == 24 && m != 0)
            else { return nil }
            hour = h
            minute = m
        }
        self.init(year: year, month: month, day: day, hour: hour, minute: minute)
    }

    /// Reads a time of day `HH:mm` or `HH:mm:ss` as minutes since midnight (0 to 1440).
    public static func minutesOfDay(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0...24).contains(h), (0...59).contains(m)
        else { return nil }
        let total = h * 60 + m
        return total <= 1440 ? total : nil
    }

    /// `HH:mm:00` for minutes since midnight. 1440 is written as `24:00:00`.
    public static func timeOfDayText(_ minutes: Int) -> String {
        "\(zeroPad(minutes / 60, 2)):\(zeroPad(minutes % 60, 2)):00"
    }
}

// MARK: - Foundation bridge (the app's UI edge only)

extension WallTime {
    /// The same wall-clock reading as a `Date` interpreted in UTC.
    public var utcDate: Date { Date(timeIntervalSince1970: TimeInterval(minutes) * 60) }

    /// The wall-clock reading of a `Date` interpreted in UTC, to the minute.
    public init(utcDate: Date) {
        self.init(minutes: Int((utcDate.timeIntervalSince1970 / 60).rounded(.down)))
    }
}
