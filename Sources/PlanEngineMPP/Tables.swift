// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation
import PlanEngine

/// A calendar's hours: seven days of 60 bytes from Sunday, then the exceptions, then the
/// work weeks.
struct CalendarHours {
    static let dayLength = 60, exceptionLength = 92

    private(set) var elements: [XMLItem] = []

    init(_ bytes: Bytes?, isBase: Bool) {
        var days: [XMLItem] = []
        for day in 0..<7 {
            if let own = bytes.flatMap({ CalendarHours.day($0.part(day * CalendarHours.dayLength, CalendarHours.dayLength)) }) {
                days.append(CalendarHours.weekDay(day, own))
            } else if isBase {
                days.append(CalendarHours.weekDay(day, day == 0 || day == 6 ? [] : [(480, 720), (780, 1020)]))
            }
        }
        if !days.isEmpty { elements.append(XMLItem("WeekDays", children: days)) }
        guard let bytes else { return }
        var at = 7 * CalendarHours.dayLength + 4
        var exceptions: [XMLItem] = []
        for _ in 0..<min(bytes.u32(at - 4) ?? 0, bytes.count / CalendarHours.exceptionLength) {
            let part = bytes.part(at, CalendarHours.exceptionLength)
            guard let length = part.u32(88), length < 4096 else { return }
            if let item = CalendarHours.exception(part, name: bytes.part(at + 92, length).text()) { exceptions.append(item) }
            at += CalendarHours.exceptionLength + (length + 3) / 4 * 4
        }
        if !exceptions.isEmpty { elements.append(XMLItem("Exceptions", children: exceptions)) }
        var weeks: [XMLItem] = []
        let count = min(bytes.u32(at) ?? 0, bytes.count / 436)
        at += 4
        for _ in 0..<count {
            let part = bytes.tail(at)
            guard let from = part.u16(420), let to = part.u16(422), let length = part.u32(432), length < 4096 else { break }
            var children = [CalendarHours.period(from, to), .leaf("Name", part.part(436, length).text())]
            for day in 0..<7 {
                if let own = CalendarHours.day(part.part(day * CalendarHours.dayLength, CalendarHours.dayLength)) {
                    children.append(CalendarHours.weekDay(day, own))
                }
            }
            weeks.append(XMLItem("WorkWeek", children: children))
            at += 436 + (length + 3) / 4 * 4
        }
        if !weeks.isEmpty { elements.append(XMLItem("WorkWeeks", children: weeks)) }
    }

    /// A day's hours in minutes; nil where the day is as in the calendar it is based on.
    private static func day(_ part: Bytes) -> [(Int, Int)]? {
        guard let inherits = part.u16(0), inherits != 1, let count = part.u16(2) else { return nil }
        return (0..<min(5, count)).compactMap { index in
            guard let start = part.u16(8 + index * 2), let length = part.u32(20 + index * 4), length > 0 else { return nil }
            let from = start / 10
            return from < 1440 ? (from, min(1440, from + length / 10)) : nil
        }
    }

    private static func times(_ hours: [(Int, Int)]) -> [XMLItem] {
        guard !hours.isEmpty else { return [] }
        return [XMLItem("WorkingTimes", children: hours.map { from, to in
            XMLItem("WorkingTime", children: [
                .leaf("FromTime", WallTime.timeOfDayText(from)), .leaf("ToTime", WallTime.timeOfDayText(to % 1440)),
            ])
        })]
    }

    private static func weekDay(_ day: Int, _ hours: [(Int, Int)]) -> XMLItem {
        XMLItem("WeekDay", children: [.leaf("DayType", day + 1), .leaf("DayWorking", !hours.isEmpty)] + times(hours))
    }

    private static func period(_ from: Int, _ to: Int) -> XMLItem {
        XMLItem("TimePeriod", children: [
            .leaf("FromDate", WallTime(day: MPPDate.epoch + from)), .leaf("ToDate", WallTime(day: MPPDate.epoch + max(from, to), minuteOfDay: 1439)),
        ])
    }

    private static func exception(_ part: Bytes, name: String) -> XMLItem? {
        guard let from = part.u16(0), let to = part.u16(2), from > 0, let type = part.u32(72) else { return nil }
        let count = part.u16(4) ?? 1
        var out: [XMLItem] = [
            .leaf("EnteredByOccurrences", part.u32(8) == 1), period(from, to), .leaf("Occurrences", count), .leaf("Name", name),
            .leaf("Type", type),
        ]
        func byte(_ offset: Int) -> Int { Int(part[offset] ?? 0) }
        switch type {
        case 2: out += [.leaf("Month", byte(76)), .leaf("MonthDay", byte(77))]
        case 3: out += [.leaf("Month", byte(76)), .leaf("MonthPosition", byte(77)), .leaf("MonthItem", byte(78))]
        case 4: out += [.leaf("MonthDay", byte(76)), .leaf("Period", max(1, byte(78)))]
        case 5: out += [.leaf("MonthPosition", byte(76)), .leaf("MonthItem", byte(77)), .leaf("Period", max(1, part.u16(78) ?? 1))]
        case 6: out += [.leaf("DaysOfWeek", byte(76)), .leaf("Period", max(1, part.u16(78) ?? 1))]
        default:
            // Every so many days: what the dates and the number of times leave between them.
            let every = count > 1 && to > from && (to - from) % (count - 1) == 0 ? (to - from) / (count - 1) : 1
            out.append(.leaf("Period", every))
        }
        let hours = day(part.part(12, CalendarHours.dayLength)) ?? []
        out.append(.leaf("DayWorking", !hours.isEmpty))
        return XMLItem("Exception", children: out + times(hours))
    }

    // MARK: Writing

    /// A calendar's hours, or nil for one that has none of its own.
    static func bytes(_ calendar: ProjectCalendar) -> [UInt8]? {
        let isBase = calendar.isBaseCalendar
        // Days a calendar leaves alone: Project's own hours in a base calendar, its base's in another.
        let usual = isBase ? ProjectCalendar.standard(uid: 1).week : [:]
        let week = Weekday.allCases.sorted { $0.rawValue < $1.rawValue }.map { day in
            let hours = calendar.week[day] ?? (isBase ? .nonWorking : nil)
            return isBase && hours == usual[day] ?? .nonWorking ? nil : hours
        }
        if week.allSatisfy({ $0 == nil }) && calendar.exceptions.isEmpty && calendar.workWeeks.isEmpty { return nil }
        var out: [UInt8] = []
        for hours in week { out += dayBytes(hours) }
        out += .le32(calendar.exceptions.count)
        for (index, exception) in calendar.exceptions.enumerated() { out += bytes(exception, number: index + 1) }
        out += .le32(calendar.workWeeks.count)
        for (index, week) in calendar.workWeeks.enumerated() {
            for day in Weekday.allCases.sorted(by: { $0.rawValue < $1.rawValue }) { out += dayBytes(week.days[day]) }
            let name = name(week.name)
            out += .joined(.le16(MPPDate.day(week.firstDay)), .le16(MPPDate.day(week.lastDay)), .le32(index + 1), .le32(0), .le32(name.count), padded(name))
        }
        return out
    }

    private static func name(_ text: String) -> [UInt8] { text.isEmpty ? [] : .text(text) }

    private static func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4) }

    private static func bytes(_ exception: CalendarException, number: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: exceptionLength)
        out.put(.joined(.le16(MPPDate.day(exception.firstDay)), .le16(MPPDate.day(exception.lastDay)), .le16(min(65535, max(1, exception.occurrenceCount)))), at: 0)
        out.put(dayBytes(exception.schedule), at: 12)
        func rule(_ type: Int, _ bytes: [UInt8]) { out.put(.le32(type) + bytes, at: 72) }
        func byte(_ value: Int) -> UInt8 { UInt8(min(255, max(0, value))) }
        switch exception.recurrence {
        case .everyDay, .daily: rule(1, [])
        case let .yearlyOnDay(month, day): rule(2, [byte(month - 1), byte(day)])
        case let .yearlyByPosition(month, position, item): rule(3, [byte(month - 1), byte(position), byte(item.rawValue)])
        case let .monthlyOnDay(every, day): rule(4, [byte(day), 0, byte(every)])
        case let .monthlyByPosition(every, position, item): rule(5, [byte(position), byte(item.rawValue)] + .le16(every))
        case let .weekly(every, days): rule(6, [byte(days.reduce(0) { $0 | $1.maskBit }), 0] + .le16(every))
        }
        let name = name(exception.name)
        out.put(.joined(.le32(number), .le32(0), .le32(name.count)), at: 80)
        return out + padded(name)
    }

    static func dayBytes(_ hours: DaySchedule?) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: dayLength)
        guard let hours else {
            out.put(.le16(1), at: 0)
            return out
        }
        let spans = hours.intervals.prefix(5)
        out.put(.le16(spans.count), at: 2)
        var total = 0
        for (index, span) in spans.enumerated() {
            total += span.length * 10
            out.put(.le16(span.start * 10), at: 8 + index * 2)
            out.put(.le32(span.length * 10), at: 20 + index * 4)
            out.put(.le32(total), at: 40 + index * 4)
        }
        out.put(.le32(total), at: 4)
        return out
    }
}

/// A resource's dated rates and units: a count, then the values with the date each lasts to.
enum RateTables {
    private static let header = 16, rateLength = 44, unitsLength = 20
    /// Past the last date Project takes, which is how "from now on" is written.
    private static let noEnd = 873_000_000
    private static let openUnits = 873_115_199, openRate = 873_100_791

    private static func periods(_ bytes: Bytes, length: Int) -> [(part: Bytes, from: WallTime?, to: WallTime?)] {
        var out: [(Bytes, WallTime?, WallTime?)] = []
        var from: WallTime?
        for index in 0..<min(bytes.u16(0) ?? 0, (bytes.count - header) / length + 1) {
            let part = bytes.part(header + index * length, length)
            guard part.count >= length, let end = part.u32(length - 4) else { break }
            let to = end >= noEnd ? nil : MPPDate.readTenths(end)
            out.append((part, from, to))
            from = to
            if to == nil { break }
        }
        return out
    }

    private static func dates(_ from: WallTime?, _ to: WallTime?, _ names: (String, String)) -> [XMLItem] {
        [.leaf(names.0, from?.iso8601 ?? "1984-01-01T00:00:00"), .leaf(names.1, to?.iso8601 ?? "2049-12-31T23:59:00")]
    }

    static func rates(_ bytes: Bytes, table: Int) -> [XMLItem] {
        periods(bytes, length: rateLength).map { part, from, to in
            func format(_ offset: Int) -> Int { part.u16(offset).flatMap { $0 == 0xFFFF ? nil : $0 } ?? 2 }
            return XMLItem("Rate", children: dates(from, to, ("RatesFrom", "RatesTo")) + [
                .leaf("RateTable", table), .leaf("StandardRate", part.double(0) ?? 0), .leaf("StandardRateFormat", format(8)),
                .leaf("OvertimeRate", part.double(16) ?? 0), .leaf("OvertimeRateFormat", format(24)),
                .leaf("CostPerUse", part.double(32) ?? 0),
            ])
        }
    }

    // MARK: Writing

    private static func bytes(_ entries: [[UInt8]]) -> [UInt8] {
        .joined(.le16(entries.count), .le16(4), .le32(header), .zeros(8), entries.flatMap { $0 })
    }

    static func bytes(_ entries: [RateEntry]) -> [UInt8] {
        bytes(entries.enumerated().map { index, entry in
            let end = index == entries.count - 1 ? nil : entry.to ?? entries[index + 1].from
            func format(_ code: Int) -> [UInt8] { .le16(code == 0 ? 0xFFFF : code) + .zeros(6) }
            return .joined(.le(entry.standardRate), format(entry.standardRateFormat), .le(entry.overtimeRate), format(entry.overtimeRateFormat),
                           .le(entry.costPerUse * 100), .le32(end.map(MPPDate.tenths) ?? openRate))
        }) + .zeros(8)
    }

    static func bytes(_ periods: [AvailabilityPeriod]) -> [UInt8] {
        bytes(periods.enumerated().map { index, period in
            let end = index == periods.count - 1 ? period.to : periods[index + 1].from ?? period.to
            return .joined(.le(period.units * 10_000), .le32(0xFF), .le32(0), .le32(end.map(MPPDate.tenths) ?? openUnits))
        })
    }

    /// The rate a cost resource's assignment is given for its made-up work: none without an amount, and 1 with one. That ends a day after
    /// `minutes` of working time, or never.
    static func money(hasAmount: Bool, over minutes: Int?) -> [UInt8] {
        func entry(_ rate: Double, _ end: Int) -> [UInt8] {
            .joined(.le(rate), .le32(2), .le32(0), .le(0), .le32(2), .le32(0), .le(0), .le32(end))
        }
        guard hasAmount, let minutes else { return bytes([entry(hasAmount ? 1 : 0, openRate)]) }
        return bytes([entry(1, (1440 + minutes) * 10), entry(0, openRate)]) + .zeros(8)
    }

    static func availability(_ bytes: Bytes) -> [XMLItem] {
        periods(bytes, length: unitsLength).map { part, from, to in
            // One period starts where the last one ends; Project gives its last minute instead.
            let to = to.map { $0.minutes % 1440 == 0 ? WallTime(minutes: $0.minutes - 1) : $0 }
            return XMLItem("AvailabilityPeriod", children: dates(from, to, ("AvailableFrom", "AvailableTo")) + [
                .leaf("AvailableUnits", (part.double(0) ?? 10_000) / 10_000),
            ])
        }
    }
}

/// How an assignment's work is spread: what is left in one value, what is done in another.
enum WorkSpreadBytes {
    static func read(_ row: RecordTable.Row) -> WorkSpread? {
        read(done: row.own[AssignmentField.actualSpread], left: row.own[AssignmentField.remainingSpread], resumes: row.date(AssignmentField.resume))
    }

    /// The same of a row that is to be written.
    static func read(_ row: RowBuilder) -> WorkSpread? {
        read(done: row.own[AssignmentField.actualSpread].map { Bytes($0) }, left: row.own[AssignmentField.remainingSpread].map { Bytes($0) },
             resumes: row.bytes(AssignmentField.resume).flatMap { MPPDate.read(Bytes($0)) })
    }

    private static func read(done: Bytes?, left: Bytes?, resumes: WallTime?) -> WorkSpread? {
        let done = done.map { steps($0, length: 20) } ?? []
        var left = left.map { steps($0, length: 28) } ?? []
        // Someone who is done before the others stops until those are, which says nothing (twice H-086 Task 14).
        while left.count > 1, left.last?.work == 0 { left.removeLast() }
        guard done.count + left.count > 1 else { return nil }
        return WorkSpread(done: done, left: left, resumes: done.isEmpty ? nil : resumes)
    }

    /// Steps of working time, each with the work in it. The file adds both up as it goes: work
    /// in thousandths of a minute and time in eightieths of one.
    private static func steps(_ bytes: Bytes, length: Int) -> [WorkSpread.Step] {
        // After the 16 bits that say where the steps start come others that can be anything.
        guard let count = bytes.u16(0), let start = bytes.u16(4), start >= 28, bytes.count >= start else { return [] }
        let all = bytes.double(16) ?? 0, time = Double(bytes.u32(24) ?? 0) / 80
        // Work at one pace is in the opening values alone; what follows means nothing, and some files have nothing there.
        if count == 0 { return time > 0 && all > 0 ? [WorkSpread.Step(minutes: time, work: all / 1000)] : [] }
        var out: [WorkSpread.Step] = []
        var work = 0.0, reached = 0.0
        // What comes after the steps it counts was left there by an earlier save.
        for index in 0..<count {
            let part = bytes.part(start + index * length, length)
            guard part.count == length, let end = part.u32(length - 4).map({ Double($0) / 80 }), let sum = part.double(0), end > reached else { break }
            // A step with no rate is a stop. What is left says which of them levelling made.
            let isStop = part.double(8) ?? 0 == 0
            out.append(WorkSpread.Step(minutes: end - reached, work: isStop ? 0 : max(0, sum - work) / 1000, isLeveling: isStop && length == 28 && part.u32(20) == 1))
            reached = end
            if !isStop { work = sum }
        }
        return out
    }
}

extension WorkSpreadBytes {
    /// Time as these values have it, in eightieths of a minute.
    private static func time(_ minutes: Double) -> [UInt8] { .le32(Int(rounding: minutes * 80)) }

    /// Work in thousandths of a minute.
    private static func thousandths(_ work: Double) -> Double { (work * 1000).withoutNoise }

    /// The units at work, `whole` for one all told.
    private static func pace(_ step: WorkSpread.Step, whole: Double) -> Double { step.minutes > 0 ? thousandths(step.work) * (whole / 1000) / step.minutes : 0 }

    /// Work done, by the step.
    static func done(_ steps: [WorkSpread.Step]) -> [UInt8] {
        let steps = steps.isEmpty ? [WorkSpread.Step(minutes: 0, work: 0)] : steps
        var work = 0.0, minutes = 0.0, entries: [UInt8] = []
        func rate(_ step: WorkSpread.Step) -> Double { pace(step, whole: 10_000) }
        for step in steps {
            work += step.work
            minutes += step.minutes
            entries += .joined(.le(thousandths(work)), .le(rate(step)), time(minutes))
        }
        return .joined(.le16(minutes > 0 ? steps.count : 0), .le16(24), .le32(36), .le(rate(steps[0])), .le(thousandths(work)), time(minutes), .zeros(8), entries)
    }

    /// Times worked: a count, then when each starts and ends.
    static func hours(_ hours: [(from: WallTime, to: WallTime)]) -> [UInt8] {
        .joined(.le16(hours.count), .le16(2 * hours.count), .le32(16), .zeros(8), hours.flatMap { MPPDate.bytes($0.from) + MPPDate.bytes($0.to) })
    }

    /// Work still to do. Level work is in the opening values alone; more steps follow them.
    static func left(_ spread: WorkSpread, units: Double) -> [UInt8] {
        let steps = spread.left, all = thousandths(steps.reduce(0) { $0 + $1.work }), minutes = steps.reduce(0) { $0 + $1.minutes }
        func rate(_ step: WorkSpread.Step) -> Double { pace(step, whole: 160_000) }
        func entry(_ work: Double, _ rate: Double, _ minutes: Double, isLeveling: Bool = false) -> [UInt8] {
            .joined(.le(work), .le(rate), .le32(0), .le32(isLeveling ? 1 : 0), time(minutes))
        }
        // A milestone has its units and no time.
        let isEmpty = steps.isEmpty && spread.done.isEmpty
        let opening = isEmpty ? (units * 160_000).withoutNoise : steps.first.map(rate) ?? 0, isLevel = steps.count <= 1
        var out: [UInt8] = .joined(.le16(isLevel ? 0 : steps.count), .le16(32), .le32(44), .le(opening), .le(all), time(minutes),
                                   .le32(0), .le32(isLevel && !isEmpty ? 1 : 0), .zeros(8))
        if isLevel {
            // Finished work leaves its total behind.
            if steps.isEmpty, !spread.done.isEmpty {
                let work = spread.done.reduce(0) { $0 + $1.work }, time = spread.done.reduce(0) { $0 + $1.minutes }
                return out + entry(thousandths(work), rate(WorkSpread.Step(minutes: time, work: work)), time)
            }
            if spread.done.isEmpty { return out + entry(0, 0, 0) }
            let last = entry(all, opening, minutes)
            return out + last + last
        }
        var work = 0.0, reached = 0.0, last: [UInt8] = []
        for step in steps {
            work += step.work
            reached += step.minutes
            last = entry(thousandths(work), rate(step), reached, isLeveling: step.isLeveling)
            out += last
        }
        return spread.done.isEmpty ? out : out + last
    }
}

extension Double {
    /// Whole where only adding up shares keeps it from being so.
    var withoutNoise: Double { abs(self - rounded()) < 1e-4 ? rounded() : self }
}

/// The part of the views PlanEngine reads: the tables' columns, and what is on the Timeline.
struct ViewStorage {
    private(set) var tables: [MPPDetails.Table] = []
    /// Each view's timeline as XML, by the view's number, and the tasks on any of them.
    private(set) var timelines: [(uid: Int, text: String)] = []
    private(set) var timelineTasks: Set<Int> = []

    static let tableName = "CTable", viewName = "CV_iew", sheetName = "CEdl"
    static let columnsField = 6, settingsField = 6, timelineField = 47
    /// Where a view's settings have the timeline as well. Project 2010 has it only there.
    static let timelineSetting = 0x2240_002F

    init(_ container: CompoundFile) {
        guard let views = container.root.child(MPPFile.views) else { return }
        if let node = views.child(ViewStorage.tableName) {
            func stream(_ name: String) -> Bytes { Bytes(node.child(name)?.data ?? []) }
            let own = RecordTable.own(index: stream("VarMeta"), data: stream("Var2Data"))
            for record in RecordTable.records(flags: stream("FixedMeta"), data: stream("FixedData"), length: 10) {
                guard (record.flags.u32(0) ?? 0) & 2 == 0, record.data.count > 100, let uid = record.data.u32(0),
                      let bytes = own[uid]?[ViewStorage.columnsField], let table = ViewStorage.table(bytes, name: record.data.text(4)) else { continue }
                tables.append(table)
            }
        }
        if let node = views.child(ViewStorage.viewName) {
            let own = RecordTable.own(index: Bytes(node.child("VarMeta")?.data ?? []), data: Bytes(node.child("Var2Data")?.data ?? []))
            for uid in own.keys.sorted() {
                guard let text = own[uid]?[ViewStorage.timelineField]?.text() ?? own[uid]?[ViewStorage.settingsField].flatMap({ PropertyStream($0.array)[ViewStorage.timelineSetting]?.text() }),
                      text.contains("<TLViewData") else { continue }
                timelines.append((uid, text))
                if let root = try? XMLItem.parse(Data(text.utf8)) { collect(root) }
            }
        }
    }

    private mutating func collect(_ item: XMLItem) {
        func attribute(_ name: String) -> String? { item.attributes.first { $0.name == name }?.value }
        if attribute("onTL") == "1", let uid = attribute("uid").flatMap(Int.init) { timelineTasks.insert(uid) }
        for child in item.children { collect(child) }
    }

    private static func table(_ bytes: Bytes, name: String) -> MPPDetails.Table? {
        guard let last = bytes.u16(4), bytes.count >= 127 else { return nil }
        var columns: [MPPDetails.Column] = []
        for index in 0...min(last, 512) {
            let part = bytes.part(12 + index * 115, 115)
            guard part.count >= 12, let field = part.u32(0) else { break }
            // A place kept for nothing.
            if field == 0xFFFF_FFFF { continue }
            columns.append(MPPDetails.Column(fieldID: field, width: Int(part[4] ?? 10), title: part.text(13), alignment: Int(part[7] ?? 0)))
        }
        return MPPDetails.Table(name: name.replacingOccurrences(of: "&", with: ""), isResourceTable: (columns.first?.fieldID ?? 0) >= CustomFieldID.resourceBase, columns: columns)
    }
}
