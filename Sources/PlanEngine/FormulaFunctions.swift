// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

extension Formula {
    /// The functions a formula can use, by name in small letters: those Microsoft lists for custom fields in Project, and others of Visual Basic's that
    /// Project takes. Left out are CDec, which Project refuses; Rnd, whose numbers are others with each calculation; and TypeName and VarType, which tell kinds of
    /// number apart that are all one here.
    enum Function: String, CaseIterable, Sendable {
        case asc, cbool, cbyte, ccur, cdate, cdbl, chr, cint, clng, csng, cstr, cvar, hex, oct, str, strconv, val
        case date, dateadd, datediff, datepart, dateserial, datevalue, day, hour, isdate, minute, month, monthname, now, second, time, timer
        case timeserial, timevalue, weekday, weekdayname, year
        case projdateadd, projdateconv, projdatediff, projdatesub, projdatevalue, projdurconv, projdurvalue
        case choose, iif, isempty, iserror, isnull, isnumeric, `switch`
        case abs, atn, cos, exp, fix, int, log, round, sgn, sin, sqr, tan
        case format, formatcurrency, formatdatetime, formatnumber, formatpercent, instr, instrrev, lcase, left, len, ltrim, mid, partition, replace, right, rtrim, space
        case strcomp, string, strreverse, trim, ucase

        /// How many arguments it can have.
        var arguments: ClosedRange<Int> {
            switch self {
            case .date, .now, .time, .timer: return 0...0
            case .formatdatetime, .monthname, .projdateconv, .projdurconv, .round, .weekday: return 1...2
            case .weekdayname: return 1...3
            case .format: return 1...4
            case .formatcurrency, .formatnumber, .formatpercent: return 1...5
            case .left, .right, .string: return 2...2
            case .mid, .projdateadd, .projdatediff, .projdatesub, .strcomp, .strconv: return 2...3
            case .datepart, .instr, .instrrev: return 2...4
            case .choose, .switch: return 2...Int.max
            case .dateadd, .dateserial, .iif, .timeserial: return 3...3
            case .datediff: return 3...5
            case .replace: return 3...6
            case .partition: return 4...4
            default: return 1...1
            }
        }

        /// Whether it makes nothing of nothing. To the others nothing is a mistake.
        var passesNothing: Bool {
            switch self {
            case .abs, .cvar, .day, .fix, .hex, .hour, .instr, .instrrev, .int, .lcase, .left, .len, .ltrim, .mid, .minute, .month, .oct, .right, .rtrim, .second, .strcomp,
                 .string, .trim, .ucase, .weekday, .year: return true
            default: return false
            }
        }
    }
}

extension Formula.Working {
    typealias Value = Formula.Value

    func call(_ function: Formula.Function, _ parts: [Formula.Part]) throws -> Value {
        // IIf looks only at the side it takes. Every other function works out all it is given.
        if function == .iif { return try value(of: parts[isTrue(try value(of: parts[0])) ? 1 : 2]) }
        var given: [Value] = []
        for part in parts { given.append(try value(of: part)) }
        if function.passesNothing, given.contains(.nothing) { return .nothing }
        return try value(of: function, given)
    }

    private func value(of function: Formula.Function, _ given: [Value]) throws -> Value {
        let first = given.first ?? .number(0)
        /// An argument that has to be a whole number, and what it is when left out.
        func integer(_ index: Int, or other: Int? = nil) throws -> Int {
            guard index < given.count else { if let other { return other } else { throw Formula.NoValue() } }
            return try whole(given[index])
        }
        /// A part of a date or time, which Visual Basic takes as a small whole number.
        func part(_ index: Int) throws -> Int { Int(try whole(given[index], in: -32_768...32_767)) }
        func units(_ index: Int) throws -> [UInt16] { Array(try text(given[index]).utf16) }
        func string(_ letters: some Sequence<UInt16>) throws -> Value { .text(try limited(String(decoding: Array(letters), as: UTF16.self))) }
        /// Whether texts are told apart by capitals: only when 0 says so.
        func tellsCapitals(_ index: Int) throws -> Bool { try integer(index, or: 1) == 0 }
        /// The first day of the week: Sunday, unless an argument names another, and with 0 the region's.
        func firstDay(_ index: Int, or other: Int = 1) throws -> Weekday {
            let number = try integer(index, or: other)
            if number == 0 { return at.region.firstDayOfWeek }
            guard let day = Weekday(rawValue: number) else { throw Formula.NoValue() }
            return day
        }
        func rule(_ index: Int) throws -> Int { max(1, try integer(index, or: 1)) }
        func calendar() throws -> WorkingTime {
            guard let time = at.calendar(given.count > 2 ? try text(given[2]) : nil) else { throw Formula.NoValue() }
            return time
        }

        switch function {
        // One kind of value from another.
        case .cbool:
            if case .text(let text) = first, ["true", "false"].contains(text.lowercased()) { return .yes(text.lowercased() == "true") }
            return .yes(try number(first) != 0)
        case .cbyte: return .number(try whole(first, in: 0...255))
        case .cint: return .number(try whole(first, in: -32_768...32_767))
        case .clng: return .number(try whole(first, in: -2_147_483_648...2_147_483_647))
        case .ccur: return .number((try number(first) * 10_000).rounded(.toNearestOrEven) / 10_000)
        case .cdbl: return .number(try number(first))
        case .csng: return .number(DecimalDigits(try number(first), significant: 7).number)
        case .cstr: return .text(try text(first))
        case .cvar: return first
        case .cdate: return .date(try date(first))
        case .hex, .oct:
            let number = Int(try whole(first, in: -2_147_483_648...4_294_967_295))
            return .text(String(number < 0 ? number + 4_294_967_296 : number, radix: function == .hex ? 16 : 8, uppercase: true))
        case .str:
            // A number above 0 has a space where the sign would be, and there is no 0 before the point.
            var text = Formula.text(try number(first), .dayFirst)
            if text.hasPrefix("0.") || text.hasPrefix("-0.") { text = text.replacingOccurrences(of: "0.", with: ".", range: text.range(of: "0.")) }
            return .text(text.hasPrefix("-") ? text : " " + text)
        case .val: return .number(Formula.leadingNumber(of: try text(first)))
        case .asc:
            guard let letter = try text(first).first, let byte = String(letter).data(using: .windowsCP1252, allowLossyConversion: true)?.first else { throw Formula.NoValue() }
            return .number(Double(byte))
        case .chr:
            let byte = UInt8(try whole(first, in: 0...255))
            return .text(String(data: Data([byte]), encoding: .windowsCP1252) ?? "")
        case .strconv:
            let text = try text(first)
            switch try integer(1) {
            case 1: return .text(text.uppercased())
            case 2: return .text(text.lowercased())
            case 3: return .text(Formula.proper(text))
            default: throw Formula.NoValue()
            }

        // Dates.
        case .now: return .date(Formula.seconds(at.now))
        case .date: return .date(at.now.rounded(.down))
        case .time: return .date(Formula.seconds(at.now - at.now.rounded(.down)))
        case .timer: return .number(((at.now - at.now.rounded(.down)) * 8_640_000).rounded() / 100)
        case .isdate:
            if case .text(let text) = first { return .yes(at.region.date(in: text, today: at.now) != nil) }
            return .yes(first.isAnyDate)
        case .datevalue: return .date(try date(first).rounded(.down))
        case .timevalue:
            let days = try date(first)
            return .date(Formula.seconds(days - days.rounded(.down)))
        case .dateserial:
            let year = Region.year(try part(0)), months = year * 12 + (try part(1)) - 1, from = floorDiv(months, 12)
            guard (0...10_000).contains(from) else { throw Formula.NoValue() }
            return .date(try known(Double(WallTime.dayIndex(year: from, month: floorMod(months, 12) + 1, day: 1) + (try part(2)) - 1 + Formula.firstDay)))
        case .timeserial: return .date(Double((try part(0)) * 3600 + (try part(1)) * 60 + (try part(2))) / 86_400)
        case .day: return .number(Double(try moment(first).date.day))
        case .month: return .number(Double(try moment(first).date.month))
        case .year: return .number(Double(try moment(first).date.year))
        case .hour: return .number(Double(try moment(first).hour))
        case .minute: return .number(Double(try moment(first).minute))
        case .second: return .number(Double(try moment(first).second % 60))
        case .weekday: return .number(Double(Moment.daysIntoWeek(try moment(first).day, from: try firstDay(1)) + 1))
        case .monthname, .weekdayname:
            let isMonth = function == .monthname, isShort = given.count > 1 && isTrue(given[1]), number = try integer(0)
            guard (1...(isMonth ? 12 : 7)).contains(number) else { throw Formula.NoValue() }
            if isMonth { return .text((isShort ? at.region.shortMonthNames : at.region.monthNames)[number - 1]) }
            // The first is the region's first day, not Sunday.
            let day = (number - 1 + (try firstDay(2, or: 0)).rawValue - 1) % 7
            return .text((isShort ? at.region.shortDayNames : at.region.dayNames)[day])
        case .dateadd: return .date(try known(try later(try moment(given[2]), by: try number(given[1]).rounded(.towardZero), try text(first)).days))
        case .datediff:
            return .number(Double(try between(try moment(given[1]), try moment(given[2]), try text(first), firstDay: try firstDay(3))))
        case .datepart:
            let moment = try moment(given[1]), date = moment.date
            switch try text(first).lowercased() {
            case "yyyy": return .number(Double(date.year))
            case "q": return .number(Double((date.month + 2) / 3))
            case "m": return .number(Double(date.month))
            case "y": return .number(Double(moment.dayOfYear))
            case "d": return .number(Double(date.day))
            case "w": return .number(Double(Moment.daysIntoWeek(moment.day, from: try firstDay(2)) + 1))
            case "ww": return .number(Double(moment.week(from: try firstDay(2), rule: try rule(3))))
            case "h": return .number(Double(moment.hour))
            case "n": return .number(Double(moment.minute))
            case "s": return .number(Double(moment.second % 60))
            default: throw Formula.NoValue()
            }

        // Project's own.
        case .projdateadd, .projdatesub:
            let start = try projectDate(first), length = try length(given[1]), time = length.isElapsed ? .elapsed() : try calendar()
            return .at(time.addWorking(start, function == .projdatesub ? -length.minutes : length.minutes))
        case .projdatediff: return .number(Double(try calendar().workingMinutes(from: try projectDate(first), to: try projectDate(given[1]))))
        case .projdateconv:
            let format = try integer(1, or: 255), days = first == .noDate ? Formula.never : try date(first)
            guard Value.date(days).isProjectDate else { return .text("NA") }
            guard let text = at.region.text(ofDate: days, format: format == 255 ? at.region.dateFormat : format) else { throw Formula.NoValue() }
            return .text(text)
        case .projdatevalue:
            if case .text(let text) = first, text.trimmingCharacters(in: .whitespaces).uppercased() == "NA" { return .noDate }
            if first == .noDate { return first }
            let own = Value.date(try date(first))
            guard own.isProjectDate else { throw Formula.NoValue() }
            return own
        case .projdurconv:
            let code = try integer(1, or: DurationFormatCode.of(PlanDuration(minutes: 0, unit: at.durationUnit)).code), format = DurationFormatCode(code: code)
            return .text(PlanDuration(minutes: Int(try whole(first, in: -1e12...1e12)), unit: format.unit, isElapsed: format.isElapsed, isEstimated: format.isEstimated).formatted(at.sizes))
        case .projdurvalue: return .number(Double(try length(.text(try text(first))).minutes))

        // One of several.
        case .iif: return given[isTrue(first) ? 1 : 2]
        case .choose:
            // The number is cut off, not rounded.
            let index = try number(first).rounded(.towardZero)
            return index >= 1 && index < Double(given.count) ? given[Int(index)] : .nothing
        case .switch: return stride(from: 0, to: given.count - 1, by: 2).first { isTrue(given[$0]) }.map { given[$0 + 1] } ?? .nothing
        case .isnumeric:
            switch first {
            case .number, .yes: return .yes(true)
            case .date, .nothing: return .yes(false)
            case .text(let text): return .yes(at.region.amount(in: text) != nil)
            }
        case .isnull: return .yes(first == .nothing)
        // No field is ever empty, and a part without a value leaves the whole formula without one.
        case .isempty, .iserror: return .yes(false)

        // Numbers.
        case .abs: return .number(Swift.abs(try number(first)))
        case .atn: return .number(Foundation.atan(try number(first)))
        case .cos: return .number(Foundation.cos(try number(first)))
        case .exp: return .number(try finite(Foundation.exp(try number(first))))
        case .log: return .number(try finite(Foundation.log(try number(first))))
        case .sgn:
            let number = try number(first)
            return .number(number > 0 ? 1 : number < 0 ? -1 : 0)
        case .sin: return .number(Foundation.sin(try number(first)))
        case .sqr: return .number(try finite(try number(first).squareRoot()))
        case .tan: return .number(try finite(Foundation.tan(try number(first))))
        case .fix, .int:
            let whole = try number(first).rounded(function == .fix ? .towardZero : .down)
            return first.isAnyDate && first != .noDate ? .date(whole) : .number(whole)
        case .round:
            let places = try integer(1, or: 0), number = try number(first)
            guard (0...22).contains(places) else { throw Formula.NoValue() }
            let share = pow(10, Double(places)), shifted = number * share
            return .number(shifted.isFinite ? shifted.rounded(.toNearestOrEven) / share : number)

        // Texts.
        case .format:
            if first == .nothing { return .text("") }
            return .text(try limited(try format(first, given.count > 1 ? try text(given[1]) : "", firstDay: try firstDay(2), rule: try rule(3))))
        case .formatcurrency, .formatnumber, .formatpercent: return .text(try formatted(function, given))
        case .formatdatetime:
            let days = try date(first), moment = Moment(days)
            switch try integer(1, or: 0) {
            case 0: return .text(at.region.text(ofDate: days))
            case 1: return .text(at.region.text(moment, at.region.longDate))
            case 2: return .text(at.region.text(moment, at.region.shortDate))
            case 3: return .text(at.region.text(moment, at.region.longTime))
            case 4: return .text(at.region.text(moment, "hh:nn"))
            default: throw Formula.NoValue()
            }
        case .len: return .number(Double(try units(0).count))
        case .lcase: return .text(try text(first).lowercased())
        case .ucase: return .text(try text(first).uppercased())
        case .left: return try string(try units(0).prefix(try count(given[1])))
        case .right: return try string(try units(0).suffix(try count(given[1])))
        case .mid:
            let from = try integer(1)
            guard from > 0 else { throw Formula.NoValue() }
            let rest = try units(0).dropFirst(from - 1)
            return try string(given.count > 2 ? rest.prefix(try count(given[2])) : rest)
        case .trim, .ltrim, .rtrim:
            var letters = try units(0)[...]
            if function != .rtrim { letters = letters.drop { $0 == 32 } }
            if function != .ltrim { while letters.last == 32 { letters.removeLast() } }
            return try string(letters)
        case .space: return try string(repeatElement(32, count: try count(first, upTo: Formula.longestText)))
        case .string:
            let count = try count(first, upTo: Formula.longestText)
            guard let letter = given[1].isText ? try units(1).first : UInt16(clamping: try integer(1)) else { throw Formula.NoValue() }
            return try string(repeatElement(letter, count: count))
        case .strcomp:
            let isExact = try tellsCapitals(2), one = try text(first), other = try text(given[1])
            return .number(Double(isExact ? Formula.order(one, other) : Formula.order(one.lowercased(), other.lowercased())))
        case .instr:
            // The place to begin at comes first, and can be left out.
            let own = given.count > 2 ? 1 : 0, from = own == 1 ? try integer(0) : 1
            guard from > 0 else { throw Formula.NoValue() }
            let isExact = try tellsCapitals(3), all = try letters(given[own], isExact), sought = try letters(given[own + 1], isExact)
            guard from <= all.count else { return .number(0) }
            return .number(Double((Formula.place(of: sought, in: all, from: from - 1) ?? -1) + 1))
        case .instrrev:
            // The place it has to end at or before; -1 is the end.
            let from = try integer(2, or: -1), isExact = try tellsCapitals(3), all = try letters(first, isExact), sought = try letters(given[1], isExact)
            guard from > 0 || from == -1 else { throw Formula.NoValue() }
            let end = from == -1 ? all.count : from, last = end - sought.count
            guard end > 0, end <= all.count, last >= 0 else { return .number(0) }
            if sought.isEmpty { return .number(Double(end)) }
            return .number(Double(((0...last).last { all[$0..<($0 + sought.count)].elementsEqual(sought) } ?? -1) + 1))
        case .strreverse: return .text(String(try text(first).reversed()))
        case .partition:
            let number = try integer(0), start = try integer(1), stop = try integer(2), step = try integer(3)
            guard start >= 0, stop > start, step > 0 else { throw Formula.NoValue() }
            let width = max(String(start - 1).count, String(stop + 1).count)
            func side(_ number: Int?) -> String {
                let digits = number.map(String.init) ?? ""
                return String(repeating: " ", count: width - digits.count) + digits
            }
            if number < start { return .text(side(nil) + ":" + side(start - 1)) }
            if number > stop { return .text(side(stop + 1) + ":" + side(nil)) }
            let from = number - (number - start) % step
            return .text(side(from) + ":" + side(min(from + step - 1, stop)))
        case .replace:
            let from = try integer(3, or: 1), most = try integer(4, or: -1), isExact = try tellsCapitals(5)
            guard from > 0, most >= -1 else { throw Formula.NoValue() }
            let all = try units(0), folded = try letters(first, isExact), sought = try letters(given[1], isExact), other = try units(2)
            // Lower case can have other lengths than capitals, in a few languages.
            guard folded.count == all.count else { throw Formula.NoValue() }
            var out: [UInt16] = [], place = from - 1, done = 0
            guard place < all.count else { return .text("") }
            while !sought.isEmpty, most < 0 || done < most, let next = Formula.place(of: sought, in: folded, from: place) {
                out += all[place..<next] + other
                place = next + sought.count
                done += 1
                if out.count > Formula.longestText { throw Formula.NoValue() }
            }
            return try string(out + all[place...])
        }
    }

    // MARK: Arguments

    /// A number that has to be a whole one: a half goes to the even one.
    private func whole(_ value: Value, in range: ClosedRange<Double>) throws -> Double {
        let whole = try number(value).rounded(.toNearestOrEven)
        guard range.contains(whole) else { throw Formula.NoValue() }
        return whole
    }

    private func whole(_ value: Value) throws -> Int { Int(try whole(value, in: -1e9...1e9)) }

    /// How many characters: none less than none.
    private func count(_ value: Value, upTo most: Int = 1_000_000_000) throws -> Int { Int(try whole(value, in: 0...Double(most))) }

    private func letters(_ value: Value, _ isExact: Bool) throws -> [UInt16] { Array((isExact ? try text(value) : try text(value).lowercased()).utf16) }

    private func moment(_ value: Value) throws -> Moment { Moment(try date(value)) }

    /// A date that calendars have.
    private func projectDate(_ value: Value) throws -> WallTime {
        guard let time = Value.date(try date(value)).time, Region.projectDates.contains(time.dayIndex) else { throw Formula.NoValue() }
        return time
    }

    /// A length of time: minutes, or a text such as 2d.
    private func length(_ value: Value) throws -> PlanDuration {
        guard case .text(let text) = value else { return PlanDuration(minutes: Int(try whole(value, in: -1e9...1e9))) }
        guard let length = PlanDuration.parse(text, sizes: at.sizes, defaultUnit: at.durationUnit), Swift.abs(length.minutes) < 1_000_000_000 else { throw Formula.NoValue() }
        return length
    }

    // MARK: Dates

    /// Moves a date by so many of Visual Basic's intervals. Months keep the day, or take the last one of a shorter month.
    private func later(_ moment: Moment, by number: Double, _ interval: String) throws -> Moment {
        guard Swift.abs(number) < 1e12 else { throw Formula.NoValue() }
        let count = Int(number)
        var out = moment
        func add(months: Int) throws {
            let date = moment.date, all = date.year * 12 + date.month - 1 + months, year = floorDiv(all, 12), month = floorMod(all, 12) + 1
            guard (100...9999).contains(year) else { throw Formula.NoValue() }
            out.day = WallTime.dayIndex(year: year, month: month, day: min(date.day, WallTime.daysInMonth(year: year, month: month)))
        }
        func add(seconds: Int) {
            let all = moment.day * 86_400 + moment.second + seconds
            (out.day, out.second) = (floorDiv(all, 86_400), floorMod(all, 86_400))
        }
        switch interval.lowercased() {
        case "yyyy", "q", "m":
            guard Swift.abs(count) < 200_000 else { throw Formula.NoValue() }
            try add(months: count * (interval.lowercased() == "m" ? 1 : interval.lowercased() == "q" ? 3 : 12))
        case "y", "d", "w": out.day += count
        case "ww": out.day += count * 7
        case "h": add(seconds: count * 3600)
        case "n": add(seconds: count * 60)
        case "s": add(seconds: count)
        default: throw Formula.NoValue()
        }
        return out
    }

    /// How many intervals lie between two dates: how often one begins, except for w, which counts whole weeks.
    private func between(_ start: Moment, _ end: Moment, _ interval: String, firstDay: Weekday) throws -> Int {
        func seconds(_ moment: Moment) -> Int { moment.day * 86_400 + moment.second }
        func boundaries(_ length: Int) -> Int { floorDiv(seconds(end), length) - floorDiv(seconds(start), length) }
        let from = start.date, to = end.date
        switch interval.lowercased() {
        case "yyyy": return to.year - from.year
        case "q": return (to.year * 4 + (to.month - 1) / 3) - (from.year * 4 + (from.month - 1) / 3)
        case "m": return (to.year * 12 + to.month) - (from.year * 12 + from.month)
        case "y", "d": return end.day - start.day
        case "w": return (end.day - start.day) / 7
        case "ww": return ((end.day - Moment.daysIntoWeek(end.day, from: firstDay)) - (start.day - Moment.daysIntoWeek(start.day, from: firstDay))) / 7
        case "h": return boundaries(3600)
        case "n": return boundaries(60)
        case "s": return boundaries(1)
        default: throw Formula.NoValue()
        }
    }
}

extension Formula {
    /// Where `sought` begins in `all`, from a place on.
    static func place(of sought: [UInt16], in all: [UInt16], from: Int) -> Int? {
        guard !sought.isEmpty else { return from }
        guard all.count - from >= sought.count else { return nil }
        return (from...(all.count - sought.count)).first { all[$0] == sought[0] && all[$0..<($0 + sought.count)].elementsEqual(sought) }
    }

    /// Each word with a capital, and small letters after it.
    static func proper(_ text: String) -> String {
        var out = "", isFirst = true
        for letter in text {
            out += isFirst ? letter.uppercased() : letter.lowercased()
            isFirst = letter.isWhitespace
        }
        return out
    }

    /// The number a text begins with, for Val: spaces don't count, and what can't be a number ends it. It always has a point.
    static func leadingNumber(of text: String) -> Double {
        let letters = Array(text.utf8.filter { $0 != 32 && $0 != 9 && $0 != 10 && $0 != 13 })
        if letters.count > 2, letters[0] == UInt8(ascii: "&"), let radix = [UInt8(ascii: "H"): 16, UInt8(ascii: "O"): 8][letters[1] & 0xDF] {
            var number = 0.0
            for letter in letters[2...] {
                guard let digit = Int(String(UnicodeScalar(letter)), radix: radix) else { break }
                number = number * Double(radix) + Double(digit)
            }
            return number
        }
        var end = 0, hasPoint = false, hasDigit = false
        func isDigit(_ index: Int) -> Bool { letters.indices.contains(index) && letters[index] >= 48 && letters[index] <= 57 }
        if let sign = letters.first, sign == UInt8(ascii: "-") || sign == UInt8(ascii: "+") { end = 1 }
        while end < letters.count {
            if isDigit(end) { hasDigit = true } else if letters[end] == UInt8(ascii: "."), !hasPoint { hasPoint = true } else { break }
            end += 1
        }
        guard hasDigit else { return 0 }
        if end < letters.count, letters[end] & 0xDF == UInt8(ascii: "E") || letters[end] & 0xDF == UInt8(ascii: "D") {
            let sign = letters.indices.contains(end + 1) && (letters[end + 1] == UInt8(ascii: "-") || letters[end + 1] == UInt8(ascii: "+")) ? 1 : 0
            if isDigit(end + 1 + sign) {
                var last = end + 1 + sign
                while isDigit(last) { last += 1 }
                end = last
            }
        }
        let number = Double(String(decoding: letters[..<end], as: UTF8.self).replacingOccurrences(of: "d", with: "e", options: .caseInsensitive)) ?? 0
        return number.isFinite ? number : 0
    }
}
