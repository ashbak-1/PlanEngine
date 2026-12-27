// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// What formulas read of a plan: its fields' values by number (`FieldNames`), as Project counts them (SPEC 5.12). Money is in units of
/// currency; work, durations and slack are in minutes. A number it returns nil for has no value here, whichever row is asked.
final class FieldValues {
    typealias Value = Formula.Value

    private let project: Project
    private let clocks: ClockFactory
    /// What the current date is taken to be: a plan's own, and not the clock's, so that calculating a plan again gives the same.
    let today: WallTime

    init(_ project: Project) {
        self.project = project
        clocks = ClockFactory(project: project)
        today = project.currentDate ?? project.statusDate ?? project.startDate
    }

    private lazy var outlineNumbers = project.outlineNumbers()
    private lazy var rows = Dictionary(project.tasks.enumerated().map { ($0.element.uid, $0.offset) }, uniquingKeysWith: { first, _ in first })
    private lazy var resources = Dictionary(project.resources.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
    private lazy var assignmentsByTask = Dictionary(grouping: project.assignments, by: \.taskUID)
    private lazy var assignmentsByResource = Dictionary(grouping: project.assignments, by: \.resourceUID)
    private lazy var inactive = Set(project.tasks.lazy.filter { !$0.isActive }.map(\.uid))
    private lazy var progress = WorkProgress.of(project)
    private lazy var amounts = WorkAmounts.byTask(project, progress.assignments)
    private lazy var reached = WorkProgress.reached(project.tasks, assignmentsByTask.mapValues { $0.map(\.uid) }, progress)
    private lazy var successors: [Int: [(row: Int, link: Dependency)]] = {
        var out: [Int: [(row: Int, link: Dependency)]] = [:]
        for (row, task) in project.tasks.enumerated() { for link in task.predecessors { out[link.predecessorUID, default: []].append((row, link)) } }
        return out
    }()
    private lazy var calendars = Dictionary(project.calendars.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
    /// Base calendars by name in small letters, and then the resources by theirs.
    private lazy var calendarUIDs: [String: Int] = {
        let named = project.calendars.filter(\.isBaseCalendar).map { ($0.name.lowercased(), $0.uid) }
            + project.resources.filter { !$0.name.isEmpty }.map { ($0.name.lowercased(), $0.calendarUID ?? project.calendarUID) }
        return Dictionary(named, uniquingKeysWith: { first, _ in first })
    }()
    private var totals: [Int: ResourceTotals] = [:]

    // MARK: Calendars

    /// The working time of a calendar by name: a base calendar's, or a resource's own by the resource's name.
    func calendar(named name: String) -> WorkingTime? { calendarUIDs[name.trimmingCharacters(in: .whitespaces).lowercased()].map { clocks.calendar($0) } }

    func calendar(of task: PlanTask) -> WorkingTime { clocks.base(task) }

    /// What a resource's days are counted by: its base calendar, without the days it has off itself.
    func calendar(of resource: Resource) -> WorkingTime { clocks.calendar(base(of: resource)) }

    private func base(of resource: Resource) -> Int {
        guard let uid = resource.calendarUID, let own = calendars[uid] else { return project.calendarUID }
        return own.baseCalendarUID ?? uid
    }

    // MARK: Tasks

    func value(_ field: Int, of task: PlanTask, row: Int) -> Value? {
        let number = field - FieldOwner.task.base
        if let custom = CustomFieldID.field(field) { return FieldValues.custom(task.customValues[field], custom.kind) }
        if let baseline = FieldValues.baselines[number] { return value(baseline.field, of: task.baselines[baseline.number]) }
        switch number {
        case 0: return .minutes(task.work)
        case 2: return .number(work(of: task).worked)
        case 3: return .minutes(task.work - (task.baselines[0]?.work ?? 0))
        case 4: return .number(Double(task.work) - work(of: task).worked)
        case 5: return .number(task.cost)
        case 7: return .number(task.actualCost)
        case 8: return .number(task.fixedCost)
        case 9: return .number(task.cost - (task.baselines[0]?.cost ?? 0))
        case 10: return .number(max(0, task.cost - task.actualCost))
        case 11: return .number(task.earnedValue.bcwp)
        case 12: return .number(task.earnedValue.bcws)
        case 13: return .number(task.earnedValue.sv)
        case 14: return .text(task.name)
        case 16: return .text(code(ofRow: row))
        case 17: return .number(Double(task.constraint.kind.rawValue))
        case 18: return .at(task.constraint.kind.needsDate ? task.constraint.date : nil)
        case 19: return .yes(task.isCritical)
        case 20: return .minutes(task.levelingDelay.minutes)
        case 21: return .minutes(task.freeSlack)
        case 22: return .minutes(task.totalSlack)
        case 23: return .number(Double(row + 1))
        case 24: return .yes(task.isShownAsMilestone || task.isSummary && task.duration.minutes == 0)
        case 25: return .number(Double(task.priority))
        case 26: return .text(task.passThrough.value("SubprojectName") ?? "")
        case 28: return .minutes(task.doneMinutes)
        case 29, 1287: return .minutes(task.duration.minutes)
        case 30: return .minutes(task.duration.minutes - (task.baselines[0]?.duration?.minutes ?? 0))
        case 31: return .minutes(task.duration.minutes - task.doneMinutes)
        case 32: return .number(Double(task.percentComplete))
        case 33: return .number(((work(of: task).share ?? Double(task.percentComplete) / 100) * 100).rounded())
        case 35, 1285: return .at(task.start)
        case 36, 1286: return .at(task.finish)
        case 37: return .at(task.earlyStart)
        case 38: return .at(task.earlyFinish)
        case 39: return .at(task.lateStart)
        case 40: return .at(task.lateFinish)
        case 41: return .at(task.actualStart ?? (task.percentComplete > 0 ? task.start : nil))
        case 42: return .at(task.actualFinish ?? (task.percentComplete >= 100 ? task.finish : nil))
        case 45: return .minutes(task.baselines[0]?.start.map { clocks.base(task).workingMinutes(from: $0, to: task.start) } ?? 0)
        case 46: return .minutes(task.baselines[0]?.finish.map { clocks.base(task).workingMinutes(from: $0, to: task.finish) } ?? 0)
        case 47: return .text(links(before: task) { String($0 + 1) })
        case 48: return .text(links(after: task) { String($0 + 1) })
        case 49: return .text(resourceNames(on: task))
        case 50: return .text(people(on: task).map(\.resource.initials).joined(separator: ","))
        case 82: return .yes(task.passThrough.value("Rollup") == "1")
        case 83: return .number(task.earnedValue.cv)
        case 84: return .text(planName)
        case 85: return .number(Double(task.outlineLevel))
        case 86: return .number(Double(task.uid))
        case 92: return .yes(task.isSummary)
        case 93: return .at(task.passThrough.value("CreateDate").flatMap(WallTime.init(iso8601:)))
        case 94: return .text(task.notes)
        case 95: return .text(links(before: task) { String(project.tasks[$0].uid) })
        case 96: return .text(links(after: task) { String(project.tasks[$0].uid) })
        case 99: return .at(reached[task.uid]?.resume)
        case 100: return .at(reached[task.uid]?.stop)
        case 102: return .text(outlineNumbers[row])
        case 109: return .yes(task.passThrough.value("HideBar") == "1")
        case 112: return .text(task.passThrough.value("Contact") ?? "")
        case 113:
            var groups: [String] = []
            for person in people(on: task) where !person.resource.group.isEmpty && !groups.contains(person.resource.group) { groups.append(person.resource.group) }
            return .text(groups.joined(separator: ","))
        case 120: return .number(task.earnedValue.acwp)
        case 128: return .number(Double(task.type.rawValue))
        case 129: return .yes(task.isRecurring)
        case 132: return .yes(task.isEffortDriven)
        case 163: return .number(work(of: task).overtime)
        case 164: return .number(work(of: task).overtimeWorked)
        case 165: return .number(work(of: task).overtime - work(of: task).overtimeWorked)
        case 166: return .number(Double(task.work) - work(of: task).overtime)
        case 168: return .number(work(of: task).overtimeCost)
        case 169: return .number(work(of: task).overtimeSpent)
        case 170: return .number(work(of: task).overtimeCost - work(of: task).overtimeSpent)
        case 200: return .number(Double(task.fixedCostAccrual.rawValue))
        case 217: return .text(task.hyperlink?.shownText ?? "")
        case 218: return .text(task.hyperlink?.address ?? "")
        case 219: return .text(task.hyperlink?.subAddress ?? "")
        case 220: return .text(task.hyperlink.map(FieldValues.wholeAddress) ?? "")
        case 232: return .yes(task.passThrough.value("ExternalTask") == "1")
        case 252: return .yes(task.passThrough.value("LevelingCanSplit") != "0")
        case 253: return .yes(task.passThrough.value("LevelAssignments") != "0")
        case 396: return .yes(task.duration.isEstimated)
        case 399: return .yes(task.ignoresResourceCalendars)
        case 402: return .text(task.calendarUID.flatMap { calendars[$0]?.name } ?? "None")
        case 437: return .at(task.deadline)
        case 438: return .minutes(task.actualStart != nil || task.percentComplete > 0 ? 0 : task.totalSlack)
        case 439: return .minutes(task.totalSlack)
        case 441: return .number(task.earnedValue.vac(costing: task.cost))
        case 449: return .text(links(before: task, code: true) { code(ofRow: $0) })
        case 450: return .text(links(after: task, code: true) { code(ofRow: $0) })
        case 452: return .text(task.hyperlink?.screenTip ?? "")
        case 537: return .number(task.earnedValue.cpi)
        case 538: return .number(task.earnedValue.spi)
        case 539: return .number(task.earnedValue.cvPercent.rounded())
        case 540: return .number(task.earnedValue.svPercent.rounded())
        case 541: return .number(task.earnedValue.eac(costing: task.cost))
        case 542: return .number(task.earnedValue.tcpi)
        case 543: return .number(status(of: task))
        case 1119: return .number(Double(task.physicalPercentComplete))
        case 1122: return .number(Double(task.earnedValueMethod.rawValue))
        case 1279: return .yes(task.isActive)
        case 1280: return .yes(task.isManual)
        default: return nil
        }
    }

    /// The numbers of tasks' baseline fields. Baseline's own dates and duration have two each.
    private static let baselines: [Int: (number: Int, field: BaselineField)] = {
        var out: [Int: (number: Int, field: BaselineField)] = [43: (0, .start), 44: (0, .finish), 27: (0, .duration), 6: (0, .cost), 1: (0, .work)]
        for number in 0...10 {
            let name = number == 0 ? "Baseline" : "Baseline\(number)"
            for field in BaselineField.allCases {
                if let known = FieldNames.number("\(name) \(field.rawValue)", of: .task) { out[known - FieldOwner.task.base] = (number, field) }
            }
            if number > 0 {
                let first = FieldNames.number("\(name) Cost", of: .task).map { $0 - FieldOwner.task.base - 2 } ?? 0
                (out[first], out[first + 1], out[first + 5]) = ((number, .start), (number, .finish), (number, .duration))
            }
        }
        return out
    }()

    private enum BaselineField: String, CaseIterable { case start = "Start", finish = "Finish", duration = "Duration", work = "Work", cost = "Cost" }

    private func value(_ field: BaselineField, of baseline: Baseline?) -> Value {
        switch field {
        case .start: return .at(baseline?.start)
        case .finish: return .at(baseline?.finish)
        case .duration: return .minutes(baseline?.duration?.minutes ?? 0)
        case .work: return .minutes(baseline?.work ?? 0)
        case .cost: return .number(baseline?.cost ?? 0)
        }
    }

    /// A task's own code, or its outline number.
    private func code(ofRow row: Int) -> String { project.tasks[row].passThrough.value("WBS") ?? outlineNumbers[row] }

    /// The plan's name without the kind of file it is.
    private var planName: String {
        for ending in [".mpp", ".xml"] where project.name.lowercased().hasSuffix(ending) { return String(project.name.dropLast(ending.count)) }
        return project.name
    }

    private typealias Work = (worked: Double, share: Double?, overtime: Double, overtimeWorked: Double, overtimeCost: Double, overtimeSpent: Double)

    /// Work done on a task, in minutes, and its overtime with its cost.
    private func work(of task: PlanTask) -> Work {
        guard let own = amounts[task.uid], own.work > 0 else { return (Double(task.work) * Double(task.percentComplete) / 100, nil, 0, 0, 0, 0) }
        let share = own.worked / own.work
        return (Double(task.work) * share, share, own.overtime / 1000, own.overtimeWorked / 1000, own.overtimeCost / 100, own.overtimeSpent / 100)
    }

    /// The tasks linked to one, as Project lists them: 3FS+1 day, or with codes 1.2[FS+1 day].
    private func links(before task: PlanTask, code: Bool = false, _ name: (Int) -> String) -> String {
        task.predecessors.compactMap { link in rows[link.predecessorUID].map { link.text(name($0), code: code, project.unitSizes) } }.joined(separator: ",")
    }

    private func links(after task: PlanTask, code: Bool = false, _ name: (Int) -> String) -> String {
        (successors[task.uid] ?? []).map { $0.link.text(name($0.row), code: code, project.unitSizes) }.joined(separator: ",")
    }

    private func people(on task: PlanTask) -> [(assignment: Assignment, resource: Resource)] {
        (assignmentsByTask[task.uid] ?? []).compactMap { assignment in resources[assignment.resourceUID].map { (assignment, $0) } }
    }

    /// Ann,Bob[50%],Concrete[20 m3],Travel[$150.00].
    private func resourceNames(on task: PlanTask) -> String {
        people(on: task).filter { !$0.resource.name.isEmpty }.map { assignment, resource in
            switch resource.type {
            case .work: return abs(assignment.units - 1) < 0.000_05 ? resource.name : "\(resource.name)[\(PlanDuration.numberText(assignment.units * 100))%]"
            case .material: return "\(resource.name)[\([PlanDuration.numberText(assignment.units), resource.materialLabel].filter { !$0.isEmpty }.joined(separator: " "))]"
            case .cost:
                let amount = NumberPattern("#,##0.00").text(assignment.costAmount, .monthFirst)
                return assignment.costAmount == 0 ? resource.name : "\(resource.name)[\(project.currencySymbol)\(amount)]"
            }
        }.joined(separator: ",")
    }

    /// Project's Status: 0 complete, 1 on schedule, 2 late, 3 in the future. A task is on schedule when it has got to the midnight before the
    /// status date.
    private func status(of task: PlanTask) -> Double {
        let date = project.statusDate ?? today
        if task.percentComplete >= 100 { return 0 }
        if task.start > date { return 3 }
        return (reached[task.uid]?.stop ?? task.start) >= date.startOfDay ? 1 : 2
    }

    private static func wholeAddress(_ link: Hyperlink) -> String { link.address + (link.subAddress.isEmpty ? "" : "#" + link.subAddress) }

    /// A custom field's value: 0, no or an empty text where there is none, and NA for a date.
    static func custom(_ value: CustomValue?, _ kind: CustomFieldKind) -> Value? {
        let text = value?.value ?? ""
        switch kind {
        case .number: return .number(Double(text) ?? 0)
        case .cost: return .number((Double(text) ?? 0) / 100)
        case .duration: return .number(XSDDuration.exactMinutes(text) ?? 0)
        case .flag: return .yes(text == "1" || text.lowercased() == "true")
        case .text: return .text(text)
        case .date, .start, .finish:
            guard let time = WallTime(iso8601: text) else { return .noDate }
            // The seconds, which only a formula gives a date.
            let seconds = text.utf8.count >= 19 ? Int(text.dropFirst(17).prefix(2)) ?? 0 : 0
            return .date(Formula.seconds(Formula.days(to: time) + Double(seconds) / 86_400))
        // A code's value is a row of its table, which the plan holds as it came.
        case .outlineCode: return nil
        }
    }

    // MARK: Resources

    private struct ResourceTotals {
        /// Work in minutes; money in units of currency.
        var work = 0.0, worked = 0.0, overtime = 0.0, overtimeWorked = 0.0, overtimeCost = 0.0, overtimeSpent = 0.0, spent = 0.0
        var start: WallTime?, finish: WallTime?
    }

    /// Added up from a resource's assignments, but not from those of inactive tasks.
    private func totals(of resource: Resource) -> ResourceTotals {
        if let known = totals[resource.uid] { return known }
        var out = ResourceTotals()
        for assignment in assignmentsByResource[resource.uid] ?? [] where !inactive.contains(assignment.taskUID) {
            var own = WorkAmounts(assignment, resource.type, progress.assignments[assignment.uid])
            if own.overtime > 0 { own.price(resource.rateEntries(table: assignment.costRateTable).first?.overtimeRate ?? 0) }
            out.work += own.work / 1000
            out.worked += own.worked / 1000
            out.overtime += own.overtime / 1000
            out.overtimeWorked += own.overtimeWorked / 1000
            out.overtimeCost += own.overtimeCost / 100
            out.overtimeSpent += own.overtimeSpent / 100
            out.spent += assignment.actualCost
            out.start = min(out.start ?? assignment.start, assignment.start)
            out.finish = max(out.finish ?? assignment.finish, assignment.finish)
        }
        totals[resource.uid] = out
        return out
    }

    func value(_ field: Int, of resource: Resource, row: Int) -> Value? {
        if let custom = CustomFieldID.field(field) { return FieldValues.custom(resource.customValues[field], custom.kind) }
        let type = resource.type
        /// What only some kinds of resource have. The others have an empty text, with which nothing can be calculated.
        func only(_ kinds: ResourceType..., value: @autoclosure () -> Value) -> Value { kinds.contains(type) ? value() : .text("") }
        /// The rates that apply now.
        var rates: RateEntry {
            let entries = resource.rateEntries(table: 0)
            return entries.last { $0.from.map { $0 <= today } ?? true } ?? entries[0]
        }
        /// The units a resource has now, and since when and how long it has them. Between its periods it has none.
        var available: AvailabilityPeriod {
            let periods = resource.availability
            if periods.isEmpty { return AvailabilityPeriod(from: nil, to: nil, units: resource.maxUnits) }
            if let now = periods.first(where: { ($0.from.map { $0 <= today } ?? true) && ($0.to.map { $0 > today } ?? true) }) { return now }
            return AvailabilityPeriod(from: periods.compactMap(\.to).filter { $0 <= today }.max()?.adding(minutes: 1),
                                      to: periods.compactMap(\.from).filter { $0 > today }.min()?.adding(minutes: -1), units: 0)
        }
        func baseline(_ name: String) -> String? { resource.passThrough.elements("Baseline").first { ($0.int("Number") ?? 0) == 0 }?.string(name) }
        var baselineWork: Double { baseline("Work").flatMap(XSDDuration.exactMinutes) ?? 0 }
        var baselineCost: Double { (baseline("Cost").flatMap(Double.init) ?? 0) / 100 }

        switch field - FieldOwner.resource.base {
        case 0: return .number(Double(row + 1))
        case 1: return .text(resource.name)
        case 2: return .text(resource.initials)
        case 3: return .text(resource.group)
        case 4: return only(.work, value: .number(available.units))
        case 5: return only(.work, value: .text(calendars[base(of: resource)]?.name ?? project.projectCalendar.name))
        case 6: return only(.work, .material, value: .number(rates.standardRate))
        case 7: return only(.work, value: .number(rates.overtimeRate))
        case 10: return .text(resource.passThrough.value("Code") ?? "")
        case 11: return .number(totals(of: resource).spent)
        case 12: return .number(resource.cost)
        case 13: return only(.work, .material, value: .number(totals(of: resource).work))
        case 14: return only(.work, .material, value: .number(totals(of: resource).worked))
        case 15: return only(.work, .material, value: .number(baselineWork))
        case 16: return .number(totals(of: resource).overtime)
        case 17: return .number(baselineCost)
        case 18: return only(.work, .material, value: .number(rates.costPerUse))
        case 19: return .number(Double(resource.accrual.rawValue))
        case 21: return .number(max(0, resource.cost - totals(of: resource).spent))
        case 22: return only(.work, .material, value: .number(totals(of: resource).work - totals(of: resource).worked))
        case 23: return .number(type == .cost ? 0 : totals(of: resource).work - baselineWork)
        case 24: return .number(resource.cost - baselineCost)
        case 25: return .yes(resource.isOverallocated)
        case 26: return .number(type == .work ? resource.peakUnits : 0)
        case 27: return .number(Double(resource.uid))
        case 28: return .text(resource.notes)
        case 29:
            let own = totals(of: resource)
            return .number(type == .cost || own.work == 0 ? 0 : (own.worked / own.work * 100).rounded())
        case 35: return .text(resource.email)
        case 38: return only(.work, .material, value: .number(totals(of: resource).work - totals(of: resource).overtime))
        case 39: return .number(totals(of: resource).overtimeWorked)
        case 40: return .number(totals(of: resource).overtime - totals(of: resource).overtimeWorked)
        case 47: return only(.work, value: .number(totals(of: resource).overtimeCost))
        case 48: return only(.work, value: .number(totals(of: resource).overtimeSpent))
        case 49: return only(.work, value: .number(totals(of: resource).overtimeCost - totals(of: resource).overtimeSpent))
        case 51: return .number(resource.earnedValue.bcws)
        case 52: return .number(resource.earnedValue.bcwp)
        case 53: return .number(resource.earnedValue.acwp)
        case 54: return .number(resource.earnedValue.sv)
        case 57: return .at(available.from)
        case 58: return .at(available.to)
        case 138: return .text(resource.hyperlink?.shownText ?? "")
        case 139: return .text(resource.hyperlink?.address ?? "")
        case 140: return .text(resource.hyperlink?.subAddress ?? "")
        case 141: return .text(resource.hyperlink.map(FieldValues.wholeAddress) ?? "")
        case 163: return .yes(type == .work && resource.passThrough.value("CanLevel") != "0")
        case 262: return .at(totals(of: resource).finish)
        case 265: return .at(totals(of: resource).start)
        case 268: return .number(resource.earnedValue.cv)
        case 273: return .text(planName)
        case 299: return .text(resource.materialLabel)
        case 300: return .number(type == .work ? 0 : type == .material ? 1 : 2)
        case 301: return .number(resource.earnedValue.vac(costing: resource.cost))
        case 312: return .text(resource.hyperlink?.screenTip ?? "")
        case 699: return .number(resource.passThrough.value("BookingType").flatMap(Double.init) ?? 0)
        case 726: return .at(resource.passThrough.value("CreationDate").flatMap(WallTime.init(iso8601:)))
        default: return nil
        }
    }

    // MARK: The project

    func value(ofProject field: Int) -> Value? {
        func text(_ name: String) -> Value { .text(project.passThrough.value(name) ?? "") }
        switch field - FieldOwner.project.base {
        case 0: return text("Company")
        case 1: return text("Manager")
        case 2: return .at(project.startDate)
        case 3: return .at(project.finishDate)
        case 6: return .at(project.passThrough.value("CreationDate").flatMap(WallTime.init(iso8601:)))
        case 7: return .at(project.passThrough.value("LastSaved").flatMap(WallTime.init(iso8601:)))
        case 8: return .text(project.title)
        case 9: return text("Subject")
        case 12: return text("Author")
        case 13: return text("Keywords")
        case 14: return .text(project.projectCalendar.name)
        case 28: return .minutes(project.defaultStartTime)
        case 29: return .minutes(project.minutesPerDay)
        case 30: return .minutes(project.minutesPerWeek)
        case 33: return .minutes(project.defaultFinishTime)
        case 69: return .at(project.statusDate)
        case 73: return text("Category")
        case 99: return .at(today)
        case 104: return .number(project.passThrough.value("Revision").flatMap(Double.init) ?? 0)
        case 106: return .number(Double(project.resources.count))
        case 129: return .number(Double(project.tasks.count))
        default: return nil
        }
    }
}

extension Formula.Value {
    static func minutes(_ minutes: Int) -> Formula.Value { .number(Double(minutes)) }
}

extension Dependency {
    /// A link as Project lists it in Predecessors: 3, 3SS, 3FS+1 day; and with codes 1.2[FS+1 day].
    func text(_ task: String, code: Bool, _ sizes: UnitSizes) -> String {
        var own = ""
        if let percentLag {
            let share = PlanDuration.numberText(Double(percentLag.linkLag))
            if percentLag.linkLag != 0 { own = "\(percentLag.linkLag > 0 ? "+" : "")\(share)%" }
        } else if lag.minutes != 0 {
            own = "\(lag.minutes > 0 ? "+" : "")\(lag.formatted(sizes))"
        }
        guard type != .finishToStart || !own.isEmpty else { return task }
        return code ? "\(task)[\(type.code)\(own)]" : "\(task)\(type.code)\(own)"
    }
}
