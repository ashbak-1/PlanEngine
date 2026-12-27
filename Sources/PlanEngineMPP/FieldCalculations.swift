// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine

/// What a custom field's values are worked out from.
struct FieldCalculation: Hashable {
    /// With the fields in it by number, as Project saves it.
    var formula: String?
    var summaries: SummaryCalculation

    /// Nil for a field whose values are all typed.
    init?(_ field: CustomField, in project: Project) {
        guard field.isCalculated else { return nil }
        formula = field.formula.map { Formula.withNumbers($0, for: field.fieldID, in: project) }
        summaries = field.summaries
    }

    init?(formula: String?, summaries: SummaryCalculation) {
        guard formula != nil || summaries != .none else { return nil }
        self.formula = formula
        self.summaries = summaries
    }
}

/// The formulas, roll-ups and graphical indicators of custom fields (setting `0x2401390`, docs/MPP.md 4.5): an entry for each
/// field that has one of them, or a list. What PlanEngine doesn't know of an entry stays as it is when the rest of it changes.
struct FieldCalculations {
    private struct Entry {
        static let head = 36

        let field: Int
        var flags = FieldCalculations.usual
        var formula: String?
        /// The formula's part: its text, a NUL and what fills up eight bytes.
        var text: [UInt8] = []
        /// The criteria of the indicators: for tasks, for summary tasks, for the project's own row.
        var criteria: [[UInt8]] = [[], [], []]

        init(_ field: Int) { self.field = field }

        /// Nil if it isn't laid out as in every file so far.
        init?(_ field: Int, _ bytes: Bytes) {
            self.field = field
            guard let flags = bytes.u32(0), bytes.u32(4) == 0xFFFF_FFFF else { return nil }
            let ends = (0..<7).compactMap { bytes.u32(8 + 4 * $0) }
            guard ends.count == 7, ends[0] >= Entry.head, ends[0] == ends[1], ends[1] == ends[2], ends[2] == ends[3], ends[3] <= ends[4], ends[4] <= ends[5],
                  ends[5] <= ends[6], ends[6] == bytes.count else { return nil }
            self.flags = flags
            text = bytes.part(Entry.head, ends[0] - Entry.head).array
            criteria = (3..<6).map { bytes.part(ends[$0], ends[$0 + 1] - ends[$0]).array }
            if flags & FieldCalculations.hasFormula != 0 { formula = Bytes(text).text() }
        }

        var bytes: [UInt8] {
            var end = Entry.head + text.count
            var out: [UInt8] = .le32s(flags, 0xFFFF_FFFF, end, end, end, end)
            for part in criteria {
                end += part.count
                out += .le32(end)
            }
            return out + text + criteria.flatMap { $0 }
        }

        /// Whether nothing is left that it is there for.
        var isEmpty: Bool { flags & ~FieldCalculations.usual == 0 && criteria.allSatisfy(\.isEmpty) }
    }

    /// Values in tooltips, and summary rows that take the other rows' indicators.
    private static let usual = 0x0D
    private static let hasFormula = 0x10, hasList = 0x1_0020, rollsUp = 0x40, isForSummaries = 0x80, rollUp = 12

    private var entries: [Entry] = []

    init() {}

    /// Nil if there is more to it than PlanEngine knows, so that it can't be written again.
    init?(_ bytes: Bytes?) {
        guard let bytes, let size = bytes.u32(0), size == bytes.count, let count = bytes.u32(4), count <= (size - 8) / 8 else { return nil }
        var at = 8 + 8 * count
        for index in 0..<count {
            guard let field = bytes.u32(8 + 8 * index), let start = bytes.u32(12 + 8 * index), start == at, let length = bytes.u32(start + 32), length <= size - start,
                  let entry = Entry(field, bytes.part(start, length)), entries.last.map({ $0.field < field }) ?? true else { return nil }
            entries.append(entry)
            at += length
        }
        guard at == size else { return nil }
    }

    func bytes() -> [UInt8] {
        let parts = entries.map(\.bytes)
        var index: [UInt8] = [], at = 8 + 8 * entries.count
        for (entry, part) in zip(entries, parts) {
            index += .le32s(entry.field, at)
            at += part.count
        }
        return .joined(.le32(at), .le32(entries.count), index, parts.flatMap { $0 })
    }

    /// What each field is worked out from, unless its values are typed.
    var calculations: [Int: FieldCalculation] {
        Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            let summaries: SummaryCalculation = if entry.flags & FieldCalculations.rollsUp != 0 {
                .rollUp(RollUp(rawValue: entry.flags >> FieldCalculations.rollUp & 15) ?? .maximum)
            } else { entry.flags & FieldCalculations.isForSummaries != 0 ? .formula : .none }
            return FieldCalculation(formula: entry.formula, summaries: summaries).map { (entry.field, $0) }
        })
    }

    /// Gives a field another formula or roll-up, or none. Its indicators stay.
    mutating func set(_ field: Int, _ calculation: FieldCalculation?) {
        let place = entries.firstIndex { $0.field >= field } ?? entries.count
        let isNew = place == entries.count || entries[place].field != field
        if isNew { entries.insert(Entry(field), at: place) }
        var flags = entries[place].flags & ~(FieldCalculations.hasFormula | FieldCalculations.rollsUp | FieldCalculations.isForSummaries | 15 << FieldCalculations.rollUp)
        switch calculation?.summaries ?? .none {
        case .none: break
        case .formula: flags |= FieldCalculations.isForSummaries
        case .rollUp(let kind): flags |= FieldCalculations.rollsUp | kind.rawValue << FieldCalculations.rollUp
        }
        // Nothing is chosen from a list where a formula says what the value is.
        if calculation?.formula != nil { flags = flags & ~FieldCalculations.hasList | FieldCalculations.hasFormula }
        entries[place].flags = flags
        if entries[place].formula != calculation?.formula {
            entries[place].formula = calculation?.formula
            var text = calculation?.formula.map { [UInt8].text($0) } ?? []
            text += .zeros((8 - text.count % 8) % 8)
            entries[place].text = text
        }
        if entries[place].isEmpty { entries.remove(at: place) }
    }

    /// Everything the file says of a field, its indicators too.
    mutating func remove(_ fields: Set<Int>) { entries.removeAll { fields.contains($0.field) } }
}
