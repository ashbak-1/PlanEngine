// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// The fields in a formula, by name and by number (SPEC 5.12). Project shows `[Name]` and saves `[MSPJ188743694]`.
extension Formula {
    /// The formula with each field's own name, as Project shows it. A number PlanEngine has no name for stays.
    public static func withNames(_ formula: String) -> String {
        replacingFields(in: formula) { fieldNumber($0).flatMap(FieldNames.name) }
    }

    /// The formula with each field's number, as Project saves it. `owner` is what the formula's field is of, and `aliases`
    /// are the names given to custom fields. A name that no field has stays.
    public static func withNumbers(_ formula: String, of owner: FieldOwner, aliases: [Int: String] = [:]) -> String {
        replacingFields(in: formula) { FieldNames.number($0, of: owner, aliases: aliases).map { "MSPJ\($0)" } }
    }

    /// The formula of a plan's custom field with numbers. Two formulas that Project shows alike are alike here too: a few fields
    /// have a second number.
    package static func withNumbers(_ formula: String, for field: Int, in project: Project) -> String {
        withNumbers(withNames(formula), of: FieldOwner(field) ?? .task,
                    aliases: Dictionary(project.customFields.lazy.filter { !$0.alias.isEmpty }.map { ($0.fieldID, $0.alias) }, uniquingKeysWith: { first, _ in first }))
    }

    /// The number in `MSPJ188743694`.
    static func fieldNumber(_ name: String) -> Int? {
        let name = name.trimmingCharacters(in: .whitespaces)
        return name.prefix(4).uppercased() == "MSPJ" ? Int(name.dropFirst(4)) : nil
    }

    /// Changes what stands between square brackets, other than in a text. Nil leaves it.
    private static func replacingFields(in formula: String, by change: (String) -> String?) -> String {
        var out = "", rest = Substring(formula), isText = false
        while let character = rest.first {
            if character == "\"" { isText.toggle() }
            if character == "[", !isText, let end = rest.firstIndex(of: "]") {
                let name = String(rest[rest.index(after: rest.startIndex)..<end])
                out += "[" + (change(name.trimmingCharacters(in: .whitespaces)) ?? name) + "]"
                rest = rest[rest.index(after: end)...]
            } else {
                out.append(character)
                rest.removeFirst()
            }
        }
        return out
    }
}
