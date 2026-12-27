// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation
import PlanEngine
@testable import PlanEngineMPP

/// A file as somebody left it, made up for these tests: a plan's rows as PlanEngine writes them,
/// and beside them views that remember things of single rows (docs/MPP.md, 4.8).
struct MadeUpFile {
    typealias Value = (uid: Int, field: Int, fieldClass: Int, data: [UInt8])
    var container: CompoundFile

    static let tables = ["CTable", "CFilter", "CGrouping", "CMap", "CReport"]

    /// `isOlder` for one laid out as an older version of Project does it.
    init(_ project: Project, details: MPPDetails = MPPDetails(), isOlder: Bool = false) throws {
        let bytes = try MPPWriter.data(project, details: details, over: isOlder ? MadeUpBlank.data(isOlder: true) : nil, template: RoundTripTests.blank)
        container = try CompoundFile([UInt8](bytes))
        func folder(_ name: String, _ children: [CompoundFile.Node]) -> CompoundFile.Node {
            CompoundFile.Node(name: name, isStorage: true, classID: .zeros(16), state: 0, times: .zeros(16), data: [], children: children)
        }
        func stream(_ name: String, _ data: [UInt8]) -> CompoundFile.Node {
            CompoundFile.Node(name: name, isStorage: false, classID: .zeros(16), state: 0, times: .zeros(16), data: data, children: [])
        }
        // Nothing looks into the tables, the filters and all else, so anything will do. Only values begin with their length.
        func made(_ name: String, _ part: String, _ rest: Int) -> CompoundFile.Node {
            let data = Array("\(name) \(part)".utf8) + .zeros(rest)
            return stream(part, part == "Var2Data" ? .le32(data.count) + data : data)
        }
        var props = PropertyStream(.zeros(16))
        for number in 1...7 { for kind in [0x1_0000, 0x100_0000, 0x200_0000] { props.set(kind + number, .le32(kind == 0x200_0000 ? 99 : 1), type: 3) } }
        container.root.children.append(folder(MPPFile.views, [ViewStorage.viewName, ViewStorage.sheetName].map { folder($0, [stream("VarMeta", .zeros(24)), stream("Var2Data", [])]) }
            + MadeUpFile.tables.enumerated().map { index, name in folder(name, ["FixedMeta", "FixedData", "VarMeta", "Var2Data"].map { made(name, $0, index * 7) }) }
            + [stream("Props", props.bytes())]))
        container.root.children.append(folder("MsoDataStore", [stream("Item", [1, 2, 3])]))
        container.set(["\u{5}SummaryInformation"], MadeUpFile.properties)
        container.set(["\u{5}DocumentSummaryInformation"], MadeUpFile.properties)
    }

    var data: Data { Data(container.bytes()) }

    /// Document properties with nothing in them.
    private static let properties: [UInt8] = .joined(.le32(0xFFFE), .zeros(20), .le32(1), .zeros(16), .le32(48), .le32(8), .le32(0))

    /// One of the project's settings.
    mutating func setSetting(_ key: Int, _ value: [UInt8]) {
        var props = PropertyStream(container.stream(MPPFile.project, "Props") ?? .zeros(16))
        props.set(key, value, type: 0)
        container.set([MPPFile.project, "Props"], props.bytes())
    }

    // MARK: Views

    /// A view's or a sheet's settings.
    static func settings(_ values: [(key: Int, data: [UInt8])]) -> [UInt8] {
        var out = PropertyStream(.zeros(16))
        for (key, data) in values { out.set(key, data, type: 65) }
        return out.bytes()
    }

    /// Whose rows a view shows, and where its chart was scrolled to.
    static func kind(_ fieldClass: Int, scroll: Int = 0) -> (key: Int, data: [UInt8]) {
        (0x2240_0007, .joined(.zeros(8), .le32(fieldClass << 16 | 23), .zeros(19), .le32(scroll), .zeros(2)))
    }

    /// Entries that start with their row's number, and are not like each other.
    static func entries(_ rows: [Int], _ length: Int) -> [UInt8] { rows.flatMap { row in .le32(row) + (4..<length).map { UInt8(truncatingIfNeeded: row &* 31 &+ $0) } } }

    mutating func setViews(_ views: [Int: [Int: [UInt8]]], sheets: [Int: [UInt8]] = [:]) {
        let own = views.keys.sorted().flatMap { uid in views[uid]!.keys.sorted().map { field -> Value in (uid, field, 0x2240, views[uid]![field]!) } }
        _ = TableBuilder.write(own, MPPFile.views, ViewStorage.viewName, into: &container)
        _ = TableBuilder.write(sheets.keys.sorted().map { ($0, ViewStorage.settingsField, 0x2640, sheets[$0]!) }, MPPFile.views, ViewStorage.sheetName, into: &container)
    }

    /// The settings of a view, or of a sheet, in a file.
    static func settings(of uid: Int, in data: Data, _ table: String = ViewStorage.viewName) throws -> PropertyStream {
        let values = TableBuilder.values(MPPFile.views, table, in: try CompoundFile([UInt8](data)))
        return PropertyStream(values.first { $0.uid == uid && $0.field == ViewStorage.settingsField }?.data ?? [])
    }

    static func timeline(of uid: Int, in data: Data) throws -> String {
        let values = TableBuilder.values(MPPFile.views, ViewStorage.viewName, in: try CompoundFile([UInt8](data)))
        return Bytes(values.first { $0.uid == uid && $0.field == ViewStorage.timelineField }?.data ?? []).text()
    }

    // MARK: Rows

    /// The place of a row, and that of a field in it.
    private func find(_ kind: PlanTable, _ uid: Int, _ field: Int) throws -> (map: FieldMap, index: Int, place: FieldMap.Place) {
        let map = try MPPFile(container.bytes()).table(kind).map, flags = Bytes(container.stream(MPPFile.project, kind.name, "FixedMeta") ?? []), data = Bytes(container.stream(MPPFile.project, kind.name, "FixedData") ?? [])
        let records = RecordTable.records(flags: flags, data: data, length: map.flagLengths.0), offset = map[kind.uid]!.offset!
        let index = records.firstIndex { ($0.flags.u32(0) ?? 0) & 6 == 0 && $0.data.i32(offset) == uid }
        return (map, index!, map[field]!)
    }

    mutating func setFlag(_ kind: PlanTable, _ uid: Int, _ field: Int, _ on: Bool) throws {
        let (map, index, place) = try find(kind, uid, field)
        let stream = place.block == 0 ? "FixedMeta" : "Fixed2Meta", size = place.block == 0 ? map.flagLengths.0 : map.flagLengths.1
        var bytes = container.stream(MPPFile.project, kind.name, stream)!
        bytes.setBit((16 + index * size + 8) * 8 + place.bit, on)
        container.set([MPPFile.project, kind.name, stream], bytes)
    }

    /// Changes a value of fixed length.
    mutating func setValue(_ kind: PlanTable, _ uid: Int, _ field: Int, _ value: [UInt8]) throws {
        let (map, index, place) = try find(kind, uid, field)
        let isFirst = place.block == 0, size = isFirst ? map.flagLengths.0 : map.flagLengths.1
        let row = Bytes(container.stream(MPPFile.project, kind.name, isFirst ? "FixedMeta" : "Fixed2Meta")!).u32(16 + index * size + 4)!
        var bytes = container.stream(MPPFile.project, kind.name, isFirst ? "FixedData" : "Fixed2Data")!
        bytes.put(value, at: row + place.offset!)
        container.set([MPPFile.project, kind.name, isFirst ? "FixedData" : "Fixed2Data"], bytes)
    }

    /// Gives a row a value of any length.
    mutating func setOwn(_ kind: PlanTable, _ uid: Int, _ field: Int, _ value: [UInt8]) throws {
        var values = TableBuilder.values(MPPFile.project, kind.name, in: container).filter { $0.uid != uid || $0.field != field }
        values.append((uid, field, kind.fieldClass, value))
        _ = TableBuilder.write(values, MPPFile.project, kind.name, into: &container)
        try setFlag(kind, uid, field, true)
    }

    /// Gives a row a value, however its field is kept.
    mutating func set(_ kind: PlanTable, _ uid: Int, _ field: Int, _ value: [UInt8]) throws {
        if try find(kind, uid, field).place.offset == nil { try setOwn(kind, uid, field, value) } else { try setValue(kind, uid, field, value) }
    }

    /// Puts a line with nothing on it into a sheet.
    mutating func addBlankLine(_ kind: PlanTable, uid: Int, id: Int, position: Double) throws {
        let map = try MPPFile(container.bytes()).table(kind).map
        add(kind, flags: (.le32(4) + .zeros(map.flagLengths.0 - 4), .zeros(map.flagLengths.1)), data: (.joined(.le32(uid), .le32(id), .le(position)), .zeros(map.rowLengths.1)))
    }

    mutating func add(_ row: RowBuilder, _ kind: PlanTable, uid: Int) {
        add(kind, flags: (row.flags.first, row.flags.second), data: (row.fixed.first, row.fixed.second))
        _ = TableBuilder.write(TableBuilder.values(MPPFile.project, kind.name, in: container) + row.own.map { (uid, $0.key, kind.fieldClass, $0.value) }, MPPFile.project, kind.name, into: &container)
    }

    private mutating func add(_ kind: PlanTable, flags: ([UInt8], [UInt8]), data: ([UInt8], [UInt8])) {
        for (name, dataName, own, row) in [("FixedMeta", "FixedData", flags.0, data.0), ("Fixed2Meta", "Fixed2Data", flags.1, data.1)] {
            var index = container.stream(MPPFile.project, kind.name, name)!, rows = container.stream(MPPFile.project, kind.name, dataName)!, own = own
            index.put(.le32(Bytes(index).u32(8)! + 1), at: 8)
            own.put(.le32(rows.count), at: 4)
            index += own
            rows += row
            container.set([MPPFile.project, kind.name, name], index)
            container.set([MPPFile.project, kind.name, dataName], rows)
        }
    }

    /// Gives a field of tasks or of resources a list to choose from.
    mutating func addList(_ field: Int, _ list: [UInt8], _ values: [(uid: Int, name: String, guid: [UInt8])]) throws {
        let file = try MPPFile(container.bytes()), map = file.outlineCodes.map
        try change { fields in
            fields.define(field, list: list)
            fields.shapes.set(list, levels: 1)
        }
        for (index, value) in values.enumerated() {
            var row = OutlineCodeWriter.row(OutlineCodeWriter.Value(uid: value.uid, parent: 0, level: 1, name: value.name, description: "", entry: OutlineCodeWriter.Entry(list: list, guid: value.guid)), map)
            row.set(OutlineCodeField.row, value.uid)
            row.set(OutlineCodeField.position, bytes: .le(Double(index + 1)))
            add(row, .outlineCodes, uid: value.uid)
        }
    }

    /// Changes what the file says of its custom fields.
    mutating func change(_ change: (inout CustomFieldSettings) -> Void) throws {
        var fields = try CustomFieldSettings(MPPFile(container.bytes()))!
        change(&fields)
        for (kind, block) in [(PlanTable.tasks, fields.tasks), (.resources, fields.resources), (.assignments, fields.assignments)] {
            var props = PropertyStream(container.stream(MPPFile.project, kind.name, "Props")!)
            props.set(ProjectKey.customFields, block.bytes(), type: 0)
            container.set([MPPFile.project, kind.name, "Props"], props.bytes())
        }
        setSetting(CustomFieldSettings.companions, fields.companions.bytes())
        setSetting(CustomFieldSettings.shapes, fields.shapes.bytes())
        setSetting(CustomFieldSettings.calculations, fields.calculations.bytes())
    }

    /// The rows of a file by unique number.
    static func rows(_ data: Data, _ kind: PlanTable) throws -> [Int: RecordTable.Row] {
        let table = try MPPFile([UInt8](data)).table(kind)
        return Dictionary(table.rows.filter { $0.fixed.0.count >= table.map.rowLengths.0 }.compactMap { row in row.int(kind.uid).map { ($0, table.row(row, uid: $0)) } }, uniquingKeysWith: { first, _ in first })
    }
}
