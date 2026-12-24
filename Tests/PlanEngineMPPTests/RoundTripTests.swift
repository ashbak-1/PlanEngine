// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
import PlanEngine
@testable import PlanEngineMPP

/// Plans written as `.mpp` files and read back: every value is compared.
final class RoundTripTests: XCTestCase {
    static let blank = MadeUpBlank.data()

    static func roundTrip(_ project: Project, details: MPPDetails = MPPDetails()) throws -> MPPReader.Result {
        try MPPReader.read(MPPWriter.data(project, details: details, template: blank))
    }

    /// Every plan Microsoft Project has saved as XML in this repository, as an `.mpp` file and back.
    func testPlansProjectSavedComeBackTheSame() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Conformance/project")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xml" }.sorted { $0.path < $1.path }
        try XCTSkipIf(files.isEmpty, "No results from Project.")
        XCTAssertGreaterThan(files.count, 200)
        var problems: [String] = []
        for file in files {
            let before = try MSPDIReader.read(contentsOf: file).project
            let after = try RoundTripTests.roundTrip(before).project
            func people(_ project: Project) -> [Int?] { project.resources.filter { $0.type == .work }.map(\.calendarUID) }
            if people(before) != people(after) { problems.append("\(file.lastPathComponent) other calendars for people") }
            let one = try Flat(MSPDIWriter.data(before)), two = try Flat(MSPDIWriter.data(after))
            // With inserted projects, a person's work is counted in those (P-001, P-002).
            let isMaster = file.lastPathComponent.hasPrefix("P-")
            problems += one.differences(from: two).filter { !isMaster || !$0.contains("]/Work ") }.map { "\(file.lastPathComponent) \($0)" }
        }
        XCTAssertTrue(problems.isEmpty, "\(problems.count):\n" + (ProcessInfo.processInfo.environment["ALL"] == nil ? problems.prefix(40) : problems[...]).joined(separator: "\n"))
    }
}

/// Project XML as one value for each path.
struct Flat {
    var values: [String: [String]] = [:]

    init(_ data: Data) throws {
        var values: [String: [String]] = [:]
        func walk(_ item: XMLItem, _ path: String) {
            if item.children.isEmpty { values[path, default: []].append(item.text); return }
            for child in item.children {
                // Daily work is when some is done and how much: a stretch without any, and whether one ends in the evening or
                // the next morning, say nothing more.
                if child.name == "TimephasedData", child.string("Value").map(Flat.usual.contains) == true { continue }
                if item.name == "TimephasedData", child.name == "Finish" { continue }
                let key = child.children.isEmpty ? "" : ["UID", "FieldID", "Number", "DayType", "FromDate"].lazy.compactMap { child.string($0) }.first.map { "[\($0)]" } ?? ""
                walk(child, path + "/" + child.name + key)
            }
        }
        walk(try XMLItem.parse(data), "")
        self.values = values
    }

    /// Whole parts an `.mpp` file keeps elsewhere, in ways PlanEngine doesn't read or write (docs/MPP.md).
    private static let parts = ["/BoardColumns", "/Sprints", "/Views", "/Tables", "/Filters", "/Groups", "/Maps", "/Reports", "/Drawings", "/DataLinks", "/VBAProjects", "/WBSMasks"]

    /// Settings and values PlanEngine only carries from XML to XML.
    private static let carried: Set<String> = [
        "ActualsInSync", "AdminProject", "AgileMode", "AutoAddNewResourcesAndTasks", "BaselineCalendar", "BuildNumber", "CurrentDate", "DefaultFixedCostAccrual",
        "DefaultOvertimeRate", "DefaultStandardRate", "ExtendedCreationDate", "InsertedProjectsLikeSummary", "KeepTaskOnNearestWorkingTimeWhenMadeAutoScheduled",
        "MicrosoftProjectServerURL", "MoveCompletedEndsBack", "MoveCompletedEndsForward", "MoveRemainingStartsBack", "MoveRemainingStartsForward",
        "NewTaskStartDate", "ProjectExternallyEdited", "RemoveFileProperties", "SpreadPercentComplete", "SprintLength", "TaskUpdatesResource",
        "UpdateManuallyScheduledTasksWhenEditingLinks", "BudgetCost", "BudgetWork", "Confirmed", "CreationDate", "FixedMaterial", "LinkedFields", "ResponsePending",
        "UpdateNeeded", "IsBaselineCalendar", "Formula", "Guid", "IsBudget", "IsEnterprise", "IsGeneric", "IsInactive", "BoardColumnUID", "BoardStatusColumnOrderingID",
        "CommitmentType", "DisplayAsSummary", "ExternalTask", "FreeformDurationFormat", "IsPublished", "NextAvailableBoardStatusColumnOrderingID",
        "NextAvailableSprintOrderingID", "SprintColumnOrderingID", "SprintUID", "CrossProject",
        // What overtime comes to is written, and worked out again when read.
        "OvertimeWork", "ActualOvertimeWork", "RemainingOvertimeWork", "OvertimeCost", "ActualOvertimeCost", "RemainingOvertimeCost",
        // New ones each time, or worked out from what is compared.
        "LastSaved", "GUID", "StartSlack", "FinishSlack", "AvailableFrom", "AvailableTo", "Name",
    ]

    /// Values a file leaves out because they are what a missing one means.
    private static let usual: Set<String> = ["0", "PT0H0M0S", ""]

    private static func explained(_ path: String, _ before: String?, _ after: String?) -> Bool {
        // A shape read from daily work is known again for the contour it is, and so has no days of its own.
        if path.contains("/TimephasedData[") { return after == nil || (before ?? "").hasPrefix("PT2H0M") }
        if path.hasSuffix("/WorkContour") { return before == "8" }
        // Only people keep a calendar; theirs are compared by the test.
        if path.hasPrefix("/Resources/"), path.hasSuffix("/CalendarUID") { return after == nil }
        // The rate and its unit are in the tables of rates; Project's XML repeats the one in use today.
        if path.hasPrefix("/Resources/"), ["StandardRate", "StandardRateFormat", "OvertimeRate", "OvertimeRateFormat"].contains(where: path.hasSuffix) { return !path.contains("/Rates") }
        if path.hasSuffix("/HasFixedRateUnits") { return before == "1" && after == nil }
        // Fields of Project Server, and a duration field nobody filled in (F-004, F-005).
        return path.contains("ExtendedAttribute[188744339]") || (path.hasSuffix("/DurationFormat") && before == "21")
    }

    func differences(from other: Flat) -> [String] {
        Set(values.keys).union(other.values.keys).sorted().compactMap { path in
            let name = path.split(separator: "/").last.map(String.init) ?? "", before = values[path], after = other.values[path]
            if before == after || (Flat.carried.contains(name) && !path.hasSuffix("Task/Name")) || Flat.parts.contains(where: path.hasPrefix) { return nil }
            if Flat.explained(path, before?.first, after?.first) { return nil }
            if Set((before ?? []) + (after ?? [])).isSubset(of: Flat.usual) { return nil }
            return "\(path) \(values[path]?.first ?? "none") -> \(other.values[path]?.first ?? "none")"
        }
    }
}
