// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import PlanEngine

/// The plan's name, start date, scheduling options and project calendar.
struct ProjectSettingsView: View {
    @Binding var project: Project
    @Environment(\.dismiss) private var dismiss

    init(project: Binding<Project>) {
        _project = project
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Plan") {
                    CommitField(title: "Name", value: project.name) { text in
                        project.name = text
                        return true
                    }
                    CommitField(title: "Title", value: project.title) { text in
                        project.title = text
                        return true
                    }
                    Picker("Schedule from", selection: Binding(get: { project.scheduleFromStart }, set: { fromStart in
                        project.setScheduleFromStart(fromStart)
                    })) {
                        Text("Start date").tag(true)
                        Text("Finish date").tag(false)
                    }
                    if project.scheduleFromStart {
                        WallTimePicker(title: "Start", time: project.startDate) { project.setStartDate($0) }
                        LabeledContent("Finish", value: Format.dateTime(project.finishDate))
                    } else {
                        LabeledContent("Start", value: Format.dateTime(project.startDate))
                        WallTimePicker(title: "Finish", time: project.finishDate) { project.setFinishDate($0) }
                    }
                    LabeledContent("Cost", value: Format.money(project.cost, project))
                    CommitField(title: "Currency symbol", value: project.currencySymbol) { text in
                        project.currencySymbol = text.trimmingCharacters(in: .whitespaces)
                        return true
                    }
                    Toggle("Honour constraint dates", isOn: Binding(get: { project.honorConstraints }, set: { isOn in
                        project.honorConstraints = isOn
                        project.reschedule()
                    }))
                    Stepper(value: Binding(get: { project.minutesPerDay / 60 }, set: { hours in
                        project.minutesPerDay = hours * 60
                        project.minutesPerWeek = hours * 60 * 5
                        project.reschedule()
                    }), in: 1...24) {
                        LabeledContent("Hours in a day", value: "\(project.minutesPerDay / 60)")
                    }
                }
                CalendarEditor(project: $project)
                if !project.scheduleWarnings.isEmpty {
                    Section("Scheduling notes") {
                        ForEach(project.scheduleWarnings, id: \.self) { warning in
                            Text(warning.message).font(.callout)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Project Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }
}

/// Common working hours.
enum WorkingHours: String, CaseIterable, Identifiable {
    case eightToFive, nineToFiveThirty, sevenThirtyToFour, allDay

    var id: String { rawValue }

    var title: String {
        switch self {
        case .eightToFive: return "8:00 to 17:00, 1 hour lunch"
        case .nineToFiveThirty: return "9:00 to 17:30, 30 minute lunch"
        case .sevenThirtyToFour: return "7:30 to 16:00, 30 minute lunch"
        case .allDay: return "24 hours"
        }
    }

    var schedule: DaySchedule {
        switch self {
        case .eightToFive: return .standard
        case .nineToFiveThirty: return DaySchedule([WorkInterval(9, 0, 13, 0), WorkInterval(13, 30, 17, 30)])
        case .sevenThirtyToFour: return DaySchedule([WorkInterval(7, 30, 12, 0), WorkInterval(12, 30, 16, 0)])
        case .allDay: return .allDay
        }
    }
}

/// The project calendar: which days are worked, the hours, and holidays.
struct CalendarEditor: View {
    @Binding var project: Project

    @State private var holidayName = ""
    @State private var from = Date()
    @State private var to = Date()
    @State private var everyYear = false

    init(project: Binding<Project>) {
        _project = project
    }

    private var calendar: ProjectCalendar { project.projectCalendar }

    private var currentHours: WorkingHours? {
        let working = calendar.week.values.filter(\.isWorking)
        guard let first = working.first, working.allSatisfy({ $0 == first }) else { return nil }
        return WorkingHours.allCases.first { $0.schedule == first }
    }

    var body: some View {
        Section("Working week: \(calendar.name)") {
            ForEach(Weekday.mondayFirst, id: \.self) { day in
                Toggle(day.name, isOn: Binding(get: { calendar.week[day]?.isWorking ?? false }, set: { isOn in
                    var edited = calendar
                    edited.week[day] = isOn ? (currentHours ?? .eightToFive).schedule : .nonWorking
                    project.updateCalendar(edited)
                }))
            }
            Picker("Hours", selection: Binding(get: { currentHours }, set: { hours in
                guard let hours else { return }
                apply(hours)
            })) {
                if currentHours == nil { Text("Custom").tag(WorkingHours?.none) }
                ForEach(WorkingHours.allCases) { Text($0.title).tag(WorkingHours?.some($0)) }
            }
        }
        Section("Holidays and exceptions") {
            if calendar.exceptions.isEmpty {
                Text("No holidays yet.").foregroundStyle(.secondary)
            }
            ForEach(Array(calendar.exceptions.enumerated()), id: \.offset) { index, exception in
                HStack {
                    VStack(alignment: .leading) {
                        Text(exception.name.isEmpty ? "Exception" : exception.name)
                        Text(describe(exception)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        var edited = calendar
                        edited.exceptions.remove(at: index)
                        project.updateCalendar(edited)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            TextField("New holiday name", text: $holidayName)
            DatePicker("From", selection: $from, displayedComponents: .date)
                .environment(\.timeZone, .utc)
            DatePicker("To", selection: $to, in: from..., displayedComponents: .date)
                .environment(\.timeZone, .utc)
            Toggle("Every year", isOn: $everyYear)
            Button("Add Holiday", action: addHoliday)
                .disabled(holidayName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear {
            from = project.startDate.startOfDay.utcDate
            to = from
        }
    }

    /// Sets the hours on every working day and keeps "1 day" equal to a working day.
    private func apply(_ hours: WorkingHours) {
        var edited = calendar
        var workingDays = 0
        for day in Weekday.allCases where edited.week[day]?.isWorking == true {
            edited.week[day] = hours.schedule
            workingDays += 1
        }
        project.minutesPerDay = hours.schedule.workingMinutes
        project.minutesPerWeek = hours.schedule.workingMinutes * max(1, workingDays)
        project.updateCalendar(edited)
    }

    private func addHoliday() {
        let first = WallTime(utcDate: from).dayIndex
        let last = max(first, WallTime(utcDate: to).dayIndex)
        let name = holidayName.trimmingCharacters(in: .whitespaces)
        var exception = CalendarException(name: name, firstDay: first, lastDay: last)
        if everyYear {
            let date = WallTime(day: first).ymd
            exception = CalendarException(name: name, firstDay: first, lastDay: first + 365 * 30,
                                          recurrence: .yearlyOnDay(month: date.month, day: date.day))
        }
        var edited = calendar
        edited.exceptions.append(exception)
        project.updateCalendar(edited)
        holidayName = ""
        everyYear = false
    }

    private func describe(_ exception: CalendarException) -> String {
        let first = Format.date(WallTime(day: exception.firstDay))
        let last = Format.date(WallTime(day: exception.lastDay))
        let hours = exception.schedule.isWorking ? "changed hours" : "not working"
        switch exception.recurrence {
        case .everyDay:
            return exception.firstDay == exception.lastDay ? "\(first), \(hours)" : "\(first) to \(last), \(hours)"
        case let .yearlyOnDay(month, day):
            return "Every year on \(day) \(Format.months[month - 1]), \(hours)"
        default:
            return "Repeats from \(first) to \(last), \(hours)"
        }
    }
}
