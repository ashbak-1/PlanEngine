// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// Writes Microsoft Project XML (SPEC 4). Children are written in the schema's
/// order, with the elements the model does not own put back where they were.
public enum MSPDIWriter {
    public static let namespace = "http://schemas.microsoft.com/project"

    public static func data(_ project: Project) -> Data {
        Data(element(project).documentBytes())
    }

    public static func xml(_ project: Project) -> String {
        element(project).document()
    }

    public static func element(_ project: Project) -> XMLItem {
        var owned: [XMLItem] = [
            XMLItem.leaf("SaveVersion", 14),
            XMLItem.leaf("Name", project.name),
        ]
        if !project.title.isEmpty { owned.append(XMLItem.leaf("Title", project.title)) }
        owned += [
            XMLItem.leaf("ScheduleFromStart", project.scheduleFromStart),
            XMLItem.leaf("StartDate", project.startDate),
            XMLItem.leaf("FinishDate", project.finishDate),
            XMLItem.leaf("CriticalSlackLimit", project.criticalSlackLimit),
            XMLItem.leaf("CurrencySymbol", project.currencySymbol),
            XMLItem.leaf("CalendarUID", project.calendarUID),
            XMLItem.leaf("DefaultStartTime", WallTime.timeOfDayText(project.defaultStartTime)),
            XMLItem.leaf("DefaultFinishTime", WallTime.timeOfDayText(project.defaultFinishTime)),
            XMLItem.leaf("MinutesPerDay", project.minutesPerDay),
            XMLItem.leaf("MinutesPerWeek", project.minutesPerWeek),
            XMLItem.leaf("DaysPerMonth", project.daysPerMonth),
            XMLItem.leaf("HonorConstraints", !project.honorConstraints),
            XMLItem.leaf("SplitsInProgressTasks", project.splitsInProgressTasks),
            XMLItem.leaf("MultipleCriticalPaths", project.multipleCriticalPaths),
        ]
        if let status = project.statusDate { owned.append(XMLItem.leaf("StatusDate", status)) }
        if let current = project.currentDate { owned.append(XMLItem.leaf("CurrentDate", current)) }
        owned.append(XMLItem.leaf("BaselineForEarnedValue", project.earnedValueBaseline))
        owned.append(XMLItem.leaf("DefaultTaskEVMethod", project.defaultEarnedValueMethod.rawValue))
        owned.append(XMLItem("Calendars", children: project.calendars.map(calendar)))
        let lookup = Lookup(project), clocks = ClockFactory(project: project), assigned = Dictionary(grouping: project.assignments, by: \.taskUID)
        var assignments: [XMLItem], reached: [Int: WorkProgress.Reached] = [:], kept = project.passThrough
        if project.tasks.contains(where: { $0.percentComplete > 0 || $0.actualStart != nil }) {
            // Project drops what is done unless the file says that no other program has changed it, and then takes it as each assignment has it (SPEC 4.7).
            let progress = WorkProgress.of(project)
            assignments = underWay(project, progress, lookup: lookup, clocks: clocks, assigned)
            reached = WorkProgress.reached(project.tasks, assigned.mapValues { $0.map(\.uid) }, progress)
            owned.append(XMLItem.leaf("ProjectExternallyEdited", false))
        } else {
            assignments = project.assignments.map { assignment($0, lookup: lookup, clocks: clocks, others: assigned[$0.taskUID] ?? []) }
            for task in project.tasks where !task.splits.isEmpty && assigned[task.uid] == nil {
                if let item = TimephasedWork.unassigned(task, uid: project.nextAssignmentUID + assignments.count, clocks: clocks) { assignments.append(item) }
            }
        }
        owned.append(XMLItem("Tasks", children: tasks(project, reached: reached)))
        owned.append(XMLItem("Resources", children: project.resources.enumerated().map { resource($0.element, id: $0.offset + 1) }))
        owned.append(XMLItem("Assignments", children: assignments))
        customFields(project, into: &kept)
        var root = XMLItem("Project", children: SchemaOrder.merge(owned, kept, order: MSPDISchema.projectOrder))
        root.attributes = [XMLItemAttribute(name: "xmlns", value: namespace)]
        return root
    }

    /// Puts the custom fields' names and formulas into their definitions, which otherwise stay as
    /// they were read, and adds a definition for a field that has none (SPEC 5.12).
    static func customFields(_ project: Project, into kept: inout [PassThrough]) {
        guard !project.customFields.isEmpty else { return }
        var definitions = kept.elements("ExtendedAttributes").first ?? XMLItem("ExtendedAttributes")
        for field in project.customFields {
            // Year, month, day is read right in every region.
            let formula = field.formula.map { Formula.withDates(Formula.withNumbers($0, for: field.fieldID, in: project), of: .monthFirst, as: .yearFirst) }
            if let index = definitions.children.firstIndex(where: { $0.int("FieldID") == field.fieldID }) {
                let was = definitions.children[index].string("Formula")
                let isSame = was.map { !$0.contains("#") && Formula.withNumbers($0, for: field.fieldID, in: project) == formula } ?? (formula == nil)
                define(&definitions.children[index], alias: field.alias, formula: isSame ? was : formula, field.summaries)
            } else {
                definitions.children.append(definition(field.fieldID, name: field.name, alias: field.alias, formula: formula, field.summaries))
            }
        }
        kept.set("ExtendedAttributes", [definitions], in: .project)
    }

    /// A custom field's definition holds these in this order. The schema's page leaves `SecondaryGuid` out, which Project 16 writes.
    private static let definitionOrder: SchemaSequence = [
        "FieldID", "FieldName", "CFType", "Guid", "ElemType", "MaxMultiValues", "UserDef", "Alias", "SecondaryPID", "SecondaryGuid", "AutoRollDown",
        "DefaultGuid", "Ltuid", "PhoneticAlias", "RollupType", "CalculationType", "Formula", "RestrictValues", "ValuelistSortOrder", "AppendNewValues",
        "Default", "ValueList",
    ]

    /// The definition of a custom field (`ExtendedAttribute`).
    package static func definition(_ fieldID: Int, name: String = "", alias: String, formula: String?, _ summaries: SummaryCalculation) -> XMLItem {
        var out = XMLItem("ExtendedAttribute", children: [.leaf("FieldID", fieldID), .leaf("FieldName", CustomFieldID.name(fieldID) ?? name)])
        define(&out, alias: alias, formula: formula, summaries)
        return out
    }

    private static func define(_ node: inout XMLItem, alias: String, formula: String?, _ summaries: SummaryCalculation) {
        if node.string("Alias") ?? "" != alias { node.set("Alias", alias.isEmpty ? nil : alias, order: definitionOrder) }
        if node.string("Formula") ?? "" != formula ?? "" { node.set("Formula", formula, order: definitionOrder) }
        guard SummaryCalculation(calculationType: node.int("CalculationType"), rollupType: node.int("RollupType")) != summaries else { return }
        node.set("CalculationType", summaries.calculationType.map(String.init), order: definitionOrder)
        node.set("RollupType", summaries.rollupType.map(String.init), order: definitionOrder)
    }

    /// A row's values in custom fields.
    static func customValues(_ values: [Int: CustomValue]) -> [XMLItem] {
        values.sorted { $0.key < $1.key }.map { fieldID, stored in
            var children = [XMLItem.leaf("FieldID", fieldID), XMLItem.leaf("Value", stored.value)]
            if let format = stored.durationFormat { children.append(XMLItem.leaf("DurationFormat", format)) }
            return XMLItem("ExtendedAttribute", children: children)
        }
    }

    // MARK: Calendars (SPEC 4.3)

    static func calendar(_ calendar: ProjectCalendar) -> XMLItem {
        var owned: [XMLItem] = [
            XMLItem.leaf("UID", calendar.uid),
            XMLItem.leaf("Name", calendar.name),
            XMLItem.leaf("IsBaseCalendar", calendar.isBaseCalendar),
        ]
        if let base = calendar.baseCalendarUID { owned.append(XMLItem.leaf("BaseCalendarUID", base)) }
        var weekDays: [XMLItem] = []
        for day in Weekday.allCases {
            if let schedule = calendar.week[day] {
                weekDays.append(weekDay(day, schedule))
            } else if calendar.isBaseCalendar {
                weekDays.append(weekDay(day, .nonWorking))
            }
        }
        if !weekDays.isEmpty { owned.append(XMLItem("WeekDays", children: weekDays)) }
        if !calendar.exceptions.isEmpty {
            owned.append(XMLItem("Exceptions", children: calendar.exceptions.map(exception)))
        }
        if !calendar.workWeeks.isEmpty {
            owned.append(XMLItem("WorkWeeks", children: calendar.workWeeks.map(workWeek)))
        }
        return XMLItem("Calendar", children: SchemaOrder.merge(owned, calendar.passThrough, order: MSPDISchema.calendarOrder))
    }

    static func weekDay(_ day: Weekday, _ schedule: DaySchedule) -> XMLItem {
        var children: [XMLItem] = [XMLItem.leaf("DayType", day.rawValue), XMLItem.leaf("DayWorking", schedule.isWorking)]
        if schedule.isWorking { children.append(workingTimes(schedule)) }
        return XMLItem("WeekDay", children: children)
    }

    static func workingTimes(_ schedule: DaySchedule) -> XMLItem {
        XMLItem("WorkingTimes", children: schedule.intervals.map { interval in
            XMLItem("WorkingTime", children: [
                XMLItem.leaf("FromTime", WallTime.timeOfDayText(interval.start)),
                XMLItem.leaf("ToTime", WallTime.timeOfDayText(interval.end == 1440 ? 0 : interval.end)),
            ])
        })
    }

    static func timePeriod(_ firstDay: Int, _ lastDay: Int) -> XMLItem {
        XMLItem("TimePeriod", children: [
            XMLItem.leaf("FromDate", WallTime(day: firstDay)),
            XMLItem.leaf("ToDate", WallTime(day: lastDay, minuteOfDay: 23 * 60 + 59)),
        ])
    }

    static func exception(_ exception: CalendarException) -> XMLItem {
        var children: [XMLItem] = [
            XMLItem.leaf("EnteredByOccurrences", false),
            timePeriod(exception.firstDay, exception.lastDay),
            XMLItem.leaf("Occurrences", exception.occurrenceCount),
            XMLItem.leaf("Name", exception.name),
        ]
        switch exception.recurrence {
        case .everyDay:
            children += [XMLItem.leaf("Type", 1), XMLItem.leaf("Period", 1)]
        case let .daily(every):
            children += [XMLItem.leaf("Type", 1), XMLItem.leaf("Period", every)]
        case let .weekly(every, days):
            let mask = days.reduce(0) { $0 | $1.maskBit }
            children += [XMLItem.leaf("Type", 6), XMLItem.leaf("Period", every), XMLItem.leaf("DaysOfWeek", mask)]
        case let .monthlyOnDay(every, day):
            children += [XMLItem.leaf("Type", 4), XMLItem.leaf("Period", every), XMLItem.leaf("MonthDay", day)]
        case let .monthlyByPosition(every, position, item):
            children += [XMLItem.leaf("Type", 5), XMLItem.leaf("Period", every), XMLItem.leaf("MonthItem", item.rawValue),
                         XMLItem.leaf("MonthPosition", position)]
        case let .yearlyOnDay(month, day):
            children += [XMLItem.leaf("Type", 2), XMLItem.leaf("Period", 1), XMLItem.leaf("Month", month - 1), XMLItem.leaf("MonthDay", day)]
        case let .yearlyByPosition(month, position, item):
            children += [XMLItem.leaf("Type", 3), XMLItem.leaf("Period", 1), XMLItem.leaf("MonthItem", item.rawValue),
                         XMLItem.leaf("MonthPosition", position), XMLItem.leaf("Month", month - 1)]
        }
        children.append(XMLItem.leaf("DayWorking", exception.schedule.isWorking))
        if exception.schedule.isWorking { children.append(workingTimes(exception.schedule)) }
        return XMLItem("Exception", children: SchemaOrder.merge(children, [], order: MSPDISchema.exceptionOrder))
    }

    static func workWeek(_ week: WorkWeek) -> XMLItem {
        var children: [XMLItem] = [timePeriod(week.firstDay, week.lastDay), XMLItem.leaf("Name", week.name)]
        for day in Weekday.allCases {
            if let schedule = week.days[day] { children.append(weekDay(day, schedule)) }
        }
        return XMLItem("WorkWeek", children: children)
    }

    // MARK: Tasks (SPEC 4.4 to 4.6)

    /// `reached`: how far the tasks that have begun are, and where they go on.
    static func tasks(_ project: Project, reached: [Int: WorkProgress.Reached]) -> [XMLItem] {
        let sizes = project.unitSizes
        let calendarTime = WorkingTime(calendarUID: project.calendarUID, calendars: project.calendars)
        let span = calendarTime.workingMinutes(from: project.startDate, to: project.finishDate)
        let earliest = project.tasks.map(\.start).min() ?? project.startDate
        let summary = XMLItem("Task", children: [
            XMLItem.leaf("UID", 0),
            XMLItem.leaf("ID", 0),
            XMLItem.leaf("Name", project.title.isEmpty ? project.name : project.title),
            XMLItem.leaf("Type", TaskType.fixedDuration.rawValue),
            XMLItem.leaf("OutlineNumber", "0"),
            XMLItem.leaf("OutlineLevel", 0),
            XMLItem.leaf("Start", min(earliest, project.startDate)),
            XMLItem.leaf("Finish", project.finishDate),
            XMLItem.leaf("Duration", XSDDuration.text(minutes: max(0, span))),
            XMLItem.leaf("DurationFormat", 7),
            XMLItem.leaf("Summary", true),
            XMLItem.leaf("PercentComplete", overallPercent(project)),
        ])
        let numbers = project.outlineNumbers()
        var out = [summary]
        for (index, task) in project.tasks.enumerated() {
            // A summary task's duration is its subtasks'; the one a manual one was given is its dates'.
            let given = task.isSummary && task.isManual ? task.manualStart.flatMap { start in task.manualFinish.map { calendarTime.workingMinutes(from: start, to: $0) } } : nil
            out.append(self.task(task, id: index + 1, outlineNumber: numbers[index], sizes: sizes, manualMinutes: given, reached: reached[task.uid]))
        }
        return out
    }

    package static func overallPercent(_ project: Project) -> Int {
        var weighted = 0.0
        var total = 0.0
        for task in project.tasks where !task.isSummary && task.isActive {
            let weight = Double(max(0, task.duration.minutes))
            weighted += weight * Double(task.percentComplete)
            total += weight
        }
        return total > 0 ? Int(rounding: weighted / total) : 0
    }

    static func task(_ task: PlanTask, id: Int, outlineNumber: String, sizes: UnitSizes, manualMinutes: Int? = nil, reached: WorkProgress.Reached? = nil) -> XMLItem {
        let duration = task.duration
        let actual = Int(rounding: Double(duration.minutes) * task.doneShare)
        var owned: [XMLItem] = [
            XMLItem.leaf("UID", task.uid),
            XMLItem.leaf("ID", id),
            XMLItem.leaf("Name", task.name),
            XMLItem.leaf("Type", task.type.rawValue),
            XMLItem.leaf("IsNull", false),
            XMLItem.leaf("OutlineNumber", outlineNumber),
            XMLItem.leaf("OutlineLevel", task.outlineLevel),
            XMLItem.leaf("Priority", task.priority),
            XMLItem.leaf("Start", task.start),
            XMLItem.leaf("Finish", task.finish),
            XMLItem.leaf("Duration", XSDDuration.text(minutes: duration.minutes)),
            XMLItem.leaf("DurationFormat", DurationFormatCode.of(duration).code),
            XMLItem.leaf("Work", XSDDuration.text(minutes: task.work)),
        ]
        if let reached { owned += [XMLItem.leaf("Stop", reached.stop), XMLItem.leaf("Resume", reached.resume)] }
        owned += [
            XMLItem.leaf("EffortDriven", task.isEffortDriven),
            XMLItem.leaf("Estimated", duration.isEstimated),
            // One whose subtasks take no time is a milestone to Project too (DF-41).
            XMLItem.leaf("Milestone", task.isShownAsMilestone || task.isSummary && duration.minutes == 0),
            XMLItem.leaf("Summary", task.isSummary),
            XMLItem.leaf("Critical", task.isCritical),
            XMLItem.leaf("EarlyStart", task.earlyStart),
            XMLItem.leaf("EarlyFinish", task.earlyFinish),
            XMLItem.leaf("LateStart", task.lateStart),
            XMLItem.leaf("LateFinish", task.lateFinish),
            XMLItem.leaf("FreeSlack", task.freeSlack * 10),
            XMLItem.leaf("TotalSlack", task.totalSlack * 10),
            XMLItem.leaf("PercentComplete", task.percentComplete),
            XMLItem.leaf("ActualDuration", XSDDuration.text(minutes: actual)),
            XMLItem.leaf("RemainingDuration", XSDDuration.text(minutes: max(0, duration.minutes - actual))),
            XMLItem.leaf("ConstraintType", task.constraint.kind.rawValue),
            XMLItem.leaf("CalendarUID", task.calendarUID ?? -1),
        ]
        if let start = task.actualStart { owned.append(XMLItem.leaf("ActualStart", start)) }
        if let finish = task.actualFinish { owned.append(XMLItem.leaf("ActualFinish", finish)) }
        if let date = task.constraint.date, task.constraint.kind.needsDate { owned.append(XMLItem.leaf("ConstraintDate", date)) }
        if let deadline = task.deadline { owned.append(XMLItem.leaf("Deadline", deadline)) }
        owned += [
            XMLItem.leaf("FixedCost", money(task.fixedCost)),
            XMLItem.leaf("FixedCostAccrual", task.fixedCostAccrual.rawValue),
            XMLItem.leaf("Cost", money(task.cost)),
            XMLItem.leaf("ActualCost", money(task.actualCost)),
            XMLItem.leaf("RemainingCost", money(max(0, task.cost - task.actualCost))),
            XMLItem.leaf("PhysicalPercentComplete", task.physicalPercentComplete),
            XMLItem.leaf("EarnedValueMethod", task.earnedValueMethod.rawValue),
        ]
        owned += earnedValue(task.earnedValue, variances: [.cv])
        if task.ignoresResourceCalendars { owned.append(XMLItem.leaf("IgnoreResourceCalendar", true)) }
        if task.levelingDelay.minutes != 0 {
            let (value, format) = levelingDelay(task.levelingDelay, sizes: sizes)
            owned.append(XMLItem.leaf("LevelingDelay", value))
            owned.append(XMLItem.leaf("LevelingDelayFormat", format))
        }
        if !task.notes.isEmpty { owned.append(XMLItem.leaf("Notes", task.notes)) }
        owned += task.hyperlink?.elements ?? []
        for link in task.predecessors { owned.append(predecessorLink(link)) }
        if task.isRecurring { owned.append(XMLItem.leaf("Recurring", true)) }
        owned += customValues(task.customValues)
        for number in task.baselines.keys.sorted() {
            if let baseline = task.baselines[number] { owned.append(self.baseline(baseline, number: number)) }
        }
        var kept = task.passThrough
        // Not in Microsoft's published schema pages: Project writes Name, Active, Manual (SPEC 4.4).
        let nameOrder = Double(MSPDISchema.taskOrder.position(of: "Name") ?? 2)
        if !task.isActive {
            kept.append(PassThrough(node: XMLItem.leaf("Active", false), order: nameOrder + 0.001))
        }
        if task.isManual {
            kept.append(PassThrough(node: XMLItem.leaf("Manual", true), order: nameOrder + 0.002))
            // A manually scheduled task may have no dates yet.
            if !task.isSummary, task.manualStart == nil { owned.removeAll { $0.name == "Start" } }
            if !task.isSummary, task.manualStart == nil, task.manualFinish == nil { owned.removeAll { $0.name == "Finish" } }
            if let start = task.manualStart { kept.set("ManualStart", start.iso8601, in: .task) }
            if let finish = task.manualFinish { kept.set("ManualFinish", finish.iso8601, in: .task) }
            if task.manualStart != nil { kept.set("ManualDuration", XSDDuration.text(minutes: manualMinutes ?? duration.minutes), in: .task) }
        }
        return XMLItem("Task", children: SchemaOrder.merge(owned, kept, order: MSPDISchema.taskOrder))
    }

    enum Variance { case sv, cv, vac }

    /// The earned value elements, in cents (SPEC 5.9). Each parent holds a different set of variances.
    static func earnedValue(_ value: EarnedValue, variances: [Variance]) -> [XMLItem] {
        var out = [XMLItem.leaf("BCWS", money(value.bcws)), XMLItem.leaf("BCWP", money(value.bcwp)),
                   XMLItem.leaf("ACWP", money(value.acwp))]
        for variance in variances {
            switch variance {
            case .sv: out.append(XMLItem.leaf("SV", money(value.sv)))
            case .cv: out.append(XMLItem.leaf("CV", money(value.cv)))
            case .vac: out.append(XMLItem.leaf("VAC", money(value.vac)))
            }
        }
        return out
    }

    /// Money as Project XML holds it: in cents, with at most two decimals
    /// (SPEC 4.7). 12.34 is written as 1234.
    static func money(_ value: Double) -> Double {
        (value * 10_000).rounded() / 100
    }

    /// A levelling delay in tenths of a minute with its format, as Project 16
    /// writes it (Project run 1), not in the format's unit as Microsoft's example shows.
    static func levelingDelay(_ delay: PlanDuration, sizes: UnitSizes) -> (Int, Int) {
        (delay.minutes * 10, DurationFormatCode.of(delay).code)
    }

    static func predecessorLink(_ link: Dependency) -> XMLItem {
        var owned: [XMLItem] = [
            XMLItem.leaf("PredecessorUID", link.predecessorUID),
            XMLItem.leaf("Type", link.type.rawValue),
        ]
        if let percent = link.percentLag {
            owned += [XMLItem.leaf("LinkLag", percent.linkLag), XMLItem.leaf("LagFormat", percent.format)]
        } else {
            owned += [XMLItem.leaf("LinkLag", link.lag.minutes * 10), XMLItem.leaf("LagFormat", DurationFormatCode.of(link.lag).code)]
        }
        return XMLItem("PredecessorLink", children: SchemaOrder.merge(owned, link.passThrough, order: MSPDISchema.predecessorLinkOrder))
    }

    static func baseline(_ baseline: Baseline, number: Int) -> XMLItem {
        var owned: [XMLItem] = [XMLItem.leaf("Number", number)]
        if let start = baseline.start { owned.append(XMLItem.leaf("Start", start)) }
        if let finish = baseline.finish { owned.append(XMLItem.leaf("Finish", finish)) }
        if let duration = baseline.duration {
            owned.append(XMLItem.leaf("Duration", XSDDuration.text(minutes: duration.minutes)))
            owned.append(XMLItem.leaf("DurationFormat", DurationFormatCode.of(duration).code))
        }
        if let work = baseline.work { owned.append(XMLItem.leaf("Work", XSDDuration.text(minutes: work))) }
        if let cost = baseline.cost { owned.append(XMLItem.leaf("Cost", money(cost))) }
        return XMLItem("Baseline", children: SchemaOrder.merge(owned, baseline.passThrough, order: MSPDISchema.taskBaselineOrder))
    }

    // MARK: Resources and assignments (SPEC 4.7)

    static func resource(_ resource: Resource, id: Int) -> XMLItem {
        var owned: [XMLItem] = [
            XMLItem.leaf("UID", resource.uid),
            XMLItem.leaf("ID", id),
            XMLItem.leaf("Name", resource.name),
            // Project writes a cost resource as Type 0 with IsCostResource 1 and opens
            // that as a cost resource; given Type 1 or 2 it opens a work resource
            // (runs 2c and 2e, CONFORMANCE 3.13).
            XMLItem.leaf("Type", resource.type == .cost ? ResourceType.material.rawValue : resource.type.rawValue),
            XMLItem.leaf("IsNull", false),
        ]
        let isCost = resource.type == .cost
        // A cost resource has no units, rates or work in Project's own files.
        if !isCost { owned.append(XMLItem.leaf("MaxUnits", resource.maxUnits)) }
        if !resource.initials.isEmpty { owned.append(XMLItem.leaf("Initials", resource.initials)) }
        if !resource.group.isEmpty { owned.append(XMLItem.leaf("Group", resource.group)) }
        if !resource.email.isEmpty { owned.append(XMLItem.leaf("EmailAddress", resource.email)) }
        if resource.type == .material && !resource.materialLabel.isEmpty {
            owned.append(XMLItem.leaf("MaterialLabel", resource.materialLabel))
        }
        if let calendarUID = resource.calendarUID { owned.append(XMLItem.leaf("CalendarUID", calendarUID)) }
        if !resource.notes.isEmpty { owned.append(XMLItem.leaf("Notes", resource.notes)) }
        owned += resource.hyperlink?.elements ?? []
        if resource.type == .cost { owned.append(XMLItem.leaf("IsCostResource", true)) }
        if !isCost {
            owned += [
                XMLItem.leaf("StandardRate", resource.standardRate),
                XMLItem.leaf("StandardRateFormat", resource.standardRateFormat),
                XMLItem.leaf("OvertimeRate", resource.overtimeRate),
                XMLItem.leaf("CostPerUse", money(resource.costPerUse)),
                XMLItem.leaf("Work", XSDDuration.text(minutes: resource.work)),
            ]
        }
        owned.append(XMLItem.leaf("AccrueAt", resource.accrual.rawValue))
        owned.append(XMLItem.leaf("Cost", money(resource.cost)))
        if !resource.rates.isEmpty && !isCost { owned.append(rates(resource)) }
        if !resource.availability.isEmpty && !isCost {
            owned.append(XMLItem("AvailabilityPeriods", children: resource.availability.map { period in
                XMLItem("AvailabilityPeriod", children: [
                    XMLItem.leaf("AvailableFrom", period.from.map(\.iso8601) ?? "1984-01-01T00:00:00"),
                    XMLItem.leaf("AvailableTo", period.to.map(\.iso8601) ?? "2049-12-31T23:59:00"),
                    XMLItem.leaf("AvailableUnits", period.units),
                ])
            }))
        }
        owned += earnedValue(resource.earnedValue, variances: [.sv, .cv])
        owned += customValues(resource.customValues)
        return XMLItem("Resource", children: SchemaOrder.merge(owned, resource.passThrough, order: MSPDISchema.resourceOrder))
    }

    /// Cost rate tables A to E (SPEC 5.10); table A from the resource's own rates
    /// when it has one rate, so an edited rate is saved.
    static func rates(_ resource: Resource) -> XMLItem {
        var items: [XMLItem] = []
        for table in 0...4 {
            let entries = table == 0 ? resource.rateEntries(table: 0) : resource.rates.filter { $0.table == table }
            for entry in entries {
                items.append(XMLItem("Rate", children: [
                    XMLItem.leaf("RatesFrom", entry.from.map(\.iso8601) ?? "1984-01-01T00:00:00"),
                    XMLItem.leaf("RatesTo", entry.to.map(\.iso8601) ?? "2049-12-31T23:59:00"),
                    XMLItem.leaf("RateTable", table),
                    XMLItem.leaf("StandardRate", entry.standardRate),
                    XMLItem.leaf("StandardRateFormat", entry.standardRateFormat),
                    XMLItem.leaf("OvertimeRate", entry.overtimeRate),
                    XMLItem.leaf("OvertimeRateFormat", entry.overtimeRateFormat),
                    XMLItem.leaf("CostPerUse", money(entry.costPerUse)),
                ]))
            }
        }
        return XMLItem("Rates", children: items)
    }

    /// The assignments of a plan in which something has begun, and the rows Project has for tasks nobody is on.
    private static func underWay(_ project: Project, _ progress: (assignments: [Int: WorkProgress], unassigned: [Int: WorkProgress]), lookup: Lookup, clocks: ClockFactory,
                                 _ assigned: [Int: [Assignment]]) -> [XMLItem] {
        var out = project.assignments.map { assignment in
            let everyone = assigned[assignment.taskUID] ?? []
            return self.assignment(assignment, lookup: lookup, clocks: clocks, others: everyone, progress: progress.assignments[assignment.uid], everyone.compactMap { progress.assignments[$0.uid] })
        }
        for task in project.tasks {
            guard let own = progress.unassigned[task.uid], !task.splits.isEmpty || task.percentComplete > 0 || task.actualStart != nil else { continue }
            // A wait that its duration has taken in isn't work.
            var row = Assignment(uid: project.nextAssignmentUID + out.count, taskUID: task.uid, resourceUID: -65535, work: Int(rounding: own.spread.work))
            row.start = own.spread.work > 0 && !task.isManual ? own.clock.nextWorkingStart(task.start) : task.start
            row.finish = task.finish
            out.append(assignment(row, lookup: lookup, clocks: clocks, others: [], progress: own, [own]))
        }
        return out
    }

    /// `progress`: how far it is, in a plan in which something has begun, and `everyone`'s on the task.
    static func assignment(_ assignment: Assignment, lookup: Lookup, clocks: ClockFactory, others: [Assignment], progress: WorkProgress? = nil,
                           _ everyone: @autoclosure () -> [WorkProgress] = []) -> XMLItem {
        let task = lookup.task(assignment.taskUID), resource = lookup.resource(assignment.resourceUID), isMoney = resource?.type == .cost
        var owned: [XMLItem] = [
            XMLItem.leaf("UID", assignment.uid),
            XMLItem.leaf("TaskUID", assignment.taskUID),
            XMLItem.leaf("ResourceUID", assignment.resourceUID),
            XMLItem.leaf("Finish", assignment.finish),
            XMLItem.leaf("Start", assignment.start),
        ]
        var amounts = WorkAmounts(assignment, resource?.type ?? .work, progress), state = (isStarted: false, isFinished: false), share = 0.0
        if isMoney, assignment.costAmount > 0 {
            // Reading XML, Project takes 2,000 for an hour of a cost resource's, though in its own files an hour is 10,000 (CONFORMANCE 3.13).
            amounts.work *= 5
            amounts.worked *= 5
        }
        if let progress, let task {
            state = progress.state(of: assignment, resource?.type, on: task, everyone())
            // An amount is spent, and work is done.
            let (done, all) = isMoney ? (assignment.actualCost, assignment.costAmount) : (amounts.worked, amounts.work)
            share = all > 0 ? done / all : state.isFinished ? 1 : 0
            if !isMoney, state.isStarted { owned += [XMLItem.leaf("Stop", progress.stop), XMLItem.leaf("Resume", progress.resume)] }
        }
        owned.append(XMLItem.leaf("PercentWorkComplete", min(100, max(0, Int(rounding: share * 100)))))
        func length(_ thousandths: Double) -> String { XSDDuration.text(exactMinutes: thousandths / 1000) }
        var kept = assignment.passThrough
        // A cost resource's assignment is an amount. Project writes no units for it, and an internal value in Work, which PlanEngine
        // leaves out where Project doesn't need it (SPEC 4.7).
        if !isMoney || progress != nil {
            owned += [
                XMLItem.leaf("ActualWork", length(amounts.worked)),
                XMLItem.leaf("RemainingWork", length(amounts.work - amounts.worked)),
                XMLItem.leaf("Work", length(amounts.work)),
            ]
        }
        if !isMoney {
            owned.append(XMLItem.leaf("Units", assignment.units))
            if assignment.overtimeWork > 0 { owned.append(XMLItem.leaf("OvertimeWork", XSDDuration.text(minutes: assignment.overtimeWork))) }
            var spread: [XMLItem] = [], contour = assignment.customShape != nil ? 8 : assignment.contour.rawValue
            if let progress {
                if progress.spread.stopsWithin { contour = 8 }
                // Someone whose work is level and goes on at once needs no more than how much of it is done. A material does, or it loses that.
                if contour != 0 || progress.waits || resource?.type != .work { spread = TimephasedWork.elements(progress, of: assignment.uid, from: assignment.start, amounts) }
            } else if let task {
                spread = TimephasedWork.elements(assignment, of: task, clocks: clocks, others: others)
                if !spread.isEmpty { contour = 8 }
            }
            if contour != 0 { owned.append(XMLItem.leaf("WorkContour", contour)) }
            owned += spread
        } else if let progress {
            kept.set("HasFixedRateUnits", "1", in: .assignment)
            owned += TimephasedWork.elements(progress, of: assignment.uid, from: progress.dates?.start ?? assignment.start, amounts)
        }
        if assignment.delay > 0 { owned.append(XMLItem.leaf("Delay", assignment.delay * 10)) }
        if assignment.levelingDelay > 0 {
            // In tenths of a minute of working time, shown in days (V-002: 19200 for 4 days).
            owned += [XMLItem.leaf("LevelingDelay", assignment.levelingDelay * 10), XMLItem.leaf("LevelingDelayFormat", 7)]
        }
        if assignment.costRateTable != 0 { owned.append(XMLItem.leaf("CostRateTable", assignment.costRateTable)) }
        owned += [
            XMLItem.leaf("Cost", money(assignment.cost)),
            XMLItem.leaf("ActualCost", money(assignment.actualCost)),
            XMLItem.leaf("RemainingCost", money(max(0, assignment.cost - assignment.actualCost))),
        ]
        owned += assignment.hyperlink?.elements ?? []
        if state.isStarted || state.isFinished { owned.append(XMLItem.leaf("ActualStart", progress?.dates?.start ?? assignment.start)) }
        if state.isFinished { owned.append(XMLItem.leaf("ActualFinish", progress?.dates?.finish ?? assignment.finish)) }
        owned += earnedValue(assignment.earnedValue, variances: [.sv, .cv, .vac])
        for number in assignment.baselines.keys.sorted() {
            if let baseline = assignment.baselines[number] { owned.append(self.baseline(baseline, number: number)) }
        }
        return XMLItem("Assignment", children: SchemaOrder.merge(owned, kept, order: MSPDISchema.assignmentOrder))
    }
}

/// A plan's tasks and resources by UID, for work that looks up one per assignment.
struct Lookup {
    private let tasks: [PlanTask]
    private let resources: [Resource]
    private let taskIndex: [Int: Int]
    private let resourceIndex: [Int: Int]

    init(_ project: Project) {
        tasks = project.tasks
        resources = project.resources
        taskIndex = Dictionary(project.tasks.enumerated().map { ($0.element.uid, $0.offset) }, uniquingKeysWith: { first, _ in first })
        resourceIndex = Dictionary(project.resources.enumerated().map { ($0.element.uid, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    func task(_ uid: Int) -> PlanTask? { taskIndex[uid].map { tasks[$0] } }
    func resource(_ uid: Int) -> Resource? { resourceIndex[uid].map { resources[$0] } }
}
