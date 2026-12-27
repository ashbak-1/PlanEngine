// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// A number's digits: the 15 that are sure, which is how many Visual Basic shows.
struct DecimalDigits {
    private(set) var isNegative: Bool
    /// From the first that isn't 0 to the last. None for 0.
    private(set) var digits: [UInt8] = []
    /// How many of them stand before the point; less than 0 when zeros come between it and the first.
    private(set) var whole = 0

    init(_ number: Double, significant: Int = 15) {
        isNegative = number < 0
        guard number != 0, number.isFinite else { return }
        // Such as 1.23456789012346e+17.
        let parts = String(format: "%.\(significant - 1)e", abs(number)).split(separator: "e")
        digits = parts[0].utf8.filter { $0 != UInt8(ascii: ".") }.map { $0 - UInt8(ascii: "0") }
        whole = (Int(parts[1]) ?? 0) + 1
        dropZeros()
    }

    private mutating func dropZeros() {
        while digits.last == 0 { digits.removeLast() }
        if digits.isEmpty { (whole, isNegative) = (0, false) }
    }

    /// How many digits stand after the point.
    var places: Int { max(0, digits.count - whole) }

    /// The digit at a place: 0 for the ones, 1 for the tens, -1 for the first after the point.
    func digit(_ place: Int) -> String {
        let index = whole - 1 - place
        return digits.indices.contains(index) ? String(digits[index]) : "0"
    }

    /// With no more than so many digits after the point. A half goes away from 0.
    func rounded(places: Int) -> DecimalDigits {
        let keep = whole + places
        guard keep < digits.count else { return self }
        var out = self
        out.digits = keep > 0 ? Array(digits[..<keep]) : []
        if keep >= 0, digits[keep] >= 5 {
            var index = keep - 1
            while index >= 0, out.digits[index] == 9 {
                out.digits[index] = 0
                index -= 1
            }
            if index >= 0 { out.digits[index] += 1 } else {
                out.digits.insert(1, at: 0)
                out.whole += 1
            }
        }
        out.dropZeros()
        return out
    }

    /// The same digits with so many before the point.
    func moved(toWhole whole: Int) -> DecimalDigits {
        var out = self
        if !digits.isEmpty { out.whole = whole }
        return out
    }

    /// In full, however many zeros it takes.
    func text(_ separator: String) -> String {
        let before = (0..<max(1, whole)).reversed().map(digit).joined()
        return (isNegative ? "-" : "") + before + (places > 0 ? separator + (1...places).map { digit(-$0) }.joined() : "")
    }

    /// With an exponent: 1.5E+20.
    func text(_ separator: String, exponentWidth: Int) -> String {
        let exponent = digits.isEmpty ? 0 : whole - 1
        return moved(toWhole: 1).text(separator) + "E" + (exponent < 0 ? "-" : "+") + zeroPad(abs(exponent), exponentWidth)
    }

    var number: Double { Double(text(".", exponentWidth: 1)) ?? 0 }
}

extension Formula {
    /// A number as & joins it to a text: up to 15 digits, and with an exponent from 1E+15 up and where more than 15 places after the point would be needed.
    static func text(_ number: Double, _ region: Region) -> String {
        let digits = DecimalDigits(number)
        return digits.whole > 15 || digits.places > 15 ? digits.text(region.decimalSeparator, exponentWidth: 2) : digits.text(region.decimalSeparator)
    }
}

/// `Format`, as in Visual Basic: patterns for numbers, dates and texts (SPEC 5.12).
extension Formula.Working {
    /// A value by a pattern. A text that is no number, or no date, stays as it is.
    func format(_ value: Formula.Value, _ pattern: String, firstDay: Weekday, rule: Int) throws -> String {
        let region = at.region
        switch pattern.lowercased() {
        case "": return try text(value)
        case "general date": return try date(value, "c") ?? text(value)
        case "long date": return try date(value, region.longDate) ?? text(value)
        case "medium date": return try date(value, "dd-mmm-yy") ?? text(value)
        case "short date": return try date(value, region.shortDate) ?? text(value)
        case "long time": return try date(value, region.longTime) ?? text(value)
        case "medium time": return try date(value, "hh:nn AM/PM") ?? text(value)
        case "short time": return try date(value, "hh:nn") ?? text(value)
        case "general number": return try numeric(value).map { Formula.text($0, region) } ?? text(value)
        case "currency": return try numeric(value).map { NumberPattern(region.pattern(ofMoney: "#,##0.00")).text($0, region) } ?? text(value)
        case "fixed": return try numeric(value).map { NumberPattern("0.00").text($0, region) } ?? text(value)
        case "standard": return try numeric(value).map { NumberPattern("#,##0.00").text($0, region) } ?? text(value)
        case "percent": return try numeric(value).map { NumberPattern("0.00%").text($0, region) } ?? text(value)
        case "scientific": return try numeric(value).map { NumberPattern("0.00E+00").text($0, region) } ?? text(value)
        case "yes/no": return try numeric(value).map { $0 == 0 ? "No" : "Yes" } ?? text(value)
        case "true/false": return try numeric(value).map { $0 == 0 ? "False" : "True" } ?? text(value)
        case "on/off": return try numeric(value).map { $0 == 0 ? "Off" : "On" } ?? text(value)
        default: break
        }
        switch FormatPattern.kind(of: pattern) {
        case .number:
            guard let number = try numeric(value) else { return try text(value) }
            let sections = FormatPattern.sections(of: pattern)
            let own = number < 0 ? 1 : number == 0 ? 2 : 0
            // A section left empty is as the first.
            if own > 0, own < sections.count, !sections[own].isEmpty { return NumberPattern(sections[own]).text(abs(number), region) }
            return NumberPattern(sections[0]).text(number, region)
        case .date: return try date(value, pattern, firstDay: firstDay, rule: rule) ?? text(value)
        case .text: return FormatPattern.fill(FormatPattern.sections(of: pattern)[0], with: try text(value))
        }
    }

    /// A value as the number a pattern shows, or nil for a text that is none.
    private func numeric(_ value: Formula.Value) throws -> Double? {
        if case .text(let text) = value { return at.region.amount(in: text) }
        if case .date(let days) = value { return try known(days) }
        return try number(value)
    }

    /// `FormatNumber`, `FormatCurrency` and `FormatPercent`. After the number come how many places it shows, and three choices: a 0 before the point, brackets for less than
    /// nothing, and thousands apart. -1 is yes and 0 is no; -2 leaves it to the region, and -1 places do.
    func formatted(_ function: Formula.Function, _ given: [Formula.Value]) throws -> String {
        let own = try number(given[0]) * (function == .formatpercent ? 100 : 1), places = given.count > 1 ? Int(try number(given[1]).rounded(.toNearestOrEven)) : -1
        guard (-1...99).contains(places) else { throw Formula.NoValue() }
        func choice(_ index: Int, or other: Bool) throws -> Bool {
            guard index < given.count else { return other }
            let choice = try number(given[index]).rounded(.toNearestOrEven)
            return choice == -2 ? other : choice != 0
        }
        let hasZero = try choice(2, or: true), hasBrackets = try choice(3, or: false), isApart = try choice(4, or: true)
        let shown = places < 0 ? 2 : places, isNegative = DecimalDigits(own).rounded(places: shown).isNegative
        var pattern = (isApart ? "#,##" : "") + (hasZero || shown == 0 ? "0" : "#") + (shown > 0 ? "." + String(repeating: "0", count: shown) : "")
        if function == .formatcurrency { pattern = at.region.pattern(ofMoney: pattern) }
        let text = NumberPattern(pattern).text(abs(own), at.region) + (function == .formatpercent ? "%" : "")
        return !isNegative ? text : hasBrackets ? "(\(text))" : "-" + text
    }

    /// A value as a date by a pattern, or nil for a text that is none.
    private func date(_ value: Formula.Value, _ pattern: String, firstDay: Weekday = .sunday, rule: Int = 1) throws -> String? {
        if case .text(let text) = value, at.region.date(in: text, today: at.now) == nil { return nil }
        return at.region.text(Moment(try date(value)), pattern, firstDay: firstDay, rule: rule)
    }
}

/// What a pattern of `Format` is for, and its sections.
enum FormatPattern {
    enum Kind { case number, date, text }

    /// The pattern's characters that aren't between quotation marks or behind a backslash.
    private static func signs(of pattern: String) -> [(offset: Int, sign: Character)] {
        var out: [(Int, Character)] = [], isQuoted = false, isNext = false
        for (offset, letter) in pattern.enumerated() {
            if isNext { isNext = false; continue }
            if letter == "\"" { isQuoted.toggle() } else if !isQuoted {
                if letter == "\\" { isNext = true } else { out.append((offset, letter)) }
            }
        }
        return out
    }

    /// By the first sign that means something in one kind only.
    static func kind(of pattern: String) -> Kind {
        for (_, sign) in signs(of: pattern) {
            if "@&<>!".contains(sign) { return .text }
            if "0#".contains(sign) { return .number }
            if "cdwmqyhnsCDWMQYHNS".contains(sign) { return .date }
        }
        return pattern.lowercased().contains("am/pm") || pattern.lowercased().contains("ttttt") ? .date : .number
    }

    /// What stands between the semicolons.
    static func sections(of pattern: String) -> [String] {
        let letters = Array(pattern)
        var out: [String] = [], start = 0
        for (offset, sign) in signs(of: pattern) where sign == ";" {
            out.append(String(letters[start..<offset]))
            start = offset + 1
        }
        return out + [String(letters[start...])]
    }

    /// Puts a text's characters in the places of a pattern, from the right: `@` is one or a space, `&` one or nothing.
    static func fill(_ pattern: String, with text: String) -> String {
        var pieces: [(literal: String?, orSpace: Bool)] = [], isNext = false, isQuoted = false, fromLeft = false, casing: Character?
        for letter in pattern {
            if isNext || isQuoted && letter != "\"" { pieces.append((String(letter), false)); isNext = false; continue }
            switch letter {
            case "\"": isQuoted.toggle()
            case "\\": isNext = true
            case "@": pieces.append((nil, true))
            case "&": pieces.append((nil, false))
            case "!": fromLeft = true
            case "<", ">": casing = letter
            default: pieces.append((String(letter), false))
            }
        }
        let letters = Array(casing == "<" ? text.lowercased() : casing == ">" ? text.uppercased() : text)
        let places = pieces.filter { $0.literal == nil }.count
        guard places > 0 else { return pieces.map { $0.literal ?? "" }.joined() + String(letters) }
        var out = "", place = 0
        for piece in pieces {
            if let literal = piece.literal { out += literal; continue }
            /// Which character goes here. What there is no place for goes with the first, or from the left with the last.
            let index = fromLeft ? place : letters.count - places + place
            if place == 0, !fromLeft, index > 0 { out += String(letters[..<index]) }
            if letters.indices.contains(index) { out.append(letters[index]) } else if piece.orSpace { out += " " }
            if place == places - 1, fromLeft, letters.count > places { out += String(letters[places...]) }
            place += 1
        }
        return out
    }
}

/// A pattern of `Format` for numbers: `#,##0.00`, `0%`, `0.00E+00`.
struct NumberPattern {
    private enum Piece { case digit(isNeeded: Bool), point, literal(String), exponent(alwaysSigned: Bool, width: Int) }

    private var pieces: [Piece] = []
    /// The places for digits before and after the point.
    private var before = 0, after = 0
    private var isGrouped = false, scale = 1.0, isScientific = false

    /// A text as a part of a pattern that shows it as it is.
    static func literal(_ text: String) -> String { text.map { "\\" + String($0) }.joined() }

    init(_ pattern: String) {
        let letters = Array(pattern)
        var at = 0, hasPoint = false
        /// Commas since the last place for a digit: they divide by 1,000 each where no more digits follow before the point.
        var commas = 0
        while at < letters.count {
            let letter = letters[at]
            at += 1
            switch letter {
            case "0", "#":
                if commas > 0, !hasPoint { isGrouped = true }
                commas = 0
                pieces.append(.digit(isNeeded: letter == "0"))
                if hasPoint { after += 1 } else { before += 1 }
            case ".":
                guard !hasPoint else { pieces.append(.literal(".")); continue }
                hasPoint = true
                for _ in 0..<commas { scale /= 1000 }
                commas = 0
                pieces.append(.point)
            case ",": if before > 0, !hasPoint { commas += 1 }
            case "%":
                scale *= 100
                pieces.append(.literal("%"))
            case "e", "E":
                // An exponent has a sign; an e by itself disappears.
                guard at < letters.count, letters[at] == "+" || letters[at] == "-" else { continue }
                let sign = letters[at]
                at += 1
                let width = letters[at...].prefix { $0 == "0" || $0 == "#" }.count
                at += width
                isScientific = true
                pieces.append(.exponent(alwaysSigned: sign == "+", width: width))
            case "\\":
                if at < letters.count { pieces.append(.literal(String(letters[at]))) }
                at += 1
            case "\"":
                let end = letters[at...].firstIndex(of: "\"") ?? letters.count
                pieces.append(.literal(String(letters[at..<end])))
                at = end + 1
            default: pieces.append(.literal(String(letter)))
            }
        }
        for _ in 0..<commas { scale /= 1000 }
    }

    func text(_ number: Double, _ region: Region) -> String {
        guard before + after > 0 || pieces.contains(where: { if case .point = $0 { true } else { false } }) else {
            return pieces.map { if case .literal(let text) = $0 { text } else { "" } }.joined()
        }
        var digits = DecimalDigits(number * scale), exponent = 0
        if isScientific, !digits.digits.isEmpty {
            let own = digits.whole, shown = digits.moved(toWhole: max(1, before)).rounded(places: after)
            exponent = own - max(1, before)
            digits = shown
            // 9.99 can become 10.0, which is 1.0 with the next exponent.
            if digits.whole > max(1, before) { digits = digits.moved(toWhole: max(1, before)); exponent += 1 }
        } else { digits = digits.rounded(places: after) }

        var out = "", place = max(before, digits.whole) - 1, fraction = 0
        /// The digits from `place` down to `last`, those that no place was left for in front.
        func add(downTo last: Int, isNeeded: Bool) {
            while place >= last {
                if place < digits.whole || isNeeded && place == last {
                    out += digits.digit(place)
                    if isGrouped, place > 0, place % 3 == 0 { out += region.groupingSeparator }
                }
                place -= 1
            }
        }
        var left = before
        for piece in pieces {
            switch piece {
            case .literal(let text): out += text
            case .digit(let isNeeded) where left > 0:
                left -= 1
                add(downTo: left, isNeeded: isNeeded)
            case .digit(let isNeeded):
                fraction += 1
                if isNeeded || digits.places >= fraction { out += digits.digit(-fraction) }
            case .point:
                add(downTo: 0, isNeeded: false)
                out += region.decimalSeparator
            case .exponent(let alwaysSigned, let width):
                out += "E" + (exponent < 0 ? "-" : alwaysSigned ? "+" : "") + zeroPad(abs(exponent), width)
            }
        }
        return (digits.isNegative ? "-" : "") + out
    }
}
