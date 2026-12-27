// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// What a field is of. Project numbers the fields of each from another base.
public enum FieldOwner: CaseIterable, Sendable {
    case task, resource, project

    public var base: Int {
        switch self {
        case .task: return CustomFieldID.taskBase
        case .resource: return CustomFieldID.resourceBase
        case .project: return 0x240_0000
        }
    }

    /// Nil for a field of something else, such as an assignment.
    public init?(_ field: Int) {
        guard let owner = FieldOwner.allCases.first(where: { field >= $0.base && field < $0.base + 0x1_0000 }) else { return nil }
        self = owner
    }
}

/// Project's names for its fields, which formulas use, by number (SPEC 5.12). The names are those Project 16 gives for
/// each number (`FieldConstantToFieldName`); its documentation of the numbers has some that it shows otherwise.
public enum FieldNames {
    /// The name of a task's, a resource's or a project's field: Finish, Max Units, Status Date, Text3.
    public static func name(_ field: Int) -> String? { CustomFieldID.name(field) ?? names[field] }

    /// The number of the field a formula of `owner`'s means by a name, in capitals or not. Every formula can use the project's
    /// fields too. `aliases` are the names given to custom fields.
    public static func number(_ name: String, of owner: FieldOwner, aliases: [Int: String] = [:]) -> Int? {
        let key = name.lowercased()
        if let known = numbers[owner]?[key] ?? numbers[.project]?[key] { return known }
        return aliases.filter { FieldOwner($0.key) == owner && $0.value.lowercased() == key }.keys.min()
    }

    private static let names: [Int: String] = {
        var out: [Int: String] = [:]
        for (owner, table) in [(FieldOwner.task, tasks), (.resource, resources), (.project, projects)] {
            for run in table.split(separator: ";") {
                let parts = run.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, let first = Int(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
                for (index, name) in parts[1].split(separator: ",").enumerated() {
                    out[owner.base + first + index] = name.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        for n in 1...10 {
            /// Baselines 1 to 10 have the same fields each, a fixed distance apart.
            func add(_ first: Int, _ fields: [(at: Int, name: String)]) {
                for field in fields { out[first + field.at] = "Baseline\(n) \(field.name)" }
            }
            add(FieldOwner.task.base + 482 + 11 * (n - 1) + (n > 5 ? 7 : 0), [(0, "Start"), (1, "Finish"), (2, "Cost"), (3, "Work"), (5, "Duration")])
            add(FieldOwner.task.base + 1173 + 7 * n, [(0, "Fixed Cost Accrual"), (1, "Deliverable Start"), (2, "Deliverable Finish"), (3, "Budget Work"), (4, "Budget Cost")])
            add(FieldOwner.task.base + 1299 + 3 * n, [(0, "Start"), (1, "Finish"), (2, "Duration")])
            add(FieldOwner.resource.base + 342 + 10 * (n - 1), [(0, "Work"), (1, "Cost"), (6, "Start"), (7, "Finish")])
            add(FieldOwner.resource.base + 756 + 4 * n, [(0, "Budget Work"), (1, "Budget Cost")])
        }
        return out
    }()

    private static let numbers: [FieldOwner: [String: Int]] = {
        var out: [FieldOwner: [String: Int]] = [:]
        // Tasks have two fields called Start: one is the date, the other what a manual task's cell shows, which may be a text.
        // The later number is the second one's, and that is the one Project puts into formulas. The same goes for the finish,
        // the duration and the baselines'.
        for (field, name) in names.sorted(by: { $0.key < $1.key }) { FieldOwner(field).map { out[$0, default: [:]][name.lowercased()] = field } }
        for (owner, fields) in [(FieldOwner.task, CustomFieldID.tasks), (.resource, CustomFieldID.resources)] {
            for kind in CustomFieldKind.allCases {
                for field in fields(kind) { CustomFieldID.name(field).map { out[owner, default: [:]][$0.lowercased()] = field } }
            }
        }
        return out
    }()

    // Runs of names whose numbers follow one another, after the first one's. The custom fields and those of baselines 1 to 10
    // are made by rule, and Project Server's own fields are left out.

    private static let tasks = """
        0: Work, Baseline Work, Actual Work, Work Variance, Remaining Work, Cost, Baseline Cost, Actual Cost, Fixed Cost, Cost Variance, Remaining Cost,
        BCWP, BCWS, SV, Name; 16: WBS, Constraint Type, Constraint Date, Critical, Leveling Delay, Free Slack, Total Slack, ID, Milestone, Priority,
        Subproject File, Baseline Duration, Actual Duration, Duration, Duration Variance, Remaining Duration, % Complete, % Work Complete; 35: Start, Finish,
        Early Start, Early Finish, Late Start, Late Finish, Actual Start, Actual Finish, Baseline Start, Baseline Finish, Start Variance, Finish Variance,
        Predecessors, Successors, Resource Names, Resource Initials; 71: Marked; 82: Rollup, CV, Project, Outline Level, Unique ID; 92: Summary, Created,
        Notes, Unique ID Predecessors, Unique ID Successors, Objects, Linked Fields, Resume, Stop; 102: Outline Number; 109: Hide Bar, Confirmed,
        Update Needed, Contact, Resource Group; 120: ACWP; 128: Type, Recurring; 132: Effort Driven; 163: Overtime Work, Actual Overtime Work,
        Remaining Overtime Work, Regular Work; 168: Overtime Cost, Actual Overtime Cost, Remaining Overtime Cost; 200: Fixed Cost Accrual; 205: Indicators;
        217: Hyperlink, Hyperlink Address, Hyperlink SubAddress, Hyperlink Href; 224: Assignment, Overallocated; 232: External Task; 246: Subproject Read Only;
        250: Response Pending, TeamStatus Pending, Leveling Can Split, Level Assignments; 256: Work Contour; 349: Resource Phonetics; 366: Assignment Delay,
        Assignment Units, Cost Rate Table, Preleveled Start, Preleveled Finish; 396: Estimated; 399: Ignore Resource Calendar; 402: Task Calendar;
        437: Deadline, Start Slack, Finish Slack; 441: VAC; 446: Group By Summary; 449: WBS Predecessors, WBS Successors, Resource Type; 537: CPI, SPI, CV%,
        SV%, EAC, TCPI, Status; 1119: Physical % Complete, Request/Demand, Status Indicator, Earned Value Method; 1139: Actual Work Protected,
        Actual Overtime Work Protected; 1143: GUID, Task Calendar GUID; 1146: Deliverable GUID, Deliverable Type; 1152: Deliverable Start, Deliverable Finish;
        1165: Publish, Status Manager, Error Message; 1171: Budget Work, Budget Cost, Baseline Fixed Cost Accrual, Baseline Deliverable Start,
        Baseline Deliverable Finish, Baseline Budget Work, Baseline Budget Cost; 1276: Deliverable Name; 1279: Active, Task Mode, Placeholder, Warning;
        1285: Start, Finish, Duration; 1299: Baseline Start, Baseline Finish, Baseline Duration; 1332: Ignore Warnings; 1335: Peak; 1338: Scheduled Start,
        Scheduled Finish, Scheduled Duration
        """

    private static let resources = """
        0: ID, Name, Initials, Group, Max Units, Base Calendar, Standard Rate, Overtime Rate; 10: Code, Actual Cost, Cost, Work, Actual Work, Baseline Work,
        Overtime Work, Baseline Cost, Cost Per Use, Accrue At; 21: Remaining Cost, Remaining Work, Work Variance, Cost Variance, Overallocated, Peak,
        Unique ID, Notes, % Work Complete; 33: Objects, Linked Fields, Email Address; 38: Regular Work, Actual Overtime Work, Remaining Overtime Work;
        47: Overtime Cost, Actual Overtime Cost, Remaining Overtime Cost; 51: BCWS, BCWP, ACWP, SV; 57: Available From, Available To; 86: Indicators;
        138: Hyperlink, Hyperlink Address, Hyperlink SubAddress, Hyperlink Href; 144: Assignment; 159: Task Summary Name; 163: Can Level, Work Contour;
        252: Phonetics; 257: Assignment Delay, Assignment Units, Baseline Start, Baseline Finish, Confirmed, Finish, Leveling Delay, Response Pending, Start,
        TeamStatus Pending, Update Needed, CV, Cost Rate Table; 272: Workgroup, Project; 299: Material Label, Type, VAC; 306: Group By Summary;
        311: User Logon Account; 340: WBS; 686: Generic; 690: Request/Demand; 696: Inactive; 699: Booking Type; 726: Created; 728: GUID, Calendar GUID;
        738: Error Message; 740: Default Assignment Owner; 752: Budget, Budget Work, Budget Cost, Import, Baseline Budget Work, Baseline Budget Cost;
        800: Team Assignment Pool, Cost Center
        """

    private static let projects = """
        0: Company, Manager, Project Start, Project Finish; 6: Creation Date, Last Update, Title, Subject; 12: Author, Keywords, Project Calendar;
        28: Default Start Time, Minutes Per Day, Minutes Per Week; 33: Default Finish Time; 69: Status Date; 73: Category; 99: Current Date;
        104: Revision; 106: Resource Count; 129: Task Count
        """
}
