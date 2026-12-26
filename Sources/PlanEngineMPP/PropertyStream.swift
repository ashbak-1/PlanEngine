// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// A `Props` stream: numbered values one after another. The project's settings, the maps of
/// where each field is kept and the custom fields' names are stored like this.
struct PropertyStream {
    struct Item: Equatable {
        var key: Int
        var type: Int
        var data: [UInt8]
    }

    private(set) var header: [UInt8]
    private(set) var items: [Item]
    /// Whether all of it was read. Only then can it be written again without losing anything.
    private(set) var isWhole = false
    private var places: [Int: Int] = [:]

    init(_ stream: [UInt8]) {
        let bytes = Bytes(stream)
        header = bytes.part(0, 16).array
        items = []
        var at = 16
        for _ in 0..<(bytes.u16(12) ?? 0) {
            guard let size = bytes.u32(at), let key = bytes.u32(at + 4), let type = bytes.u32(at + 8), size <= bytes.count - at - 12 else { break }
            places[key] = items.count
            items.append(Item(key: key, type: type, data: bytes.part(at + 12, size).array))
            at += 12 + size + size % 2
        }
        isWhole = items.count == bytes.u16(12) && at == bytes.count
    }

    subscript(_ key: Int) -> Bytes? { places[key].map { Bytes(items[$0].data) } }

    /// Changes a value, keeping its type; adds it when `type` says what a new one is.
    mutating func set(_ key: Int, _ data: [UInt8], type: Int? = nil) {
        if let place = places[key] {
            items[place].data = data
        } else if let type {
            places[key] = items.count
            items.append(Item(key: key, type: type, data: data))
        }
    }

    mutating func remove(_ keys: Set<Int>) {
        items.removeAll { keys.contains($0.key) }
        places = Dictionary(items.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { _, last in last })
    }

    /// The file's own values, with what this one has that `before` hadn't, and all of those of which `isNew` says so.
    func merged(into kept: PropertyStream, since before: PropertyStream, always isNew: (Int) -> Bool) -> PropertyStream {
        var out = kept, gone: Set<Int> = []
        func has(_ stream: PropertyStream, _ key: Int) -> Item? { stream.places[key].map { stream.items[$0] } }
        for item in items where isNew(item.key) || has(before, item.key) != item { out.set(item.key, item.data, type: item.type) }
        for item in kept.items where places[item.key] == nil && (isNew(item.key) || has(before, item.key) != nil) { gone.insert(item.key) }
        if !gone.isEmpty { out.remove(gone) }
        return out
    }

    func bytes() -> [UInt8] {
        var body: [UInt8] = []
        for item in items {
            body += [UInt8].le32s(item.data.count, item.key, item.type) + item.data
            if item.data.count % 2 == 1 { body.append(0) }
        }
        var out = header
        let length = body.count + 12
        out.put(.le32(length) + .le32(length), at: 0)
        out.put(.le16(items.count), at: 12)
        return out + body
    }
}

/// The settings PlanEngine reads and writes, by their number in the project's `Props`.
enum ProjectKey {
    static let taskMap = 131_092, resourceMap = 131_093, calendarMap = 131_094, assignmentMap = 131_095, linkMap = 131_096
    static let outlineCodeMap = 131_097
    static let guid = 0x240_0029
    static let start = 0x240_0002, finish = 0x240_0003, scheduleFromStart = 0x240_0004, created = 0x240_0006, lastSaved = 0x240_0007
    static let title = 0x240_0008, calendarName = 0x240_000E, currencySymbol = 0x240_0010, currencyPosition = 0x240_0011
    static let currencyDigits = 0x240_0012, criticalSlack = 0x240_0014, durationUnit = 0x240_0015, workUnit = 0x240_0016
    static let splitsInProgress = 0x240_001A, autolink = 0x240_001B, startTime = 0x240_001C, minutesPerDay = 0x240_001D
    static let minutesPerWeek = 0x240_001E, finishTime = 0x240_0021, firstWeekday = 0x240_0025, fiscalStartMonth = 0x240_002C
    static let taskType = 0x240_0031, effortDriven = 0x240_0032, multipleCriticalPaths = 0x240_0039, linksWin = 0x240_003A
    static let levelFrom = 0x240_003E, levelTo = 0x240_003F, fiscalYearByStart = 0x240_0041, entersActualCosts = 0x240_0042
    static let spreadsActualCost = 0x240_0044, statusDate = 0x240_0045, estimated = 0x240_138A, daysPerMonth = 0x240_138F
    static let baselineSaved = 0x240_1395, earnedValueMethod = 0x240_13A9, earnedValueBaseline = 0x240_13AE
    static let currencyCode = 0x240_13BB, newTasksManual = 0x240_13C8, oldCounters = 0x240_00AE
    /// The GUID of the project's calendar, and the name and GUID of the one Project made for the baselines.
    static let calendarGUID = 0x240_13C2, baselineCalendar = 0x240_1393, baselineCalendarGUID = 0x240_13BD
    /// Copies of the document's properties, which files that began in an older version of Project have.
    static let company = 0x240_0000, manager = 0x240_0001, comments = 0x240_0005, subject = 0x240_0009, author = 0x240_000C, keywords = 0x240_000D
    /// The resource pool the plan uses, the files it shares resources with, and what it is to them (`ResourceSharing`).
    static let pool = 0x240_000B, sharing = 0x240_000F, sawPool = 0x240_0024, linkedPlans = 0x240_00A2, hasSharers = 0x240_00A5, hasLinkedPlans = 0x240_00AF
    /// In the file's `Props14`: what it was called when saved, how it is protected, and the cipher if it takes a password to open.
    static let fileName = 0x3540_0008, protection = 0x3540_0000, cipher = 0x3540_0004
    /// In a table's own `Props`: the custom fields' names and lookup lists.
    static let customFields = 0x440_0001
}
