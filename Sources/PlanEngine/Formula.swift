// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation

/// A custom field definition (Project XML `ExtendedAttributes`), with its formula
/// if it has one (SPEC 5.12).
public struct CustomField: Hashable, Sendable {
    public var fieldID: Int
    public var name: String
    public var alias: String
    public var formula: String?

    public init(fieldID: Int, name: String, alias: String = "", formula: String? = nil) {
        self.fieldID = fieldID
        self.name = name
        self.alias = alias
        self.formula = formula
    }

    /// The kind of value the field holds, from its name (Number1, Text3, Duration2...).
    public var kind: CustomFieldKind {
        for kind in CustomFieldKind.allCases where name.hasPrefix(kind.prefix) { return kind }
        return .text
    }
}

public enum CustomFieldKind: CaseIterable, Sendable {
    case cost, date, duration, finish, flag, number, start, text, outlineCode

    /// Project's name for the fields of this kind, before their number.
    public var prefix: String {
        switch self {
        case .cost: return "Cost"
        case .date: return "Date"
        case .duration: return "Duration"
        case .finish: return "Finish"
        case .flag: return "Flag"
        case .number: return "Number"
        case .start: return "Start"
        case .text: return "Text"
        case .outlineCode: return "Outline"
        }
    }
}

/// Project's numbers for its custom fields (`FieldID` in Project XML).
public enum CustomFieldID {
    public static let taskBase = 188_743_680, resourceBase = 205_520_896

    private static let task: [CustomFieldKind: [Int]] = [
        .text: [51, 54, 57, 60, 63, 66, 67, 68, 69, 70] + Array(317...336),
        .number: Array(87...91) + Array(302...316),
        .date: Array(265...274),
        .flag: Array(72...81) + Array(292...301),
        .cost: [106, 107, 108] + Array(258...264),
        .duration: [103, 104, 105] + Array(275...281),
        .start: [52, 55, 58, 61, 64, 282, 284, 286, 288, 290],
        .finish: [53, 56, 59, 62, 65, 283, 285, 287, 289, 291],
        .outlineCode: Array(stride(from: 416, through: 434, by: 2)),
    ]
    private static let resource: [CustomFieldKind: [Int]] = [
        .text: [8, 9, 30, 31, 32, 97, 98, 99, 100, 101] + Array(225...244),
        .number: Array(112...116) + Array(205...219),
        .date: Array(173...182),
        .flag: Array(127...135) + [126] + Array(195...204),
        .cost: [123, 124, 125] + Array(166...172),
        .duration: [117, 118, 119] + Array(183...189),
        .start: Array(102...106) + Array(220...224),
        .finish: Array(107...111) + Array(190...194),
        .outlineCode: Array(stride(from: 278, through: 296, by: 2)),
    ]
    private static let known: [Int: (kind: CustomFieldKind, number: Int)] = {
        var out: [Int: (kind: CustomFieldKind, number: Int)] = [:]
        for (base, fields) in [(taskBase, task), (resourceBase, resource)] {
            for (kind, ids) in fields { for (index, id) in ids.enumerated() { out[base + id] = (kind, index + 1) } }
        }
        return out
    }()

    /// The fields of one kind, in order: Text1 comes first in `tasks(.text)`.
    public static func tasks(_ kind: CustomFieldKind) -> [Int] { (task[kind] ?? []).map { taskBase + $0 } }
    public static func resources(_ kind: CustomFieldKind) -> [Int] { (resource[kind] ?? []).map { resourceBase + $0 } }

    /// The kind and number of a custom field, or nil for another field.
    public static func field(_ id: Int) -> (kind: CustomFieldKind, number: Int)? { known[id] }

    /// Project's own name for a custom field, such as Text1 or Outline Code2.
    public static func name(_ id: Int) -> String? {
        known[id].map { ($0.kind == .outlineCode ? "Outline Code" : $0.kind.prefix) + String($0.number) }
    }
}

/// A task's value in a custom field, as Project XML holds it (`ExtendedAttribute`).
public struct CustomValue: Hashable, Sendable {
    public var value: String
    public var durationFormat: Int?

    public init(_ value: String, durationFormat: Int? = nil) {
        self.value = value
        self.durationFormat = durationFormat
    }
}

/// Project's formula language for custom fields (SPEC 5.12): VBA-style expressions
/// over task fields, with Project's date functions on the project calendar.
public enum Formula {
    public enum Value: Equatable {
        case number(Double)
        case text(String)
        case bool(Bool)
        case date(WallTime)

        var number: Double {
            switch self {
            case .number(let x): return x
            case .text(let s): return Double(s.trimmingCharacters(in: .whitespaces)) ?? 0
            case .bool(let b): return b ? -1 : 0
            case .date(let d): return Double(d.minutes)
            }
        }

        var bool: Bool {
            switch self {
            case .bool(let b): return b
            case .text(let s): return s.lowercased() == "true" || (Double(s) ?? 0) != 0
            default: return number != 0
            }
        }

        var text: String {
            switch self {
            case .number(let x): return Formula.numberText(x)
            case .text(let s): return s
            case .bool(let b): return b ? "True" : "False"
            case .date(let d): return d.iso8601
            }
        }
    }

    public struct Failure: Error, CustomStringConvertible {
        public var description: String
    }

    /// The fields a formula can read, by name and by Project's field number (`[MSPJnnn]`
    /// in saved formulas; the numbers are those Project 16 wrote in the F family).
    static let fieldNumbers: [Int: String] = [
        188743694: "Name", 188744967: "Duration", 188743685: "Cost", 188743712: "% Complete",
        188743702: "Total Slack", 188744965: "Start", 188744966: "Finish", 188743705: "Priority",
    ]

    /// A task field's value for formulas: durations and slack in minutes, money in
    /// currency units, dates as dates.
    static func field(_ name: String, of task: PlanTask, in project: Project) -> Value? {
        switch name.lowercased() {
        case "name": return .text(task.name)
        case "duration": return .number(Double(task.duration.minutes))
        case "work": return .number(Double(task.work))
        case "cost": return .number(task.cost)
        case "actual cost": return .number(task.actualCost)
        case "fixed cost": return .number(task.fixedCost)
        case "% complete", "percent complete": return .number(Double(task.percentComplete))
        case "physical % complete": return .number(Double(task.physicalPercentComplete))
        case "total slack": return .number(Double(task.totalSlack))
        case "free slack": return .number(Double(task.freeSlack))
        case "priority": return .number(Double(task.priority))
        case "start": return .date(task.start)
        case "finish": return .date(task.finish)
        case "early start": return .date(task.earlyStart)
        case "early finish": return .date(task.earlyFinish)
        case "late start": return .date(task.lateStart)
        case "late finish": return .date(task.lateFinish)
        case "actual start": return task.actualStart.map { .date($0) } ?? .text("NA")
        case "actual finish": return task.actualFinish.map { .date($0) } ?? .text("NA")
        case "deadline": return task.deadline.map { .date($0) } ?? .text("NA")
        case "critical": return .bool(task.isCritical)
        case "milestone": return .bool(task.isShownAsMilestone)
        case "summary": return .bool(task.isSummary)
        case "active": return .bool(task.isActive)
        case "unique id": return .number(Double(task.uid))
        case "outline level": return .number(Double(task.outlineLevel))
        case "notes": return .text(task.notes)
        case "bcws": return .number(task.earnedValue.bcws)
        case "bcwp": return .number(task.earnedValue.bcwp)
        case "acwp": return .number(task.earnedValue.acwp)
        case "sv": return .number(task.earnedValue.sv)
        case "cv": return .number(task.earnedValue.cv)
        default:
            if let field = project.customFields.first(where: { $0.name.lowercased() == name.lowercased()
                                                              || (!$0.alias.isEmpty && $0.alias.lowercased() == name.lowercased()) }),
               let stored = task.customValues[field.fieldID] {
                return Formula.value(stored.value, kind: field.kind)
            }
            return nil
        }
    }

    static func value(_ text: String, kind: CustomFieldKind) -> Value {
        switch kind {
        case .number: return .number(Double(text) ?? 0)
        case .cost: return .number((Double(text) ?? 0) / 100)
        case .flag: return .bool(text == "1" || text.lowercased() == "true")
        case .duration: return .number(Double(XSDDuration.minutes(text) ?? 0))
        case .date, .start, .finish: return WallTime(iso8601: text).map { .date($0) } ?? .text("NA")
        case .text, .outlineCode: return .text(text)
        }
    }

    // MARK: Evaluating

    /// Evaluates `formula` for `task`.
    public static func evaluate(_ formula: String, task: PlanTask, in project: Project, calendar: WorkingTime) throws -> Value {
        var parser = Parser(tokens: try tokenize(formula))
        let expression = try parser.parseExpression()
        guard parser.atEnd else { throw Failure(description: "unexpected text after the formula") }
        let context = Context(task: task, project: project, calendar: calendar)
        return try expression.evaluate(context)
    }

    struct Context {
        let task: PlanTask
        let project: Project
        let calendar: WorkingTime
    }

    indirect enum Expression {
        case literal(Value)
        case field(String)
        case unary(String, Expression)
        case binary(String, Expression, Expression)
        case call(String, [Expression])

        func evaluate(_ c: Context) throws -> Value {
            switch self {
            case .literal(let v):
                return v
            case .field(let name):
                if name.uppercased().hasPrefix("MSPJ"), let number = Int(name.dropFirst(4)) {
                    guard let known = Formula.fieldNumbers[number] else {
                        throw Failure(description: "field [\(name)] is not supported")
                    }
                    return try Expression.field(known).evaluate(c)
                }
                guard let v = Formula.field(name, of: c.task, in: c.project) else {
                    throw Failure(description: "field [\(name)] is not supported")
                }
                return v
            case .unary(let op, let operand):
                let v = try operand.evaluate(c)
                return op == "-" ? .number(-v.number) : .bool(!v.bool)
            case .binary(let op, let l, let r):
                let a = try l.evaluate(c)
                if op == "and" && !a.bool { return .bool(false) }
                if op == "or" && a.bool { return .bool(true) }
                let b = try r.evaluate(c)
                return Formula.apply(op, a, b)
            case .call(let name, let args):
                return try Formula.call(name.lowercased(), args, c)
            }
        }
    }

    static func apply(_ op: String, _ a: Value, _ b: Value) -> Value {
        switch op {
        case "+":
            if case .date(let d) = a { return .date(d.adding(minutes: Int(rounding: b.number))) }
            if case .text(let x) = a, case .text(let y) = b { return .text(x + y) }
            return .number(a.number + b.number)
        case "-":
            if case .date(let d) = a {
                if case .date(let e) = b { return .number(Double(d.minutes - e.minutes) / 1440) }
                return .date(d.adding(minutes: -Int(rounding: b.number)))
            }
            return .number(a.number - b.number)
        case "*": return .number(a.number * b.number)
        case "/": return .number(b.number == 0 ? 0 : a.number / b.number)
        case "\\": return .number(b.number == 0 ? 0 : (a.number / b.number).rounded(.towardZero))
        case "mod": return .number(b.number == 0 ? 0 : a.number.truncatingRemainder(dividingBy: b.number))
        case "^": return .number(pow(a.number, b.number))
        case "&": return .text(a.text + b.text)
        case "and": return .bool(a.bool && b.bool)
        case "or": return .bool(a.bool || b.bool)
        default:
            let order: Int
            switch (a, b) {
            case (.text(let x), .text(let y)): order = x == y ? 0 : (x < y ? -1 : 1)
            case (.date(let x), .date(let y)): order = x == y ? 0 : (x < y ? -1 : 1)
            default: order = a.number == b.number ? 0 : (a.number < b.number ? -1 : 1)
            }
            switch op {
            case "=": return .bool(order == 0)
            case "<>": return .bool(order != 0)
            case "<": return .bool(order < 0)
            case ">": return .bool(order > 0)
            case "<=": return .bool(order <= 0)
            default: return .bool(order >= 0)
            }
        }
    }

    static func call(_ name: String, _ args: [Expression], _ c: Context) throws -> Value {
        func arg(_ i: Int) throws -> Value {
            guard i < args.count else { throw Failure(description: "\(name) needs \(i + 1) arguments") }
            return try args[i].evaluate(c)
        }
        func date(_ i: Int) throws -> WallTime {
            let v = try arg(i)
            if case .date(let d) = v { return d }
            if case .text(let s) = v, let d = WallTime(iso8601: s) { return d }
            throw Failure(description: "\(name) needs a date")
        }
        switch name {
        case "iif":
            return try arg(0).bool ? arg(1) : arg(2)
        case "switch":
            var i = 0
            while i + 1 < args.count {
                if try arg(i).bool { return try arg(i + 1) }
                i += 2
            }
            return .text("")
        case "choose":
            let index = Int(try arg(0).number)
            return index >= 1 && index < args.count ? try arg(index) : .text("")
        case "projdateadd":
            return .date(c.calendar.addWorking(try date(0), Int(rounding: try arg(1).number)))
        case "projdatesub":
            return .date(c.calendar.addWorking(try date(0), -Int(rounding: try arg(1).number)))
        case "projdatediff":
            return .number(Double(c.calendar.workingMinutes(from: try date(0), to: try date(1))))
        case "projdurconv":
            return .number(try arg(0).number)
        case "datediff":
            let unit = try arg(0).text.lowercased()
            let a = try date(1), b = try date(2)
            switch unit {
            case "n": return .number(Double(b.minutes - a.minutes))
            case "h": return .number(Double(b.minutes / 60 - a.minutes / 60))
            case "ww", "w": return .number(Double((b.dayIndex - a.dayIndex) / 7))
            case "m": return .number(Double((b.ymd.year - a.ymd.year) * 12 + b.ymd.month - a.ymd.month))
            case "yyyy": return .number(Double(b.ymd.year - a.ymd.year))
            default: return .number(Double(b.dayIndex - a.dayIndex))
            }
        case "dateadd":
            let unit = try arg(0).text.lowercased()
            let n = Int(rounding: try arg(1).number)
            let d = try date(2)
            switch unit {
            case "n": return .date(d.adding(minutes: n))
            case "h": return .date(d.adding(minutes: n * 60))
            case "ww", "w": return .date(d.adding(days: n * 7))
            default: return .date(d.adding(days: n))
            }
        case "year": return .number(Double(try date(0).ymd.year))
        case "month": return .number(Double(try date(0).ymd.month))
        case "day": return .number(Double(try date(0).ymd.day))
        case "weekday": return .number(Double(try date(0).weekday.rawValue))
        case "format":
            let v = try arg(0)
            return .text(args.count > 1 ? Formula.format(v, try arg(1).text) : v.text)
        case "ucase": return .text(try arg(0).text.uppercased())
        case "lcase": return .text(try arg(0).text.lowercased())
        case "trim": return .text(try arg(0).text.trimmingCharacters(in: .whitespaces))
        case "len": return .number(Double(try arg(0).text.count))
        case "left":
            return .text(String(try arg(0).text.prefix(max(0, Int(try arg(1).number)))))
        case "right":
            return .text(String(try arg(0).text.suffix(max(0, Int(try arg(1).number)))))
        case "mid":
            let s = Array(try arg(0).text)
            let start = max(1, Int(try arg(1).number)) - 1
            let length = args.count > 2 ? max(0, Int(try arg(2).number)) : s.count
            guard start < s.count else { return .text("") }
            return .text(String(s[start..<min(s.count, start + length)]))
        case "instr":
            let s = try arg(0).text, t = try arg(1).text
            guard let range = s.range(of: t) else { return .number(0) }
            return .number(Double(s.distance(from: s.startIndex, to: range.lowerBound) + 1))
        case "cstr", "str": return .text(try arg(0).text)
        case "cdbl", "val", "cint", "clng":
            let x = try arg(0).number
            return .number(name == "cint" || name == "clng" ? x.rounded(.toNearestOrEven) : x)
        case "abs": return .number(abs(try arg(0).number))
        case "int": return .number(try arg(0).number.rounded(.down))
        case "fix": return .number(try arg(0).number.rounded(.towardZero))
        case "sgn": let x = try arg(0).number; return .number(x > 0 ? 1 : x < 0 ? -1 : 0)
        case "sqr": return .number(sqrt(max(0, try arg(0).number)))
        case "round":
            let places = args.count > 1 ? Int(try arg(1).number) : 0
            let scale = pow(10, Double(places))
            return .number((try arg(0).number * scale).rounded(.toNearestOrEven) / scale)
        case "isnull": return .bool(false)
        default:
            throw Failure(description: "function \(name) is not supported")
        }
    }

    /// A number as VBA's CStr writes it: no trailing zeros, no exponent for everyday sizes.
    static func numberText(_ x: Double) -> String {
        let rounded = (x * 1e9).rounded() / 1e9
        if rounded == rounded.rounded() && abs(rounded) < 1e15 { return String(Int64(rounded)) }
        var text = String(format: "%.9f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// Format() with a numeric pattern such as "0", "0.0", "#,##0.00" or "0%".
    static func format(_ v: Value, _ pattern: String) -> String {
        if case .date(let d) = v {
            let (y, m, day) = d.ymd
            return String(format: "%02d/%02d/%04d", day, m, y)
        }
        var number = v.number
        let percent = pattern.hasSuffix("%")
        if percent { number *= 100 }
        let core = percent ? String(pattern.dropLast()) : pattern
        let decimals = core.split(separator: ".", maxSplits: 1).dropFirst().first.map { $0.filter { $0 == "0" || $0 == "#" }.count } ?? 0
        var text = String(format: "%.\(decimals)f", number)
        if core.contains(",") {
            let parts = text.split(separator: ".", maxSplits: 1)
            var whole = String(parts[0])
            let negative = whole.hasPrefix("-")
            if negative { whole.removeFirst() }
            var grouped = ""
            for (i, ch) in whole.reversed().enumerated() {
                if i > 0 && i % 3 == 0 { grouped.append(",") }
                grouped.append(ch)
            }
            text = (negative ? "-" : "") + String(grouped.reversed()) + (parts.count > 1 ? "." + parts[1] : "")
        }
        return text + (percent ? "%" : "")
    }

    // MARK: Parsing

    enum Token: Equatable {
        case number(Double), text(String), field(String), name(String), symbol(String)
    }

    static func tokenize(_ s: String) throws -> [Token] {
        let chars = Array(s)
        var out: [Token] = []
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace { i += 1; continue }
            if ch == "\"" {
                var text = ""
                i += 1
                while i < chars.count {
                    if chars[i] == "\"" {
                        if i + 1 < chars.count && chars[i + 1] == "\"" { text.append("\""); i += 2; continue }
                        break
                    }
                    text.append(chars[i]); i += 1
                }
                guard i < chars.count else { throw Failure(description: "a string is not closed") }
                i += 1
                out.append(.text(text))
            } else if ch == "[" {
                var name = ""
                i += 1
                while i < chars.count && chars[i] != "]" { name.append(chars[i]); i += 1 }
                guard i < chars.count else { throw Failure(description: "a field name is not closed") }
                i += 1
                out.append(.field(name.trimmingCharacters(in: .whitespaces)))
            } else if ch.isNumber || (ch == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                var text = ""
                while i < chars.count && (chars[i].isNumber || chars[i] == ".") { text.append(chars[i]); i += 1 }
                out.append(.number(Double(text) ?? 0))
            } else if ch.isLetter || ch == "_" {
                var text = ""
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { text.append(chars[i]); i += 1 }
                out.append(.name(text))
            } else {
                let two = i + 1 < chars.count ? String([ch, chars[i + 1]]) : ""
                if ["<=", ">=", "<>"].contains(two) {
                    out.append(.symbol(two)); i += 2
                } else if "+-*/\\^&=<>(),;".contains(ch) {
                    // Some locales separate arguments with ";" (the manifest's descriptions do).
                    out.append(.symbol(ch == ";" ? "," : String(ch))); i += 1
                } else {
                    throw Failure(description: "unexpected character \(ch)")
                }
            }
        }
        return out
    }

    struct Parser {
        var tokens: [Token]
        var index = 0

        var atEnd: Bool { index >= tokens.count }
        func peek() -> Token? { index < tokens.count ? tokens[index] : nil }

        mutating func take(_ symbol: String) -> Bool {
            if peek() == .symbol(symbol) { index += 1; return true }
            return false
        }

        mutating func takeWord(_ word: String) -> Bool {
            if case .name(let n)? = peek(), n.lowercased() == word { index += 1; return true }
            return false
        }

        mutating func parseExpression() throws -> Expression { try parseOr() }

        mutating func parseOr() throws -> Expression {
            var left = try parseAnd()
            while takeWord("or") { left = .binary("or", left, try parseAnd()) }
            return left
        }

        mutating func parseAnd() throws -> Expression {
            var left = try parseNot()
            while takeWord("and") { left = .binary("and", left, try parseNot()) }
            return left
        }

        mutating func parseNot() throws -> Expression {
            if takeWord("not") { return .unary("not", try parseNot()) }
            return try parseComparison()
        }

        mutating func parseComparison() throws -> Expression {
            var left = try parseConcat()
            while true {
                guard case .symbol(let s)? = peek(), ["=", "<>", "<", ">", "<=", ">="].contains(s) else { break }
                index += 1
                left = .binary(s, left, try parseConcat())
            }
            return left
        }

        mutating func parseConcat() throws -> Expression {
            var left = try parseAdd()
            while take("&") { left = .binary("&", left, try parseAdd()) }
            return left
        }

        mutating func parseAdd() throws -> Expression {
            var left = try parseMod()
            while true {
                if take("+") { left = .binary("+", left, try parseMod()) }
                else if take("-") { left = .binary("-", left, try parseMod()) }
                else { break }
            }
            return left
        }

        mutating func parseMod() throws -> Expression {
            var left = try parseIntDiv()
            while takeWord("mod") { left = .binary("mod", left, try parseIntDiv()) }
            return left
        }

        mutating func parseIntDiv() throws -> Expression {
            var left = try parseMul()
            while take("\\") { left = .binary("\\", left, try parseMul()) }
            return left
        }

        mutating func parseMul() throws -> Expression {
            var left = try parseUnary()
            while true {
                if take("*") { left = .binary("*", left, try parseUnary()) }
                else if take("/") { left = .binary("/", left, try parseUnary()) }
                else { break }
            }
            return left
        }

        mutating func parseUnary() throws -> Expression {
            if take("-") { return .unary("-", try parseUnary()) }
            if take("+") { return try parseUnary() }
            return try parsePower()
        }

        mutating func parsePower() throws -> Expression {
            let base = try parsePrimary()
            if take("^") { return .binary("^", base, try parseUnary()) }
            return base
        }

        mutating func parsePrimary() throws -> Expression {
            guard let token = peek() else { throw Failure(description: "the formula ends too soon") }
            index += 1
            switch token {
            case .number(let x): return .literal(.number(x))
            case .text(let s): return .literal(.text(s))
            case .field(let name): return .field(name)
            case .symbol("("):
                let inner = try parseExpression()
                guard take(")") else { throw Failure(description: "a ( is not closed") }
                return inner
            case .name(let n):
                switch n.lowercased() {
                case "true": return .literal(.bool(true))
                case "false": return .literal(.bool(false))
                default: break
                }
                guard take("(") else { throw Failure(description: "\(n) is not a function call") }
                var args: [Expression] = []
                if !take(")") {
                    repeat { args.append(try parseExpression()) } while take(",")
                    guard take(")") else { throw Failure(description: "\(n)( is not closed") }
                }
                return .call(n, args)
            default:
                throw Failure(description: "unexpected \(token)")
            }
        }
    }
}

/// Fills in every formula custom field after scheduling (SPEC 5.12).
enum FormulaCalculator {
    static func apply(to project: inout Project) {
        let formulas = project.customFields.filter { ($0.formula ?? "").isEmpty == false }
        guard !formulas.isEmpty else { return }
        let calendar = ClockFactory(project: project).calendar(nil)
        var warned = Set<Int>()
        for index in project.tasks.indices {
            let task = project.tasks[index]
            for field in formulas {
                // Project leaves summary rows out unless told to use the formula there.
                if task.isSummary {
                    project.tasks[index].customValues[field.fieldID] = nil
                    continue
                }
                do {
                    let value = try Formula.evaluate(field.formula ?? "", task: task, in: project, calendar: calendar)
                    project.tasks[index].customValues[field.fieldID] = stored(value, kind: field.kind)
                } catch {
                    if !warned.contains(field.fieldID) {
                        warned.insert(field.fieldID)
                        project.scheduleWarnings.append(PlanWarning(
                            "The formula in \(field.alias.isEmpty ? field.name : field.alias) can't be calculated: \(error). Its values were left as they were."))
                    }
                }
            }
        }
    }

    /// The value as Project saves it; a zero, empty or false value is left out, as
    /// Project leaves it out (F-001: no Number1 for a value of 0).
    static func stored(_ value: Formula.Value, kind: CustomFieldKind) -> CustomValue? {
        switch kind {
        case .number:
            let x = value.number
            return abs(x) < 1e-12 ? nil : CustomValue(Formula.numberText(x))
        case .cost:
            let cents = (value.number * 100).rounded()
            return cents == 0 ? nil : CustomValue(Formula.numberText(cents))
        case .flag:
            return value.bool ? CustomValue("1") : nil
        case .duration:
            let minutes = Int(rounding: value.number)
            return minutes == 0 ? nil : CustomValue(XSDDuration.text(minutes: minutes), durationFormat: 21)
        case .date, .start, .finish:
            if case .date(let d) = value { return CustomValue(d.iso8601) }
            return nil
        case .text, .outlineCode:
            let text = value.text
            return text.isEmpty ? nil : CustomValue(text)
        }
    }
}
