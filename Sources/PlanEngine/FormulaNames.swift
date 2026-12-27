// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// Formulas as Project shows them and as it saves them (SPEC 5.12): `[Start]>#5/01/2027#` where the day comes first is saved as
/// `[MSPJ188744965]>#1/5/2027#` in an .mpp file.
extension Formula {
    /// The formula with each field's own name, and its dates as `region` writes them. A number PlanEngine has no name for stays, and so
    /// does what isn't a date.
    public static func withNames(_ formula: String, region: Region = .monthFirst) -> String {
        replacing(in: formula, fields: { fieldNumber($0).flatMap(FieldNames.name) },
                  dates: { Region.monthFirst.date(in: $0, today: nil).map { region.text(ofDate: $0.days) } })
    }

    /// The formula with each field's number, and its dates with the month first. `owner` is what the formula's field is of, `aliases` are the
    /// names given to custom fields, and `region` is where its dates were typed, which need a year. A name that no field has stays.
    public static func withNumbers(_ formula: String, of owner: FieldOwner, aliases: [Int: String] = [:], region: Region = .monthFirst) -> String {
        replacing(in: formula, fields: { FieldNames.number($0, of: owner, aliases: aliases).map { "MSPJ\($0)" } },
                  dates: { region.date(in: $0, today: nil).map { Region.monthFirst.text(ofDate: $0.days) } })
    }

    /// The formula with the dates between two # as another region writes them. What isn't a date with a year stays.
    static func withDates(_ formula: String, of region: Region, as other: Region) -> String {
        replacing(in: formula, fields: { _ in nil }, dates: { region.date(in: $0, today: nil).map { other.text(ofDate: $0.days) } })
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

    /// Changes what stands between square brackets and between two #, other than in a text. Nil leaves it.
    private static func replacing(in formula: String, fields: (String) -> String?, dates: (String) -> String?) -> String {
        var out = "", rest = Substring(formula), isText = false
        while let character = rest.first {
            if character == "\"" { isText.toggle() }
            let after = rest.dropFirst()
            if !isText, character == "[" || character == "#", let end = after.firstIndex(of: character == "[" ? "]" : "#") {
                let content = String(after[..<end])
                out += "\(character)\((character == "[" ? fields : dates)(content.trimmingCharacters(in: .whitespaces)) ?? content)\(after[end])"
                rest = after[after.index(after: end)...]
            } else {
                out.append(character)
                rest = after
            }
        }
        return out
    }
}
