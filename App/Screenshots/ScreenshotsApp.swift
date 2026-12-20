// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanEngine
#if os(macOS)
import AppKit
import QuartzCore
#endif

/// A second app target used only to take screenshots in CI: it opens the
/// sample plan on the screen named by the `-screen` launch argument.
///
/// Launch arguments:
/// - `-screen <name>`: list, chart, task, settings, resources, editor (the default),
///   inspector (the task inspector at its usual column width, outlined), inspector-parts
///   (each inspector section on its own at that width) or roundtrip
///   (the sample written as Microsoft Project XML, read back and opened the way the
///   document app opens a file).
/// - `-exportXML <path>`: also write the sample plan to `path` as Microsoft Project XML.
/// - `-shotPath <path>` (Mac only): save the window as a PNG at `path`, then quit.
/// - `-shotDelay <seconds>` (Mac only): how long to wait before saving; 5 by default.
@main
struct ScreenshotsApp: App {
    init() {
        if let path = UserDefaults.standard.string(forKey: "exportXML") {
            try? MSPDIWriter.data(DemoPlan.make().project).write(to: URL(fileURLWithPath: path))
        }
    }

    var body: some Scene {
        WindowGroup {
            DemoHost(screen: UserDefaults.standard.string(forKey: "screen") ?? "editor")
        }
        #if os(macOS)
        .defaultSize(width: 1440, height: 900)
        #endif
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
        #if os(macOS)
        content.onAppear { MacCapture.scheduleIfRequested() }
        #else
        content
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch screen {
        case "list", "chart":
            phoneScreen
        case "task":
            NavigationStack {
                TaskInspector(project: $project, uid: focusTask)
                    .navigationTitle(project.task(uid: focusTask)?.name ?? "Task")
                    .inlineTitle()
            }
        case "settings":
            ProjectSettingsView(project: $project)
        case "resources":
            ResourcesView(project: $project, expandedResource: focusResource)
        case "roundtrip":
            RoundTripHost(project: project)
        case "inspector-parts":
            InspectorParts(project: $project, uid: focusTask)
        case "inspector":
            // The task inspector at its usual column width, outlined, to show
            // whether anything in it is wider than the column.
            TaskInspector(project: $project, uid: focusTask)
                .frame(width: 330)
                .border(Color.red)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            editor
        }
    }

    @ViewBuilder
    private var phoneScreen: some View {
        #if os(iOS)
        if screen == "list" {
            CompactPlanView(project: $project)
        } else {
            ChartScreen(project: project)
        }
        #else
        Text("The \(screen) screen is for iPhone only.")
        #endif
    }

    @ViewBuilder
    private var editor: some View {
        #if os(macOS)
        // As in the Mac app, where the document window holds the editor directly.
        PlanEditorView(project: $project, initialSelection: [focusTask])
        #else
        NavigationStack {
            PlanEditorView(project: $project, initialSelection: [focusTask])
        }
        #endif
    }
}

/// Each section of the task inspector in a form of its own at the inspector's
/// usual width, outlined, to show which section is wider than the column.
struct InspectorParts: View {
    @Binding var project: Project
    let uid: Int

    var body: some View {
        if let task = project.task(uid: uid) {
            let form = TaskForm(project: $project, task: task)
            VStack(spacing: 4) {
                part("Task") { form.taskSection }
                part("Progress") { form.progressSection }
                part("Scheduling") { form.schedulingSection }
                part("Cost") { form.costSection }
                part("Predecessors") { form.predecessorSection }
                part("Resources") { form.resourceSection }
                part("Baseline") { form.baselineSection }
                part("Notes") { form.notesSection }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func part<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0) {
            Text(name).font(.caption).frame(width: 110, alignment: .leading).padding(.leading, 8)
            Spacer(minLength: 0)
            Form { content() }
                .formStyle(.grouped)
                .frame(width: 330, height: 74)
                .border(Color.red)
            Spacer(minLength: 0)
            Color.clear.frame(width: 118)
        }
    }
}

/// Writes the sample plan as Microsoft Project XML, reads it back and shows it
/// the way the document app shows an opened file, warnings included.
struct RoundTripHost: View {
    @State private var document: PlanDocument

    init(project: Project) {
        var document = PlanDocument()
        do {
            let result = try MSPDIReader.read(MSPDIWriter.data(project))
            var read = result.project
            read.reschedule()
            document.project = read
            document.openingWarnings = result.warnings + read.scheduleWarnings
        } catch {
            document.project = project
            document.openingWarnings = [PlanWarning("Round trip failed: \(error.localizedDescription)")]
        }
        _document = State(initialValue: document)
    }

    var body: some View {
        ContentView(document: $document)
    }
}

private extension View {
    @ViewBuilder
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

#if os(macOS)
/// Saves the app's own window as a PNG when launched with `-shotPath`, then quits.
/// Drawing its own window needs no screen-recording permission on the CI runner.
@MainActor
enum MacCapture {
    private static var scheduled = false

    static func scheduleIfRequested() {
        let defaults = UserDefaults.standard
        guard !scheduled, let path = defaults.string(forKey: "shotPath") else { return }
        scheduled = true
        let delay = defaults.double(forKey: "shotDelay") > 0 ? defaults.double(forKey: "shotDelay") : 5
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            capture(to: URL(fileURLWithPath: path))
            NSApp.terminate(nil)
        }
    }

    private static func capture(to url: URL) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        guard let window = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let content = window.contentView else { return }
        // The frame view holds the title bar and toolbar as well as the content.
        let view = content.superview ?? content
        let rect = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
        view.cacheDisplay(in: rect, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        // A second picture drawn from the layer tree, in case the first one misses
        // layer-only content. Saved next to the first as <name>-layers.png.
        guard let layer = view.layer else { return }
        let scale = window.backingScaleFactor
        let width = Int(rect.width * scale), height = Int(rect.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        guard let image = context.makeImage() else { return }
        let layersURL = url.deletingPathExtension().appendingPathExtension("layers.png")
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: layersURL)
    }
}
#endif
