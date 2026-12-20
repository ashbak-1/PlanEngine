// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanEngine

extension WallTime {
    /// The wall-clock time on this device now.
    static var now: WallTime {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: Date())
        return WallTime(year: parts.year ?? 2026, month: parts.month ?? 1, day: parts.day ?? 1,
                        hour: parts.hour ?? 0, minute: parts.minute ?? 0)
    }
}

extension TimeZone {
    /// Plan dates have no time zone, so the app shows and picks them in UTC (SPEC 2.1).
    static let utc = TimeZone(identifier: "UTC")!
}

enum Format {
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "Mon 2 Mar 26"
    static func date(_ time: WallTime) -> String {
        let d = time.ymd
        return "\(time.weekday.shortName) \(d.day) \(months[d.month - 1]) \(String(format: "%02d", d.year % 100))"
    }

    /// "Mon 2 Mar 26 08:00"
    static func dateTime(_ time: WallTime) -> String {
        "\(date(time)) \(String(format: "%02d:%02d", time.hour, time.minute))"
    }

    /// Working minutes as days of the plan, for example "3 days".
    static func days(_ minutes: Int, _ project: Project) -> String {
        PlanDuration(minutes: minutes, unit: .days).formatted(project.unitSizes)
    }

    static func percent(_ units: Double) -> String {
        "\(Int((units * 100).rounded()))%"
    }

    private static let moneyFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    /// "$1,234.56" with the plan's currency symbol.
    static func money(_ value: Double, _ project: Project) -> String {
        let text = moneyFormatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
        return project.currencySymbol + text
    }

    /// Reads "1,234.5", "$80" or "80/h" as a number; nil if it is not one.
    static func number(_ text: String) -> Double? {
        let cleaned = text.filter { $0.isNumber || $0 == "." || $0 == "-" }
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }
}

/// Picks a plan date. The picker runs in UTC so the wall-clock reading is what is stored.
struct WallTimePicker: View {
    let title: String
    let time: WallTime
    var components: DatePickerComponents = [.date, .hourAndMinute]
    let onChange: (WallTime) -> Void

    var body: some View {
        DatePicker(title, selection: Binding(get: { time.utcDate }, set: { onChange(WallTime(utcDate: $0)) }),
                   displayedComponents: components)
            .environment(\.timeZone, .utc)
    }
}

/// A text field that hands its text over when editing ends (Return or leaving
/// the field), not on every keystroke. `commit` returns false to reject the text.
struct CommitField: View {
    let title: String
    let value: String
    let showsLabel: Bool
    let commit: (String) -> Bool

    @State private var text = ""
    @FocusState private var focused: Bool

    init(title: String, value: String, showsLabel: Bool = true, commit: @escaping (String) -> Bool) {
        self.title = title
        self.value = value
        self.showsLabel = showsLabel
        self.commit = commit
    }

    var body: some View {
        if showsLabel {
            LabeledContent(title) {
                field.multilineTextAlignment(.trailing)
            }
        } else {
            field
        }
    }

    private var field: some View {
        // The title is the placeholder. On a Mac a form also shows a text field's
        // title as a label, which would repeat the LabeledContent label.
        TextField(title, text: $text)
            .labelsHidden()
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { _, newValue in
                if !focused { text = newValue }
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { save() }
            }
            .onSubmit { save() }
            .onDisappear { save() }
    }

    private func save() {
        guard text != value else { return }
        if !commit(text) { text = value }
    }
}

enum Zoom: String, CaseIterable, Identifiable {
    case days, weeks, months

    var id: String { rawValue }

    var title: String {
        switch self {
        case .days: return "Days"
        case .weeks: return "Weeks"
        case .months: return "Months"
        }
    }

    var pointsPerDay: CGFloat {
        switch self {
        case .days: return 40
        case .weeks: return 14
        case .months: return 3.5
        }
    }
}

enum PlanSheet: String, Identifiable {
    case settings, resources
    var id: String { rawValue }
}

enum PlanDurationText {
    /// "40", "2.5": a number without trailing zeros.
    static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
