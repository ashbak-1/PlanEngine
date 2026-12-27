// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine

/// One row to be written. It starts as a copy of a row of the blank plan, so what PlanEngine
/// doesn't know of is as Project wrote it, or as the row of a file being saved over.
struct RowBuilder {
    let map: FieldMap
    private(set) var flags: (first: [UInt8], second: [UInt8])
    private(set) var fixed: (first: [UInt8], second: [UInt8])
    private(set) var own: [Int: [UInt8]] = [:]

    /// A row of nothing but zeros. It always has its values of fixed length, and has to say so.
    init(_ map: FieldMap) {
        self.map = map
        flags = (.zeros(map.flagLengths.0), .zeros(map.flagLengths.1))
        fixed = (.zeros(map.rowLengths.0), .zeros(map.rowLengths.1))
        for case let place? in map.places where place.offset != nil { setBit(place, true) }
    }

    /// The row with its flags off and none of its values of any length, laid out as `map` says: no two versions of Project keep all fields in the same places.
    init(_ row: RecordTable.Row, laidOutBy map: FieldMap? = nil) {
        self.init(map ?? row.map)
        for (field, place) in self.map.places.enumerated() {
            if let place, let value = row.bytes(field), value.count == place.length { set(field, bytes: value) }
        }
    }

    /// All of a file's row, what isn't known of it too; nil if some of it is missing.
    init?(whole row: RecordTable.Row) {
        guard row.isWhole else { return nil }
        map = row.map
        // The first eight bytes say how many values it has and where it is, which its new table says anew.
        func flags(_ bytes: Bytes, _ length: Int) -> [UInt8] { .zeros(8) + bytes.part(8, length - 8).array }
        self.flags = (flags(row.flags.0, map.flagLengths.0), flags(row.flags.1, map.flagLengths.1))
        fixed = (row.fixed.0.part(0, map.rowLengths.0).array, row.fixed.1.part(0, map.rowLengths.1).array)
        own = row.own.mapValues(\.array)
    }

    private mutating func setBit(_ place: FieldMap.Place, _ on: Bool) {
        if place.block == 0 { flags.first.setBit(64 + place.bit, on) } else { flags.second.setBit(64 + place.bit, on) }
    }

    /// Puts a value where this version of the file keeps the field; nothing if it has no such field.
    mutating func set(_ field: Int, bytes: [UInt8]?) {
        guard let place = map[field], !place.isFlag else { return }
        if let offset = place.offset {
            guard let bytes, bytes.count <= place.length else { return }
            if place.block == 0 {
                if offset + bytes.count <= fixed.first.count { fixed.first.put(bytes, at: offset) }
            } else if offset + bytes.count <= fixed.second.count {
                fixed.second.put(bytes, at: offset)
            }
        } else {
            own[field] = bytes
            // Project takes a value for missing unless the row says it is there.
            setBit(place, bytes != nil)
        }
    }

    mutating func set(_ field: Int, _ value: Int) { set(field, bytes: map[field]?.kind == 2 ? .le16(value) : .le32(value)) }
    mutating func set(_ field: Int, _ value: Double) { set(field, bytes: .le(value)) }
    mutating func set(_ field: Int, _ value: WallTime?) { set(field, bytes: MPPDate.bytes(value)) }
    mutating func set(_ field: Int, _ value: String?) { set(field, bytes: value.flatMap { $0.isEmpty ? nil : .text($0) }) }

    mutating func set(_ field: Int, _ on: Bool) {
        guard let place = map[field], place.isFlag else { return }
        setBit(place, on)
    }

    /// A link, and the flag that says that there is one.
    mutating func set(_ field: Int, _ link: Hyperlink?, _ flag: Int) {
        set(field, bytes: link.map(HyperlinkBytes.bytes))
        set(flag, link != nil)
    }

    /// A value of fixed length the row has.
    func bytes(_ field: Int) -> [UInt8]? {
        guard let place = map[field], let offset = place.offset else { return nil }
        let block = place.block == 0 ? fixed.first : fixed.second
        return offset + place.length <= block.count ? Array(block[offset..<(offset + place.length)]) : nil
    }

    // MARK: Bringing a row up to date

    /// The file's own row, with what this one has that `before` hadn't. Both are made the same way,
    /// so where they are alike the plan hasn't changed, and the file's value stays though it may
    /// say more, or be a little different. The fields in `restating` count as changed all the same.
    /// Nil if some of the file's row is missing.
    func merged(into kept: RecordTable.Row, since before: RowBuilder, _ rules: RowRules, restating: Set<Int> = []) -> RowBuilder? {
        guard var out = RowBuilder(whole: kept) else { return nil }
        for field in rules.references { out.set(field, bytes: nil) }
        var changed = changes(since: before).union(restating).subtracting(rules.places)
        if !changed.isEmpty {
            for field in rules.derived { out.set(field, bytes: nil) }
            for group in rules.groups where !changed.isDisjoint(with: group.of) { changed.formUnion(group.also) }
        }
        for field in changed.union(rules.places) { out.copy(field, from: self) }
        return out
    }

    /// The fields that aren't the same in both rows.
    func changes(since before: RowBuilder) -> Set<Int> {
        var out: Set<Int> = []
        if own != before.own { for field in Set(own.keys).union(before.own.keys) where own[field] != before.own[field] { out.insert(field) } }
        guard flags != before.flags || fixed != before.fixed else { return out }
        for case let (field, place?) in map.places.enumerated() {
            if place.isFlag {
                if isOn(place) != before.isOn(place) { out.insert(field) }
            } else if let offset = place.offset {
                let range = offset..<(offset + place.length)
                if place.block == 0 ? fixed.first[range] != before.fixed.first[range] : fixed.second[range] != before.fixed.second[range] { out.insert(field) }
            }
        }
        return out
    }

    private func isOn(_ place: FieldMap.Place) -> Bool {
        let bit = 64 + place.bit
        return (place.block == 0 ? flags.first : flags.second)[bit / 8] >> (bit % 8) & 1 == 1
    }

    private mutating func copy(_ field: Int, from other: RowBuilder) {
        guard let place = map[field] else { return }
        if place.isFlag { setBit(place, other.isOn(place)) } else { set(field, bytes: place.offset == nil ? other.own[field] : other.bytes(field)) }
    }
}

/// How the rows of a table that stay in a file are brought up to date (docs/MPP.md, 5).
struct RowRules {
    /// What says where the row is or names others by their number or GUID: always as in the new plan.
    var places: Set<Int> = []
    /// Lists of other rows' numbers that Project makes again: never kept.
    var references: [Int] = []
    /// What Project works out from the rest of the row: gone as soon as anything else in it has changed.
    var derived: [Int] = []
    /// Values that belong together: when one of the first has changed, the others are the new plan's as well.
    typealias Group = (of: Set<Int>, also: Set<Int>)
    var groups: [Group] = []
}

/// Puts a table together: its rows' two blocks of fixed values, the flags that go with
/// them and the values of any length.
///
/// Its rows are written in the order of their unique numbers, whatever order they were added
/// in. Project's own files have no other, and it takes some closed parts of the outline for
/// open ones when a summary task comes after a row with a higher number.
struct TableBuilder {
    /// The number each kind of row's values carry in the index.
    let fieldClass: Int
    private typealias Row = (uid: Int, flags: ([UInt8], [UInt8]), data: ([UInt8], [UInt8]))
    /// The places Project keeps at the front, and the rows.
    private var front: [Row] = [], rows: [Row] = []
    private var values: [(uid: Int, field: Int, data: [UInt8])] = []

    init(fieldClass: Int) { self.fieldClass = fieldClass }

    var count: Int { front.count + rows.count }

    mutating func add(front flags: ([UInt8], [UInt8]), data: ([UInt8], [UInt8])) { front.append((0, flags, data)) }

    /// Puts back a line with nothing on it, where it is now.
    mutating func add(_ line: RecordTable.BlankLine, id: Int, position: Double, _ map: FieldMap) {
        let second = line.fixed.1.part(0, map.rowLengths.1).array
        guard second.count == map.rowLengths.1, line.flags.0.count == map.flagLengths.0, line.flags.1.count == map.flagLengths.1 else { return }
        rows.append((line.uid, (line.flags.0.array, line.flags.1.array), (.joined(.le32(line.uid), .le32(id), .le(position)), second)))
    }

    mutating func add(_ row: RowBuilder, uid: Int) {
        var flags = row.flags.first
        // The row says how many values of any length it has.
        flags[2] = UInt8(min(255, row.own.count))
        rows.append((uid, (flags, row.flags.second), (row.fixed.first, row.fixed.second)))
        for (field, data) in row.own { values.append((uid, field, data)) }
    }

    mutating func add(value data: [UInt8], uid: Int, field: Int) { values.append((uid, field, data)) }

    /// Replaces the table's streams, and says how long its values are.
    func write(_ storage: String, table: String, into container: inout CompoundFile) -> Int {
        let all = front + rows.enumerated().sorted { ($0.element.uid, $0.offset) < ($1.element.uid, $1.offset) }.map(\.element)
        func fixed(_ name: String, _ data: String, _ part: (Row) -> (flags: [UInt8], data: [UInt8])) {
            guard let old = container.stream(storage, table, name) else { return }
            var index: [UInt8] = [], blocks: [UInt8] = []
            for row in all {
                var (flags, block) = part(row)
                flags.put(.le32(blocks.count), at: 4)
                index += flags
                blocks += block
            }
            var header = Array(old.prefix(16))
            header.put(.le32(count) + .le32(blocks.count), at: 8)
            container.set([storage, table, name], header + index)
            container.set([storage, table, data], blocks)
        }
        fixed("FixedMeta", "FixedData") { ($0.flags.0, $0.data.0) }
        fixed("Fixed2Meta", "Fixed2Data") { ($0.flags.1, $0.data.1) }
        guard container.stream(storage, table, "VarMeta") != nil else { return 0 }
        // A field of another kind has that in the upper half of its number, so it comes after the table's own as it should.
        return TableBuilder.write(values.sorted { ($0.uid, $0.field) < ($1.uid, $1.field) }.map { ($0.uid, $0.field & 0xFFFF, $0.field > 0xFFFF ? $0.field >> 16 : fieldClass, $0.data) },
                                  storage, table, into: &container)
    }

    static func write(_ values: [(uid: Int, field: Int, fieldClass: Int, data: [UInt8])], _ storage: String, _ table: String,
                      into container: inout CompoundFile) -> Int {
        var header = Array((container.stream(storage, table, "VarMeta") ?? []).prefix(24))
        var index: [UInt8] = [], data: [UInt8] = []
        index.reserveCapacity(values.count * 12)
        for value in values {
            index += [UInt8].le32s(value.uid, data.count)
            index += [UInt8].le16(value.field) + [UInt8].le16(value.fieldClass)
            data += .le32(value.data.count)
            data += value.data
        }
        header.put(.le32(values.count), at: 8)
        header.put(.le32(data.count), at: 20)
        container.set([storage, table, "VarMeta"], header + index)
        if !data.isEmpty || container.stream(storage, table, "Var2Data") != nil { container.set([storage, table, "Var2Data"], data) }
        return data.count
    }

    /// A table's values as they are, to change some and write them back.
    static func values(_ storage: String, _ table: String, in container: CompoundFile) -> [(uid: Int, field: Int, fieldClass: Int, data: [UInt8])] {
        let index = Bytes(container.stream(storage, table, "VarMeta") ?? []), data = Bytes(container.stream(storage, table, "Var2Data") ?? [])
        return (0..<min(index.u32(8) ?? 0, index.count / 12)).compactMap { entry in
            let at = 24 + entry * 12
            guard let uid = index.u32(at), let offset = index.u32(at + 4), let field = index.u16(at + 8), let kind = index.u16(at + 10),
                  let length = data.u32(offset) else { return nil }
            return (uid, field, kind, data.part(offset + 4, length).array)
        }
    }
}
