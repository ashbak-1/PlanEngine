// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PlanEngine

/// The plan's tables.
enum PlanTable {
    case tasks, resources, calendars, assignments, links, outlineCodes

    var name: String {
        switch self {
        case .tasks: return "TBkndTask"
        case .resources: return "TBkndRsc"
        case .calendars: return "TBkndCal"
        case .assignments: return "TBkndAssn"
        case .links: return "TBkndCons"
        case .outlineCodes: return "TBkndOutlCode"
        }
    }

    /// Its number in the settings.
    var number: Int {
        switch self {
        case .tasks: return 1
        case .resources: return 2
        case .calendars: return 3
        case .assignments: return 4
        case .links: return 5
        case .outlineCodes: return 8
        }
    }

    /// What the index of its values calls its rows.
    var fieldClass: Int {
        switch self {
        case .tasks: return 0x0B40
        case .resources: return 0x0C40
        case .calendars: return 0x0D40
        case .assignments: return 0x0F40
        case .links: return 0x0E40
        case .outlineCodes: return 0x1640
        }
    }

    /// The setting that has the map of its fields.
    var map: Int {
        switch self {
        case .tasks: return ProjectKey.taskMap
        case .resources: return ProjectKey.resourceMap
        case .calendars: return ProjectKey.calendarMap
        case .assignments: return ProjectKey.assignmentMap
        case .links: return ProjectKey.linkMap
        case .outlineCodes: return ProjectKey.outlineCodeMap
        }
    }

    /// The field that has a row's unique number.
    var uid: Int {
        switch self {
        case .tasks: return TaskField.uid
        case .resources: return ResourceField.uid
        case .calendars: return CalendarField.uid
        case .assignments: return AssignmentField.uid
        case .links: return LinkField.uid
        case .outlineCodes: return OutlineCodeField.uid
        }
    }
}

/// Where a table's rows keep each field, as the file itself says. Every version of
/// Project moves fields about, so nothing here is at a place the reader assumes.
///
/// A row has two blocks, each with flags and values of fixed length of its own, and its map
/// has the fields of the first block before those of the second.
struct FieldMap {
    struct Place {
        var kind: Int
        /// The block it is in, 0 or 1.
        var block: Int
        /// Where the block has its value of fixed length; nil for a flag, and for a value kept by itself.
        var offset: Int?
        /// How many bytes a value of fixed length has.
        var length: Int
        /// The number of its bit in the block's flags: what a flag says, or whether the row has a value.
        var bit: Int

        var isFlag: Bool { FieldMap.isFlag(kind) }
    }

    private(set) var places: [Place?] = []
    private(set) var count = 0
    /// How long a row's flags are in each block: eight bytes, then room for a bit more than the block has fields.
    private(set) var flagLengths = (9, 9)
    /// How long the values of fixed length are together in each block.
    private(set) var rowLengths = (0, 0)
    /// Whether those values follow each other without a gap, as in every version so far. Only then is all of a row known, and can one be made up.
    private(set) var isComplete = false

    static let flag = 0x0B, wideFlag = 0x64
    private static let lengths = [2: 2, 3: 4, 5: 8, 19: 4, 29: 4, 72: 16, 101: 8, 102: 8]

    private static func isFlag(_ kind: Int) -> Bool { kind == flag || kind == wideFlag }

    init(_ bytes: Bytes?) {
        guard let bytes else { return }
        count = bytes.count / 28
        let entries = (0..<count).map { index in
            let part = bytes.part(index * 28, 28)
            return (offset: part.u16(4) ?? 65535, id: (part.u32(12) ?? 0) & 0xFFFF, kind: part.u16(20) ?? 0)
        }
        // The second block starts at the value whose offset is lower than the last one's, or at the flags right before it.
        var last = 0, second = count
        for (index, entry) in entries.enumerated() where !FieldMap.isFlag(entry.kind) && entry.offset != 65535 {
            if entry.offset < last {
                second = index
                while second > 0, FieldMap.isFlag(entries[second - 1].kind) { second -= 1 }
                break
            }
            last = entry.offset
        }
        flagLengths = (8 + second / 8 + 1, 8 + (count - second) / 8 + 1)
        var ends = [0, 0]
        isComplete = count > 0
        for (index, entry) in entries.enumerated() where !FieldMap.isFlag(entry.kind) && entry.offset != 65535 {
            let block = index < second ? 0 : 1, length = FieldMap.lengths[entry.kind]
            if entry.offset != ends[block] || length == nil { isComplete = false }
            ends[block] = entry.offset + (length ?? 0)
        }
        rowLengths = (ends[0], ends[1])
        for (index, entry) in entries.enumerated() where entry.id < 4096 {
            if places.count <= entry.id { places += Array(repeating: nil, count: entry.id + 1 - places.count) }
            guard places[entry.id] == nil else { continue }
            places[entry.id] = Place(kind: entry.kind, block: index < second ? 0 : 1,
                                     offset: entry.offset == 65535 || FieldMap.isFlag(entry.kind) ? nil : entry.offset,
                                     length: FieldMap.lengths[entry.kind] ?? 0, bit: index < second ? index : index - second)
        }
    }

    subscript(_ id: Int) -> Place? { id < places.count ? places[id] : nil }
}

/// A table of tasks, resources, links, assignments or calendars: for each row a record of
/// fixed-length values in two blocks, flags, and values of any length by field.
struct RecordTable {
    struct Row {
        let map: FieldMap
        let flags: (Bytes, Bytes)
        let fixed: (Bytes, Bytes)
        /// Values of any length by field. Project Server's own fields, from 0x8000 up, can be of
        /// another kind than the table's rows; their number then has the kind in its upper half.
        fileprivate(set) var own: [Int: Bytes]

        /// Whether it has all the values its map says, so that it can be written again.
        var isWhole: Bool {
            fixed.0.count >= map.rowLengths.0 && fixed.1.count >= map.rowLengths.1 && flags.0.count >= map.flagLengths.0 && flags.1.count >= map.flagLengths.1
        }

        /// Whether the file knows the field at all.
        func has(_ id: Int) -> Bool { map[id] != nil }

        private func value(_ id: Int, _ length: Int) -> Bytes? {
            if let place = map[id], let offset = place.offset {
                let part = (place.block == 0 ? fixed.0 : fixed.1).part(offset, length)
                return part.count == length ? part : nil
            }
            return own[id].flatMap { $0.count >= length ? $0 : nil }
        }

        /// A value of fixed length as it is.
        func bytes(_ id: Int) -> [UInt8]? {
            guard let place = map[id], place.offset != nil else { return nil }
            return value(id, place.length)?.array
        }

        func u16(_ id: Int) -> Int? { value(id, 2)?.u16(0) }
        func int(_ id: Int) -> Int? {
            if map[id]?.kind == 2 { return u16(id) }
            return value(id, 4)?.i32(0)
        }
        func double(_ id: Int) -> Double? { value(id, 8)?.double(0) }
        func date(_ id: Int) -> WallTime? { value(id, 4).flatMap { MPPDate.read($0) } }
        func text(_ id: Int) -> String? { own[id].map { $0.text() } }
        func guid(_ id: Int) -> [UInt8]? {
            value(id, 16).map(\.array).flatMap { $0.allSatisfy { $0 == 0 } ? nil : $0 }
        }

        func flag(_ id: Int) -> Bool? {
            guard let place = map[id], place.isFlag else { return nil }
            return (place.block == 0 ? flags.0 : flags.1).bit(64 + place.bit)
        }
    }

    /// A line of a sheet with nothing on it. All it has is where it is, and always in the same places, whatever the map says.
    struct BlankLine {
        let flags: (Bytes, Bytes), fixed: (Bytes, Bytes)
        /// Its own number, or another if the plan has given that to a new row.
        var uid: Int

        init(flags: (Bytes, Bytes), fixed: (Bytes, Bytes)) {
            (self.flags, self.fixed) = (flags, fixed)
            uid = fixed.0.i32(0) ?? 0
        }

        var hasOwnNumber: Bool { fixed.0.i32(0) == uid }
        var id: Int { fixed.0.i32(4) ?? 0 }
        /// The number that puts it in order.
        var position: Double { fixed.0.double(8) ?? 0 }
    }

    let map: FieldMap
    let rows: [Row]
    let blankLines: [BlankLine]

    /// How a record's flags start: a deleted one stays in the file, marked, until Project next
    /// tidies it, and another mark is for one that is only a place where a row could be.
    private static let deleted = 2, place = 4

    /// Whether it is one of the places Project keeps at the front of most tables, which have their number and 0xFFFF where rows have a unique number.
    static func isFront(_ record: (flags: Bytes, data: Bytes)) -> Bool { (record.flags.u32(0) ?? 0) & place != 0 && record.data.u16(2) == 0xFFFF }

    init(map: Bytes?, node: CompoundFile.Node?, fieldClass: Int) {
        self.map = FieldMap(map)
        func stream(_ name: String) -> Bytes { Bytes(node?.child(name)?.data ?? []) }
        let first = RecordTable.records(flags: stream("FixedMeta"), data: stream("FixedData"), length: self.map.flagLengths.0)
        let second = RecordTable.records(flags: stream("Fixed2Meta"), data: stream("Fixed2Data"), length: self.map.flagLengths.1)
        let own = RecordTable.own(index: stream("VarMeta"), data: stream("Var2Data"), fieldClass: fieldClass)
        var rows: [Row] = [], blankLines: [BlankLine] = []
        rows.reserveCapacity(first.count)
        for (index, record) in first.enumerated() {
            let marks = record.flags.u32(0) ?? 0
            if marks & RecordTable.deleted != 0 || RecordTable.isFront(record) { continue }
            let other = index < second.count ? second[index] : (flags: .empty, data: .empty)
            if marks & RecordTable.place == 0 {
                rows.append(Row(map: self.map, flags: (record.flags, other.flags), fixed: (record.data, other.data), own: [:]))
            } else {
                blankLines.append(BlankLine(flags: (record.flags, other.flags), fixed: (record.data, other.data)))
            }
        }
        self.rows = rows
        self.blankLines = blankLines
        values = own
    }

    /// The values of any length, by the row's unique number and then field.
    private let values: [Int: [Int: Bytes]]

    /// A row with the values kept under its unique number.
    func row(_ row: Row, uid: Int) -> Row {
        var row = row
        row.own = values[uid] ?? [:]
        return row
    }

    func values(of uid: Int) -> [Int: Bytes] { values[uid] ?? [:] }

    /// Splits a block into its records. The flags have one entry per record, as long as the map says.
    /// Where that can't be right, it is the length that gives every entry a place of its own in the
    /// data. Records needn't be in order there, and bytes may be left over at the end.
    static func records(flags: Bytes, data: Bytes, length: Int) -> [(flags: Bytes, data: Bytes)] {
        guard let stated = flags.u32(8), stated > 0 else { return [] }
        let room = flags.count - 16
        func offsets(_ size: Int) -> [Int]? {
            // A plan that shares its resources can say it has more: rows that are gone, but for their data.
            let count = size == length && size > 0 ? min(stated, room / size) : stated
            guard size >= 8, count > 0, count * size <= room else { return nil }
            var out: [Int] = []
            out.reserveCapacity(count)
            for index in 0..<count {
                guard let offset = flags.u32(16 + index * size + 4), offset <= data.count else { return nil }
                out.append(offset)
            }
            return out
        }
        let others = (8...max(8, min(400, room / stated))).filter { $0 != length }
        var best: (size: Int, places: [Int], oddities: Int)?
        for size in [length] + others {
            guard let places = offsets(size) else { continue }
            let sorted = places.sorted()
            // Every record starts somewhere else, but for empty ones at the end.
            guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0 < $1 || $0 == data.count }) else { continue }
            // Records out of order and a gap at the front happen, but rarely.
            let oddities = zip(places, places.dropFirst()).count { $0 > $1 } + (sorted[0] == 0 ? 0 : 1)
            if oddities < (best?.oddities ?? .max) { best = (size, places, oddities) }
            if oddities == 0 || size == length { break }
        }
        guard let best else { return [] }
        let sorted = best.places.sorted()
        var next: [Int: Int] = [:]
        next.reserveCapacity(sorted.count)
        for (from, to) in zip(sorted, sorted.dropFirst() + [data.count]) { next[from] = to }
        return best.places.enumerated().map { index, offset in
            (flags.part(16 + index * best.size, best.size), data.part(offset, (next[offset] ?? offset) - offset))
        }
    }

    static func own(index: Bytes, data: Bytes, fieldClass: Int? = nil) -> [Int: [Int: Bytes]] {
        var out: [Int: [Int: Bytes]] = [:]
        for entry in 0..<min(index.u32(8) ?? 0, index.count / 12) {
            let at = 24 + entry * 12
            guard let uid = index.u32(at), let offset = index.u32(at + 4), let field = index.u16(at + 8), let kind = index.u16(at + 10),
                  let length = data.u32(offset) else { continue }
            out[uid, default: [:]][field < 0x8000 || kind == fieldClass || fieldClass == nil ? field : kind << 16 | field] = data.part(offset + 4, length)
        }
        return out
    }
}
