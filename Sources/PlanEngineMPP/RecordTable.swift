// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PlanEngine

/// Where a table's rows keep each field, as the file itself says. Every version of
/// Project moves fields about, so nothing here is at a place the reader assumes.
struct FieldMap {
    struct Place {
        var kind: Int
        /// The block of fixed-length values it is in, 0 or 1, and where; nil for one kept by itself.
        var offset: Int?
        var block: Int
        /// Its number in the map, which is the number of its bit in the row's flags.
        var bit: Int
    }

    private(set) var places: [Place?] = []
    private(set) var count = 0

    static let flag = 0x0B, wideFlag = 0x64

    init(_ bytes: Bytes?) {
        guard let bytes else { return }
        var last = 0, block = 0
        count = bytes.count / 28
        for index in 0..<count {
            let at = index * 28
            guard let offset = bytes.u16(at + 4), let field = bytes.u32(at + 12), let kind = bytes.u16(at + 20) else { break }
            let isFlag = kind == FieldMap.flag || kind == FieldMap.wideFlag
            if !isFlag && offset != 65535 {
                if offset < last { block += 1 }
                last = offset
            }
            let id = field & 0xFFFF
            guard id < 4096 else { continue }
            if places.count <= id { places += Array(repeating: nil, count: id + 1 - places.count) }
            if places[id] == nil {
                places[id] = Place(kind: kind, offset: isFlag || offset == 65535 || block > 1 ? nil : offset, block: block, bit: index)
            }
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
            guard let place = map[id], place.kind == FieldMap.flag || place.kind == FieldMap.wideFlag else { return nil }
            let first = max(0, flags.0.count - 8) * 8
            return place.bit < first ? flags.0.bit(64 + place.bit) : flags.1.bit(64 + place.bit - first)
        }
    }

    let map: FieldMap
    let rows: [Row]

    /// Deleted rows stay in the file, marked, until Project next tidies it.
    private static let deleted = 2

    init(map: Bytes?, node: CompoundFile.Node?, sizes: ClosedRange<Int>, secondSizes: ClosedRange<Int>) {
        self.map = FieldMap(map)
        func stream(_ name: String) -> Bytes { Bytes(node?.child(name)?.data ?? []) }
        let first = RecordTable.records(flags: stream("FixedMeta"), data: stream("FixedData"), sizes: sizes)
        let second = RecordTable.records(flags: stream("Fixed2Meta"), data: stream("Fixed2Data"), sizes: secondSizes)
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

    /// Splits a block into its records. The flags have one fixed-length entry per record, whose
    /// length the file doesn't give; bytes may be left over at the end. It is the length that
    /// gives every entry a place of its own in the data. Records needn't be in order there.
    static func records(flags: Bytes, data: Bytes, sizes: ClosedRange<Int>) -> [(flags: Bytes, data: Bytes)] {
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
        // The usual lengths first, and of those the one that fills the block exactly.
        let usual = sizes.sorted { (room == count * $0 ? 0 : 1, -$0) < (room == count * $1 ? 0 : 1, -$1) }
        let others = (8...max(8, min(400, room / count))).filter { !sizes.contains($0) }
        var best: (size: Int, places: [Int], oddities: Int)?
        for size in usual + others {
            guard let places = offsets(size) else { continue }
            let sorted = places.sorted()
            // Every record starts somewhere else, but for empty ones at the end.
            guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0 < $1 || $0 == data.count }) else { continue }
            // Records out of order and a gap at the front happen, but rarely.
            let oddities = zip(places, places.dropFirst()).count { $0 > $1 } + (sorted[0] == 0 ? 0 : 1)
            if oddities < (best?.oddities ?? .max) { best = (size, places, oddities) }
            if oddities == 0 { break }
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
