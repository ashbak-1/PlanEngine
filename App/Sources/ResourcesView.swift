// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanKit.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanKit

/// People, materials and costs that can be assigned to tasks.
struct ResourcesView: View {
    @Binding var project: Project
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var newType: ResourceType = .work

    init(project: Binding<Project>) {
        _project = project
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
                        ResourceRow(project: $project, resource: resource)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(project.isReadOnly)
            .navigationTitle("Resources")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 440, minHeight: 480)
    }
}

struct ResourceRow: View {
    @Binding var project: Project
    let resource: Resource

    var body: some View {
        DisclosureGroup {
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
            if resource.type == .work {
                Stepper(value: Binding(get: { Int((resource.maxUnits * 100).rounded()) },
                                       set: { value in update { $0.maxUnits = Double(value) / 100 } }),
                        in: 0...1000, step: 25) {
                    LabeledContent("Max units", value: Format.percent(resource.maxUnits))
                }
            }
            LabeledContent("Assigned to", value: "\(project.assignments(ofResource: resource.uid).count) task(s)")
            Button("Remove Resource", role: .destructive) {
                project.removeResource(resource.uid)
            }
        } label: {
            HStack {
                Text(resource.name)
                Spacer()
                Text(resource.type.name).foregroundStyle(.secondary)
            }
        }
    }

    private func update(_ change: (inout Resource) -> Void) {
        var edited = resource
        change(&edited)
        project.updateResource(edited)
    }
}
