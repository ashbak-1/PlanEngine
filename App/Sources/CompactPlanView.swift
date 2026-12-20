// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import PlanEngine

/// iPhone: a task list; tapping a task opens its details. The Gantt chart is
/// its own screen (SPEC 10).
struct CompactPlanView: View {
    @Binding var project: Project

    @State private var path: [Int] = []
    @State private var showingChart = false
    @State private var sheet: PlanSheet?
    @State private var csv: CSVFile?
    @State private var exportingCSV = false
    @State private var levelingReport: LevelingReport?

    init(project: Binding<Project>) {
        _project = project
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(project.tasks) { task in
                    NavigationLink(value: task.uid) {
                        CompactTaskRow(task: task, sizes: project.unitSizes)
                    }
                }
                .onDelete { offsets in
                    project.deleteTasks(Set(offsets.map { project.tasks[$0].uid }))
                }
            }
            .listStyle(.plain)
            .overlay {
                if project.tasks.isEmpty {
                    ContentUnavailableView("No Tasks", systemImage: "calendar.badge.plus",
                                           description: Text("Tap + to add the first task."))
                }
            }
            .navigationTitle(project.name)
            .navigationDestination(for: Int.self) { uid in
                TaskInspector(project: $project, uid: uid)
                    .navigationTitle(project.task(uid: uid)?.name ?? "Task")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        let uid = project.addTask()
                        path.append(uid)
                    } label: {
                        Label("Add Task", systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Gantt Chart") { showingChart = true }
                        Button("Set Baseline") { project.setBaseline(0) }
                        Button("Level Resources") { levelingReport = project.levelResources() }
                        Button("Clear Levelling") { project.clearLeveling() }
                        Button("Project Settings…") { sheet = .settings }
                        Button("Resources…") { sheet = .resources }
                        Button("Export Task List as CSV…") {
                            csv = CSVFile(project: project)
                            exportingCSV = true
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showingChart) {
            ChartScreen(project: project)
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .settings: ProjectSettingsView(project: $project)
            case .resources: ResourcesView(project: $project)
            }
        }
        .fileExporter(isPresented: $exportingCSV, document: csv, contentType: .commaSeparatedText,
                      defaultFilename: "\(project.name) tasks") { _ in }
        .alert("Levelling", isPresented: Binding(get: { levelingReport != nil }, set: { if !$0 { levelingReport = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(levelingReport?.summary ?? "")
        }
    }
}

struct CompactTaskRow: View {
    let task: PlanTask
    let sizes: UnitSizes

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Color.clear.frame(width: CGFloat(max(0, task.outlineLevel - 1)) * 12, height: 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if task.isShownAsMilestone { Image(systemName: "diamond.fill").font(.caption2) }
                    Text(task.name.isEmpty ? "Untitled" : task.name)
                        .fontWeight(task.isSummary ? .semibold : .regular)
                        .foregroundStyle(task.isCritical && !task.isSummary ? Color.red : Color.primary)
                }
                Text("\(Format.date(task.start)) to \(Format.date(task.finish)) · \(task.duration.formatted(sizes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(task.percentComplete)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// The Gantt chart on its own, read-only, with a narrow name column.
struct ChartScreen: View {
    let project: Project

    @Environment(\.dismiss) private var dismiss
    @State private var collapsed: Set<Int> = []
    @State private var selection: Set<Int> = []
    @State private var zoom: Zoom = .weeks

    init(project: Project) {
        self.project = project
    }

    var body: some View {
        NavigationStack {
            PlanGrid(project: project, collapsed: $collapsed, selection: $selection, zoom: zoom, compact: true)
                .navigationTitle("Gantt Chart")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("Zoom", selection: $zoom) {
                            ForEach(Zoom.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}
#endif
