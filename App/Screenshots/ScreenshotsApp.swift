// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanKit.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanKit

/// A second app target used only to take screenshots in CI: it opens the
/// sample plan on the screen named by the `-screen` launch argument.
@main
struct ScreenshotsApp: App {
    var body: some Scene {
        WindowGroup {
            DemoHost(screen: UserDefaults.standard.string(forKey: "screen") ?? "editor")
        }
    }
}

struct DemoHost: View {
    let screen: String
    private let focusTask: Int
    private let focusResource: Int
    @State private var project: Project

    init(screen: String) {
        self.screen = screen
        let demo = DemoPlan.make()
        focusTask = demo.task
        focusResource = demo.resource
        _project = State(initialValue: demo.project)
    }

    var body: some View {
        switch screen {
        case "list":
            CompactPlanView(project: $project)
        case "chart":
            ChartScreen(project: project)
        case "task":
            NavigationStack {
                TaskInspector(project: $project, uid: focusTask)
                    .navigationTitle(project.task(uid: focusTask)?.name ?? "Task")
                    .navigationBarTitleDisplayMode(.inline)
            }
        case "settings":
            ProjectSettingsView(project: $project)
        case "resources":
            ResourcesView(project: $project, expandedResource: focusResource)
        default:
            NavigationStack {
                PlanEditorView(project: $project, initialSelection: [focusTask])
            }
        }
    }
}
