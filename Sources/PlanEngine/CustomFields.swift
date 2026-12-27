// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// A custom field definition (Project XML `ExtendedAttributes`), with its formula
/// if it has one (SPEC 5.12).
public struct CustomField: Hashable, Sendable {
    public var fieldID: Int
    public var name: String
    public var alias: String
    /// The formula every row that isn't a summary takes its value from. Project saves the fields
    /// in it by number; `Formula.withNames` and `Formula.withNumbers` change one into the other.
    public var formula: String?
    /// Where summary tasks take their value from.
    public var summaries: SummaryCalculation

    public init(fieldID: Int, name: String, alias: String = "", formula: String? = nil, summaries: SummaryCalculation = .none) {
        self.fieldID = fieldID
        self.name = name
        self.alias = alias
        self.formula = formula
        self.summaries = summaries
    }

    /// The kind of value the field holds, from its number or else its name (Number1, Text3, Duration2...).
    public var kind: CustomFieldKind {
        if let known = CustomFieldID.field(fieldID) { return known.kind }
        for kind in CustomFieldKind.allCases where name.hasPrefix(kind.prefix) { return kind }
        return .text
    }

    /// Whether any row's value is worked out and not typed.
    public var isCalculated: Bool { formula != nil || summaries != .none }

    /// Whether the value is worked out on summary tasks, or on the other rows. A text can't be added up, for example.
    public func isCalculated(onSummary: Bool) -> Bool {
        let hasFormula = !(formula ?? "").isEmpty
        guard onSummary else { return hasFormula }
        switch summaries {
        case .none: return false
        case .formula: return hasFormula
        case .rollUp(let how): return kind.rollUps.contains(how)
        }
    }
}

/// Where a custom field's value on a summary task comes from (Project's "Calculation for task and group summary rows").
public enum SummaryCalculation: Hashable, Sendable {
    /// It is typed there, or empty in a field with a formula.
    case none
    case rollUp(RollUp)
    /// The field's formula, as on other tasks.
    case formula

    /// From Project XML's `CalculationType` and `RollupType`.
    public init(calculationType: Int?, rollupType: Int?) {
        switch calculationType {
        case 1: self = .rollUp(rollupType.flatMap(RollUp.init(rawValue:)) ?? .maximum)
        case 2: self = .formula
        default: self = .none
        }
    }

    public var calculationType: Int? {
        switch self {
        case .none: return nil
        case .rollUp: return 1
        case .formula: return 2
        }
    }

    public var rollupType: Int? { if case .rollUp(let kind) = self { kind.rawValue } else { nil } }
}

/// How the values under a summary task become its own, by Project XML's `RollupType`.
public enum RollUp: Int, CaseIterable, Sendable {
    /// The largest, or for a flag whether any is set.
    case maximum = 0
    /// The smallest, or for a flag whether all are set.
    case minimum = 1
    /// How many tasks are under it, summary tasks too.
    case countAll = 2
    case sum = 3
    /// The average of the tasks under it that aren't summary tasks.
    case average = 4
    /// The average of the tasks one level under it.
    case averageOfFirstLevel = 5
    case countOfFirstLevel = 6
    /// How many tasks that aren't summary tasks are under it.
    case countOfTasks = 7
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

/// A task's or a resource's value in a custom field, as Project XML holds it (`ExtendedAttribute`).
public struct CustomValue: Hashable, Sendable {
    public var value: String
    public var durationFormat: Int?

    public init(_ value: String, durationFormat: Int? = nil) {
        self.value = value
        self.durationFormat = durationFormat
    }
}
