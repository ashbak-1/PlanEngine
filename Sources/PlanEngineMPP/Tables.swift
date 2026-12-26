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

    /// The rate a cost resource's assignment is given: one for its made-up work, then none.
    static func amount(work: Double) -> [UInt8] {
        func entry(_ rate: Double, _ end: Int) -> [UInt8] {
            .joined(.le(rate), .le32(2), .le32(0), .le(0), .le32(2), .le32(0), .le(0), .le32(end))
        }
        return bytes([entry(1, Int(rounding: work * 8)), entry(0, openRate)]) + .zeros(8)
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
        let done = row.own[AssignmentField.actualSpread].map { steps($0, length: 20) } ?? []
        var left = row.own[AssignmentField.remainingSpread].map { steps($0, length: 28) } ?? []
        // Someone who is done before the others stops until those are, which says nothing (twice H-086 Task 14).
        while left.count > 1, left.last?.work == 0 { left.removeLast() }
        guard done.count + left.count > 1 else { return nil }
        return WorkSpread(done: done, left: left, resumes: done.isEmpty ? nil : row.date(AssignmentField.resume))
    }

    /// Steps of working time, each with the work in it. The file adds both up as it goes: work
    /// in thousandths of a minute and time in eightieths of one.
    private static func steps(_ bytes: Bytes, length: Int) -> [WorkSpread.Step] {
        guard let count = bytes.u16(0), let start = bytes.u32(4), start >= 28, bytes.count > start else { return [] }
        let all = bytes.double(16) ?? 0, time = Double(bytes.u32(24) ?? 0) / 80
        // Work at one pace is in the opening values alone; what follows means nothing.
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

    /// Units at work.
    private static func pace(_ step: WorkSpread.Step) -> Double { step.minutes > 0 ? thousandths(step.work) / 1000 / step.minutes : 0 }

    /// Work in thousandths of a minute, without the noise of adding shares up.
    private static func thousandths(_ work: Double) -> Double {
        let value = work * 1000, whole = value.rounded()
        return abs(value - whole) < 1e-4 ? whole : value
    }

    /// Work done, by the step.
    static func done(_ steps: [WorkSpread.Step]) -> [UInt8] {
        let steps = steps.isEmpty ? [WorkSpread.Step(minutes: 0, work: 0)] : steps
        var work = 0.0, minutes = 0.0, entries: [UInt8] = []
        func rate(_ step: WorkSpread.Step) -> Double { pace(step) * 10_000 }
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
        func rate(_ step: WorkSpread.Step) -> Double { pace(step) * 160_000 }
        func entry(_ work: Double, _ rate: Double, _ minutes: Double, isLeveling: Bool = false) -> [UInt8] {
            .joined(.le(work), .le(rate), .le32(0), .le32(isLeveling ? 1 : 0), time(minutes))
        }
        // A milestone has its units and no time.
        let isEmpty = steps.isEmpty && spread.done.isEmpty
        let opening = isEmpty ? units * 160_000 : steps.first.map(rate) ?? 0, isLevel = steps.count <= 1
        var out: [UInt8] = .joined(.le16(isLevel ? 0 : steps.count), .le16(32), .le32(44), .le(opening), .le(all), time(minutes),
                                   .le32(0), .le32(isLevel && !isEmpty ? 1 : 0), .zeros(8))
        if isLevel {
            // Finished work leaves its total behind.
            if steps.isEmpty, !spread.done.isEmpty {
                let work = spread.done.reduce(0) { $0 + $1.work }, time = spread.done.reduce(0) { $0 + $1.minutes }
                return out + entry(thousandths(work), time > 0 ? work / time * 160_000 : 0, time)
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

extension WorkSpread {
    /// The same time with this much work spread evenly over it.
    func level(work: Double) -> WorkSpread {
        let all = (done + left).reduce(0) { $0 + $1.minutes }
        func level(_ steps: [Step]) -> [Step] {
            let minutes = steps.reduce(0) { $0 + $1.minutes }
            return minutes > 0 ? [Step(minutes: minutes, work: work * minutes / all)] : []
        }
        return WorkSpread(done: level(done), left: level(left), resumes: resumes)
    }
}

/// How a custom field with a name or a list is defined.
struct CustomFieldDefinition {
    let field: Int, companion: Int, type: Int, kind: Int
    let list: [UInt8]?

    init?(_ field: Int, list: [UInt8]?) {
        guard let known = CustomFieldID.field(field), field < CustomFieldID.resourceBase else { return nil }
        self.field = field
        self.list = list
        // Assignments have a field for each of the task's: twenty flags, thirty texts and so on.
        let place: (first: Int, type: Int, kind: Int)
        switch known.kind {
        case .date: place = (0x4000, 0x13, 1)
        case .flag: place = (0x400A, 0x0B, 4)
        case .cost: place = (0x401E, 5, 0)
        case .duration: place = (0x4028, 3, 2)
        case .finish: place = (0x4032, 0x13, 3)
        case .number: place = (0x403C, 5, 5)
        case .outlineCode: place = (0x4050, 8, 7)
        case .start: place = (0x405A, 0x13, 6)
        case .text: place = (0x4064, 8, 7)
        }
        companion = 0x0F40_0000 + place.first + known.number - 1
        type = place.type
        kind = place.kind
    }

    func bytes(forTasks: Bool) -> [UInt8] {
        let own = forTasks ? field : companion, other = forTasks ? companion : field
        var out: [UInt8] = .joined(.le32(own), .le32(type), .le32(other), .le32(kind), .le32(list == nil ? 0 : 1))
        out += [0xB7, 0x39, 0x00, 0x00, 0xBE, 0x8B, 0xEB, 0x4C, 0x82, 0xC4, 0xFA, 0x8C]
        out += [UInt8(own >> 24 & 255), UInt8(own >> 16 & 255), UInt8(own >> 8 & 255), UInt8(own & 255)]
        out += list ?? .zeros(16)
        return out + .zeros(88 - out.count)
    }

    /// The names, two lists PlanEngine leaves empty, then the definitions.
    static func block(names: [Int: String], rows: [[UInt8]]) -> [UInt8] {
        var index: [UInt8] = [], text: [UInt8] = []
        for field in names.keys.sorted() {
            index += [UInt8].le32s(field, 8 + names.count * 8 + text.count)
            text += .text(names[field] ?? "")
        }
        let size = 8 + index.count + text.count, empty: [UInt8] = .joined(.le32(8), .le32(8), .le32(0))
        return .joined(.le32(size), .le32(size), .le32(names.count), index, text, empty, empty, .le32(rows.count), .le32(rows.count * 88), rows.flatMap { $0 })
    }
}

/// The lookup lists of outline codes, from Project XML's `OutlineCodes`.
struct OutlineCodeWriter {
    private(set) var lists: [Int: [UInt8]] = [:]
    private(set) var aliases: [Int: String] = [:]
    private var values: [(id: Int, parent: Int, level: Int, name: String, description: String, guid: [UInt8], list: [UInt8], position: Int)] = []
    private var guids: Set<[UInt8]> = []

    init(_ definitions: [XMLItem]) {
        var next = 1
        for definition in definitions.flatMap({ $0.children(named: "OutlineCode") }) {
            guard let field = definition.int("FieldID"), CustomFieldID.field(field)?.kind == .outlineCode else { continue }
            let list = GUIDText.own(definition.string("Guid"))
            lists[field] = list
            if let alias = definition.string("Alias"), !alias.isEmpty { aliases[field] = alias }
            // Every value in the file has a number of its own, whichever list it is in.
            let items = definition.child("Values")?.children(named: "Value") ?? []
            var numbers: [Int: Int] = [:], above: [Int: Int] = [:], kept: [(item: XMLItem, guid: [UInt8], position: Int)] = []
            for (index, item) in items.enumerated() {
                let guid = GUIDText.own(item.string("FieldGUID"))
                guard guids.insert(guid).inserted else { continue }
                let id = item.int("ValueID") ?? -1
                numbers[id] = next + kept.count
                above[id] = item.int("ParentValueID")
                kept.append((item, guid, index + 1))
            }
            for (index, value) in kept.enumerated() {
                var level = 1, parent = value.item.int("ParentValueID")
                while let up = parent, numbers[up] != nil, level < 100 {
                    level += 1
                    parent = above[up]
                }
                values.append((next + index, value.item.int("ParentValueID").flatMap { numbers[$0] } ?? 0, level, value.item.text("Value") ?? "",
                               value.item.text("Description") ?? "", value.guid, list, value.position))
            }
            next += kept.count
        }
    }

    func has(_ guid: [UInt8]) -> Bool { guids.contains(guid) }

    /// The shape of each list's codes: any letters at each level, with a dot between.
    var masks: [UInt8] {
        let depth = Dictionary(values.map { ($0.list, $0.level) }, uniquingKeysWith: max)
        let own = lists.sorted { $0.key < $1.key }.map(\.value).reduce(into: [[UInt8]]()) { if !$0.contains($1) { $0.append($1) } }
        return own.reduce(into: .joined(.le32(own.count + 1), GUIDText.top, .le32(0))) { out, list in
            let levels = max(1, depth[list] ?? 1)
            out += list + .le32(levels)
            for _ in 0..<levels { out += .joined(.le32(3), .le32(0x2E), .le32(0)) }
            out += [4, 1, 0, 0, 0, 0]
        }
    }

    /// A row's codes: which field, and the value chosen for it.
    static func choices(_ items: [XMLItem], base: Int) -> [(field: Int, value: Int, guid: [UInt8])] {
        items.compactMap { item in
            guard let field = item.int("FieldID"), CustomFieldID.field(field)?.kind == .outlineCode,
                  let guid = item.string("ValueGUID").flatMap(GUIDText.bytes) else { return nil }
            return (field - base, item.int("ValueID") ?? 0, guid)
        }
    }

    /// The number the file gives the value with this GUID.
    func number(_ guid: [UInt8]) -> Int { values.first { $0.guid == guid }?.id ?? 0 }

    func fill(_ table: inout TableBuilder) {
        // The top of every list.
        table.add(flags: ([0, 0, 1, 0, 0, 0, 0, 0, 0x93, 1], [0, 0, 0, 0, 0, 0, 0, 0, 0x0F, 0]),
                  data: (.zeros(10) + [255, 255, 255, 255], .joined(GUIDText.own(nil), [0, 0], GUIDText.top)))
        table.add(value: .zeros(8), uid: 0, field: 23)
        for (index, value) in values.enumerated() {
            let isDescribed = !value.description.isEmpty
            table.add(flags: ([0, 0, isDescribed ? 3 : 2, 0, 0, 0, 0, 0, 0xD3, isDescribed ? 3 : 1], [0, 0, 0, 0, 0, 0, 0, 0, 0x1F, 0]),
                      data: (.joined(.le32(index + 1), .le32(value.id), .le16(value.level), .le32(value.parent)), .joined(value.guid, [21, 0], value.list)))
            table.add(value: .text(value.name), uid: value.id, field: 22)
            table.add(value: .le(Double(value.position)), uid: value.id, field: 23)
            if isDescribed { table.add(value: .text(value.description), uid: value.id, field: 8) }
        }
    }
}

/// The names given to custom fields, and the lookup list of those that have one.
struct CustomFieldNames {
    var items: [(fieldID: Int, alias: String)] = []
    var lists: [Int: [UInt8]] = [:]

    init(_ file: MPPFile, table: String) {
        guard let stream = file.container.stream(MPPFile.project, table, "Props"),
              let bytes = PropertyStream(stream)[ProjectKey.customFields] else { return }
        var at = 0
        for section in 0..<3 {
            guard let size = bytes.u32(at), size + 4 <= bytes.count - at else { return }
            if section == 0 {
                let part = bytes.part(at + 4, size)
                for index in 0..<min(part.u32(4) ?? 0, size / 8) {
                    guard let field = part.u32(8 + index * 8), let offset = part.u32(12 + index * 8), offset > 0 else { break }
                    let name = part.text(offset)
                    if !name.isEmpty { items.append((field, name)) }
                }
            }
            at += 4 + size
        }
        for index in 0..<min(bytes.u32(at) ?? 0, bytes.count / 88) {
            let part = bytes.part(at + 8 + index * 88, 88)
            guard let field = part.u32(0), part.count == 88 else { break }
            let list = part.part(36, 16).array
            if list.contains(where: { $0 != 0 }) { lists[field] = list }
        }
    }
}

/// The lists outline codes take their values from.
struct OutlineCodeTables {
    struct Value { var uid: Int, parent: Int, guid: [UInt8], list: [UInt8], own: Bytes, name: String, description: String }

    private(set) var values: [Value] = []
    private(set) var fields: Set<Int> = []
    private var lists: [Int: [UInt8]] = [:]
    private var byGUID: [[UInt8]: Value] = [:]

    init() {}

    init(_ file: MPPFile) {
        lists = CustomFieldNames(file, table: "TBkndTask").lists
        lists.merge(CustomFieldNames(file, table: "TBkndRsc").lists) { first, _ in first }
        guard let node = file.container.root.child(MPPFile.project)?.child("TBkndOutlCode") else { return }
        func stream(_ name: String) -> Bytes { Bytes(node.child(name)?.data ?? []) }
        let lengths = FieldMap(file.settings[ProjectKey.outlineCodeMap]).flagLengths
        let first = RecordTable.records(flags: stream("FixedMeta"), data: stream("FixedData"), length: lengths.0)
        let second = RecordTable.records(flags: stream("Fixed2Meta"), data: stream("Fixed2Data"), length: lengths.1)
        let own = RecordTable.own(index: stream("VarMeta"), data: stream("Var2Data"))
        for (index, record) in first.enumerated() where index < second.count {
            guard (record.flags.u32(0) ?? 0) & 2 == 0, record.data.count >= 14, second[index].data.count >= 34,
                  let uid = record.data.u32(4), let parent = record.data.i32(10), let value = own[uid]?[22] else { continue }
            values.append(Value(uid: uid, parent: parent, guid: second[index].data.part(0, 16).array, list: second[index].data.part(18, 16).array,
                                own: value, name: value.text(), description: own[uid]?[8]?.text() ?? ""))
        }
        byGUID = Dictionary(values.map { ($0.guid, $0) }, uniquingKeysWith: { first, _ in first })
        let codes = Set(TaskField.outlineCodes.map { $0 + CustomFieldID.taskBase } + ResourceField.outlineCodes.map { $0 + CustomFieldID.resourceBase })
        let used = Set(values.map(\.list))
        fields = Set(lists.filter { codes.contains($0.key) && used.contains($0.value) }.keys)
    }

    /// Project XML's `OutlineCodes`.
    func definitions(names: [Int: String]) -> [XMLItem] {
        guard !fields.isEmpty else { return [] }
        return [XMLItem("OutlineCodes", children: fields.sorted().map { field in
            let list = lists[field] ?? []
            var out: [XMLItem] = [.leaf("Guid", GUIDText.text(list)), .leaf("FieldID", field), .leaf("FieldName", CustomFieldID.name(field) ?? "")]
            if let alias = names[field] { out.append(.leaf("Alias", alias)) }
            let own = values.filter { $0.list == list }, known = Set(own.map(\.uid))
            out.append(XMLItem("Values", children: own.map { value in
                XMLItem("Value", children: [
                    .leaf("ValueID", value.uid), .leaf("FieldGUID", GUIDText.text(value.guid)), .leaf("Type", 21),
                    .leaf("ParentValueID", known.contains(value.parent) ? value.parent : 0), .leaf("Value", value.name), .leaf("Description", value.description),
                ])
            }))
            return XMLItem("OutlineCode", children: out)
        })]
    }

    static func isChoice(_ bytes: Bytes) -> Bool { (22...26).contains(bytes.count) && bytes[0] == 1 && (bytes[1] == 7 || bytes[1] == 4) }

    /// The value a field was given from its list: a mark, the value's number (or -1) and its GUID.
    func chosen(_ bytes: Bytes?) -> Value? {
        guard let bytes, OutlineCodeTables.isChoice(bytes), let uid = bytes.u32(2) else { return nil }
        return byGUID[bytes.part(6, 16).array] ?? values.first { $0.uid == uid }
    }

    /// A row's outline codes. A chosen value is kept in the field after the code's own.
    func values(_ row: RecordTable.Row, fields ids: [Int], base: Int) -> [XMLItem] {
        ids.compactMap { id in
            guard let value = chosen(row.own[id + 1]) else { return nil }
            return XMLItem("OutlineCode", children: [
                .leaf("FieldID", base + id), .leaf("ValueID", value.uid), .leaf("ValueGUID", GUIDText.text(value.guid)),
            ])
        }
    }
}

/// The part of the views PlanEngine reads: the tables' columns, and what is on the Timeline.
struct ViewStorage {
    private(set) var tables: [MPPDetails.Table] = []
    private(set) var timelineTasks: Set<Int> = []

    static let tableName = "CTable", viewName = "CV_iew"
    static let nameField = 1, columnsField = 6, timelineField = 47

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
                guard let text = own[uid]?[ViewStorage.timelineField]?.text(), text.contains("<TLViewData"),
                      let root = try? XMLItem.parse(Data(text.utf8)) else { continue }
                collect(root)
            }
        }
    }

    private mutating func collect(_ item: XMLItem) {
        func attribute(_ name: String) -> String? { item.attributes.first { $0.name == name }?.value }
        if attribute("onTL") == "1", let uid = attribute("uid").flatMap(Int.init) { timelineTasks.insert(uid) }
        for child in item.children { collect(child) }
    }

    // MARK: Writing

    /// The Timeline's own XML with these tasks on it.
    static func timeline(_ text: String, tasks: [(uid: Int, guid: String)]) -> String {
        // Every item is listed twice, as itself and for where its label goes.
        var out = text
        let bar = text.contains("<tl id=\"1\"") ? 1 : 0
        for (tag, end) in [("m", "</mlSet>"), ("t", "</tskSet>")] {
            guard let place = out.range(of: end) else { continue }
            var kept = out[..<place.lowerBound]
            if let first = kept.range(of: "<\(tag) id=", options: .backwards), kept[first.lowerBound...].contains("onTL=\"1\"") {
                let items = kept.components(separatedBy: "<\(tag) id=")
                kept = Substring(items.enumerated().filter { $0.offset == 0 || !$0.element.contains("onTL=\"1\"") }.map(\.element).joined(separator: "<\(tag) id="))
            }
            out = kept + tasks.map { "<\(tag) id=\"{\($0.guid)}\" uid=\"\($0.uid)\" onTL=\"1\" barid=\"\(bar)\"/>" }.joined() + out[place.lowerBound...]
        }
        return out
    }

    /// The sheet's state names the file it was saved in. That is the blank plan's place on
    /// someone's disk: the same length again, without saying where.
    static func withoutPath(_ data: [UInt8]) -> [UInt8] {
        var props = PropertyStream(data)
        guard let place = props[0x2640_0031] else { return data }
        let text = place.text(), path = text.prefix { $0 != "!" }
        guard path.lowercased().hasSuffix(".mpp"), path.utf16.count > 7 else { return data }
        let plain = "C:\\" + String(repeating: "_", count: path.utf16.count - 7) + ".mpp"
        props.set(0x2640_0031, Array([UInt8].text(plain).dropLast(2)) + place.tail(plain.utf16.count * 2).array)
        return props.bytes()
    }

    /// The rows a sheet last drew, which Project draws again when it opens the file.
    static func paintedRows(_ data: [UInt8], tasks: [Int]) -> [UInt8]? {
        var props = PropertyStream(data)
        guard let rows = props[0x2640_0035], let layout = props[0x2640_003D], let old = layout.u32(0), old < layout.count / 4 else { return nil }
        let height = layout.u16(4 + (old + 1) * 4).flatMap { $0 > 0 ? $0 : nil } ?? 42
        let uids = tasks.flatMap { [UInt8].le32($0) }
        props.set(0x2640_0035, uids + rows.tail(old * 4).array)
        props.set(0x2640_003D, .joined(.le32(tasks.count), (0...tasks.count).flatMap { [UInt8].le32($0 * height) }, layout.tail(4 + (old + 1) * 4).array))
        if let painted = props[0x2640_0024] {
            props.set(0x2640_0024, uids + [UInt8](repeating: 255, count: max(0, painted.count - uids.count)))
        }
        return props.bytes()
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
