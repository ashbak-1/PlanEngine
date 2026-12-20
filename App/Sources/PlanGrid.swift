// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanEngine

/// Column widths of the task table.
enum Columns {
    static let id: CGFloat = 34
    static let name: CGFloat = 230
    static let duration: CGFloat = 72
    static let date: CGFloat = 96
    static let percent: CGFloat = 46
    static let padding: CGFloat = 12
    static let full: CGFloat = id + 6 + name + duration + date * 2 + percent + padding
    static let compactName: CGFloat = 170
}

/// The task table and the Gantt chart, sharing one vertical scroll so rows line
/// up; the chart also scrolls sideways under its timescale.
struct PlanGrid: View {
    let project: Project
    @Binding var collapsed: Set<Int>
    @Binding var selection: Set<Int>
    let zoom: Zoom
    var compact = false

    @State private var scrollX: CGFloat = 0

    init(project: Project, collapsed: Binding<Set<Int>>, selection: Binding<Set<Int>>, zoom: Zoom, compact: Bool = false) {
        self.project = project
        _collapsed = collapsed
        _selection = selection
        self.zoom = zoom
        self.compact = compact
    }

    static let rowHeight: CGFloat = 28
    static let headerHeight: CGFloat = 44

    var body: some View {
        let chart = GanttChart(project: project, collapsed: collapsed, baseline: 0)
        let pointsPerDay = zoom.pointsPerDay
        let tableWidth = compact ? Columns.compactName + Columns.padding : Columns.full
        let rowNumbers = Dictionary(project.tasks.enumerated().map { ($0.element.uid, $0.offset + 1) },
                                    uniquingKeysWith: { first, _ in first })
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                TaskTableHeader(compact: compact)
                    .frame(width: tableWidth, height: Self.headerHeight)
                Divider()
                TimescaleHeader(chart: chart, pointsPerDay: pointsPerDay, offset: scrollX, zoom: zoom)
                    .frame(maxWidth: .infinity, minHeight: Self.headerHeight, maxHeight: Self.headerHeight)
                    .clipped()
            }
            .frame(height: Self.headerHeight)
            Divider()
            if chart.bars.isEmpty {
                ContentUnavailableView("No Tasks", systemImage: "calendar.badge.plus",
                                       description: Text("Add a task to start the plan."))
            } else {
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(chart.bars) { bar in
                                if let task = project.task(uid: bar.id) {
                                    row(bar: bar, task: task, number: rowNumbers[bar.id] ?? 0)
                                }
                            }
                        }
                        .frame(width: tableWidth)
                        Divider()
                        ScrollView(.horizontal) {
                            GanttCanvas(chart: chart, pointsPerDay: pointsPerDay, rowHeight: Self.rowHeight,
                                        selection: selection, today: chart.x(WallTime.now))
                                .frame(width: CGFloat(chart.span.upperBound) * pointsPerDay,
                                       height: CGFloat(chart.bars.count) * Self.rowHeight)
                                .contentShape(Rectangle())
                                .onTapGesture(coordinateSpace: .local) { location in
                                    let hit = chart.task(atX: Double(location.x / pointsPerDay), y: Double(location.y),
                                                         rowHeight: Double(Self.rowHeight))
                                    if let hit { selection = [hit] } else { selection = [] }
                                }
                                .background(GeometryReader { geometry in
                                    Color.clear.preference(key: ChartScrollOffset.self,
                                                           value: -geometry.frame(in: .named("chart")).minX)
                                })
                        }
                        .coordinateSpace(.named("chart"))
                        .onPreferenceChange(ChartScrollOffset.self) { scrollX = $0 }
                    }
                }
            }
        }
    }

    private func row(bar: GanttChart.Bar, task: PlanTask, number: Int) -> some View {
        TaskRow(task: task, number: number, sizes: project.unitSizes, isCollapsed: bar.isCollapsed,
                isSelected: selection.contains(task.uid), compact: compact) {
            if collapsed.contains(task.uid) { collapsed.remove(task.uid) } else { collapsed.insert(task.uid) }
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .modifier(KeyboardSelection(toggle: { toggle(task.uid) }, extend: { extend(to: task.uid) }))
        .onTapGesture { selection = [task.uid] }
        .contextMenu {
            Button(selection.contains(task.uid) ? "Remove from Selection" : "Add to Selection") {
                toggle(task.uid)
            }
        }
    }

    private func toggle(_ uid: Int) {
        if selection.contains(uid) { selection.remove(uid) } else { selection.insert(uid) }
    }

    /// Shift-click: everything from the first selected row to this one.
    private func extend(to uid: Int) {
        let uids = project.tasks.map(\.uid)
        guard let target = uids.firstIndex(of: uid),
              let anchor = uids.firstIndex(where: { selection.contains($0) }) else {
            selection = [uid]
            return
        }
        selection = Set(uids[min(anchor, target)...max(anchor, target)])
    }
}

/// Command-click adds or removes a row; Shift-click selects a range. Mac only:
/// iOS has no modifier-key taps, so iPad and iPhone use the context menu.
private struct KeyboardSelection: ViewModifier {
    let toggle: () -> Void
    let extend: () -> Void

    func body(content: Content) -> some View {
        #if os(macOS)
        content.highPriorityGesture(
            TapGesture().modifiers(.command).onEnded { toggle() }
                .exclusively(before: TapGesture().modifiers(.shift).onEnded { extend() })
        )
        #else
        content
        #endif
    }
}

private struct ChartScrollOffset: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct TaskTableHeader: View {
    let compact: Bool

    var body: some View {
        HStack(spacing: 0) {
            if !compact {
                Text("ID").frame(width: Columns.id, alignment: .trailing).padding(.trailing, 6)
            }
            Text("Task").frame(width: compact ? Columns.compactName : Columns.name, alignment: .leading)
            if !compact {
                Text("Duration").frame(width: Columns.duration, alignment: .leading)
                Text("Start").frame(width: Columns.date, alignment: .leading)
                Text("Finish").frame(width: Columns.date, alignment: .leading)
                Text("Done").frame(width: Columns.percent, alignment: .trailing)
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, Columns.padding / 2)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 6)
    }
}

struct TaskRow: View {
    let task: PlanTask
    let number: Int
    let sizes: UnitSizes
    let isCollapsed: Bool
    let isSelected: Bool
    let compact: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if !compact {
                Text("\(number)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: Columns.id, alignment: .trailing)
                    .padding(.trailing, 6)
            }
            nameCell
                .frame(width: compact ? Columns.compactName : Columns.name, alignment: .leading)
            if !compact {
                Text(task.duration.formatted(sizes)).frame(width: Columns.duration, alignment: .leading)
                Text(Format.date(task.start)).frame(width: Columns.date, alignment: .leading)
                Text(Format.date(task.finish)).frame(width: Columns.date, alignment: .leading)
                Text("\(task.percentComplete)%").frame(width: Columns.percent, alignment: .trailing)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, Columns.padding / 2)
        .frame(maxHeight: .infinity)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
    }

    private var nameCell: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(max(0, task.outlineLevel - 1)) * 14)
            if task.isSummary {
                Button(action: onToggle) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption2.weight(.bold))
                        .frame(width: 14)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 14)
            }
            if task.isShownAsMilestone {
                Image(systemName: "diamond.fill").font(.caption2).foregroundStyle(.secondary)
            }
            Text(task.name.isEmpty ? "Untitled" : task.name)
                .fontWeight(task.isSummary ? .semibold : .regular)
                .foregroundStyle(task.isCritical && !task.isSummary ? Color.red : Color.primary)
        }
    }
}
