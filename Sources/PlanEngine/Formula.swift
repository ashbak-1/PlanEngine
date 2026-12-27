// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// A formula in the language Project has for custom fields (SPEC 5.12): expressions as in Visual Basic over a task's or a
/// resource's fields. It is read once, and then worked out for as many rows as need it.
public struct Formula: Sendable {
    /// What a formula, or a part of it, gives.
    public enum Value: Hashable, Sendable {
        case number(Double)
        case text(String)
        /// What yes/no fields and functions such as IsDate give. In arithmetic it is -1 or 0, which is also what True and False,
        /// comparisons, And and Or give.
        case yes(Bool)
        /// Days since 30 December 1899. Less than one is a time without a day.
        case date(Double)
        /// What Choose and Switch give when nothing is chosen: Visual Basic's Null. What is calculated with it is nothing as well, and no field holds it.
        case nothing

        /// A date field that has no date, which Project shows as NA. It is later than every date.
        public static let noDate = Value.date(Formula.never)

        public static func at(_ time: WallTime?) -> Value { time.map { .date(Formula.days(to: $0)) } ?? .noDate }
    }

    /// Days since 30 December 1899, which is how formulas count dates.
    public static func days(to time: WallTime) -> Double { Double((firstDay * 1440 + time.minutes) * 60) / 86_400 }

    /// 1 January 1970 in those days.
    static let firstDay = 25_569

    /// Why a formula can't be worked out for any row.
    public struct Failure: Error, Hashable, Sendable, CustomStringConvertible {
        public var description: String
    }

    /// Thrown where a part has no value in a row, such as 1/0. Then the whole formula has none there, and Project shows #ERROR.
    public struct NoValue: Error {
        public init() {}
    }

    /// What a formula is worked out from: the fields of one row, and how the plan and its reader count.
    public struct Surroundings {
        /// A field's value by its number (`FieldNames`). Nil: there is no such field here. It throws `NoValue` for a field that has none in the row.
        public var field: (Int) throws -> Value?
        /// The working time of a calendar by name, or for nil of the calendar the row itself goes by.
        public var calendar: (String?) -> WorkingTime?
        public var sizes: UnitSizes
        /// The unit of a duration that names none.
        public var durationUnit: TimeUnit
        /// The time of a date typed without one, in minutes from midnight: in start and date fields, and in finish fields.
        public var startTime: Int, finishTime: Int
        /// What Now() gives, in days since 30 December 1899.
        public var now: Double
        public var region: Region

        public init(field: @escaping (Int) throws -> Value?, calendar: @escaping (String?) -> WorkingTime? = { _ in nil }, sizes: UnitSizes = UnitSizes(),
                    durationUnit: TimeUnit = .days, startTime: Int = 8 * 60, finishTime: Int = 17 * 60, now: Double, region: Region = .dayFirst) {
            self.field = field
            self.calendar = calendar
            self.sizes = sizes
            self.durationUnit = durationUnit
            self.startTime = startTime
            self.finishTime = finishTime
            self.now = now
            self.region = region
        }
    }

    /// The numbers of the fields it uses.
    public let fields: Set<Int>
    private let root: Part

    /// Reads a formula of `owner`'s as Project saves it: a date between two # has its month first. Its fields can be named by number or by
    /// name, and `aliases` are the names given to custom fields.
    public init(_ text: String, of owner: FieldOwner, aliases: [Int: String] = [:]) throws {
        guard text.utf8.count <= Formula.longest else { throw Failure(description: "it is longer than 32,000 characters") }
        var reader = Reader(tokens: try Reader.tokens(of: text), owner: owner, aliases: aliases)
        root = try reader.whole()
        fields = reader.fields
    }

    /// The formula's value for the row in `surroundings`, or nil where it has none, which Project shows as #ERROR.
    /// It throws a `Failure` if there is no such field here.
    public func value(in surroundings: Surroundings) throws -> Value? {
        do {
            let value = try Working(at: surroundings).value(of: root)
            return value == .nothing ? nil : value
        } catch is NoValue { return nil }
    }

    /// The number that stands for a missing date.
    static let never = 4_294_967_295.0

    /// The longest formula that Project keeps, in characters: as it is typed, with the names of fields, and as it is saved, with their numbers.
    public static let longestInProject = 4_094

    /// Longer ones, and longer texts than this, are only made to do harm: a text field holds 255 characters.
    static let longest = 32_000, longestText = 100_000, longestInField = 255

    // MARK: What a formula consists of

    indirect enum Part: Sendable {
        case value(Value)
        case field(Int)
        case negative(Part)
        case not(Part)
        /// Operations of equal rank, from left to right.
        case chain(Part, [Step])
        case call(Function, [Part])

        /// A number written in the formula, not one that something gives.
        var isWrittenNumber: Bool { if case .value(.number) = self { true } else { false } }
    }

    struct Step: Sendable {
        var operation: Operation
        var part: Part
    }

    enum Operation: String, CaseIterable, Sendable {
        case implies = "imp", equivalent = "eqv", either = "xor", or, and
        case equal = "=", different = "<>", less = "<", more = ">", atMost = "<=", atLeast = ">="
        case join = "&", plus = "+", minus = "-", remainder = "mod", wholeShare = "\\", times = "*", share = "/", power = "^"

        /// The higher, the closer it binds. Not comes before the comparisons, and a minus sign binds closest of all: -2^2 is 4.
        var rank: Int {
            switch self {
            case .implies: return 1
            case .equivalent: return 2
            case .either: return 3
            case .or: return 4
            case .and: return 5
            case .equal, .different, .less, .more, .atMost, .atLeast: return Operation.comparisons
            case .join: return 8
            case .plus, .minus: return 9
            case .remainder: return 10
            case .wholeShare: return 11
            case .times, .share: return 12
            case .power: return 13
            }
        }

        static let comparisons = 7
        static let named = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) })
    }
}

// MARK: - Reading

extension Formula {
    /// Makes parts of a formula's text.
    struct Reader {
        enum Token: Equatable {
            case number(Double), text(String), date(String), field(String), word(String), sign(String)
        }

        /// How deep the parts of a formula may stand in one another, which is twice to four times for each bracket. It keeps a formula
        /// made to do harm from using up the stack.
        private static let deepest = 400

        let tokens: [Token]
        let owner: FieldOwner
        let aliases: [Int: String]
        var fields: Set<Int> = []
        private var index = 0, depth = 0

        init(tokens: [Token], owner: FieldOwner, aliases: [Int: String]) {
            self.tokens = tokens
            self.owner = owner
            self.aliases = aliases
        }

        /// Where a comma is the decimal separator, a semicolon stands between arguments: `Round(1,25;1)`.
        static func tokens(of text: String, hasDecimalCommas: Bool = false) throws -> [Token] {
            let letters = Array(text)
            var out: [Token] = [], at = 0
            func isPoint(_ letter: Character) -> Bool { letter == "." || hasDecimalCommas && letter == "," }
            /// What stands from here to the next `end`.
            func upTo(_ end: Character, _ what: String) throws -> String {
                guard let last = letters[(at + 1)...].firstIndex(of: end) else { throw Failure(description: "\(what) isn't closed") }
                defer { at = last + 1 }
                return String(letters[(at + 1)..<last])
            }
            while at < letters.count {
                let letter = letters[at], next = at + 1 < letters.count ? letters[at + 1] : " "
                if letter.isWhitespace {
                    at += 1
                } else if letter == "\"" {
                    var content = try upTo("\"", "a text")
                    // Two quotation marks inside a text stand for one.
                    while at < letters.count, letters[at] == "\"" { content += "\"" + (try upTo("\"", "a text")) }
                    out.append(.text(content))
                } else if letter == "[" {
                    out.append(.field(try upTo("]", "a field's name").trimmingCharacters(in: .whitespaces)))
                } else if letter == "#" {
                    out.append(.date(try upTo("#", "a date")))
                } else if isDigit(letter) || letter == "." && isDigit(next) {
                    let start = at
                    while at < letters.count, isDigit(letters[at]) || isPoint(letters[at]) { at += 1 }
                    if at < letters.count, letters[at] == "e" || letters[at] == "E" {
                        var end = at + 1
                        if end < letters.count, letters[end] == "+" || letters[end] == "-" { end += 1 }
                        if end < letters.count, isDigit(letters[end]) {
                            while end < letters.count, isDigit(letters[end]) { end += 1 }
                            at = end
                        }
                    }
                    let digits = String(letters[start..<at])
                    guard let number = Double(digits.replacingOccurrences(of: ",", with: ".")), number.isFinite else { throw Failure(description: "\(digits) isn't a number") }
                    out.append(.number(number))
                } else if letter.isLetter || letter == "_" {
                    let start = at
                    while at < letters.count, letters[at].isLetter || letters[at].isNumber || letters[at] == "_" { at += 1 }
                    let word = String(letters[start..<at])
                    // Visual Basic's functions that give a text may have a dollar sign after their name.
                    if at < letters.count, letters[at] == "$" { at += 1 }
                    out.append(.word(word))
                } else if ["<=", ">=", "<>"].contains(String([letter, next])) {
                    out.append(.sign(String([letter, next])))
                    at += 2
                } else if letter == ";", !hasDecimalCommas {
                    return try tokens(of: text, hasDecimalCommas: true)
                } else if "+-*/\\^&=<>(),;".contains(letter) {
                    out.append(.sign(letter == ";" ? "," : String(letter)))
                    at += 1
                } else { throw Failure(description: "\(letter) means nothing here") }
            }
            return out
        }

        private static func isDigit(_ letter: Character) -> Bool { letter >= "0" && letter <= "9" }

        mutating func whole() throws -> Part {
            guard !tokens.isEmpty else { throw Failure(description: "it is empty") }
            let part = try expression()
            guard index == tokens.count else { throw Failure(description: "\(name(of: tokens[index])) can't stand where it does") }
            return part
        }

        private mutating func take(_ sign: String) -> Bool {
            guard index < tokens.count, tokens[index] == .sign(sign) else { return false }
            index += 1
            return true
        }

        private var operation: Operation? {
            guard index < tokens.count else { return nil }
            switch tokens[index] {
            case .sign(let sign): return Operation.named[sign]
            case .word(let word): return Operation.named[word.lowercased()]
            default: return nil
            }
        }

        private mutating func goDeeper() throws {
            depth += 1
            guard depth <= Reader.deepest else { throw Failure(description: "too much of it stands inside brackets") }
        }

        /// An expression whose operations all bind closer than `rank`.
        private mutating func expression(above rank: Int = 0) throws -> Part {
            try goDeeper()
            defer { depth -= 1 }
            var first = try operand(), steps: [Step] = []
            while let operation, operation.rank > rank {
                index += 1
                let part = try expression(above: operation.rank)
                if let last = steps.last, last.operation.rank != operation.rank {
                    first = .chain(first, steps)
                    steps = []
                }
                steps.append(Step(operation: operation, part: part))
            }
            return steps.isEmpty ? first : .chain(first, steps)
        }

        private mutating func operand() throws -> Part {
            try goDeeper()
            defer { depth -= 1 }
            guard index < tokens.count else { throw Failure(description: "something is missing at its end") }
            let token = tokens[index]
            index += 1
            switch token {
            case .number(let number): return .value(.number(number))
            case .text(let text): return .value(.text(text))
            case .date(let text):
                // As saved, a date has its month first, wherever the plan was made.
                guard let date = Region.monthFirst.date(in: text, today: nil) else { throw Failure(description: "#\(text)# isn't a date") }
                return .value(.date(date.days))
            case .field(let name): return try field(name)
            case .sign("-"):
                let part = try operand()
                if case .value(.number(let number)) = part { return .value(.number(-number)) }
                return .negative(part)
            case .sign("+"): return try operand()
            case .sign("("):
                let part = try expression()
                guard take(")") else { throw Failure(description: "a bracket isn't closed") }
                return part
            case .word(let word) where word.lowercased() == "not": return .not(try expression(above: Operation.comparisons - 1))
            case .word(let word): return try function(word)
            case .sign: throw Failure(description: "\(name(of: token)) can't stand where it does")
            }
        }

        private mutating func field(_ name: String) throws -> Part {
            guard let number = Formula.fieldNumber(name) ?? FieldNames.number(name, of: owner, aliases: aliases) else {
                throw Failure(description: "there is no field [\(name)]")
            }
            fields.insert(number)
            return .field(number)
        }

        private mutating func function(_ word: String) throws -> Part {
            let key = word.lowercased()
            guard index < tokens.count, tokens[index] == .sign("(") else {
                if let value = Formula.constants[key] { return .value(value) }
                if let function = Function(rawValue: key), function.arguments.lowerBound == 0 { return .call(function, []) }
                throw Failure(description: Function(rawValue: key) == nil ? "\(word) means nothing" : "\(word) needs brackets")
            }
            guard let function = Function(rawValue: key) else { throw Failure(description: "PlanEngine has no function \(word)") }
            index += 1
            var arguments: [Part] = []
            if !take(")") {
                repeat { arguments.append(try expression()) } while take(",")
                guard take(")") else { throw Failure(description: "the bracket after \(word) isn't closed") }
            }
            guard function.arguments.contains(arguments.count), function != .switch || arguments.count % 2 == 0 else {
                throw Failure(description: "\(word) can't have \(arguments.count) argument\(arguments.count == 1 ? "" : "s")")
            }
            return .call(function, arguments)
        }

        private func name(of token: Token) -> String {
            switch token {
            case .number(let number): return Formula.text(number, .dayFirst)
            case .text(let text): return "\"\(text)\""
            case .date(let text): return "#\(text)#"
            case .field(let name): return "[\(name)]"
            case .word(let word), .sign(let word): return word
            }
        }
    }

    /// Words that stand for a value: Visual Basic's own, and the constants of Project that its page on these functions names.
    static let constants: [String: Value] = {
        var out: [String: Value] = [:]
        for (words, value) in [(["true", "yes", "on"], -1.0), (["false", "no", "off"], 0)] { for word in words { out[word] = .number(value) } }
        let dates = ["mm_dd_yy_hh_mmam", "mm_dd_yy", "mmmm_dd_yyyy_hh_mmam", "mmmm_dd_yyyy", "mmm_dd_hh_mmam", "mmm_dd_yyy", "mmmm_dd", "mmm_dd", "ddd_mm_dd_yy_hh_mmam",
                     "ddd_mm_dd_yy", "ddd_mmm_dd_yyy", "ddd_hh_mmam", "mm_dd", "dd", "hh_mmam", "ddd_mmm_dd", "ddd_mm_dd", "ddd_dd", "www_dd", "www_dd_yy_hh_mmam", "mm_dd_yyyy"]
        for (number, name) in dates.enumerated() { out["pjdate_" + name] = .number(Double(number)) }
        out["pjdatedefault"] = .number(255)
        for (index, unit) in ["minutes", "hours", "days", "weeks", "months"].enumerated() {
            for (kind, first) in [("", 3), ("elapsed", 4)] {
                out["pj" + kind + unit] = .number(Double(first + 2 * index))
                out["pj" + kind + unit + "estimated"] = .number(Double(first + 2 * index + 32))
            }
        }
        return out
    }()
}

// MARK: - Working it out

extension Formula {
    /// One row's working out.
    struct Working {
        let at: Surroundings

        func value(of part: Part) throws -> Value {
            switch part {
            case .value(let value): return value
            case .field(let number):
                guard let value = try at.field(number) else { throw Failure(description: "PlanEngine doesn't know the value of [\(FieldNames.name(number) ?? String(number))]") }
                return value
            case .negative(let part):
                let value = try value(of: part)
                return value == .nothing ? value : .number(-(try number(value)))
            case .not(let part):
                let value = try value(of: part)
                return value == .nothing ? value : .truth(!isTrue(value))
            case .chain(let first, let steps):
                var value = try value(of: first), isWritten = first.isWrittenNumber
                for step in steps {
                    value = try result(step.operation, value, step.part, isWritten: isWritten)
                    isWritten = false
                }
                return value
            case .call(let function, let arguments): return try call(function, arguments)
            }
        }

        /// `isWritten`: the left side is a number that stands in the formula.
        private func result(_ operation: Operation, _ left: Value, _ part: Part, isWritten: Bool) throws -> Value {
            // What follows False And, or True Or, isn't looked at.
            if operation == .and, left != .nothing, !isTrue(left) { return .truth(false) }
            if operation == .or, isTrue(left) { return .truth(true) }
            let right = try value(of: part)
            if left == .nothing || right == .nothing { return try result(operation, withNothing: left, right) }
            if operation.rank == Operation.comparisons, isWritten && right.isText || part.isWrittenNumber && left.isText { throw NoValue() }
            switch operation {
            case .and, .or: return .truth(isTrue(right))
            case .either: return .truth(isTrue(left) != isTrue(right))
            case .equivalent: return .truth(isTrue(left) == isTrue(right))
            case .implies: return .truth(!isTrue(left) || isTrue(right))
            case .equal: return .truth(try order(left, right) == 0)
            case .different: return .truth(try order(left, right) != 0)
            case .less: return .truth(try order(left, right) < 0)
            case .more: return .truth(try order(left, right) > 0)
            case .atMost: return .truth(try order(left, right) <= 0)
            case .atLeast: return .truth(try order(left, right) >= 0)
            case .join: return .text(try limited(try text(left) + text(right)))
            case .plus:
                if case .text(let first) = left, case .text(let second) = right { return .text(try limited(first + second)) }
                return try sum(try number(left) + number(right), isDate: left.isAnyDate || right.isAnyDate, left, right)
            case .minus: return try sum(try number(left) - number(right), isDate: left.isAnyDate && !right.isAnyDate, left, right)
            case .times: return .number(try finite(try number(left) * number(right)))
            case .share: return .number(try finite(try number(left) / number(right)))
            case .power: return .number(try finite(pow(try number(left), try number(right))))
            case .wholeShare, .remainder:
                // Both sides are whole numbers first, and a half goes to the even one.
                let whole = try number(left).rounded(.toNearestOrEven), by = try number(right).rounded(.toNearestOrEven)
                return .number(try finite(operation == .remainder ? whole.truncatingRemainder(dividingBy: by) : (whole / by).rounded(.towardZero)))
            }
        }

        /// With nothing on one side the result is nothing, unless the other side decides by itself. & takes nothing for an empty text.
        private func result(_ operation: Operation, withNothing left: Value, _ right: Value) throws -> Value {
            let other = left == .nothing ? right : left
            guard other != .nothing else { return .nothing }
            switch operation {
            case .join: return .text(try text(other))
            case .and where !isTrue(other): return .truth(false)
            case .or where isTrue(other): return .truth(true)
            case .implies where isTrue(other) == (left == .nothing): return .truth(true)
            default: return .nothing
            }
        }

        /// Less than 0, 0 or more than 0. With a text on one side both are compared as texts, by their characters' codes; everything else as numbers.
        private func order(_ left: Value, _ right: Value) throws -> Int {
            if left.isText || right.isText {
                /// Yes and no are -1 and 0 here, although & joins them as True and False.
                func side(_ value: Value) throws -> String { if case .yes(let isYes) = value { isYes ? "-1" : "0" } else { try text(value) } }
                return Formula.order(try side(left), try side(right))
            }
            let first = try number(left), second = try number(right)
            // Project counts with decimal numbers: 1.1 + 2.2 is 3.3.
            if abs(first - second) <= max(abs(first), abs(second)) * 1e-14 { return 0 }
            return first < second ? -1 : 1
        }

        // MARK: One kind of value from another

        func number(_ value: Value) throws -> Double {
            switch value {
            case .number(let number), .date(let number): return number
            case .yes(let isYes): return isYes ? -1 : 0
            case .text(let text):
                guard let number = at.region.amount(in: text) else { throw NoValue() }
                return number
            case .nothing: throw NoValue()
            }
        }

        /// Whether a condition is met: by a number that isn't 0 once it is a whole one, and by any text but a number that is 0.
        func isTrue(_ value: Value) -> Bool {
            switch value {
            case .number(let number), .date(let number): return number.rounded(.toNearestOrEven) != 0
            case .yes(let isYes): return isYes
            case .text(let text): return at.region.amount(in: text) != 0
            case .nothing: return false
            }
        }

        /// As & joins it to a text.
        func text(_ value: Value) throws -> String {
            switch value {
            case .number(let number): return Formula.text(number, at.region)
            case .text(let text): return text
            case .yes(let isYes): return isYes ? "True" : "False"
            case .date(let date): return at.region.text(ofDate: try known(date))
            case .nothing: throw NoValue()
            }
        }

        /// A date, from a number of days or a text too.
        func date(_ value: Value) throws -> Double {
            switch value {
            case .number(let number), .date(let number): return Formula.seconds(try known(number))
            case .text(let text):
                guard let read = at.region.date(in: text, today: at.now) else { throw NoValue() }
                return read.days
            case .yes, .nothing: throw NoValue()
            }
        }

        /// A date from the year 100 to 9999, which are Visual Basic's. NA is none.
        func known(_ date: Double) throws -> Double {
            guard date > -657_435, date < 2_958_466 else { throw NoValue() }
            return date
        }

        func finite(_ number: Double) throws -> Double {
            guard number.isFinite else { throw NoValue() }
            return number
        }

        /// A sum of dates and numbers. One with NA in it is a number.
        private func sum(_ sum: Double, isDate: Bool, _ left: Value, _ right: Value) throws -> Value {
            isDate && left != .noDate && right != .noDate ? .date(Formula.seconds(try finite(sum))) : .number(try finite(sum))
        }

        /// Keeps texts from growing without end.
        func limited(_ text: String) throws -> String {
            guard text.utf8.count <= Formula.longestText else { throw NoValue() }
            return text
        }
    }

    /// The same date to the second, so that dates reached in different ways are equal.
    static func seconds(_ date: Double) -> Double { (date * 86_400).rounded() / 86_400 }

    /// Two texts by their characters' codes: less than 0, 0 or more than 0.
    static func order(_ first: String, _ second: String) -> Int {
        first.utf16.elementsEqual(second.utf16) ? 0 : first.utf16.lexicographicallyPrecedes(second.utf16) ? -1 : 1
    }
}

extension Formula.Value {
    /// What a comparison gives.
    static func truth(_ isTrue: Bool) -> Formula.Value { .number(isTrue ? -1 : 0) }

    var isText: Bool { if case .text = self { true } else { false } }
    /// A date, or NA.
    var isAnyDate: Bool { if case .date = self { true } else { false } }

    /// The date to the minute, unless it is NA, a time without a day or no date at all.
    public var time: WallTime? {
        guard case .date(let date) = self, date >= 1, date < 2_958_466 else { return nil }
        return WallTime(minutes: Int((date * 1440 + 1e-6).rounded(.down)) - Formula.firstDay * 1440)
    }

    /// Whether it is a date that Project's calendar has.
    var isProjectDate: Bool { time.map { Region.projectDates.contains($0.dayIndex) } ?? false }
}
