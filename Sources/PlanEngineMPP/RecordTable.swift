// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PlanEngine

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
        /// The number of its bit in the block's flags: what a flag says, or whether the row has a value.
        var bit: Int

        var isFlag: Bool { FieldMap.isFlag(kind) }
    }

    private(set) var places: [Place?] = []
    private(set) var count = 0
    /// How long a row's flags are in each block: eight bytes, then room for a bit more than the block has fields.
    private(set) var flagLengths = (9, 9)

    static let flag = 0x0B, wideFlag = 0x64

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
        for (index, entry) in entries.enumerated() where entry.id < 4096 {
            if places.count <= entry.id { places += Array(repeating: nil, count: entry.id + 1 - places.count) }
            guard places[entry.id] == nil else { continue }
            places[entry.id] = Place(kind: entry.kind, block: index < second ? 0 : 1,
                                     offset: entry.offset == 65535 || FieldMap.isFlag(entry.kind) ? nil : entry.offset,
                                     bit: index < second ? index : index - second)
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
        fileprivate(set) var own: [Int: Bytes]

        /// Whether the file knows the field at all.
        func has(_ id: Int) -> Bool { map[id] != nil }

        private func value(_ id: Int, _ length: Int) -> Bytes? {
            if let place = map[id], let offset = place.offset {
                let part = (place.block == 0 ? fixed.0 : fixed.1).part(offset, length)
                return part.count == length ? part : nil
            }
            return own[id].flatMap { $0.count >= length ? $0 : nil }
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

    let map: FieldMap
    let rows: [Row]

    /// Deleted rows stay in the file, marked, until Project next tidies it.
    private static let deleted = 2

    init(map: Bytes?, node: CompoundFile.Node?) {
        self.map = FieldMap(map)
        func stream(_ name: String) -> Bytes { Bytes(node?.child(name)?.data ?? []) }
        let first = RecordTable.records(flags: stream("FixedMeta"), data: stream("FixedData"), length: self.map.flagLengths.0)
        let second = RecordTable.records(flags: stream("Fixed2Meta"), data: stream("Fixed2Data"), length: self.map.flagLengths.1)
        let own = RecordTable.own(index: stream("VarMeta"), data: stream("Var2Data"))
        var rows: [Row] = []
        rows.reserveCapacity(first.count)
        for (index, record) in first.enumerated() {
            if (record.flags.u32(0) ?? 0) & RecordTable.deleted != 0 { continue }
            let other = index < second.count ? second[index] : (flags: .empty, data: .empty)
            rows.append(Row(map: self.map, flags: (record.flags, other.flags), fixed: (record.data, other.data), own: [:]))
        }
        self.rows = rows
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
        guard let count = flags.u32(8), count > 0, count <= flags.count / 8 else { return [] }
        let room = flags.count - 16
        func offsets(_ size: Int) -> [Int]? {
            guard size >= 8, count * size <= room else { return nil }
            var out: [Int] = []
            out.reserveCapacity(count)
            for index in 0..<count {
                guard let offset = flags.u32(16 + index * size + 4), offset <= data.count else { return nil }
                out.append(offset)
            }
            return out
        }
        let others = (8...max(8, min(400, room / count))).filter { $0 != length }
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
        next.reserveCapacity(count)
        for (from, to) in zip(sorted, sorted.dropFirst() + [data.count]) { next[from] = to }
        return best.places.enumerated().map { index, offset in
            (flags.part(16 + index * best.size, best.size), data.part(offset, (next[offset] ?? offset) - offset))
        }
    }

    static func own(index: Bytes, data: Bytes) -> [Int: [Int: Bytes]] {
        var out: [Int: [Int: Bytes]] = [:]
        for entry in 0..<min(index.u32(8) ?? 0, index.count / 12) {
            let at = 24 + entry * 12
            guard let uid = index.u32(at), let offset = index.u32(at + 4), let field = index.u16(at + 8),
                  let length = data.u32(offset) else { continue }
            out[uid, default: [:]][field] = data.part(offset + 4, length)
        }
        return out
    }
}
