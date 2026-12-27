// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation
import ResultFiles
import XCTest
@testable import PlanEngine

/// The conformance cases (docs/CONFORMANCE.md): PlanEngine and Microsoft Project
/// calculate the same input plans, and every saved value is compared.
final class ConformanceTests: XCTestCase {
    /// PlanEngine's own results, written as Project XML and read back as expected
    /// values, must compare equal. This checks every input opens and the
    /// comparison itself works, before any result from Project arrives.
    func testHarnessAgainstPlanEnginesOwnResults() throws {
        let cases = try Conformance.cases()
        XCTAssertGreaterThanOrEqual(cases.count, 100, "the generator writes over 100 cases")
        var differences: [Conformance.Difference] = []
        for item in cases {
            let project = try Conformance.run(item)
            let expected = try Conformance.Expected(xml: MSPDIWriter.data(project))
            // A cost resource's Work is a value for Project alone.
            let money = project.resources.filter { $0.type == .cost }.map { " / " + $0.name }
            differences += Conformance.compare(item.name, expected: expected, actual: project).filter { difference in
                difference.field != "Work" || !money.contains { difference.item.hasSuffix($0) }
            }
        }
        XCTAssertTrue(differences.isEmpty, "\n" + Conformance.table(differences.prefix(40)))
    }

    /// Every input PlanEngine opens without a warning: the generator only writes what the reader supports.
    func testInputsOpenWithoutWarnings() throws {
        var problems: [String] = []
        for item in try Conformance.cases() where !Conformance.pendingFamilies.contains(String(item.name.prefix(1))) {
            let result = try MSPDIReader.read(contentsOf: item.input)
            problems += result.warnings.map { "\(item.name): \($0.message)" }
        }
        XCTAssertTrue(problems.isEmpty, problems.prefix(20).joined(separator: "\n"))
    }

    /// PlanEngine against every result Microsoft Project has saved so far. Reports
    /// differences; fails on unexplained ones only when CONFORMANCE_STRICT is set
    /// (the Conformance workflow), so work can go on while they are worked through.
    func testAgainstMicrosoftProject() throws {
        var compared = 0, waiting = 0
        var differences: [Conformance.Difference] = []
        for item in try Conformance.cases() {
            let url = item.result
            guard FileManager.default.fileExists(atPath: url.path) else {
                waiting += 1
                continue
            }
            compared += 1
            let expected = try Conformance.Expected(xml: Data(contentsOf: url))
            let today = expected.project["CurrentDate"].flatMap { WallTime(iso8601: $0) }
            differences += Conformance.compare(item.name, expected: expected, actual: try Conformance.run(item, currentDate: today))
        }
        let known = Conformance.knownDifferences()
        let open = differences.filter { !known.contains($0.key) && !known.contains($0.anyCaseKey) }
        let summary = "Conformance: \(compared) cases compared with Microsoft Project, \(waiting) waiting for a result; "
            + "\(open.count) unexplained differences, \(differences.count - open.count) known."
        print(summary)
        Conformance.writeReport(title: "Conformance with Microsoft Project", summary: summary, open: open)
        try Conformance.checkNoStepBack(open, against: "open-differences.txt")
        if ProcessInfo.processInfo.environment["CONFORMANCE_STRICT"] != nil {
            // Release gate (CONFORMANCE section 5): every case has a result from Project.
            XCTAssertEqual(waiting, 0, "\(waiting) cases have no result from Microsoft Project yet")
            XCTAssertTrue(open.isEmpty, "\n" + Conformance.table(open.prefix(60)))
        }
    }

    /// A cost resource the way Project saves its own (run 2e probe, CONFORMANCE 3.13):
    /// Type 0 with IsCostResource 1, and an internal value in the assignment's Work.
    func testReadsProjectsOwnCostResource() throws {
        let url = Conformance.root.appendingPathComponent("probes/_probe-cost.xml")
        var project = try MSPDIReader.read(contentsOf: url).project
        project.reschedule()
        let travel = try XCTUnwrap(project.resources.first { $0.name == "Travel" })
        XCTAssertEqual(travel.type, .cost)
        let trip = try XCTUnwrap(project.assignments.first { $0.resourceUID == travel.uid })
        XCTAssertEqual(trip.work, 0, "Work holds an internal value for a cost assignment, not work")
        XCTAssertEqual(trip.cost, 500, accuracy: 0.001)
    }

    /// Files Microsoft Project itself wrote (the first run in Conformance/project-files
    /// and the answer key in Conformance/project): PlanEngine opens each one, recalculates it and should arrive at the values Project
    /// saved in it (CONFORMANCE section 3.4). No file of the answer key may differ in more values than
    /// recorded, apart from the known differences; the first run's, whose units were wrong, only report.
    func testRecalculatesFilesProjectWrote() throws {
        let urls = Conformance.xmlFiles(under: Conformance.root.appendingPathComponent("project-files"))
            + Conformance.xmlFiles(under: Conformance.projectResults)
        var differences: [Conformance.Difference] = []
        for url in urls {
            let name = url.deletingLastPathComponent().lastPathComponent + "/" + url.deletingPathExtension().lastPathComponent
            let data = try Data(contentsOf: url)
            let result = try MSPDIReader.read(data)
            for warning in result.warnings {
                differences.append(Conformance.Difference(caseName: name, item: "(reader)", field: "warning",
                                                          project: "", planengine: warning.message))
            }
            var project = result.project
            project.reschedule()
            differences += Conformance.compare(name, expected: try Conformance.Expected(xml: data), actual: project)
        }
        if let path = ProcessInfo.processInfo.environment["PROJECT_FILES_DIFFERENCES"] {
            try differences.map { [$0.caseName, $0.item, $0.field, $0.project, $0.planengine].joined(separator: "\t") }
                .joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        let cases = Set(differences.map(\.caseName)).count
        let summary = "Files Project wrote: \(urls.count) reopened and recalculated by PlanEngine; "
            + "\(urls.count - cases) match exactly, \(cases) have differences (\(differences.count) values)."
        print(summary)
        Conformance.writeReport(title: "Recalculating files Microsoft Project wrote", summary: summary, open: differences)
        let known = Conformance.knownDifferences()
        let unexpected = differences.filter { difference in
            guard difference.caseName.hasPrefix("project/") else { return false }
            var plain = difference
            plain.caseName = String(difference.caseName.dropFirst("project/".count))
            return !known.contains(plain.key) && !known.contains(plain.anyCaseKey)
        }
        try Conformance.checkNoStepBack(unexpected, against: "open-recalculations.txt")
        if ProcessInfo.processInfo.environment["CONFORMANCE_STRICT"] != nil {
            XCTAssertTrue(unexpected.isEmpty, "\n" + Conformance.table(unexpected.prefix(40)))
        }
    }

    /// The plans as Project's import left them (`Conformance/opened`), recalculated: nothing was edited or levelled,
    /// so what differs is a date rule and nothing else (CONFORMANCE 3.24). None may differ in more values than recorded.
    func testRecalculatesPlansAsProjectOpenedThem() throws {
        let urls = Conformance.xmlFiles(under: Conformance.root.appendingPathComponent("opened"))
        var differences: [Conformance.Difference] = []
        for url in urls {
            let data = try Data(contentsOf: url)
            var project = try MSPDIReader.read(data).project
            project.reschedule()
            differences += Conformance.compare(url.deletingPathExtension().lastPathComponent,
                                               expected: try Conformance.Expected(xml: data), actual: project)
        }
        let known = Conformance.knownDifferences()
        let open = differences.filter { !known.contains("opened/" + $0.key) && !known.contains($0.anyCaseKey) }
        let cases = Set(open.map(\.caseName)).count
        let summary = "Plans as Project opened them: \(urls.count) recalculated by PlanEngine; "
            + "\(urls.count - cases) match exactly, \(cases) have differences (\(open.count) values), \(differences.count - open.count) known."
        print(summary)
        Conformance.writeReport(title: "Recalculating plans as Microsoft Project opened them", summary: summary, open: open)
        try Conformance.checkNoStepBack(open, against: "open-as-opened.txt")
        if ProcessInfo.processInfo.environment["CONFORMANCE_STRICT"] != nil {
            XCTAssertTrue(open.isEmpty, "\n" + Conformance.table(open.prefix(40)))
        }
    }
}

enum Conformance {
    /// The repository's Conformance folder, with Project's results unpacked.
    static var root: URL { ResultFiles.root }
    static var inputs: URL { root.appendingPathComponent("inputs") }
    static var projectResults: URL { root.appendingPathComponent("project") }

    /// Case families whose phase PlanEngine does not calculate yet (CONFORMANCE 3.2):
    /// their inputs may hold elements the reader keeps without using.
    static let pendingFamilies: Set<String> = []

    /// Every .xml file under a folder, in name order.
    static func xmlFiles(under folder: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        var out: [URL] = []
        for case let url as URL in walker where url.pathExtension.lowercased() == "xml" {
            out.append(url)
        }
        return out.sorted { $0.path < $1.path }
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    struct Action {
        var kind: String
        var args: [String]
    }

    struct Case {
        var name: String
        var actions: [Action]
        /// The folder its `inputs` and Project's results, `project`, are in.
        var folder = root

        var input: URL { folder.appendingPathComponent("inputs/\(name).xml") }
        var result: URL { folder.appendingPathComponent("project/\(name).xml") }
        /// The plan as Project's import left it, where that was kept (CONFORMANCE 3.18).
        var opened: URL { root.appendingPathComponent("opened/\(name).xml") }
    }

    /// The cases and their edits: the generated ones, and the small plans that each ask Project
    /// one question (`probes`).
    static func cases() throws -> [Case] {
        try [root, root.appendingPathComponent("probes")].flatMap(cases(in:))
    }

    static func cases(in folder: URL) throws -> [Case] {
        let text = try String(contentsOf: folder.appendingPathComponent("inputs/manifest.csv"), encoding: .utf8)
        var out: [Case] = []
        for line in text.split(separator: "\n").dropFirst() {
            // The first five fields never hold commas; the description may.
            let fields = line.split(separator: ",", maxSplits: 5, omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard fields.count >= 2, !fields[0].isEmpty else { continue }
            let args = Array(fields[2..<min(5, fields.count)]).filter { !$0.isEmpty }
            let action = Action(kind: fields[1], args: args)
            if out.last?.name == fields[0] {
                out[out.count - 1].actions.append(action)
            } else {
                out.append(Case(name: fields[0], actions: [action], folder: folder))
            }
        }
        return out
    }

    /// PlanEngine's result for a case: open the input, apply the edits.
    /// `currentDate`: Project replaces the plan's current date with the day it ran
    /// (runs 1 and 2); earned value without a status date is measured at it (SPEC 5.9).
    static func run(_ item: Case, currentDate: WallTime? = nil) throws -> Project {
        // Project calculated its result from the plan its import made of the input.
        let asOpened = currentDate != nil && FileManager.default.fileExists(atPath: item.opened.path)
        var project = try MSPDIReader.read(contentsOf: asOpened ? item.opened : item.input).project
        if let currentDate { project.currentDate = currentDate }
        project.reschedule()
        // A phase not built yet can leave an action with nothing to act on (P-002 links
        // to a task the inserted plan would bring); those actions are skipped until the
        // phase lands and its family leaves pendingFamilies.
        let pending = pendingFamilies.contains(String(item.name.prefix(1)))
        for action in item.actions {
            if pending {
                try? apply(action, to: &project, in: item.name)
            } else {
                try apply(action, to: &project, in: item.name)
            }
        }
        // The run asks Project to calculate once more before it saves (run_project.ps1).
        project.reschedule()
        return project
    }

    static func apply(_ action: Action, to project: inout Project, in name: String) throws {
        func arg(_ index: Int) throws -> String {
            guard index < action.args.count else { throw Failure("\(name): \(action.kind) needs argument \(index + 1)") }
            return action.args[index]
        }
        func task(_ taskName: String) throws -> Int {
            guard let task = project.tasks.first(where: { $0.name == taskName }) else {
                throw Failure("\(name): no task named \(taskName)")
            }
            return task.uid
        }
        switch action.kind {
        case "open":
            break
        case "calculate", "reopen": // Project calculates, or saves the plan and opens it again.
            project.reschedule()
        case "manual":
            project.setManual(try task(arg(0)), try arg(1) == "1")
        case "cost":
            let taskUID = try task(arg(0)), resourceName = try arg(1)
            guard let resource = project.resources.first(where: { $0.name == resourceName }) else {
                throw Failure("\(name): no resource named \(resourceName)")
            }
            if !project.assignments.contains(where: { $0.taskUID == taskUID && $0.resourceUID == resource.uid }) {
                project.assign(resource: resource.uid, to: taskUID)
            }
            guard let assignment = project.assignments.first(where: { $0.taskUID == taskUID && $0.resourceUID == resource.uid }) else {
                throw Failure("\(name): \(resourceName) was not assigned")
            }
            project.setCostAmount(assignment.uid, Double(try arg(2)) ?? 0)
        case "percent":
            let taskName = try arg(0)
            let accepted = project.setPercentComplete(try task(taskName), Int(try arg(1)) ?? 0)
            // "reject": Microsoft Project refuses the edit (an inactive task), so PlanEngine must too.
            let refuse = action.args.count > 2 && action.args[2] == "reject"
            if accepted == refuse {
                let projectDoes = refuse ? "refuses" : "accepts", planEngineDid = accepted ? "accepted" : "refused"
                throw Failure("\(name): Microsoft Project \(projectDoes) % complete on \(taskName); PlanEngine \(planEngineDid) it")
            }
        case "duration":
            let minutes = Double(try arg(1)) ?? 0
            project.setDuration(try task(arg(0)), .days(minutes / Double(project.minutesPerDay), sizes: project.unitSizes))
        case "assign":
            let resourceName = try arg(1)
            guard let resource = project.resources.first(where: { $0.name == resourceName }) else {
                throw Failure("\(name): no resource named \(resourceName)")
            }
            project.assign(resource: resource.uid, to: try task(arg(0)))
        case "level":
            // level <order> <withinSlack 0/1> <canSplit 0/1><individual 0/1>
            let flags = action.args.count > 2 ? action.args[2] : "00"
            project.levelResources(LevelingOptions(
                order: try arg(0) == "id" ? .idOnly : try arg(0) == "standard" ? .standard : .priorityStandard,
                onlyWithinSlack: action.args.count > 1 && action.args[1] == "1",
                individualAssignments: flags.count > 1 && flags.last == "1", splitsTasks: flags.first == "1"))
        case "baseline":
            project.setBaseline(Int(try arg(0)) ?? 0)
        case "statusdate":
            guard let date = WallTime(iso8601: try arg(0)) else { throw Failure("\(name): bad status date") }
            project.setStatusDate(date)
        case "link":
            _ = project.addLink(from: try task(arg(1)), to: try task(arg(0)))
        case "lag":
            let successor = try task(arg(0)), predecessor = try task(arg(1))
            let text = try arg(2)
            guard text.hasSuffix("%"), let percent = Double(text.dropLast()) else {
                throw Failure("\(name): lag \(text) is not a percentage")
            }
            project.setPercentLag(from: predecessor, to: successor, percent: percent)
        case "overtime":
            let taskName = try arg(0), resourceName = try arg(1)
            let taskUID = try task(taskName)
            guard let resource = project.resources.first(where: { $0.name == resourceName }),
                  let assignment = project.assignments.first(where: { $0.taskUID == taskUID && $0.resourceUID == resource.uid })
            else { throw Failure("\(name): no assignment of \(resourceName) to \(taskName)") }
            project.setOvertimeWork(assignment.uid, minutes: Int(try arg(2)) ?? 0)
        case "split":
            guard let from = WallTime(iso8601: try arg(1)), let to = WallTime(iso8601: try arg(2)) else {
                throw Failure("\(name): bad split dates")
            }
            project.splitTask(try task(arg(0)), from: from, to: to)
        case "recurring":
            let minutes = Int(try arg(1)) ?? 60
            let (rule, end) = try recurrence(try arg(2), in: name)
            guard project.insertRecurringTask(name: try arg(0), duration: PlanDuration(minutes: minutes, unit: .hours),
                                              rule: rule, from: project.startDate, end: end) != nil else {
                throw Failure("\(name): the recurrence gave no dates")
            }
        case "consolidate":
            let first = try MSPDIReader.read(contentsOf: inputs.appendingPathComponent(try arg(0) + ".xml")).project
            let second = try MSPDIReader.read(contentsOf: inputs.appendingPathComponent(try arg(1) + ".xml")).project
            // The macro inserts the second plan with the first one's last row selected,
            // so Project puts it inside the first: P-001 to P-003 all saved it one level down.
            let outer = project.insertProject(first)
            project.insertProject(second, under: outer)
        default:
            throw Failure("\(name): unknown action \(action.kind)")
        }
    }

    /// "daily/2/count=5", "weekly/1/Mon+Wed/count=6", "weekly/1/Fri/until=2026-04-03",
    /// "monthly/1/day=15/count=4", "monthly/1/first=Mon/count=3" (generate.py, RECURRING).
    static func recurrence(_ spec: String, in name: String) throws -> (RecurrenceRule, RecurrenceEnd) {
        let parts = spec.split(separator: "/").map(String.init)
        guard parts.count >= 3, let every = Int(parts[1]) else { throw Failure("\(name): bad recurrence \(spec)") }
        let weekdays: [String: Weekday] = ["Sun": .sunday, "Mon": .monday, "Tue": .tuesday, "Wed": .wednesday,
                                           "Thu": .thursday, "Fri": .friday, "Sat": .saturday]
        let endText = parts[parts.count - 1]
        let end: RecurrenceEnd
        if endText.hasPrefix("count="), let n = Int(endText.dropFirst(6)) {
            end = .after(occurrences: n)
        } else if endText.hasPrefix("until=") {
            let ymd = endText.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            guard ymd.count == 3 else { throw Failure("\(name): bad end in \(spec)") }
            end = .on(WallTime(year: ymd[0], month: ymd[1], day: ymd[2]))
        } else {
            throw Failure("\(name): no end in \(spec)")
        }
        switch parts[0] {
        case "daily":
            return (.daily(every: every), end)
        case "weekly":
            let days = Set(parts[2].split(separator: "+").compactMap { weekdays[String($0)] })
            return (.weekly(every: every, on: days), end)
        case "monthly":
            let detail = parts[2].split(separator: "=").map(String.init)
            guard detail.count == 2 else { throw Failure("\(name): bad month rule in \(spec)") }
            if detail[0] == "day", let day = Int(detail[1]) { return (.monthlyDay(every: every, day: day), end) }
            let ordinals = ["first": 1, "second": 2, "third": 3, "fourth": 4, "last": 5]
            guard let ordinal = ordinals[detail[0]], let weekday = weekdays[detail[1]] else {
                throw Failure("\(name): bad month rule in \(spec)")
            }
            return (.monthlyWeekday(every: every, ordinal: ordinal, weekday: weekday), end)
        default:
            throw Failure("\(name): bad recurrence \(spec)")
        }
    }

    // MARK: Expected values

    /// The values a Project XML file holds, by item name and element name.
    struct Expected {
        var project: [String: String] = [:]
        var tasks: [String: [String: String]] = [:]
        var resources: [String: [String: String]] = [:]
        var assignments: [String: [String: String]] = [:]
        /// Custom field values by task name and field number, and the fields with formulas.
        var customs: [String: [Int: String]] = [:]
        var formulaFields: [Int: String] = [:]

        init(xml data: Data) throws {
            let root = try XMLItem.parse(data)
            project = Expected.leaves(root)
            for node in root.child("ExtendedAttributes")?.children(named: "ExtendedAttribute") ?? [] {
                if let id = node.int("FieldID"), let formula = node.string("Formula"), !formula.isEmpty {
                    formulaFields[id] = node.string("FieldName") ?? "\(id)"
                }
            }
            var taskNames: [Int: String] = [:]
            for node in root.child("Tasks")?.children(named: "Task") ?? [] {
                // UID 0 is Project's own summary row for the whole plan.
                guard let uid = node.int("UID"), uid != 0, let name = node.string("Name"), !name.isEmpty else { continue }
                taskNames[uid] = name
                tasks[name] = Expected.leaves(node)
                for attribute in node.children(named: "ExtendedAttribute") {
                    if let id = attribute.int("FieldID") { customs[name, default: [:]][id] = attribute.string("Value") ?? "" }
                }
            }
            var resourceNames: [Int: String] = [:]
            for node in root.child("Resources")?.children(named: "Resource") ?? [] {
                guard let uid = node.int("UID"), uid != 0, let name = node.string("Name"), !name.isEmpty else { continue }
                resourceNames[uid] = name
                resources[name] = Expected.leaves(node)
            }
            for node in root.child("Assignments")?.children(named: "Assignment") ?? [] {
                guard let taskName = node.int("TaskUID").flatMap({ taskNames[$0] }),
                      let resourceName = node.int("ResourceUID").flatMap({ resourceNames[$0] }) else { continue }
                assignments["\(taskName) / \(resourceName)"] = Expected.leaves(node)
            }
        }

        /// An element's text-only children; the first of each name.
        static func leaves(_ node: XMLItem) -> [String: String] {
            var out: [String: String] = [:]
            for child in node.children where child.children.isEmpty && out[child.name] == nil {
                out[child.name] = child.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return out
        }
    }

    // MARK: Comparison

    struct Difference {
        var caseName: String
        var item: String
        var field: String
        var project: String
        var planengine: String

        var key: String { "\(caseName) | \(item) | \(field)" }
        var anyCaseKey: String { "* | \(item) | \(field)" }
    }

    /// Every value Project saved that PlanEngine calculates, compared within the
    /// tolerances in CONFORMANCE section 4.
    static func compare(_ name: String, expected: Expected, actual project: Project) -> [Difference] {
        var out: [Difference] = []
        var checker = Checker(caseName: name) { out.append($0) }

        checker.item = "Project"
        checker.date(expected.project, "StartDate", project.startDate)
        checker.date(expected.project, "FinishDate", project.finishDate)

        for task in project.tasks {
            checker.item = task.name
            guard let fields = expected.tasks[task.name] else {
                checker.missing(inProject: true)
                continue
            }
            checker.date(fields, "Start", task.start)
            checker.date(fields, "Finish", task.finish)
            checker.minutes(fields, "Duration", task.duration.minutes)
            checker.date(fields, "EarlyStart", task.earlyStart)
            checker.date(fields, "EarlyFinish", task.earlyFinish)
            checker.date(fields, "LateStart", task.lateStart)
            checker.date(fields, "LateFinish", task.lateFinish)
            checker.tenths(fields, "TotalSlack", task.totalSlack)
            checker.tenths(fields, "FreeSlack", task.freeSlack)
            checker.flag(fields, "Critical", task.isCritical)
            checker.integer(fields, "PercentComplete", task.percentComplete)
            checker.optionalDate(fields, "ActualStart", task.actualStart)
            checker.optionalDate(fields, "ActualFinish", task.actualFinish)
            checker.minutes(fields, "Work", task.work)
            checker.money(fields, "Cost", task.cost)
            checker.money(fields, "ActualCost", task.actualCost)
            checker.earnedValue(fields, task.earnedValue, variances: ["CV"])
            // Formula custom fields (phase 7, SPEC 5.12); Project leaves zero, empty and
            // false values out.
            for (id, fieldName) in expected.formulaFields.sorted(by: { $0.key < $1.key }) {
                checker.custom("Custom \(fieldName)", want: expected.customs[task.name]?[id],
                               have: task.customValues[id]?.value, money: fieldName.hasPrefix("Cost"))
            }
        }
        for name in expected.tasks.keys.sorted() where !project.tasks.contains(where: { $0.name == name }) {
            checker.item = name
            checker.missing(inProject: false)
        }

        for resource in project.resources {
            checker.item = resource.name
            guard let fields = expected.resources[resource.name] else {
                checker.missing(inProject: true)
                continue
            }
            checker.minutes(fields, "Work", resource.work)
            checker.money(fields, "Cost", resource.cost)
            // Project writes peak units to two decimals (C-004: 1.13 for 1.125).
            checker.number(fields, "PeakUnits", resource.peakUnits, tolerance: 0.005)
            checker.flag(fields, "OverAllocated", resource.isOverallocated)
            checker.earnedValue(fields, resource.earnedValue, variances: ["SV", "CV"])
        }

        var seen = Set<String>()
        for assignment in project.assignments {
            guard let task = project.task(uid: assignment.taskUID),
                  let resource = project.resources.first(where: { $0.uid == assignment.resourceUID }) else { continue }
            let key = "\(task.name) / \(resource.name)"
            seen.insert(key)
            checker.item = key
            guard let fields = expected.assignments[key] else {
                checker.missing(inProject: true)
                continue
            }
            checker.date(fields, "Start", assignment.start)
            checker.date(fields, "Finish", assignment.finish)
            checker.number(fields, "Units", assignment.units, tolerance: 0.001)
            checker.minutes(fields, "Work", assignment.work)
            checker.money(fields, "Cost", assignment.cost)
            checker.money(fields, "ActualCost", assignment.actualCost)
            checker.earnedValue(fields, assignment.earnedValue, variances: ["SV", "CV"])
        }
        for key in expected.assignments.keys.sorted() where !seen.contains(key) {
            checker.item = key
            checker.missing(inProject: false)
        }
        return out
    }

    /// Compares one item's fields; a field Project did not save is not compared.
    struct Checker {
        var caseName: String
        var item = ""
        let report: (Difference) -> Void

        init(caseName: String, report: @escaping (Difference) -> Void) {
            self.caseName = caseName
            self.report = report
        }

        func differ(_ field: String, _ project: String, _ planengine: String) {
            report(Difference(caseName: caseName, item: item, field: field, project: project, planengine: planengine))
        }

        /// An item only one engine has.
        func missing(inProject: Bool) {
            differ("(whole item)", inProject ? "missing" : "present", inProject ? "present" : "missing")
        }

        func date(_ fields: [String: String], _ field: String, _ value: WallTime) {
            guard let text = fields[field], !text.isEmpty else { return }
            guard let want = WallTime(iso8601: text) else { return differ(field, text, value.iso8601) }
            if want != value { differ(field, want.iso8601, value.iso8601) }
        }

        /// Actual dates: Project leaves the element out when there is none.
        func optionalDate(_ fields: [String: String], _ field: String, _ value: WallTime?) {
            let want = fields[field].flatMap { $0.isEmpty ? nil : WallTime(iso8601: $0) }
            if want != value { differ(field, want?.iso8601 ?? "none", value?.iso8601 ?? "none") }
        }

        func minutes(_ fields: [String: String], _ field: String, _ value: Int) {
            guard let text = fields[field], !text.isEmpty else { return }
            guard let want = XSDDuration.minutes(text) else { return differ(field, text, "\(value) min") }
            if want != value { differ(field, Conformance.hours(want), Conformance.hours(value)) }
        }

        /// Slack: Project XML holds tenths of a minute.
        func tenths(_ fields: [String: String], _ field: String, _ value: Int) {
            guard let text = fields[field], let tenths = Double(text) else { return }
            let want = Int((tenths / 10).rounded())
            if want != value { differ(field, Conformance.hours(want), Conformance.hours(value)) }
        }

        func custom(_ field: String, want: String?, have: String?, money: Bool) {
            if want == have { return }
            if let w = want, let h = have {
                if let a = Double(w), let b = Double(h), abs(a - b) <= (money ? 1 : 0.01) { return }
                if let a = WallTime(iso8601: w), let b = WallTime(iso8601: h), a == b { return }
                if let a = XSDDuration.minutes(w), let b = XSDDuration.minutes(h), a == b { return }
            }
            differ(field, want ?? "none", have ?? "none")
        }

        func flag(_ fields: [String: String], _ field: String, _ value: Bool) {
            guard let text = fields[field], !text.isEmpty else { return }
            let want = text == "1" || text.lowercased() == "true"
            if want != value { differ(field, "\(want)", "\(value)") }
        }

        func integer(_ fields: [String: String], _ field: String, _ value: Int) {
            guard let text = fields[field], let want = Int(text) else { return }
            if want != value { differ(field, "\(want)", "\(value)") }
        }

        /// Money: Project XML holds cents (SPEC 4.7); compared to the cent.
        func money(_ fields: [String: String], _ field: String, _ value: Double) {
            guard let text = fields[field], let cents = Double(text) else { return }
            let want = cents / 100
            if abs(want - value) > 0.01 + 1e-9 { differ(field, String(format: "%.2f", want), String(format: "%.2f", value)) }
        }

        /// Earned value amounts at the status date (phase 1, SPEC 5.9).
        func earnedValue(_ fields: [String: String], _ value: EarnedValue, variances: [String]) {
            money(fields, "BCWS", value.bcws)
            money(fields, "BCWP", value.bcwp)
            money(fields, "ACWP", value.acwp)
            for variance in variances {
                switch variance {
                case "SV": money(fields, "SV", value.sv)
                case "CV": money(fields, "CV", value.cv)
                default: break
                }
            }
        }

        func number(_ fields: [String: String], _ field: String, _ value: Double, tolerance: Double) {
            guard let text = fields[field], let want = Double(text) else { return }
            if abs(want - value) > tolerance + 1e-9 { differ(field, text, String(format: "%.4f", value)) }
        }
    }

    /// Minutes as hours and minutes, for the report.
    static func hours(_ minutes: Int) -> String {
        let sign = minutes < 0 ? "-" : ""
        let m = abs(minutes)
        return "\(sign)\(m / 60)h\(m % 60 == 0 ? "" : String(format: "%02d", m % 60))"
    }

    // MARK: Known differences and the report

    /// Lines of `case | item | field | reason`; `*` as the case matches every case, and `opened/` before it means the plan as opened.
    static let openDifferencesHeader = """
        # How many values still differ from Microsoft Project, by case. A case may not get worse.
        # Written by Tools/conformance/record.sh; an empty list is the release gate (docs/CONFORMANCE.md, 5).

        """

    /// No step back: a case may not differ from Project in more values than `file` records.
    /// With CONFORMANCE_RECORD set, records the counts instead.
    static func checkNoStepBack(_ open: [Difference], against file: String) throws {
        let url = root.appendingPathComponent(file)
        let counts = Dictionary(grouping: open, by: \.caseName).mapValues(\.count)
        if ProcessInfo.processInfo.environment["CONFORMANCE_RECORD"] != nil {
            let lines = counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
            try (openDifferencesHeader + lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            return
        }
        var allowed: [String: Int] = [:]
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: " ")
            if parts.count == 2 { allowed[String(parts[0])] = Int(parts[1]) }
        }
        let worse = counts.filter { $0.value > allowed[$0.key] ?? 0 }.sorted { $0.key < $1.key }
        XCTAssertTrue(worse.isEmpty, "Further from Microsoft Project than before (\(file)): "
            + worse.map { "\($0.key) \(allowed[$0.key] ?? 0) → \($0.value)" }.joined(separator: ", "))
        let better = allowed.filter { counts[$0.key] ?? 0 < $0.value }.count
        if better > 0 { print("\(better) cases are closer to Microsoft Project: run Tools/conformance/record.sh") }
    }

    static func knownDifferences() -> Set<String> {
        let url = root.appendingPathComponent("known-differences.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var keys = Set<String>()
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count >= 3 { keys.insert("\(parts[0]) | \(parts[1]) | \(parts[2])") }
        }
        return keys
    }

    static func table<S: Sequence>(_ differences: S) -> String where S.Element == Difference {
        var lines = ["| Case | Item | Field | Project | PlanEngine |", "|---|---|---|---|---|"]
        for d in differences {
            lines.append("| \(d.caseName) | \(d.item) | \(d.field) | \(d.project) | \(d.planengine) |")
        }
        return lines.joined(separator: "\n")
    }

    /// Adds a section to the report at the path in CONFORMANCE_REPORT, if set.
    /// Differences are grouped by field with a few examples of each, so one
    /// pull-request comment shows every kind of difference.
    static func writeReport(title: String, summary: String, open: [Difference], examplesPerField: Int = 6) {
        guard let path = ProcessInfo.processInfo.environment["CONFORMANCE_REPORT"] else { return }
        var text = "### \(title)\n\n\(summary)\n\n"
        if !open.isEmpty {
            let byField = Dictionary(grouping: open, by: \.field).sorted {
                $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key
            }
            let byFamily = Dictionary(grouping: open) { String($0.caseName.split(separator: "/").last?.prefix(1) ?? "?") }
                .mapValues(\.count).sorted { $0.key < $1.key }
            text += "By field: " + byField.map { "\($0.key) \($0.value.count)" }.joined(separator: ", ") + "\n\n"
            text += "By case family: " + byFamily.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + "\n\n"
            var examples: [Difference] = []
            for (_, items) in byField { examples += items.prefix(examplesPerField) }
            text += table(examples.prefix(240)) + "\n"
        }
        let url = URL(fileURLWithPath: path)
        let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (previous + text + "\n").write(to: url, atomically: true, encoding: .utf8)
        writeEveryDifference(title: title, open: open)
    }

    /// Every difference, one per line (tab-separated), for analysis outside the
    /// pull-request comment, which shows only examples. CI publishes the file on the
    /// `ci-reports` branch.
    static func writeEveryDifference(title: String, open: [Difference]) {
        guard let path = ProcessInfo.processInfo.environment["CONFORMANCE_DIFFERENCES"] else { return }
        let source = title.contains("wrote") ? "corpus" : "cases"
        func clean(_ text: String) -> String {
            text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
        }
        var lines = ""
        for d in open {
            lines += [source, d.caseName, d.item, d.field, d.project, d.planengine].map(clean).joined(separator: "\t") + "\n"
        }
        let url = URL(fileURLWithPath: path)
        let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (previous + lines).write(to: url, atomically: true, encoding: .utf8)
    }
}
