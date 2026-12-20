// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// What the Gantt chart shows, without any UI framework (SPEC 9).
///
/// The horizontal axis is in days (fractional) since `origin`, a Monday at
/// 00:00 a week or more before the plan starts. The app multiplies by its zoom
/// (points per day). The vertical axis is the row index of the visible rows.
public struct GanttChart: Sendable {
    public enum BarKind: Sendable, Hashable {
        case task, summary, milestone
    }

    public struct Bar: Identifiable, Sendable, Hashable {
        /// The task's UID.
        public var id: Int
        public var row: Int
        public var outlineLevel: Int
        public var name: String
        public var kind: BarKind
        public var start: Double
        public var end: Double
        /// Where the progress fill ends.
        public var progressEnd: Double
        public var baselineStart: Double?
        public var baselineEnd: Double?
        public var deadline: Double?
        public var isCritical: Bool
        public var isManual: Bool
        public var isLate: Bool
        public var hasChildren: Bool
        public var isCollapsed: Bool
    }

    public struct Connector: Sendable, Hashable {
        public var fromRow: Int
        public var toRow: Int
        /// Where the line leaves the predecessor (its start for SS and SF, otherwise its finish).
        public var fromX: Double
        /// Where it arrives at the successor (its finish for FF and SF, otherwise its start).
        public var toX: Double
        public var type: LinkType
        public var isCritical: Bool
    }

    public let origin: WallTime
    public let bars: [Bar]
    public let connectors: [Connector]
    /// Whole days with no working time on the project calendar, joined where they touch.
    public let nonWorkingDays: [Range<Double>]
    /// The horizontal extent, in days from `origin`.
    public let span: Range<Double>
    private let rowOfUID: [Int: Int]

    public init(project: Project, collapsed: Set<Int> = [], baseline: Int? = 0) {
        let firstDate = min(project.startDate, project.tasks.map(\.start).min() ?? project.startDate)
        let lastDate = max(project.finishDate, project.tasks.map(\.finish).max() ?? project.finishDate)
        let back = firstDate.adding(days: -7)
        let mondayOffset = (back.weekday.rawValue + 5) % 7
        let origin = WallTime(day: back.dayIndex - mondayOffset)
        self.origin = origin
        func x(_ t: WallTime) -> Double { Double(t.minutes - origin.minutes) / 1440 }

        let visible = project.visibleTaskIndices(collapsed: collapsed)
        var bars: [Bar] = []
        var rowOfUID: [Int: Int] = [:]
        for (row, index) in visible.enumerated() {
            let task = project.tasks[index]
            let kind: BarKind = task.isSummary ? .summary : (task.isShownAsMilestone ? .milestone : .task)
            let start = x(task.start)
            let end = kind == .milestone ? x(task.finish) : max(start, x(task.finish))
            let barStart = kind == .milestone ? end : start
            let saved = baseline.flatMap { task.baselines[$0] }
            bars.append(Bar(
                id: task.uid, row: row, outlineLevel: task.outlineLevel, name: task.name, kind: kind,
                start: barStart, end: end,
                progressEnd: barStart + (end - barStart) * Double(task.percentComplete) / 100,
                baselineStart: saved?.start.map(x), baselineEnd: saved?.finish.map(x),
                deadline: task.deadline.map(x),
                isCritical: task.isCritical,
                isManual: task.isManual,
                isLate: task.deadline.map { task.finish > $0 } ?? false,
                hasChildren: task.isSummary,
                isCollapsed: task.isSummary && collapsed.contains(task.uid)))
            rowOfUID[task.uid] = row
        }
        self.bars = bars
        self.rowOfUID = rowOfUID

        // A link into or out of a hidden task attaches to the summary that hides it.
        let parents = project.parentIndices()
        func visibleRow(_ index: Int) -> Int? {
            var current: Int? = index
            while let i = current {
                if let row = rowOfUID[project.tasks[i].uid] { return row }
                current = parents[i]
            }
            return nil
        }
        var indexOfUID: [Int: Int] = [:]
        for (index, task) in project.tasks.enumerated() { indexOfUID[task.uid] = index }
        var connectors: [Connector] = []
        var seen = Set<[Int]>()
        for (succIndex, task) in project.tasks.enumerated() {
            for link in task.predecessors {
                guard let predIndex = indexOfUID[link.predecessorUID],
                      let fromRow = visibleRow(predIndex), let toRow = visibleRow(succIndex), fromRow != toRow,
                      seen.insert([fromRow, toRow, link.type.rawValue]).inserted
                else { continue }
                let from = bars[fromRow]
                let to = bars[toRow]
                connectors.append(Connector(
                    fromRow: fromRow, toRow: toRow,
                    fromX: link.type.fromStart ? from.start : from.end,
                    toX: link.type.toFinish ? to.end : to.start,
                    type: link.type,
                    isCritical: from.isCritical && to.isCritical))
            }
        }
        self.connectors = connectors

        let endDay = lastDate.adding(days: 14).dayIndex
        let totalDays = max(14, endDay - origin.dayIndex + 1)
        self.span = 0..<Double(totalDays)
        let time = WorkingTime(calendarUID: project.calendarUID, calendars: project.calendars)
        var ranges: [Range<Double>] = []
        for offset in 0..<totalDays where !time.isWorkingDay(origin.dayIndex + offset) {
            let low = Double(offset)
            if let last = ranges.last, last.upperBound == low {
                ranges[ranges.count - 1] = last.lowerBound..<(low + 1)
            } else {
                ranges.append(low..<(low + 1))
            }
        }
        self.nonWorkingDays = ranges
    }

    /// Days from the origin for a time.
    public func x(_ time: WallTime) -> Double { Double(time.minutes - origin.minutes) / 1440 }

    /// The time at a position, to the minute.
    public func time(atX x: Double) -> WallTime { origin.adding(minutes: Int((x * 1440).rounded())) }

    public func row(ofTask uid: Int) -> Int? { rowOfUID[uid] }

    /// The row at a vertical position.
    public func row(atY y: Double, rowHeight: Double) -> Int? {
        guard rowHeight > 0, y >= 0 else { return nil }
        let row = Int(y / rowHeight)
        return row < bars.count ? row : nil
    }

    /// The task whose bar is at a point (x in days, y in the same unit as
    /// `rowHeight`). Milestones are hit within half a day either side.
    public func task(atX x: Double, y: Double, rowHeight: Double) -> Int? {
        guard let row = self.row(atY: y, rowHeight: rowHeight) else { return nil }
        let bar = bars[row]
        let slack = bar.kind == .milestone ? 0.5 : 0
        return x >= bar.start - slack && x <= bar.end + slack ? bar.id : nil
    }
}
