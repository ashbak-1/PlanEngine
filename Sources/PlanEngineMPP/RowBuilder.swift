// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PlanEngine

/// One row to be written, copied from a row of the blank plan so what PlanEngine doesn't
/// know of stays as Project wrote it.
struct RowBuilder {
    let map: FieldMap
    private(set) var flags: (first: [UInt8], second: [UInt8])
    private(set) var fixed: (first: [UInt8], second: [UInt8])
    private(set) var own: [Int: [UInt8]] = [:]

    /// The row with its flags off and none of its values of any length.
    init(_ row: RecordTable.Row) {
        map = row.map
        flags = (row.flags.0.array, row.flags.1.array)
        fixed = (row.fixed.0.array, row.fixed.1.array)
        flags.first.put(.le32(0), at: 0)
        for place in map.places {
            guard let place else { continue }
            if place.isFlag { setBit(place, false) } else if place.offset == nil { setPresence(place, false) }
        }
    }

    private var firstBits: Int { max(0, flags.first.count - 8) * 8 }

    private mutating func setBit(_ place: FieldMap.Place, _ on: Bool) {
        if place.bit < firstBits { flags.first.setBit(64 + place.bit, on) } else { flags.second.setBit(64 + place.bit - firstBits, on) }
    }

    /// Fields in the first block of flags each have a bit that says there is a value. In the
    /// second block that bit is always the same.
    private mutating func setPresence(_ place: FieldMap.Place, _ on: Bool) {
        if place.bit < firstBits { flags.first.setBit(64 + place.bit, on) }
    }

    /// Puts a value where this version of the file keeps the field; nothing if it has no such field.
    mutating func set(_ field: Int, bytes: [UInt8]?) {
        guard let place = map[field], !place.isFlag else { return }
        if let offset = place.offset {
            guard let bytes else { return }
            if place.block == 0 {
                if offset + bytes.count <= fixed.first.count { fixed.first.put(bytes, at: offset) }
            } else if offset + bytes.count <= fixed.second.count {
                fixed.second.put(bytes, at: offset)
            }
        } else {
            own[field] = bytes
            setPresence(place, bytes != nil)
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

    /// A value under its own number, for the tables whose map numbers these differently.
    mutating func keep(_ field: Int, _ data: [UInt8]) { own[field] = data }

    /// A GUID the row has.
    func bytes(_ field: Int) -> [UInt8]? {
        guard let place = map[field], let offset = place.offset else { return nil }
        let block = place.block == 0 ? fixed.first : fixed.second
        return offset + 16 <= block.count ? Array(block[offset..<(offset + 16)]) : nil
    }

    /// The bytes from `offset` in the first block of fixed values, for the tables whose rows have no more.
    mutating func put(_ bytes: [UInt8], at offset: Int) { fixed.first.put(bytes, at: offset) }

    mutating func putSecond(_ bytes: [UInt8], at offset: Int) { fixed.second.put(bytes, at: offset) }

    mutating func putFlagByte(_ value: UInt8, second: Bool = false) {
        if second { if flags.second.count > 8 { flags.second[8] = value } } else if flags.first.count > 8 { flags.first[8] = value }
    }
}

extension FieldMap.Place {
    var isFlag: Bool { kind == FieldMap.flag || kind == FieldMap.wideFlag }
}

/// Puts a table together: its rows' two blocks of fixed values, the flags that go with
/// them and the values of any length.
struct TableBuilder {
    /// The number each kind of row's values carry in the index.
    let fieldClass: Int
    private var first: (flags: [UInt8], data: [UInt8]) = ([], []), second: (flags: [UInt8], data: [UInt8]) = ([], [])
    private(set) var count = 0
    private var values: [(uid: Int, field: Int, data: [UInt8])] = []

    init(fieldClass: Int) { self.fieldClass = fieldClass }

    mutating func add(flags: ([UInt8], [UInt8]), data: ([UInt8], [UInt8])) {
        var one = flags.0, two = flags.1
        one.put(.le32(first.data.count), at: 4)
        two.put(.le32(second.data.count), at: 4)
        first.flags += one
        second.flags += two
        first.data += data.0
        second.data += data.1
        count += 1
    }

    mutating func add(_ row: RowBuilder, uid: Int) {
        var flags = row.flags.first
        // The row says how many values of any length it has.
        flags[2] = UInt8(min(255, row.own.count))
        add(flags: (flags, row.flags.second), data: (row.fixed.first, row.fixed.second))
        for (field, data) in row.own { values.append((uid, field, data)) }
    }

    mutating func add(value data: [UInt8], uid: Int, field: Int) { values.append((uid, field, data)) }

    /// Replaces the table's streams, and says how long its values are.
    func write(_ storage: String, table: String, into container: inout CompoundFile) -> Int {
        func stream(_ name: String) -> [UInt8] { container.stream(storage, table, name) ?? [] }
        func fixed(_ name: String, _ data: String, _ part: (flags: [UInt8], data: [UInt8])) {
            guard container.stream(storage, table, name) != nil else { return }
            var header = Array(stream(name).prefix(16))
            header.put(.le32(count) + .le32(part.data.count), at: 8)
            container.set([storage, table, name], header + part.flags)
            container.set([storage, table, data], part.data)
        }
        fixed("FixedMeta", "FixedData", first)
        fixed("Fixed2Meta", "Fixed2Data", second)
        guard container.stream(storage, table, "VarMeta") != nil else { return 0 }
        let length = TableBuilder.write(values.sorted { ($0.uid, $0.field) < ($1.uid, $1.field) }.map { ($0.uid, $0.field, fieldClass, $0.data) },
                                        storage, table, into: &container)
        return length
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
