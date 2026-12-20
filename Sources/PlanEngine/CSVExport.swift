// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation

/// The task list as CSV for Excel (SPEC 8).
public enum CSVExport {
    public static let header = [
        "ID", "Outline", "Name", "Duration", "Start", "Finish", "% Complete", "Predecessors",
        "Resources", "Cost", "Baseline Start", "Baseline Finish", "Total Slack (days)", "Critical",
    ]

    /// UTF-8 with a byte-order mark, so Excel reads the encoding correctly.
    public static func data(_ project: Project, baseline: Int = 0) -> Data {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(text(project, baseline: baseline).utf8))
        return data
    }

    public static func text(_ project: Project, baseline: Int = 0) -> String {
        let sizes = project.unitSizes
        let numbers = project.outlineNumbers()
        var rowOfUID: [Int: Int] = [:]
        for (index, task) in project.tasks.enumerated() { rowOfUID[task.uid] = index + 1 }
        var resourceNames: [Int: String] = [:]
        for resource in project.resources { resourceNames[resource.uid] = resource.name }

        var lines = [header.map(field).joined(separator: ",")]
        for (index, task) in project.tasks.enumerated() {
            let predecessors = task.predecessors.compactMap { link -> String? in
                guard let row = rowOfUID[link.predecessorUID] else { return nil }
                return linkText(row: row, link: link, sizes: sizes)
            }
            let resources = project.assignments(ofTask: task.uid).compactMap { assignment -> String? in
                guard let name = resourceNames[assignment.resourceUID] else { return nil }
                if abs(assignment.units - 1) < 0.000_5 { return name }
                return "\(name)[\(PlanDuration.numberText(assignment.units * 100))%]"
            }
            let saved = task.baselines[baseline]
            let slackDays = Double(task.totalSlack) / Double(max(1, project.minutesPerDay))
            let indent = String(repeating: "  ", count: max(0, task.outlineLevel - 1))
            let row: [String] = [
                String(index + 1),
                numbers[index],
                indent + task.name,
                task.duration.formatted(sizes),
                task.start.dateTimeText,
                task.finish.dateTimeText,
                "\(task.percentComplete)%",
                predecessors.joined(separator: ";"),
                resources.joined(separator: ";"),
                String(format: "%.2f", task.cost),
                saved?.start?.dateTimeText ?? "",
                saved?.finish?.dateTimeText ?? "",
                PlanDuration.numberText(slackDays),
                task.isCritical ? "Yes" : "No",
            ]
            lines.append(row.map(field).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// `3`, `4SS`, `5FS+2d`, `6FF-1d`, as Project writes predecessors.
    static func linkText(row: Int, link: Dependency, sizes: UnitSizes) -> String {
        var text = String(row)
        let hasLag = link.percentLag == nil && link.lag.minutes != 0
        if link.type != .finishToStart || hasLag { text += link.type.code }
        if hasLag {
            text += link.lag.minutes > 0 ? "+" : ""
            text += link.lag.compact(sizes)
        }
        return text
    }

    /// RFC 4180: quote a field holding a comma, quote, or line break.
    static func field(_ value: String) -> String {
        if value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}
