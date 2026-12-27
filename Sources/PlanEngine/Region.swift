// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// How dates and numbers are written where a plan is read: whether the day or the month comes first, names, separators. Formulas
/// read and write texts by it (SPEC 5.12). Project asks Windows and saves nothing of it in its files, so whoever opens a plan has to say.
public struct Region: Hashable, Sendable {
    /// In the letters of Visual Basic's Format: `d/mm/yyyy`. Minutes are `n`.
    public var shortDate = "d/mm/yyyy"
    public var longDate = "dddd, d mmmm yyyy"
    public var shortTime = "h:nn AM/PM"
    public var longTime = "h:nn:ss AM/PM"
    public var monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    public var shortMonthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    /// From Sunday.
    public var dayNames = Weekday.allCases.map(\.name)
    public var shortDayNames = Weekday.allCases.map(\.shortName)
    public var decimalSeparator = "."
    public var groupingSeparator = ","
    public var currencySymbol = "$"
    /// Where that stands, as in Project's files: 0 before the amount and 1 after it, 2 and 3 the same with a space between them.
    public var currencySymbolPosition = 0
    public var firstDayOfWeek = Weekday.monday
    /// How a date is written in a text field, as one of Project's numbered formats (`PjDateFormat`): 9 is Mon 4/01/27.
    public var dateFormat = 9

    public init() {}

    /// As in Australia and Britain: 4/01/2027 is 4 January.
    public static let dayFirst = Region()

    /// As in the United States: 1/4/2027 is 4 January.
    public static let monthFirst: Region = {
        var out = Region()
        out.shortDate = "m/d/yyyy"
        out.longDate = "dddd, mmmm d, yyyy"
        out.firstDayOfWeek = .sunday
        return out
    }()

    /// 2027-01-04, which is read the same everywhere.
    static let yearFirst: Region = {
        var out = Region()
        out.shortDate = "yyyy-mm-dd"
        out.longTime = "hh:nn:ss"
        return out
    }()

    /// The region of a locale. Dates are always of the Gregorian calendar, as in Project.
    public init(_ locale: Locale) {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        func pattern(_ date: DateFormatter.Style, _ time: DateFormatter.Style) -> String {
            formatter.dateStyle = date
            formatter.timeStyle = time
            return Region.pattern(formatter.dateFormat ?? "")
        }
        shortDate = pattern(.short, .none)
        longDate = pattern(.full, .none)
        shortTime = pattern(.none, .short)
        longTime = pattern(.none, .medium)
        // The three letters that Windows and Project have for months in English; elsewhere some have four.
        if locale.language.languageCode?.identifier != "en" {
            if let names = formatter.standaloneMonthSymbols, names.count == 12 { monthNames = names }
            if let names = formatter.shortStandaloneMonthSymbols, names.count == 12 { shortMonthNames = names }
            if let names = formatter.standaloneWeekdaySymbols, names.count == 7 { dayNames = names }
            if let names = formatter.shortStandaloneWeekdaySymbols, names.count == 7 { shortDayNames = names }
        }
        decimalSeparator = locale.decimalSeparator ?? "."
        groupingSeparator = locale.groupingSeparator ?? ","
        currencySymbol = locale.currencySymbol ?? "$"
        let money = NumberFormatter()
        money.locale = locale
        money.numberStyle = .currency
        // Such as ¤#,##0.00 and #,##0.00 ¤.
        let format = money.positiveFormat ?? "", symbol = format.firstIndex(of: "¤") ?? format.startIndex
        currencySymbolPosition = (symbol < format.firstIndex { "#0".contains($0) } ?? format.endIndex ? 0 : 1) + (format.contains(where: \.isWhitespace) ? 2 : 0)
        firstDayOfWeek = Weekday(rawValue: locale.calendar.firstWeekday) ?? .monday
    }

    /// Unicode's letters for a date (`d MMM y, h:mm a`) as Visual Basic's.
    private static func pattern(_ unicode: String) -> String {
        var out = "", rest = Substring(unicode)
        while let letter = rest.first {
            let run = rest.prefix { $0 == letter }.count
            rest = rest.dropFirst(run)
            switch letter {
            case "y": out += "yyyy"
            case "M", "L": out += String(repeating: "m", count: run)
            case "d": out += String(repeating: "d", count: min(run, 2))
            case "E", "c": out += run > 3 ? "dddd" : "ddd"
            case "h", "K": out += String(repeating: "h", count: run)
            case "H", "k": out += String(repeating: "h", count: run)
            case "m": out += "nn"
            case "s": out += "ss"
            case "a", "b", "B": out += "AM/PM"
            case "'":
                // Two apostrophes are one; what stands between them otherwise is a text.
                if run % 2 == 0 { out += String(repeating: "'", count: run / 2); continue }
                let text = rest.prefix { $0 != "'" }
                out += "\"\(text)\""
                rest = rest.dropFirst(text.count + 1)
            case _ where letter.isWhitespace: out += " "
            // Letters that mean nothing here, and marks for the direction of writing.
            case _ where letter.isLetter || letter.unicodeScalars.allSatisfy { $0.properties.generalCategory == .format }: break
            default: out += String(repeating: letter, count: run)
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    // MARK: What the short date tells

    /// The parts of a date in the order the short one has them.
    enum DatePart: Character { case day = "d", month = "m", year = "y" }

    var order: [DatePart] {
        var out: [DatePart] = []
        for letter in shortDate { if let part = DatePart(rawValue: letter), !out.contains(part) { out.append(part) } }
        return out.count == 3 ? out : [.day, .month, .year]
    }

    var isMonthFirst: Bool { order.first == .month }

    /// What stands between the numbers of a date.
    var dateSeparator: String { shortDate.first { !$0.isLetter }.map(String.init) ?? "/" }

    /// The short date with two digits for the year.
    private var shorterDate: String { shortDate.replacingOccurrences(of: "yyyy", with: "yy") }

    /// The short date without its year.
    private var dayAndMonth: String {
        String(shortDate.filter { $0 != "y" }).trimmingCharacters(in: CharacterSet.letters.inverted)
    }

    /// A pattern for an amount as one for a sum of money.
    func pattern(ofMoney amount: String) -> String {
        let symbol = NumberPattern.literal(currencySymbol), space = currencySymbolPosition > 1 ? " " : ""
        return currencySymbolPosition % 2 == 0 ? symbol + space + amount : amount + space + symbol
    }

    // MARK: Dates as text

    /// As & joins a date to a text: with its time, unless that is midnight, and a time without a day by itself.
    func text(ofDate days: Double) -> String {
        let moment = Moment(days)
        if days >= 0 && days < 1 { return text(moment, longTime) }
        return moment.second == 0 ? text(moment, shortDate) : text(moment, shortDate) + " " + text(moment, longTime)
    }

    /// In one of Project's formats (`PjDateFormat`), or nil if it has none with this number.
    func text(ofDate days: Double, format: Int) -> String? {
        let moment = Moment(days), isMonthFirst = isMonthFirst
        let day = isMonthFirst ? "mmm d" : "d mmm", longDay = isMonthFirst ? "mmmm d" : "d mmmm", comma = isMonthFirst ? "," : ""
        let pattern: String
        switch format {
        case 0: pattern = "\(shorterDate) \(shortTime)"
        case 1: pattern = shorterDate
        case 2: pattern = "\(longDay)\(comma) yyyy \(shortTime)"
        case 3: pattern = "\(longDay)\(comma) yyyy"
        case 4: pattern = "\(day) \(shortTime)"
        case 5: pattern = "\(day)\(comma) 'yy"
        case 6: pattern = longDay
        case 7: pattern = day
        case 8: pattern = "ddd \(shorterDate) \(shortTime)"
        case 9: pattern = "ddd \(shorterDate)"
        case 10: pattern = "ddd \(day)\(comma) 'yy"
        case 11: pattern = "ddd \(shortTime)"
        case 12: pattern = dayAndMonth
        case 13: pattern = "d"
        case 14: pattern = shortTime
        case 15: pattern = "ddd \(day)"
        case 16: pattern = "ddd \(dayAndMonth)"
        case 17: pattern = "ddd d"
        case 18, 19:
            // The week that has most of its days in the year, from Monday, and the day in it.
            let week = "W" + zeroPad(moment.week(from: .monday, rule: 2), 2), weekday = String(floorMod(moment.weekday.rawValue - 2, 7) + 1)
            let short = isMonthFirst ? "\(week)/\(weekday)" : "\(weekday)/\(week)"
            return format == 18 ? short : short + "/" + text(moment, "yy \(shortTime)")
        case 20: pattern = shortDate
        default: return nil
        }
        return text(moment, pattern)
    }

    /// A date as a text field shows it: one of Project's, or NA.
    func fieldText(ofDate days: Double) -> String {
        guard let time = Formula.Value.date(days).time, Region.projectDates.contains(time.dayIndex) else { return "NA" }
        return text(ofDate: days, format: dateFormat) ?? text(ofDate: days)
    }

    /// The days that Project's calendar has: from 1984 to 2149.
    static let projectDates = WallTime.dayIndex(year: 1984, month: 1, day: 1)..<WallTime.dayIndex(year: 2150, month: 1, day: 1)

    /// A date by a pattern of Visual Basic's Format.
    func text(_ moment: Moment, _ pattern: String, firstDay: Weekday = .sunday, rule: Int = 1) -> String {
        let letters = Array(pattern), date = moment.date
        let hasHalves = pattern.range(of: "am/pm", options: .caseInsensitive) != nil || pattern.range(of: "a/p", options: .caseInsensitive) != nil
            || pattern.range(of: "ampm", options: .caseInsensitive) != nil
        let hour = hasHalves ? (moment.hour + 11) % 12 + 1 : moment.hour
        func digits(_ number: Int, _ run: Int) -> String { run == 1 ? String(number) : zeroPad(number, 2) }
        var out = "", at = 0, isAfterHours = false
        while at < letters.count {
            let letter = letters[at], small = Character(letter.lowercased())
            if letter == "\"" {
                let end = letters[(at + 1)...].firstIndex(of: "\"") ?? letters.count
                out += String(letters[(at + 1)..<end])
                at = end + 1
                continue
            }
            if letter == "\\" {
                if at + 1 < letters.count { out.append(letters[at + 1]) }
                at += 2
                continue
            }
            if small == "a" {
                let rest = String(letters[at...].prefix(5)), half = moment.hour < 12
                if rest.lowercased() == "am/pm" {
                    out += rest.first == "a" ? (half ? "am" : "pm") : (half ? "AM" : "PM")
                    at += 5
                    continue
                }
                if rest.lowercased().hasPrefix("a/p") {
                    out += rest.first == "a" ? (half ? "a" : "p") : (half ? "A" : "P")
                    at += 3
                    continue
                }
                if rest.lowercased().hasPrefix("ampm") {
                    out += half ? "AM" : "PM"
                    at += 4
                    continue
                }
            }
            let run = letters[at...].prefix { $0.lowercased() == String(small) }.count
            var taken = run
            switch small {
            case "c":
                taken = 1
                out += text(ofDate: moment.days)
            case "d":
                switch run {
                case 1, 2: out += digits(date.day, run)
                case 3: out += shortDayNames[moment.weekday.rawValue - 1]
                case 4: out += dayNames[moment.weekday.rawValue - 1]
                case 5: out += text(moment, shortDate)
                default:
                    taken = 6
                    out += text(moment, longDate)
                }
            case "m":
                switch run {
                case 1, 2: out += digits(isAfterHours ? moment.minute : date.month, run)
                case 3: out += shortMonthNames[date.month - 1]
                default:
                    taken = 4
                    out += monthNames[date.month - 1]
                }
            case "w":
                taken = min(run, 2)
                out += String(taken == 1 ? floorMod(moment.weekday.rawValue - firstDay.rawValue, 7) + 1 : moment.week(from: firstDay, rule: rule))
            case "y":
                taken = run >= 4 ? 4 : min(run, 2)
                out += taken == 1 ? String(moment.dayOfYear) : taken == 2 ? zeroPad(date.year % 100, 2) : zeroPad(date.year, 4)
            case "q":
                taken = 1
                out += String((date.month + 2) / 3)
            case "h":
                taken = min(run, 2)
                out += digits(hour, taken)
            case "n":
                taken = min(run, 2)
                out += digits(moment.minute, taken)
            case "s":
                taken = min(run, 2)
                out += digits(moment.second % 60, taken)
            case "t" where run >= 5:
                taken = 5
                out += text(moment, longTime)
            case "/":
                taken = 1
                out += dateSeparator
            default:
                taken = 1
                out.append(letter)
            }
            // An m after the hours is minutes.
            if small == "h" { isAfterHours = true } else if small.isLetter { isAfterHours = false }
            at += taken
        }
        return out
    }

    // MARK: Reading

    /// The number a text is where a formula calculates with it, or nil. It can be a sum of money, stand between brackets for less than nothing, and be written with
    /// &H or &O, which a field doesn't take.
    func amount(in text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("("), text.hasSuffix(")") {
            return number(in: String(text.dropFirst().dropLast()), isMoney: true).flatMap { $0 < 0 ? nil : -$0 }
        }
        if let radix = ["&h": 16, "&o": 8][text.prefix(2).lowercased()] {
            let digits = text.dropFirst(2)
            return digits.first?.isHexDigit == true ? Int(digits, radix: radix).map(Double.init) : nil
        }
        return number(in: text, isMoney: true)
    }

    /// The number a text is, or nil. Its sign can stand behind it. A sum of money can have the currency's symbol.
    func number(in text: String, isMoney: Bool = false) -> Double? {
        var rest = text.trimmingCharacters(in: .whitespaces), isNegative = false
        func drop(_ sign: String) -> Bool {
            if rest.hasPrefix(sign) { rest = String(rest.dropFirst(sign.count)) } else if rest.hasSuffix(sign) { rest = String(rest.dropLast(sign.count)) } else { return false }
            rest = rest.trimmingCharacters(in: .whitespaces)
            return true
        }
        if drop("-") { isNegative = true } else { _ = drop("+") }
        if isMoney, !currencySymbol.isEmpty, drop(currencySymbol), !isNegative, drop("-") { isNegative = true }
        let whole = rest.range(of: decimalSeparator).map { rest[..<$0.lowerBound] } ?? Substring(rest), after = rest.dropFirst(whole.count)
        var plain = groupingSeparator.isEmpty ? String(whole) : whole.replacingOccurrences(of: groupingSeparator, with: "")
        if !after.isEmpty { plain += "." + after.dropFirst(decimalSeparator.count) }
        guard let first = plain.utf8.first(where: { $0 != UInt8(ascii: ".") }), (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first),
              plain.utf8.allSatisfy({ "0123456789.eE+-".utf8.contains($0) }), let number = Double(plain), number.isFinite else { return nil }
        return isNegative ? -number : number
    }

    /// The date a text is, in days since 30 December 1899 and below 1 for a time by itself, and whether it has a time. `today` gives the
    /// year of a date without one, which is none when it is nil.
    func date(in text: String, today: Double?) -> (days: Double, hasTime: Bool)? {
        enum Piece { case number(Int, digits: Int), word(String), sign(Character) }
        var pieces: [Piece] = [], rest = Substring(text.trimmingCharacters(in: .whitespaces))
        guard rest.utf8.count <= 100 else { return nil }
        while let letter = rest.first {
            if letter.isWhitespace {
                rest.removeFirst()
            } else if letter.isASCII, letter.isNumber {
                let digits = rest.prefix { $0.isASCII && $0.isNumber }
                guard digits.count <= 4, let number = Int(digits) else { return nil }
                pieces.append(.number(number, digits: digits.count))
                rest = rest.dropFirst(digits.count)
            } else if letter.isLetter {
                let word = rest.prefix { $0.isLetter }
                pieces.append(.word(word.lowercased()))
                rest = rest.dropFirst(word.count)
                // A name can be cut short with a point.
                if rest.first == "." { rest.removeFirst() }
            } else {
                pieces.append(.sign(letter))
                rest.removeFirst()
            }
        }

        // The time: 8:30, 8:30:15, 8:30 PM or 8 PM.
        var second: Int?
        func half(_ index: Int) -> Int? {
            guard index < pieces.count, case .word(let word) = pieces[index] else { return nil }
            return word == "am" || word == "a" ? 0 : word == "pm" || word == "p" ? 12 : nil
        }
        func number(_ index: Int) -> Int? { if index < pieces.count, case .number(let number, _) = pieces[index] { number } else { nil } }
        func isColon(_ index: Int) -> Bool { if index < pieces.count, case .sign(":") = pieces[index] { true } else { false } }
        for index in pieces.indices {
            guard let hour = number(index), isColon(index + 1) || half(index + 1) != nil else { continue }
            var parts = [hour], end = index + 1
            while parts.count < 3, isColon(end), let next = number(end + 1) {
                parts.append(next)
                end += 2
            }
            guard !isColon(end), parts.count > 1 || half(end) != nil, parts.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
            if let later = half(end) {
                guard (1...12).contains(hour) else { return nil }
                parts[0] = hour % 12 + later
                end += 1
            }
            guard parts[0] < 24 else { return nil }
            second = parts[0] * 3600 + (parts.count > 1 ? parts[1] * 60 : 0) + (parts.count > 2 ? parts[2] : 0)
            pieces.removeSubrange(index..<end)
            break
        }

        // The day: numbers, and a name for the month.
        var numbers: [(value: Int, isYear: Bool)] = [], month: Int?, signs: Set<Character> = [], hasWeekday = false
        func place(of word: String, in names: [String], _ short: [String]) -> Int? {
            guard word.count >= 3 || short.contains(where: { $0.lowercased() == word }) else { return nil }
            return names.firstIndex { $0.lowercased().hasPrefix(word) } ?? short.firstIndex { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) == word }
        }
        for piece in pieces {
            switch piece {
            case .number(let value, let digits): numbers.append((value, digits > 2))
            case .sign(let sign):
                guard "/-.,".contains(sign) else { return nil }
                signs.insert(sign)
            case .word(let word):
                if month == nil, let found = place(of: word, in: monthNames, shortMonthNames) { month = found + 1 }
                else if !hasWeekday, place(of: word, in: dayNames, shortDayNames) != nil { hasWeekday = true }
                else { return nil }
            }
        }
        if numbers.isEmpty, month == nil, !hasWeekday, signs.isEmpty { return second.map { (Double($0) / 86_400, true) } }

        var year = today.map { Moment($0).date.year }, day = 1
        if let month {
            switch numbers.count {
            case 1 where numbers[0].isYear || numbers[0].value > 31: year = Region.year(numbers[0].value, numbers[0].isYear)
            case 1: day = numbers[0].value
            case 2:
                let yearFirst = numbers[0].isYear
                year = Region.year(numbers[yearFirst ? 0 : 1].value, numbers[yearFirst ? 0 : 1].isYear)
                day = numbers[yearFirst ? 1 : 0].value
            default: return nil
            }
            return Region.day(year, month, day).map { (Double($0) + Double(second ?? 0) / 86_400, second != nil) }
        }
        var monthNumber: Int
        switch numbers.count {
        case 2:
            // With a point it would as well be a number.
            guard !signs.contains(".") else { return nil }
            if let index = numbers.firstIndex(where: { $0.isYear || $0.value > 31 }) {
                year = Region.year(numbers[index].value, numbers[index].isYear)
                monthNumber = numbers[1 - index].value
            } else {
                let isMonthFirst = order.filter { $0 != .year }.first == .month
                (monthNumber, day) = isMonthFirst ? (numbers[0].value, numbers[1].value) : (numbers[1].value, numbers[0].value)
                if monthNumber > 12 { (monthNumber, day) = (day, monthNumber) }
            }
        case 3:
            let parts = numbers[0].isYear ? [.year, .month, .day] : order
            monthNumber = 0
            for (part, number) in zip(parts, numbers) {
                switch part {
                case .year: year = Region.year(number.value, number.isYear)
                case .month: monthNumber = number.value
                case .day: day = number.value
                }
            }
            if monthNumber > 12 { (monthNumber, day) = (day, monthNumber) }
        default: return nil
        }
        return Region.day(year, monthNumber, day).map { (Double($0) + Double(second ?? 0) / 86_400, second != nil) }
    }

    /// The year two digits stand for: 0 to 49 are in this century.
    static func year(_ number: Int, _ isWhole: Bool = false) -> Int { isWhole || number > 99 ? number : number < 50 ? 2000 + number : 1900 + number }

    /// The days from 30 December 1899 to a date, if there is such a date.
    private static func day(_ year: Int?, _ month: Int, _ day: Int) -> Int? {
        guard let year, (100...9999).contains(year), (1...12).contains(month), (1...WallTime.daysInMonth(year: year, month: month)).contains(day) else { return nil }
        return WallTime.dayIndex(year: year, month: month, day: day) + Formula.firstDay
    }
}

/// The parts of a date that a formula counts in days.
struct Moment {
    /// Days since 1 January 1970.
    var day: Int
    /// Seconds since midnight.
    var second: Int

    init(_ days: Double) {
        let seconds = Int((days * 86_400).rounded())
        day = floorDiv(seconds, 86_400) - Formula.firstDay
        second = floorMod(seconds, 86_400)
    }

    var days: Double { Double((day + Formula.firstDay) * 86_400 + second) / 86_400 }
    var date: (year: Int, month: Int, day: Int) { WallTime.civil(fromDay: day) }
    var weekday: Weekday { WallTime.weekday(ofDay: day) }
    var hour: Int { second / 3600 }
    var minute: Int { second / 60 % 60 }
    var dayOfYear: Int { day - WallTime.dayIndex(year: date.year, month: 1, day: 1) + 1 }

    /// How many days ago the week began that starts with `first`.
    static func daysIntoWeek(_ day: Int, from first: Weekday) -> Int { floorMod(WallTime.weekday(ofDay: day).rawValue - first.rawValue, 7) }

    /// The week of the year. By rule 1 the first is that of 1 January, by 2 the first with four days in the year, by 3 the first whole one.
    func week(from first: Weekday, rule: Int) -> Int {
        func start(_ year: Int) -> Int {
            let newYear = WallTime.dayIndex(year: year, month: 1, day: 1), into = Moment.daysIntoWeek(newYear, from: first)
            return newYear - into + (rule == 2 && into > 3 || rule == 3 && into > 0 ? 7 : 0)
        }
        let year = date.year
        if rule != 1 {
            if day < start(year) { return (day - start(year - 1)) / 7 + 1 }
            if day >= start(year + 1) { return 1 }
        }
        return (day - start(year)) / 7 + 1
    }
}
