// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanEngine

/// Details of one task, editable. Every change goes through the engine and reschedules.
struct TaskInspector: View {
    @Binding var project: Project
    let uid: Int?

    var body: some View {
        if let uid, let task = project.task(uid: uid) {
            TaskForm(project: $project, task: task)
                .id(uid)
        } else {
            ContentUnavailableView("No Task Selected", systemImage: "list.bullet.indent",
                                   description: Text("Select a task to see and change its details."))
        }
    }
}

struct TaskForm: View {
    @Binding var project: Project
    let task: PlanTask

    private var sizes: UnitSizes { project.unitSizes }

    var body: some View {
        Form {
            taskSection
            if !task.isSummary {
                progressSection
                schedulingSection
                costSection
            } else {
                summarySection
            }
            predecessorSection
            if !task.isSummary { resourceSection }
            baselineSection
            notesSection
        }
        .formStyle(.grouped)
    }

    // MARK: Sections (internal so the screenshot harness can measure each one)

    var taskSection: some View {
        Section("Task") {
            CommitField(title: "Name", value: task.name) { text in
                project.renameTask(task.uid, to: text)
                return true
            }
            if task.isSummary {
                LabeledContent("Duration", value: task.duration.formatted(sizes))
            } else {
                CommitField(title: "Duration", value: task.duration.formatted(sizes)) { text in
                    guard let duration = PlanDuration.parse(text, sizes: sizes), duration.minutes >= 0 else { return false }
                    project.setDuration(task.uid, duration)
                    return true
                }
                Toggle("Milestone", isOn: Binding(get: { task.isMilestone }, set: { isOn in
                    project.updateTask(task.uid) { $0.isMilestone = isOn }
                }))
            }
            if !task.isSummary {
                Toggle("Manually scheduled", isOn: Binding(get: { task.isManual }, set: { isOn in
                    project.setManual(task.uid, isOn)
                }))
            }
            if task.isManual {
                WallTimePicker(title: "Start", time: task.manualStart ?? task.start) { newStart in
                    project.setManualStart(task.uid, newStart)
                }
            } else {
                LabeledContent("Start", value: Format.dateTime(task.start))
            }
            LabeledContent("Finish", value: Format.dateTime(task.finish))
        }
    }

    var progressSection: some View {
        Section("Progress") {
            Stepper(value: Binding(get: { task.percentComplete }, set: { project.setPercentComplete(task.uid, $0) }),
                    in: 0...100, step: 10) {
                LabeledContent("% Complete", value: "\(task.percentComplete)%")
            }
            if let start = task.actualStart {
                LabeledContent("Actual start", value: Format.dateTime(start))
            }
            if let finish = task.actualFinish {
                LabeledContent("Actual finish", value: Format.dateTime(finish))
            }
        }
    }

    var schedulingSection: some View {
        Section("Scheduling") {
            Picker("Constraint", selection: Binding(get: { task.constraint.kind }, set: { kind in
                project.updateTask(task.uid) { item in
                    item.constraint = Constraint(kind, date: kind.needsDate ? (item.constraint.date ?? item.start) : nil)
                }
            })) {
                ForEach(ConstraintKind.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            if task.constraint.kind.needsDate, let date = task.constraint.date {
                WallTimePicker(title: "Constraint date", time: date) { newDate in
                    project.updateTask(task.uid) { $0.constraint.date = newDate }
                }
            }
            Toggle("Deadline", isOn: Binding(get: { task.deadline != nil }, set: { isOn in
                project.updateTask(task.uid) { item in item.deadline = isOn ? item.finish : nil }
            }))
            if let deadline = task.deadline {
                WallTimePicker(title: "Deadline date", time: deadline) { newDate in
                    project.updateTask(task.uid) { $0.deadline = newDate }
                }
            }
            Picker("Calendar", selection: Binding(get: { task.calendarUID ?? -1 }, set: { uid in
                project.updateTask(task.uid) { $0.calendarUID = uid < 0 ? nil : uid }
            })) {
                Text("Project calendar").tag(-1)
                ForEach(project.calendars.filter { $0.isBaseCalendar }) { calendar in
                    Text(calendar.name).tag(calendar.uid)
                }
            }
            if !project.assignments(ofTask: task.uid).isEmpty {
                Toggle("Ignore resource calendars", isOn: Binding(get: { task.ignoresResourceCalendars }, set: { isOn in
                    project.updateTask(task.uid) { $0.ignoresResourceCalendars = isOn }
                }))
            }
            if task.levelingDelay.minutes > 0 {
                LabeledContent("Levelling delay", value: task.levelingDelay.formatted(project.unitSizes))
            }
            LabeledContent("Total slack", value: Format.days(task.totalSlack, project))
            LabeledContent("Free slack", value: Format.days(task.freeSlack, project))
            if task.isCritical {
                Label("On the critical path", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        }
    }

    var summarySection: some View {
        Section("Summary") {
            LabeledContent("% Complete", value: "\(task.percentComplete)%")
            LabeledContent("Total slack", value: Format.days(task.totalSlack, project))
            LabeledContent("Cost", value: Format.money(task.cost, project))
            LabeledContent("Actual cost", value: Format.money(task.actualCost, project))
        }
    }

    var costSection: some View {
        Section("Cost") {
            CommitField(title: "Fixed cost", value: Format.money(task.fixedCost, project)) { text in
                guard let amount = Format.number(text), amount >= 0 else { return false }
                project.updateTask(task.uid) { $0.fixedCost = amount }
                return true
            }
            Picker("Fixed cost accrues", selection: Binding(get: { task.fixedCostAccrual }, set: { accrual in
                project.updateTask(task.uid) { $0.fixedCostAccrual = accrual }
            })) {
                ForEach(CostAccrual.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            LabeledContent("Cost", value: Format.money(task.cost, project))
            LabeledContent("Actual cost", value: Format.money(task.actualCost, project))
            LabeledContent("Remaining cost", value: Format.money(max(0, task.cost - task.actualCost), project))
        }
    }

    var predecessorSection: some View {
        Section("Predecessors") {
            ForEach(task.predecessors, id: \.predecessorUID) { link in
                PredecessorRow(project: $project, task: task, link: link)
            }
            Menu("Add Predecessor") {
                ForEach(predecessorCandidates, id: \.uid) { candidate in
                    Button("\(rowNumber(candidate.uid))  \(candidate.name)") {
                        project.addLink(from: candidate.uid, to: task.uid)
                    }
                }
            }
            .disabled(predecessorCandidates.isEmpty)
        }
    }

    var resourceSection: some View {
        Section("Resources") {
            ForEach(project.assignments(ofTask: task.uid)) { assignment in
                AssignmentRow(project: $project, assignment: assignment)
            }
            let assigned = Set(project.assignments(ofTask: task.uid).map(\.resourceUID))
            let available = project.resources.filter { !assigned.contains($0.uid) }
            Menu("Assign Resource") {
                ForEach(available) { resource in
                    Button(resource.name) { project.assign(resource: resource.uid, to: task.uid) }
                }
            }
            .disabled(available.isEmpty)
            if project.resources.isEmpty {
                Text("Add people and other resources under More > Resources.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    var baselineSection: some View {
        if let baseline = task.baselines[0] {
            Section("Baseline") {
                if let start = baseline.start { LabeledContent("Start", value: Format.dateTime(start)) }
                if let finish = baseline.finish {
                    LabeledContent("Finish", value: Format.dateTime(finish))
                    let time = WorkingTime(calendarUID: project.calendarUID, calendars: project.calendars)
                    let variance = time.workingMinutes(from: finish, to: task.finish)
                    LabeledContent("Finish variance", value: Format.days(variance, project))
                }
                if let cost = baseline.cost {
                    LabeledContent("Cost", value: Format.money(cost, project))
                    LabeledContent("Cost variance", value: Format.money(task.cost - cost, project))
                }
            }
        }
    }

    var notesSection: some View {
        Section("Notes") {
            NotesEditor(text: task.notes) { notes in
                project.updateTask(task.uid) { $0.notes = notes }
            }
        }
    }

    // MARK: Helpers

    private var predecessorCandidates: [PlanTask] {
        let linked = Set(task.predecessors.map(\.predecessorUID))
        return project.tasks.filter { other in
            other.uid != task.uid && !linked.contains(other.uid)
                && !project.isAncestor(other.uid, of: task.uid) && !project.isAncestor(task.uid, of: other.uid)
        }
    }

    private func rowNumber(_ uid: Int) -> Int {
        (project.taskIndex(uid: uid) ?? -1) + 1
    }
}

struct PredecessorRow: View {
    @Binding var project: Project
    let task: PlanTask
    let link: Dependency

    var body: some View {
        let predecessor = project.task(uid: link.predecessorUID)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\((project.taskIndex(uid: link.predecessorUID) ?? -1) + 1)  \(predecessor?.name ?? "Missing task")")
                    .lineLimit(1)
                Spacer()
                Button(role: .destructive) {
                    project.removeLink(from: link.predecessorUID, to: task.uid)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
            }
            HStack {
                Picker("Type", selection: Binding(get: { link.type }, set: { type in
                    project.updateLink(from: link.predecessorUID, to: task.uid, type: type, lag: link.lag)
                })) {
                    ForEach(LinkType.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                CommitField(title: "Lag", value: link.lag.compact(project.unitSizes), showsLabel: false) { text in
                    guard let lag = PlanDuration.parse(text, sizes: project.unitSizes) else { return false }
                    project.updateLink(from: link.predecessorUID, to: task.uid, type: link.type, lag: lag)
                    return true
                }
                .frame(width: 80)
            }
            if link.percentLag != nil {
                Text("A percentage lag from Project is kept but not used for scheduling.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct AssignmentRow: View {
    @Binding var project: Project
    let assignment: Assignment

    var body: some View {
        let resource = project.resource(uid: assignment.resourceUID)
        HStack {
            Text(resource?.name ?? "Missing resource")
            Spacer()
            switch resource?.type ?? .work {
            case .cost:
                CommitField(title: "Amount", value: Format.money(assignment.costAmount, project), showsLabel: false) { text in
                    guard let amount = Format.number(text), amount >= 0 else { return false }
                    project.setCostAmount(assignment.uid, amount)
                    return true
                }
                .frame(width: 110)
            case .material:
                CommitField(title: "Quantity", value: PlanDurationText.number(assignment.units), showsLabel: false) { text in
                    guard let quantity = Format.number(text), quantity >= 0 else { return false }
                    project.setUnits(assignment.uid, quantity)
                    return true
                }
                .frame(width: 80)
                Text(resource?.materialLabel ?? "").foregroundStyle(.secondary)
            case .work:
                // The percentage and a bare stepper. A labelled Stepper in a Mac form
                // takes a whole form row's width, which made the inspector too wide.
                HStack(spacing: 6) {
                    Text(Format.percent(assignment.units))
                        .monospacedDigit()
                    Stepper("Units",
                            value: Binding(get: { Int((assignment.units * 100).rounded()) },
                                           set: { project.setUnits(assignment.uid, Double($0) / 100) }),
                            in: 0...1000, step: 25)
                        .labelsHidden()
                }
                .fixedSize()
            }
            Button(role: .destructive) {
                project.unassign(assignment.uid)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
        }
    }
}

/// Notes, handed over when editing ends.
struct NotesEditor: View {
    let text: String
    let commit: (String) -> Void

    @State private var draft = ""
    @FocusState private var focused: Bool

    init(text: String, commit: @escaping (String) -> Void) {
        self.text = text
        self.commit = commit
    }

    var body: some View {
        TextEditor(text: $draft)
            .frame(minHeight: 80)
            .focused($focused)
            .onAppear { draft = text }
            .onChange(of: focused) { _, isFocused in
                if !isFocused && draft != text { commit(draft) }
            }
            .onDisappear {
                if draft != text { commit(draft) }
            }
    }
}
