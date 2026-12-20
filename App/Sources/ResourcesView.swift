// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanEngine

/// People, materials and costs that can be assigned to tasks.
struct ResourcesView: View {
    @Binding var project: Project
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var newType: ResourceType = .work
    private let expandedResource: Int?

    init(project: Binding<Project>, expandedResource: Int? = nil) {
        _project = project
        self.expandedResource = expandedResource
    }

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Add a resource") {
                    TextField("Name", text: $newName)
                    Picker("Type", selection: $newType) {
                        ForEach(ResourceType.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    Button("Add Resource") {
                        project.addResource(name: trimmedName, type: newType)
                        newName = ""
                    }
                    .disabled(trimmedName.isEmpty)
                }
                Section("Resources") {
                    if project.resources.isEmpty {
                        Text("No resources yet.").foregroundStyle(.secondary)
                    }
                    ForEach(project.resources) { resource in
                        ResourceRow(project: $project, resource: resource,
                                    initiallyExpanded: resource.uid == expandedResource)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Resources")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 480)
        #endif
    }
}

struct ResourceRow: View {
    @Binding var project: Project
    let resource: Resource
    @State private var expanded: Bool

    init(project: Binding<Project>, resource: Resource, initiallyExpanded: Bool = false) {
        _project = project
        self.resource = resource
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            CommitField(title: "Name", value: resource.name) { text in
                update { $0.name = text }
                return true
            }
            CommitField(title: "Email", value: resource.email) { text in
                update { $0.email = text }
                return true
            }
            CommitField(title: "Group", value: resource.group) { text in
                update { $0.group = text }
                return true
            }
            if resource.type == .material {
                CommitField(title: "Material label (e.g. box)", value: resource.materialLabel) { text in
                    update { $0.materialLabel = text }
                    return true
                }
            }
            if resource.type == .work {
                Stepper(value: Binding(get: { Int((resource.maxUnits * 100).rounded()) },
                                       set: { value in update { $0.maxUnits = Double(value) / 100 } }),
                        in: 0...1000, step: 25) {
                    LabeledContent("Max units", value: Format.percent(resource.maxUnits))
                }
            }
            if resource.type != .cost {
                rateField(resource.type == .work ? "Standard rate per hour" : "Cost per unit", resource.standardRate) { value in
                    update { $0.standardRate = value }
                }
                if resource.type == .work {
                    rateField("Overtime rate per hour", resource.overtimeRate) { value in
                        update { $0.overtimeRate = value }
                    }
                }
                rateField("Cost per use", resource.costPerUse) { value in
                    update { $0.costPerUse = value }
                }
            }
            LabeledContent("Assigned to", value: "\(project.assignments(ofResource: resource.uid).count) task(s)")
            if resource.type == .work {
                LabeledContent("Work", value: PlanDuration(minutes: resource.work, unit: .hours).formatted(project.unitSizes))
                LabeledContent("Peak", value: Format.percent(resource.peakUnits))
                if resource.isOverallocated {
                    Label("Over-allocated: booked above \(Format.percent(resource.maxUnits)) on some days. Try More > Level Resources.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            LabeledContent("Cost", value: Format.money(resource.cost, project))
            if resource.type == .work {
                DaysOffEditor(project: $project, resource: resource)
            }
            Button("Remove Resource", role: .destructive) {
                project.removeResource(resource.uid)
            }
        } label: {
            HStack {
                Text(resource.name)
                if resource.isOverallocated {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                Spacer()
                Text(resource.type.name).foregroundStyle(.secondary)
            }
        }
    }

    private func rateField(_ title: String, _ value: Double, set: @escaping (Double) -> Void) -> some View {
        LabeledContent(title) {
            CommitField(title: title, value: Format.money(value, project), showsLabel: false) { text in
                guard let amount = Format.number(text), amount >= 0 else { return false }
                set(amount)
                return true
            }
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 140)
        }
    }

    private func update(_ change: (inout Resource) -> Void) {
        var edited = resource
        change(&edited)
        project.updateResource(edited)
    }
}

/// A person's leave and other days off, on their own calendar (SPEC 7).
struct DaysOffEditor: View {
    @Binding var project: Project
    let resource: Resource

    @State private var from = Date()
    @State private var to = Date()
    @State private var reason = ""

    init(project: Binding<Project>, resource: Resource) {
        _project = project
        self.resource = resource
    }

    var body: some View {
        let exceptions = project.resourceExceptions(resource.uid)
        Text("Days off").font(.subheadline.weight(.semibold))
        ForEach(Array(exceptions.enumerated()), id: \.offset) { index, exception in
            HStack {
                VStack(alignment: .leading) {
                    Text(exception.name.isEmpty ? "Day off" : exception.name)
                    Text(range(exception)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(role: .destructive) {
                    project.removeResourceException(resource.uid, at: index)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
            }
        }
        TextField("Reason (for example Annual leave)", text: $reason)
        DatePicker("From", selection: $from, displayedComponents: .date)
            .environment(\.timeZone, .utc)
        DatePicker("To", selection: $to, in: from..., displayedComponents: .date)
            .environment(\.timeZone, .utc)
        Button("Add Days Off") {
            let first = WallTime(utcDate: from).dayIndex
            let last = max(first, WallTime(utcDate: to).dayIndex)
            project.addResourceException(resource.uid, CalendarException(name: reason, firstDay: first, lastDay: last))
            reason = ""
        }
        .onAppear {
            from = project.startDate.startOfDay.utcDate
            to = from
        }
    }

    private func range(_ exception: CalendarException) -> String {
        let first = Format.date(WallTime(day: exception.firstDay))
        if exception.firstDay == exception.lastDay { return first }
        return "\(first) to \(Format.date(WallTime(day: exception.lastDay)))"
    }
}
