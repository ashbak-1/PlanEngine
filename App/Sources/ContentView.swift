// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import UniformTypeIdentifiers
import PlanEngine

/// Picks the layout: table, chart and inspector on Mac and iPad; a list on iPhone (SPEC 10).
struct ContentView: View {
    @Binding var document: PlanDocument

    @State private var warnings: [PlanWarning] = []
    @State private var showingWarnings = false

    init(document: Binding<PlanDocument>) {
        _document = document
    }

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        layout
            .onAppear {
                if !document.openingWarnings.isEmpty {
                    warnings = document.openingWarnings
                    showingWarnings = true
                }
            }
            .alert("Opened with changes", isPresented: $showingWarnings) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(warnings.map { "• " + $0.message }.joined(separator: "\n"))
            }
    }

    @ViewBuilder
    private var layout: some View {
        #if os(iOS)
        if sizeClass == .compact {
            CompactPlanView(project: $document.project)
        } else {
            PlanEditorView(project: $document.project)
        }
        #else
        PlanEditorView(project: $document.project)
        #endif
    }
}

/// Mac and iPad: the task table and Gantt chart side by side, with an inspector.
struct PlanEditorView: View {
    @Binding var project: Project

    @State private var selection: Set<Int> = []
    @State private var collapsed: Set<Int> = []
    @State private var zoom: Zoom = .weeks
    @State private var showingInspector = true
    @State private var sheet: PlanSheet?
    @State private var csv: CSVFile?
    @State private var exportingCSV = false
    @State private var levelingReport: LevelingReport?

    init(project: Binding<Project>, initialSelection: Set<Int> = []) {
        _project = project
        _selection = State(initialValue: initialSelection)
    }

    /// The selected tasks in row order.
    private var orderedSelection: [Int] {
        project.tasks.map(\.uid).filter { selection.contains($0) }
    }

    var body: some View {
        PlanGrid(project: project, collapsed: $collapsed, selection: $selection, zoom: zoom)
        .navigationTitle(project.name)
        .inspector(isPresented: $showingInspector) {
            TaskInspector(project: $project, uid: orderedSelection.first)
                .inspectorColumnWidth(min: 280, ideal: 330, max: 440)
        }
        .toolbar { toolbarContent }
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

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button(action: addTask) { Label("Add Task", systemImage: "plus") }
            Button(action: deleteSelection) { Label("Delete", systemImage: "trash") }
                .disabled(selection.isEmpty)
            Button(action: outdent) { Label("Outdent", systemImage: "decrease.indent") }
                .disabled(selection.isEmpty)
            Button(action: indent) { Label("Indent", systemImage: "increase.indent") }
                .disabled(selection.isEmpty)
            Button(action: linkSelection) { Label("Link Tasks", systemImage: "link") }
                .disabled(selection.count < 2)
                .help("Link the selected tasks finish-to-start, in row order. To select several, Command-click on a Mac, or touch and hold a row on iPad.")
            Picker("Zoom", selection: $zoom) {
                ForEach(Zoom.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Menu {
                Button("Set Baseline") { project.setBaseline(0) }
                Button("Clear Baseline") { project.clearBaseline(0) }
                Divider()
                Button("Level Resources") { levelingReport = project.levelResources() }
                Button("Clear Levelling") { project.clearLeveling() }
                Divider()
                Button("Project Settings…") { sheet = .settings }
                Button("Resources…") { sheet = .resources }
                Divider()
                Button("Export Task List as CSV…") {
                    csv = CSVFile(project: project)
                    exportingCSV = true
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            Button { showingInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
        }
    }

    private func addTask() {
        let uid = project.addTask(after: orderedSelection.last)
        selection = [uid]
    }

    private func deleteSelection() {
        project.deleteTasks(selection)
        selection = []
    }

    private func indent() {
        for uid in orderedSelection { project.indent(uid) }
    }

    private func outdent() {
        for uid in orderedSelection.reversed() { project.outdent(uid) }
    }

    private func linkSelection() {
        project.linkInSequence(orderedSelection)
    }
}
