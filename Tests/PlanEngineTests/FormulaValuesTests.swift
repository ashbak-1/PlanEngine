// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// Formulas and roll-ups with the value Microsoft Project gave for every task and resource (docs/CONFORMANCE.md, 3.31), against PlanEngine's.
final class FormulaValuesTests: XCTestCase {
    /// A line of `Conformance/formulas/values.tsv`.
    private struct Field {
        var id: Int
        var name: String
        /// Nil for a field whose values are typed.
        var summaries: SummaryCalculation?
        var formula: String
        /// Why PlanEngine gives something else in the rows marked with ≠.
        var reason: String
        var values: [Int: String] = [:]
        var marked: Set<Int> = []
        /// The rows below a roll-up have typed values, unless there is a formula for them.
        func isTyped(onSummary: Bool) -> Bool { summaries == nil || formula.isEmpty && !onSummary }
    }

    func testGivesProjectsValues() throws {
        var fields = 0, values = 0, differences: [String] = []
        for (plan, today, sets) in try table() {
            var scheduled = try MSPDIReader.read(contentsOf: folder.appendingPathComponent(plan)).project
            scheduled.currentDate = today
            // The computer Project ran on writes the day first.
            scheduled.region = .dayFirst
            scheduled.reschedule()
            for set in sets {
                var project = scheduled
                for field in set {
                    project.customFields.append(CustomField(fieldID: field.id, name: field.name, formula: field.formula.isEmpty ? nil : field.formula, summaries: field.summaries ?? .none))
                    for row in project.tasks.indices where FieldOwner(field.id) == .task && field.isTyped(onSummary: project.tasks[row].isSummary) {
                        project.tasks[row].customValues[field.id] = field.values[project.tasks[row].uid].map { CustomValue($0) }
                    }
                    for row in project.resources.indices where FieldOwner(field.id) == .resource && field.isTyped(onSummary: false) {
                        project.resources[row].customValues[field.id] = field.values[project.resources[row].uid].map { CustomValue($0) }
                    }
                }
                FormulaCalculator.apply(to: &project)
                XCTAssertEqual(project.scheduleWarnings.map(\.message), scheduled.scheduleWarnings.map(\.message))
                for field in set where field.summaries != nil {
                    fields += 1
                    let rows = FieldOwner(field.id) == .task
                        ? project.tasks.filter { !field.isTyped(onSummary: $0.isSummary) }.map { ($0.uid, $0.customValues[field.id]?.value) }
                        : project.resources.map { ($0.uid, $0.customValues[field.id]?.value) }
                    for (uid, have) in rows {
                        values += 1
                        let want = field.values[uid], isSame = FormulaValuesTests.isSame(want, have)
                        if field.marked.contains(uid) {
                            if isSame { differences.append("\(field.name) \(field.formula), row \(uid): \(have ?? "none") is right now; take away its mark (\(field.reason))") }
                        } else if !isSame {
                            differences.append("\(field.name) \(field.formula), row \(uid): \(have ?? "none"), in Project \(want ?? "none")")
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(fields, 600)
        XCTAssertGreaterThan(values, 6_000)
        XCTAssertTrue(differences.isEmpty, "\(differences.count) values:\n" + differences.prefix(40).joined(separator: "\n"))
    }

    /// Project leaves 0, no and an empty value out, and its XML has two decimals.
    private static func isSame(_ want: String?, _ have: String?) -> Bool {
        if (want ?? "0") == (have ?? "0") { return true }
        guard let want = Double(want ?? "0"), let have = Double(have ?? "0") else { return false }
        return abs(want - have) < 0.0051
    }

    private var folder: URL { Conformance.root.appendingPathComponent("formulas") }

    /// Each plan with its current date, and the fields that belong together.
    private func table() throws -> [(plan: String, today: WallTime?, sets: [[Field]])] {
        var out: [(plan: String, today: WallTime?, sets: [[Field]])] = []
        for line in try String(contentsOf: folder.appendingPathComponent("values.tsv"), encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch parts[0] {
            case "plan": out.append((parts[1], WallTime(iso8601: parts[2]), []))
            case "fields": out[out.count - 1].sets.append([])
            default:
                var field = Field(id: try XCTUnwrap(FieldNames.number(parts[1], of: parts[0] == "task" ? .task : .resource)), name: parts[1], formula: parts[3], reason: parts[4])
                switch parts[2] {
                case "typed": break
                case "none": field.summaries = SummaryCalculation.none
                case "formula": field.summaries = .formula
                default: field.summaries = .rollUp(try XCTUnwrap(RollUp.allCases.first { "\($0)" == parts[2] }))
                }
                for value in parts.dropFirst(5) {
                    let sign = try XCTUnwrap(value.firstIndex { $0 == "=" || $0 == "≠" }), uid = try XCTUnwrap(Int(value[..<sign]))
                    let own = String(value[value.index(after: sign)...])
                    if !own.isEmpty { field.values[uid] = own }
                    if value[sign] == "≠" { field.marked.insert(uid) }
                }
                out[out.count - 1].sets[out[out.count - 1].sets.count - 1].append(field)
            }
        }
        return out
    }
}
