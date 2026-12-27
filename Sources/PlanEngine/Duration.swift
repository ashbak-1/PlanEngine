// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// The unit a duration or lag is shown in.
public enum TimeUnit: String, CaseIterable, Sendable, Hashable {
    case minutes, hours, days, weeks, months
}

/// How long a day, week and month are in a plan (SPEC 2.2).
public struct UnitSizes: Hashable, Sendable {
    public var minutesPerDay: Int
    public var minutesPerWeek: Int
    public var daysPerMonth: Int

    public init(minutesPerDay: Int = 480, minutesPerWeek: Int = 2400, daysPerMonth: Int = 20) {
        self.minutesPerDay = minutesPerDay
        self.minutesPerWeek = minutesPerWeek
        self.daysPerMonth = daysPerMonth
    }

    /// Minutes in one of `unit`, on the working clock or the 24 x 7 clock.
    public func minutes(per unit: TimeUnit, elapsed: Bool) -> Int {
        if elapsed {
            switch unit {
            case .minutes: return 1
            case .hours: return 60
            case .days: return 1440
            case .weeks: return 10_080
            case .months: return 43_200
            }
        }
        switch unit {
        case .minutes: return 1
        case .hours: return 60
        case .days: return max(1, minutesPerDay)
        case .weeks: return max(1, minutesPerWeek)
        case .months: return max(1, minutesPerDay * daysPerMonth)
        }
    }
}

/// A task duration or a link lag: minutes plus how it is shown.
public struct PlanDuration: Hashable, Sendable {
    /// Working minutes, or elapsed minutes when `isElapsed`. Negative for a lead.
    public var minutes: Int
    public var unit: TimeUnit
    public var isElapsed: Bool
    public var isEstimated: Bool

    public init(minutes: Int, unit: TimeUnit = .days, isElapsed: Bool = false, isEstimated: Bool = false) {
        self.minutes = minutes
        self.unit = unit
        self.isElapsed = isElapsed
        self.isEstimated = isEstimated
    }

    public static let zero = PlanDuration(minutes: 0)

    /// A whole number of working days.
    public static func days(_ count: Double, sizes: UnitSizes = UnitSizes()) -> PlanDuration {
        PlanDuration(minutes: Int(rounding: count * Double(sizes.minutesPerDay)), unit: .days)
    }

    /// The value in its own unit, for example 2.5 for two and a half days.
    public func value(_ sizes: UnitSizes) -> Double {
        Double(minutes) / Double(sizes.minutes(per: unit, elapsed: isElapsed))
    }

    /// "5 days", "1 day?", "2.5 hrs", "3 edays".
    public func formatted(_ sizes: UnitSizes) -> String {
        let amount = self.value(sizes)
        let singular = abs(abs(amount) - 1) < 0.000_001
        let label: String
        switch unit {
        case .minutes: label = singular ? "min" : "mins"
        case .hours: label = singular ? "hr" : "hrs"
        case .days: label = singular ? "day" : "days"
        case .weeks: label = singular ? "wk" : "wks"
        case .months: label = singular ? "mon" : "mons"
        }
        return "\(PlanDuration.numberText(amount)) \(isElapsed ? "e" : "")\(label)\(isEstimated ? "?" : "")"
    }

    /// "2d", "4h", "15m", "1w", "3mo", "2ed", as link lags are written in the CSV.
    public func compact(_ sizes: UnitSizes) -> String {
        let suffix: String
        switch unit {
        case .minutes: suffix = "m"
        case .hours: suffix = "h"
        case .days: suffix = "d"
        case .weeks: suffix = "w"
        case .months: suffix = "mo"
        }
        return "\(PlanDuration.numberText(self.value(sizes)))\(isElapsed ? "e" : "")\(suffix)\(isEstimated ? "?" : "")"
    }

    /// A number with up to two decimals and no trailing zeros.
    static func numberText(_ value: Double) -> String {
        let hundredths = Int(rounding: abs(value) * 100)
        let whole = hundredths / 100
        let fraction = hundredths % 100
        let sign = value < 0 && hundredths != 0 ? "-" : ""
        if fraction == 0 { return "\(sign)\(whole)" }
        if fraction % 10 == 0 { return "\(sign)\(whole).\(fraction / 10)" }
        return "\(sign)\(whole).\(zeroPad(fraction, 2))"
    }

    /// Reads what a person types: a number, an optional unit (m, h, d, w, mo
    /// and their longer spellings), an optional `e` prefix for elapsed and an
    /// optional trailing `?`. A bare number is in `defaultUnit` (SPEC 2.2).
    public static func parse(_ text: String, sizes: UnitSizes, defaultUnit: TimeUnit = .days) -> PlanDuration? {
        var compactText = String(text.lowercased().filter { !$0.isWhitespace })
        var estimated = false
        if compactText.hasSuffix("?") {
            estimated = true
            compactText.removeLast()
        }
        var numberPart = ""
        var rest = Substring(compactText)
        while let first = rest.first, first.isNumber || first == "." || first == "," || (first == "-" && numberPart.isEmpty) {
            numberPart.append(first == "," ? "." : first)
            rest = rest.dropFirst()
        }
        guard let value = Double(numberPart), value.isFinite else { return nil }
        var unitText = String(rest)
        var elapsed = false
        if unitText.count > 1, unitText.hasPrefix("e") {
            elapsed = true
            unitText.removeFirst()
        }
        let unit: TimeUnit
        switch unitText {
        case "": unit = defaultUnit
        case "m", "min", "mins", "minute", "minutes": unit = .minutes
        case "h", "hr", "hrs", "hour", "hours": unit = .hours
        case "d", "dy", "day", "days": unit = .days
        case "w", "wk", "wks", "week", "weeks": unit = .weeks
        case "mo", "mon", "mons", "month", "months": unit = .months
        default: return nil
        }
        let minutes = Int(rounding: value * Double(sizes.minutes(per: unit, elapsed: elapsed)))
        return PlanDuration(minutes: minutes, unit: unit, isElapsed: elapsed, isEstimated: estimated)
    }
}

/// Project XML's `DurationFormat` and `LagFormat` codes (SPEC 2.2).
public struct DurationFormatCode: Hashable, Sendable {
    public var unit: TimeUnit
    public var isElapsed: Bool
    public var isEstimated: Bool
    /// Formats 19 and 20 (percent of the predecessor's duration).
    public var isPercent: Bool

    public init(unit: TimeUnit, isElapsed: Bool, isEstimated: Bool, isPercent: Bool = false) {
        self.unit = unit
        self.isElapsed = isElapsed
        self.isEstimated = isEstimated
        self.isPercent = isPercent
    }

    /// Decodes a format code. Null formats (21, 53) and unknown codes read as days.
    public init(code: Int) {
        let estimated = code >= 35 && code <= 53
        let base = estimated ? code - 32 : code
        switch base {
        case 3: self.init(unit: .minutes, isElapsed: false, isEstimated: estimated)
        case 4: self.init(unit: .minutes, isElapsed: true, isEstimated: estimated)
        case 5: self.init(unit: .hours, isElapsed: false, isEstimated: estimated)
        case 6: self.init(unit: .hours, isElapsed: true, isEstimated: estimated)
        case 8: self.init(unit: .days, isElapsed: true, isEstimated: estimated)
        case 9: self.init(unit: .weeks, isElapsed: false, isEstimated: estimated)
        case 10: self.init(unit: .weeks, isElapsed: true, isEstimated: estimated)
        case 11: self.init(unit: .months, isElapsed: false, isEstimated: estimated)
        case 12: self.init(unit: .months, isElapsed: true, isEstimated: estimated)
        case 19: self.init(unit: .days, isElapsed: false, isEstimated: estimated, isPercent: true)
        case 20: self.init(unit: .days, isElapsed: true, isEstimated: estimated, isPercent: true)
        default: self.init(unit: .days, isElapsed: false, isEstimated: estimated)
        }
    }

    public var code: Int {
        var base: Int
        switch (unit, isElapsed) {
        case (.minutes, false): base = 3
        case (.minutes, true): base = 4
        case (.hours, false): base = 5
        case (.hours, true): base = 6
        case (.days, false): base = 7
        case (.days, true): base = 8
        case (.weeks, false): base = 9
        case (.weeks, true): base = 10
        case (.months, false): base = 11
        case (.months, true): base = 12
        }
        if isPercent { base = isElapsed ? 20 : 19 }
        return isEstimated ? base + 32 : base
    }

    public static func of(_ duration: PlanDuration) -> DurationFormatCode {
        DurationFormatCode(unit: duration.unit, isElapsed: duration.isElapsed, isEstimated: duration.isEstimated)
    }
}

/// XML Schema `xsd:duration` values, as Project XML stores durations and work.
public enum XSDDuration {
    /// Reads `PT40H0M0S`, `P1DT2H`, `-PT8H` and similar, to whole minutes. Project writes less than nothing as `PT-8H0M0S`.
    /// Days count as 24 hours; years and months as 365 and 30 days.
    public static func minutes(_ text: String) -> Int? {
        exactMinutes(text).map { Int(rounding: $0) }
    }

    /// The same with the seconds kept, as a share of a minute.
    public static func exactMinutes(_ text: String) -> Double? {
        var negative = false, begun = false, inTime = false, sawComponent = false
        var total = 0.0
        /// The number being read, its sign, and the value of its next decimal place once past the point.
        var number = 0.0, sign = 1.0, digits = 0, place = 0.0
        for byte in text.utf8 {
            switch byte {
            case 32, 9, 10, 13: continue
            case UInt8(ascii: "-") where !begun && !negative: negative = true
            case UInt8(ascii: "P") where !begun: begun = true
            case _ where !begun: return nil
            case UInt8(ascii: "-") where digits == 0 && sign == 1: sign = -1
            case UInt8(ascii: "T"):
                guard digits == 0, !inTime else { return nil }
                inTime = true
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                let digit = Double(byte - UInt8(ascii: "0"))
                if place > 0 {
                    number += digit * place
                    place /= 10
                } else {
                    number = number * 10 + digit
                }
                digits += 1
            case UInt8(ascii: "."):
                guard place == 0 else { return nil }
                place = 0.1
            default:
                guard digits > 0 else { return nil }
                number *= sign
                switch (byte, inTime) {
                case (UInt8(ascii: "Y"), false): total += number * 525_600
                case (UInt8(ascii: "M"), false): total += number * 43_200
                case (UInt8(ascii: "W"), false): total += number * 10_080
                case (UInt8(ascii: "D"), false): total += number * 1440
                case (UInt8(ascii: "H"), true): total += number * 60
                case (UInt8(ascii: "M"), true): total += number
                case (UInt8(ascii: "S"), true): total += number / 60
                default: return nil
                }
                (number, sign, digits, place, sawComponent) = (0, 1, 0, 0, true)
            }
        }
        guard digits == 0, sawComponent else { return nil }
        return negative ? -total : total
    }

    /// `PT{h}H{m}M0S`, and less than nothing as Project writes it: `PT-1H-30M0S`.
    public static func text(minutes: Int) -> String { "PT\(minutes / 60)H\(minutes % 60)M0S" }

    /// The same with parts of a minute, to a hundredth of a second as Project writes them: `PT0H0M17.28S`. `parts` is how many a second has.
    static func text(exactMinutes minutes: Double, parts: Int = 100) -> String {
        let all = Int(rounding: minutes * Double(60 * parts)), minute = all / (60 * parts), rest = all % (60 * parts)
        return "PT\(minute / 60)H\(minute % 60)M\(XMLItem.numberText(Double(rest) / Double(parts)))S"
    }
}
