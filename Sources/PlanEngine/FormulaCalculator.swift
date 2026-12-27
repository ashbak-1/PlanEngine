// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

extension Project {
    /// Works out the custom fields that have a formula, or that add up on a summary task what is under it, from the plan as it stands (SPEC 5.12). Rescheduling does so
    /// too. A formula that can't be calculated leaves its field's values as they were, and gives a warning.
    @discardableResult
    public mutating func calculateCustomFields() -> [PlanWarning] {
        guard customFields.contains(where: \.isCalculated) else { return [] }
        // Nothing holds on to a copy of the tasks when the results go in, or all of them would be copied.
        let (tasks, resources, warnings) = CustomFieldRun(self).customValues()
        for (field, values) in tasks {
            for (row, value) in values.enumerated() where self.tasks[row].customValues[field] != value { self.tasks[row].customValues[field] = value }
        }
        for (field, values) in resources {
            for (row, value) in values.enumerated() where self.resources[row].customValues[field] != value { self.resources[row].customValues[field] = value }
        }
        return warnings
    }

    /// What `calculateCustomFields` would work out, without changing the plan. It also tells a 0 from no value at all, which the plan's own
    /// values can't. `now` is the time for `Now()`, `Date()` and `Time()`; without one they go by the current date too.
    public func customFieldResults(now: WallTime? = nil) -> CustomFieldResults {
        guard customFields.contains(where: \.isCalculated) else { return CustomFieldResults() }
        return CustomFieldRun(self, now: now).results()
    }
}

/// What a plan's formulas give, and what its summary tasks add up.
public struct CustomFieldResults: Hashable, Sendable {
    /// The values of a field in the plan's tasks, or in its resources, in their order, by the field's number. Nil: no value, which Project shows
    /// as #ERROR, or a row in which the field is typed (`CustomField.isCalculated(onSummary:)`).
    public var tasks: [Int: [Formula.Value?]] = [:], resources: [Int: [Formula.Value?]] = [:]
    /// Why a formula can't be calculated, by its field's number. The values stay as they are in the plan.
    public var problems: [Int: String] = [:]

    public init() {}
}

private final class CustomFieldRun {
    typealias Value = Formula.Value
    typealias CustomValues = [(field: Int, values: [CustomValue?])]

    private struct Field {
        let id: Int
        let kind: CustomFieldKind
        let formula: Formula?
        let summaries: SummaryCalculation
        /// Its value in each row so far. Nil: it has none there, which Project shows as #ERROR.
        var values: [Value?]

        /// Whether it is typed: in the tasks themselves when it is only added up, and in summary tasks when its formula isn't for them.
        func isTyped(onSummary: Bool) -> Bool { onSummary ? summaries == .none : formula == nil }
    }

    private let project: Project
    private let values: FieldValues
    private let now: WallTime?
    private var warnings: [PlanWarning] = [], problems: [Int: String] = [:]
    /// The fields being worked out, each after those it depends on, and their places by number.
    private var fields: [Field] = []
    private var places: [Int: Int] = [:]

    init(_ project: Project, now: WallTime? = nil) {
        self.project = project
        self.now = now
        values = FieldValues(project)
    }

    func customValues() -> (tasks: CustomValues, resources: CustomValues, warnings: [PlanWarning]) {
        calculateTasks()
        let tasks = fields.map { field in
            (field.id, project.tasks.indices.map { row in
                field.isTyped(onSummary: project.tasks[row].isSummary) ? project.tasks[row].customValues[field.id]
                    : field.values[row].flatMap { CustomValue($0, kind: field.kind) }
            })
        }
        calculateResources()
        let resources = fields.map { field in (field.id, field.values.map { $0.flatMap { CustomValue($0, kind: field.kind) } }) }
        return (tasks, resources, warnings)
    }

    func results() -> CustomFieldResults {
        var out = CustomFieldResults()
        calculateTasks()
        for field in fields {
            out.tasks[field.id] = project.tasks.indices.map { field.isTyped(onSummary: project.tasks[$0].isSummary) ? nil : field.values[$0] }
        }
        calculateResources()
        for field in fields { out.resources[field.id] = field.values }
        out.problems = problems
        return out
    }

    // MARK: Tasks

    private func calculateTasks() {
        fields = []
        guard let first = project.tasks.first else { return }
        prepare(.task, rows: project.tasks.count) { self.values.value($0, of: first, row: 0) != nil }
        guard !fields.isEmpty else { return }
        for (row, task) in project.tasks.enumerated() where !task.isSummary {
            let at = surroundings(of: task, row)
            for place in fields.indices { if let formula = fields[place].formula { fields[place].values[row] = value(of: formula, at, fields[place].kind) } }
        }
        rollUp()
    }

    private func surroundings(of task: PlanTask, _ row: Int) -> Formula.Surroundings {
        surroundings(calendar: { [values] in values.calendar(of: task) }) { [values] in values.value($0, of: task, row: row) } own: { [unowned self] in
            try self.result($0, row, onSummary: task.isSummary)
        }
    }

    /// Summary tasks from the last to the first, so that those under one are done before it.
    private func rollUp() {
        guard fields.contains(where: { $0.summaries != .none }) else { return }
        let parents = project.parentIndices()
        var under: [Int: [Int]] = [:]
        for (row, parent) in parents.enumerated() { if let parent, project.tasks[row].isActive { under[parent, default: []].append(row) } }
        /// How many tasks are under each, all of them and those that aren't summary tasks themselves.
        var counts = [(all: Int, tasks: Int)](repeating: (0, 0), count: project.tasks.count)
        /// What the tasks under each summary task add up to, by field.
        var sums = [[Double]](repeating: [Double](repeating: 0, count: project.tasks.count), count: fields.count)
        for (place, field) in fields.enumerated() {
            guard case .rollUp = field.summaries, field.formula == nil else { continue }
            for (row, task) in project.tasks.enumerated() where !task.isSummary { fields[place].values[row] = FieldValues.custom(task.customValues[field.id], field.kind) }
        }
        for (row, task) in project.tasks.enumerated().reversed() {
            guard task.isSummary else {
                for place in fields.indices { if case .number(let number)? = fields[place].values[row] { sums[place][row] = number } }
                continue
            }
            let children = under[row] ?? []
            for child in children {
                let isSummary = project.tasks[child].isSummary
                counts[row] = (counts[row].all + counts[child].all + 1, counts[row].tasks + (isSummary ? counts[child].tasks : 1))
                for place in fields.indices { sums[place][row] += sums[place][child] }
            }
            var at: Formula.Surroundings?
            for place in fields.indices {
                switch fields[place].summaries {
                case .none: break
                case .formula:
                    guard let formula = fields[place].formula else { continue }
                    let here = at ?? surroundings(of: task, row)
                    at = here
                    fields[place].values[row] = value(of: formula, here, fields[place].kind)
                case .rollUp(let kind):
                    fields[place].values[row] = value(of: kind, fields[place], children, all: counts[row].all, tasks: counts[row].tasks, sum: sums[place][row])
                }
            }
        }
    }

    /// What a summary task has for the tasks under it. A number that is missing counts as 0; a date that is missing doesn't count.
    private func value(of kind: RollUp, _ field: Field, _ children: [Int], all: Int, tasks: Int, sum: Double) -> Value? {
        guard !children.isEmpty else { return nil }
        let own = children.map { field.values[$0] }
        switch field.kind {
        case .number, .cost, .duration:
            let numbers = own.map { if case .number(let number)? = $0 { number } else { 0.0 } }
            switch kind {
            case .maximum: return numbers.max().map { .number($0) }
            case .minimum: return numbers.min().map { .number($0) }
            case .countAll: return .number(Double(all))
            case .sum: return .number(sum)
            case .average: return tasks > 0 ? .number(sum / Double(tasks)) : nil
            case .averageOfFirstLevel: return .number(numbers.reduce(0, +) / Double(numbers.count))
            case .countOfFirstLevel: return .number(Double(children.count))
            case .countOfTasks: return .number(Double(tasks))
            }
        case .flag: return .yes(kind == .minimum ? own.allSatisfy { $0 == .yes(true) } : own.contains(.yes(true)))
        case .date, .start, .finish:
            let dates = own.compactMap { value -> Double? in if case .date(let date)? = value, date != Formula.never { date } else { nil } }
            return (kind == .minimum ? dates.min() : dates.max()).map { .date($0) } ?? .noDate
        case .text, .outlineCode: return nil
        }
    }

    // MARK: Resources

    private func calculateResources() {
        fields = []
        guard let first = project.resources.first else { return }
        prepare(.resource, rows: project.resources.count) { self.values.value($0, of: first, row: 0) != nil }
        for (row, resource) in project.resources.enumerated() where !fields.isEmpty {
            let at = surroundings(calendar: { [values] in values.calendar(of: resource) }) { [values] in values.value($0, of: resource, row: row) } own: { [unowned self] in
                try self.result($0, row, onSummary: false)
            }
            for place in fields.indices { if let formula = fields[place].formula { fields[place].values[row] = value(of: formula, at, fields[place].kind) } }
        }
    }

    // MARK: One row

    /// The result in this row of a field that is worked out too, or nil for a field whose value here is typed.
    private func result(_ field: Int, _ row: Int, onSummary: Bool) throws -> Value? {
        guard let place = places[field], !fields[place].isTyped(onSummary: onSummary) else { return nil }
        if let value = fields[place].values[row] { return value }
        // A flag has nothing but yes and no, so one without a value is no to the other formulas.
        if fields[place].kind == .flag { return .yes(false) }
        throw Formula.NoValue()
    }

    private func surroundings(calendar: @escaping () -> WorkingTime, field: @escaping (Int) -> Value?, own: @escaping (Int) throws -> Value?) -> Formula.Surroundings {
        Formula.Surroundings(field: { [values] number in
            if let own = try own(number) { return own }
            return FieldOwner(number) == .project ? values.value(ofProject: number) : field(number)
        }, calendar: { [values] name in name.map { values.calendar(named: $0) } ?? calendar() }, sizes: project.unitSizes,
           durationUnit: DurationFormatCode(code: project.passThrough.value("DurationFormat").flatMap { Int($0) } ?? 7).unit,
           startTime: project.defaultStartTime, finishTime: project.defaultFinishTime, now: Formula.days(to: now ?? values.today), region: project.region)
    }

    private func value(of formula: Formula, _ at: Formula.Surroundings, _ kind: CustomFieldKind) -> Value? {
        // Every field it uses was asked for before, so this fails nowhere.
        guard let value = try? formula.value(in: at) else { return nil }
        return at.converting(value, to: kind)
    }

    // MARK: The fields

    /// Reads the formulas of one owner's fields and puts them in order. What can't be calculated keeps its values, and others that use it go by those.
    private func prepare(_ owner: FieldOwner, rows: Int, isKnown: (Int) -> Bool) {
        let defined = project.customFields.filter { $0.isCalculated && FieldOwner($0.fieldID) == owner && CustomFieldID.field($0.fieldID) != nil }
        let aliases = Dictionary(project.customFields.lazy.filter { !$0.alias.isEmpty }.map { ($0.fieldID, $0.alias) }, uniquingKeysWith: { first, _ in first })
        func warn(_ field: CustomField, _ problem: String) {
            let name = field.alias.isEmpty ? field.name : field.alias
            self.problems[field.fieldID] = problem
            warnings.append(PlanWarning("The formula in \(owner == .resource ? "the resource field " : "")\(name) can't be calculated: \(problem). Its values were left as they were."))
        }
        var found: [Field] = [], problems: [Int: String] = [:]
        for field in defined where !found.contains(where: { $0.id == field.fieldID }) {
            let own = CustomFieldID.field(field.fieldID)?.kind ?? field.kind
            guard let text = field.formula, !text.isEmpty else {
                // Only numbers, dates and flags are added up, and only on tasks.
                if owner == .task, case .rollUp(let kind) = field.summaries, own.rollUps.contains(kind) {
                    found.append(Field(id: field.fieldID, kind: own, formula: nil, summaries: field.summaries, values: []))
                }
                continue
            }
            do {
                let formula = try Formula(text, of: owner, aliases: aliases)
                if let unknown = formula.fields.sorted().first(where: { FieldOwner($0) == .project ? values.value(ofProject: $0) == nil : FieldOwner($0) != owner || !isKnown($0) }) {
                    throw Formula.Failure(description: "PlanEngine doesn't know the value of [\(FieldNames.name(unknown) ?? "MSPJ\(unknown)")]")
                }
                var summaries = field.summaries
                if case .rollUp(let kind) = summaries, !own.rollUps.contains(kind) { summaries = .none }
                found.append(Field(id: field.fieldID, kind: own, formula: formula, summaries: summaries, values: []))
            } catch { problems[field.fieldID] = "\(error)" }
        }
        // Those that nothing left depends on aren't in a circle; what remains is, or leads from one to another.
        var circle = found
        while true {
            let used = circle.reduce(into: Set<Int>()) { $0.formUnion($1.formula?.fields ?? []) }, ids = Set(circle.map(\.id))
            let kept = circle.filter { used.contains($0.id) && !($0.formula?.fields ?? []).isDisjoint(with: ids) }
            if kept.count == circle.count { break }
            circle = kept
        }
        for field in circle { problems[field.id] = "it depends on itself" }
        for field in defined { if let problem = problems.removeValue(forKey: field.fieldID) { warn(field, problem) } }

        let inCircle = Set(circle.map(\.id))
        var left = found.filter { !inCircle.contains($0.id) }
        fields = []
        while !left.isEmpty {
            let waiting = Set(left.map(\.id)), ready = left.filter { ($0.formula?.fields ?? []).isDisjoint(with: waiting) }
            fields += ready
            left.removeAll { field in ready.contains { $0.id == field.id } }
        }
        for place in fields.indices { fields[place].values = [Value?](repeating: nil, count: rows) }
        places = Dictionary(uniqueKeysWithValues: fields.enumerated().map { ($0.element.id, $0.offset) })
    }
}

extension CustomFieldKind {
    /// How values of this kind can be added up on a summary task.
    var rollUps: [RollUp] {
        switch self {
        case .number, .cost, .duration: return RollUp.allCases
        case .date, .start, .finish, .flag: return [.maximum, .minimum]
        case .text, .outlineCode: return []
        }
    }
}

extension Formula.Surroundings {
    /// What a field of a kind has of a formula's value: a number of days as text in a text field, for example. Nil: it can't hold it, and Project
    /// shows #ERROR.
    public func converting(_ value: Formula.Value?, to kind: CustomFieldKind) -> Formula.Value? {
        guard let value else { return nil }
        switch kind {
        case .text:
            switch value {
            // Project shows no value for a number written with a point in the formula, such as 1.5*2 (SPEC 5.12).
            case .number(let number): return .text(DecimalDigits(number).rounded(places: 2).text(region.decimalSeparator))
            case .text(let text): return text.utf16.count <= Formula.longestInField ? value : nil
            case .yes(let isYes): return .text(isYes ? "Yes" : "No")
            case .date(let date): return .text(region.fieldText(ofDate: date))
            case .nothing: return nil
            }
        case .number, .cost, .duration:
            switch value {
            case .nothing: return nil
            case .number: break
            case .yes(let isYes): return .number(isYes ? -1 : 0)
            case .date(let date): return kind == .duration || date == Formula.never ? nil : .number(date)
            case .text(let text):
                if kind == .duration { return PlanDuration.parse(text, sizes: sizes, defaultUnit: durationUnit).map { .minutes($0.minutes) } }
                return region.number(in: text, isMoney: kind == .cost).map { .number($0) }
            }
            guard case .number(let number) = value else { return nil }
            if kind == .duration { return abs(number) <= 214_748_364 ? .minutes(Int(rounding: number)) : nil }
            return abs(number) < 1e38 ? value : nil
        case .flag:
            switch value {
            case .number(let number): return .yes(number != 0)
            case .yes: return value
            case .date: return .yes(false)
            case .text(let text): return .yes(text.lowercased() == "yes" || region.number(in: text).map { $0 != 0 } ?? false)
            case .nothing: return nil
            }
        case .date, .start, .finish:
            switch value {
            case .number, .yes, .nothing: return nil
            case .date: return value == .noDate || value.isProjectDate ? value : nil
            case .text(let text):
                if text.trimmingCharacters(in: .whitespaces).uppercased() == "NA" { return .noDate }
                guard let read = region.date(in: text, today: now) else { return nil }
                // One typed without a time begins or ends with the day.
                let own = Formula.Value.date(read.hasTime ? read.days : Formula.seconds(read.days + Double(kind == .finish ? finishTime : startTime) / 1440))
                return own.isProjectDate ? own : nil
            }
        case .outlineCode: return nil
        }
    }
}

extension CustomValue {
    /// A formula's value as Project saves it. Zero, an empty text, no and NA are left out, as Project leaves them out (F-001: no Number1 for a value of 0).
    init?(_ value: Formula.Value, kind: CustomFieldKind) {
        switch (value, kind) {
        case (.number(let number), .number) where abs(number) >= 1e-12: self.init(XMLItem.numberText(number))
        case (.number(let number), .cost) where abs(number) >= 1e-12: self.init(XMLItem.numberText((number * 100).withoutNoise))
        case (.number(let number), .duration) where Int(rounding: number) != 0: self.init(XSDDuration.text(minutes: Int(rounding: number)), durationFormat: 21)
        case (.yes(true), .flag): self.init("1")
        case (.date(let date), .date), (.date(let date), .start), (.date(let date), .finish):
            guard let time = value.time else { return nil }
            let second = Moment(date).second % 60
            self.init(second == 0 ? time.iso8601 : String(time.iso8601.dropLast(2)) + zeroPad(second, 2))
        case (.text(let text), .text) where !text.isEmpty: self.init(text)
        default: return nil
        }
    }
}
