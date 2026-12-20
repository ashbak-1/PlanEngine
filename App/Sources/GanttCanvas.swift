// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanEngine

/// Draws the engine's `GanttChart` (SPEC 9): non-working days, bars, progress,
/// baselines, deadlines, milestones and link arrows.
struct GanttCanvas: View {
    let chart: GanttChart
    let pointsPerDay: CGFloat
    let rowHeight: CGFloat
    let selection: Set<Int>
    let today: Double

    var body: some View {
        Canvas { context, size in
            drawBackground(&context, size: size)
            for connector in chart.connectors { drawConnector(connector, in: &context) }
            for bar in chart.bars { drawBar(bar, in: &context) }
        }
    }

    private func x(_ day: Double) -> CGFloat { CGFloat(day) * pointsPerDay }

    private func drawBackground(_ context: inout GraphicsContext, size: CGSize) {
        if pointsPerDay >= 2 {
            for range in chart.nonWorkingDays {
                let rect = CGRect(x: x(range.lowerBound), y: 0,
                                  width: CGFloat(range.upperBound - range.lowerBound) * pointsPerDay, height: size.height)
                context.fill(Path(rect), with: .color(.gray.opacity(0.10)))
            }
        }
        for bar in chart.bars where selection.contains(bar.id) {
            let rect = CGRect(x: 0, y: CGFloat(bar.row) * rowHeight, width: size.width, height: rowHeight)
            context.fill(Path(rect), with: .color(.accentColor.opacity(0.12)))
        }
        var line = Path()
        line.move(to: CGPoint(x: x(today), y: 0))
        line.addLine(to: CGPoint(x: x(today), y: size.height))
        context.stroke(line, with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    private func drawBar(_ bar: GanttChart.Bar, in context: inout GraphicsContext) {
        let top = CGFloat(bar.row) * rowHeight
        let middle = top + rowHeight / 2
        let tint: Color = bar.isCritical ? .red : (bar.isManual ? .teal : .blue)

        if let start = bar.baselineStart, let end = bar.baselineEnd {
            let rect = CGRect(x: x(start), y: top + rowHeight * 0.74, width: max(2, x(end) - x(start)), height: 3)
            context.fill(Path(rect), with: .color(.gray.opacity(0.75)))
        }

        switch bar.kind {
        case .task:
            let rect = CGRect(x: x(bar.start), y: top + rowHeight * 0.22,
                              width: max(2, x(bar.end) - x(bar.start)), height: rowHeight * 0.44)
            let shape = Path(roundedRect: rect, cornerRadius: 3)
            context.fill(shape, with: .color(tint.opacity(0.35)))
            if bar.progressEnd > bar.start {
                let done = CGRect(x: rect.minX, y: rect.midY - 2.5, width: max(0, x(bar.progressEnd) - x(bar.start)), height: 5)
                context.fill(Path(done), with: .color(tint.opacity(0.9)))
            }
            if bar.isManual {
                context.stroke(shape, with: .color(tint), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            } else {
                context.stroke(shape, with: .color(tint), lineWidth: 1)
            }
        case .summary:
            let rect = CGRect(x: x(bar.start), y: top + rowHeight * 0.30,
                              width: max(2, x(bar.end) - x(bar.start)), height: rowHeight * 0.18)
            let ink = Color.primary.opacity(0.8)
            context.fill(Path(rect), with: .color(ink))
            for edge in [rect.minX, rect.maxX] {
                var cap = Path()
                cap.move(to: CGPoint(x: edge - 4, y: rect.minY))
                cap.addLine(to: CGPoint(x: edge + 4, y: rect.minY))
                cap.addLine(to: CGPoint(x: edge, y: rect.maxY + 5))
                cap.closeSubpath()
                context.fill(cap, with: .color(ink))
            }
        case .milestone:
            let centre = x(bar.end)
            let radius = rowHeight * 0.26
            var diamond = Path()
            diamond.move(to: CGPoint(x: centre, y: middle - radius))
            diamond.addLine(to: CGPoint(x: centre + radius, y: middle))
            diamond.addLine(to: CGPoint(x: centre, y: middle + radius))
            diamond.addLine(to: CGPoint(x: centre - radius, y: middle))
            diamond.closeSubpath()
            context.fill(diamond, with: .color(bar.isCritical ? .red : .primary))
        }

        if let deadline = bar.deadline {
            let dx = x(deadline)
            var arrow = Path()
            arrow.move(to: CGPoint(x: dx - 4, y: top + 2))
            arrow.addLine(to: CGPoint(x: dx + 4, y: top + 2))
            arrow.addLine(to: CGPoint(x: dx, y: top + 8))
            arrow.closeSubpath()
            context.fill(arrow, with: .color(bar.isLate ? .red : .green))
        }

        if bar.kind != .summary {
            let gap: CGFloat = bar.kind == .milestone ? rowHeight * 0.4 : 4
            context.draw(Text(bar.name).font(.caption2).foregroundColor(.secondary),
                         at: CGPoint(x: x(bar.end) + gap, y: middle), anchor: .leading)
        }
    }

    private func drawConnector(_ link: GanttChart.Connector, in context: inout GraphicsContext) {
        let y1 = CGFloat(link.fromRow) * rowHeight + rowHeight / 2
        let y2 = CGFloat(link.toRow) * rowHeight + rowHeight / 2
        let x1 = x(link.fromX)
        let x2 = x(link.toX)
        let elbow = link.type.fromStart ? x1 - 6 : x1 + 6
        var path = Path()
        path.move(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: elbow, y: y1))
        path.addLine(to: CGPoint(x: elbow, y: y2))
        path.addLine(to: CGPoint(x: x2, y: y2))
        let ink: Color = link.isCritical ? .red.opacity(0.8) : .gray
        context.stroke(path, with: .color(ink), lineWidth: 1)

        let direction: CGFloat = x2 >= elbow ? 1 : -1
        var head = Path()
        head.move(to: CGPoint(x: x2, y: y2))
        head.addLine(to: CGPoint(x: x2 - 5 * direction, y: y2 - 3.5))
        head.addLine(to: CGPoint(x: x2 - 5 * direction, y: y2 + 3.5))
        head.closeSubpath()
        context.fill(head, with: .color(ink))
    }
}

/// The two-tier timescale above the chart, drawn for the visible part only.
struct TimescaleHeader: View {
    let chart: GanttChart
    let pointsPerDay: CGFloat
    let offset: CGFloat
    let zoom: Zoom

    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
            var rule = Path()
            rule.move(to: CGPoint(x: 0, y: middle))
            rule.addLine(to: CGPoint(x: size.width, y: middle))
            context.stroke(rule, with: .color(.gray.opacity(0.4)), lineWidth: 0.5)

            let first = max(0, Int((offset / pointsPerDay).rounded(.down)) - 1)
            let last = max(first, Int(((offset + size.width) / pointsPerDay).rounded(.up)) + 1)
            for day in first...last {
                let time = chart.origin.adding(days: day)
                let date = time.ymd
                let left = CGFloat(day) * pointsPerDay - offset
                switch zoom {
                case .days:
                    if time.weekday == .monday {
                        tick(&context, at: left, from: 0, to: size.height)
                        label(&context, "\(date.day) \(Format.months[date.month - 1]) \(date.year)", at: left + 4, y: middle / 2)
                    } else {
                        tick(&context, at: left, from: middle, to: size.height)
                    }
                    label(&context, "\(time.weekday.shortName.prefix(1)) \(date.day)", at: left + 3, y: middle * 1.5)
                case .weeks:
                    if date.day == 1 {
                        tick(&context, at: left, from: 0, to: middle)
                        label(&context, "\(Format.months[date.month - 1]) \(date.year)", at: left + 4, y: middle / 2)
                    }
                    if time.weekday == .monday {
                        tick(&context, at: left, from: middle, to: size.height)
                        label(&context, "\(date.day)", at: left + 3, y: middle * 1.5)
                    }
                case .months:
                    if date.day == 1 && date.month == 1 {
                        tick(&context, at: left, from: 0, to: middle)
                        label(&context, "\(date.year)", at: left + 4, y: middle / 2)
                    }
                    if date.day == 1 {
                        tick(&context, at: left, from: middle, to: size.height)
                        label(&context, Format.months[date.month - 1], at: left + 3, y: middle * 1.5)
                    }
                }
            }
        }
    }

    private func tick(_ context: inout GraphicsContext, at x: CGFloat, from top: CGFloat, to bottom: CGFloat) {
        var path = Path()
        path.move(to: CGPoint(x: x, y: top))
        path.addLine(to: CGPoint(x: x, y: bottom))
        context.stroke(path, with: .color(.gray.opacity(0.4)), lineWidth: 0.5)
    }

    private func label(_ context: inout GraphicsContext, _ text: String, at x: CGFloat, y: CGFloat) {
        context.draw(Text(text).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: x, y: y), anchor: .leading)
    }
}
