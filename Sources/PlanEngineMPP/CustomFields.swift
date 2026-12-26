// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine

/// How a custom field with a name, a formula or a list is defined.
struct CustomFieldDefinition {
    let field: Int
    /// The field of assignments that goes with it.
    let companion: Int?
    private let type: Int, companionType: Int, kind: Int, isOutlineCode: Bool

    /// Nil for a field that isn't a custom one.
    init?(_ field: Int) {
        guard let known = CustomFieldID.field(field) else { return nil }
        self.field = field
        isOutlineCode = known.kind == .outlineCode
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
        let isOfTasks = field < CustomFieldID.resourceBase
        companion = isOfTasks ? 0x0F40_0000 + place.first + known.number - 1 : CustomFieldDefinition.companion(ofResources: field - CustomFieldID.resourceBase, known)
        type = place.type
        // The assignments' fields for tasks' durations have a type of their own, not those for resources'.
        companionType = isOfTasks && known.kind == .duration ? 0x1D : place.type
        kind = isOfTasks || !isOutlineCode ? place.kind : 0xFFFF
    }

    /// The assignments' fields for the resource's come in the same order as the resource's own.
    private static func companion(ofResources field: Int, _ known: (kind: CustomFieldKind, number: Int)) -> Int? {
        if known.kind == .outlineCode { return nil }
        if known.kind == .text, known.number <= 5 { return 0x0F40_0058 + known.number - 1 }
        return 0x0F40_0000 + field - (field >= 166 ? 7 : 4)
    }

    /// Its row among the definitions of its own table, or among the assignments'.
    func row(ofAssignments: Bool = false, list: [UInt8]?) -> [UInt8] {
        let own = ofAssignments ? companion ?? field : field, other = ofAssignments ? field : companion ?? 0xFFFF_FFFF
        // Whether it has a list to choose from. An outline code always has.
        let isList = list != nil && (ofAssignments || !isOutlineCode)
        var out: [UInt8] = .joined(.le32(own), .le32(ofAssignments ? companionType : type), .le32(other), .le32(kind), .le32(isList ? 1 : 0))
        out += [0xB7, 0x39, 0x00, 0x00, 0xBE, 0x8B, 0xEB, 0x4C, 0x82, 0xC4, 0xFA, 0x8C]
        out += [UInt8(own >> 24 & 255), UInt8(own >> 16 & 255), UInt8(own >> 8 & 255), UInt8(own & 255)]
        out += list ?? .zeros(16)
        return out + .zeros(CustomFieldBlock.rowLength - out.count)
    }
}

/// A table's custom fields: the names they were given, two lists PlanEngine doesn't know, and a
/// row for each field that has a name, a formula or a lookup list.
struct CustomFieldBlock {
    static let rowLength = 88

    /// The names by field. In some files a few are empty.
    private var texts: [(fieldID: Int, alias: String)] = []
    var names: [(fieldID: Int, alias: String)] { texts.filter { !$0.alias.isEmpty } }
    private var rows: [[UInt8]] = []
    /// The names' part as the file has it, until one of them changes.
    private var namesAsRead: [UInt8]?
    private var others: [UInt8] = .joined(.le32(8), .le32(8), .le32(0), .le32(8), .le32(8), .le32(0))
    /// Whether all of it was read. Only then can it be written again without losing anything.
    private(set) var isWhole = false

    init() {}

    init(_ file: MPPFile, _ table: PlanTable) {
        self.init(file.container.stream(MPPFile.project, table.name, "Props").flatMap { PropertyStream($0)[ProjectKey.customFields] })
    }

    init(_ bytes: Bytes?) {
        guard let bytes else { return }
        var at = 0, isComplete = true
        for section in 0..<3 {
            guard let size = bytes.u32(at), size + 4 <= bytes.count - at else { return }
            if section == 0 {
                let part = bytes.part(at + 4, size), count = part.u32(4) ?? 0
                for index in 0..<min(count, size / 8) {
                    guard let field = part.u32(8 + index * 8), let offset = part.u32(12 + index * 8), offset > 0 else { break }
                    texts.append((field, part.text(offset)))
                }
                isComplete = texts.count == count
                namesAsRead = bytes.part(0, 4 + size).array
            }
            at += 4 + size
        }
        others = bytes.part(namesAsRead?.count ?? 0, at - (namesAsRead?.count ?? 0)).array
        let count = bytes.u32(at) ?? 0
        for index in 0..<min(count, bytes.count / CustomFieldBlock.rowLength) {
            let row = bytes.part(at + 8 + index * CustomFieldBlock.rowLength, CustomFieldBlock.rowLength)
            guard row.count == CustomFieldBlock.rowLength else { break }
            rows.append(row.array)
        }
        isWhole = isComplete && rows.count == count && at + 8 + count * CustomFieldBlock.rowLength == bytes.count
    }

    private static func field(_ row: [UInt8]) -> Int { Bytes(row).u32(0) ?? 0 }
    private static func list(_ row: [UInt8]) -> [UInt8]? {
        let list = Array(row[36..<52])
        return list.contains { $0 != 0 } ? list : nil
    }

    /// The fields that have a definition.
    var fields: [Int] { rows.map(CustomFieldBlock.field) }

    /// The lookup list of each field that has one.
    var lists: [Int: [UInt8]] { Dictionary(rows.compactMap { row in CustomFieldBlock.list(row).map { (CustomFieldBlock.field(row), $0) } }, uniquingKeysWith: { _, last in last }) }

    /// Gives a field another name, or none.
    mutating func name(_ field: Int, _ name: String?) {
        guard names.first(where: { $0.fieldID == field })?.alias != name else { return }
        texts.removeAll { $0.fieldID == field }
        if let name { texts.insert((field, name), at: texts.firstIndex { $0.fieldID > field } ?? texts.count) }
        namesAsRead = nil
    }

    /// Adds a field's row. One that is there already gets only its lookup list.
    mutating func define(_ row: [UInt8]) {
        let field = CustomFieldBlock.field(row)
        if let place = rows.firstIndex(where: { CustomFieldBlock.field($0) == field }) {
            guard CustomFieldBlock.list(rows[place]) != CustomFieldBlock.list(row) else { return }
            rows[place].put(Array(row[16..<18]), at: 16)
            // With the list goes which of its values a new task has.
            rows[place].put(Array(row[36..<68]), at: 36)
        } else {
            rows.insert(row, at: rows.firstIndex { CustomFieldBlock.field($0) > field } ?? rows.count)
        }
    }

    mutating func remove(_ field: Int) { rows.removeAll { CustomFieldBlock.field($0) == field } }

    func bytes() -> [UInt8] {
        var out = namesAsRead ?? []
        if namesAsRead == nil {
            var index: [UInt8] = [], text: [UInt8] = []
            for (field, name) in texts {
                index += [UInt8].le32s(field, 8 + texts.count * 8 + text.count)
                text += .text(name)
            }
            let size = 8 + index.count + text.count
            out = .joined(.le32(size), .le32(size), .le32(texts.count), index, text)
        }
        return .joined(out, others, .le32(rows.count), .le32(rows.count * CustomFieldBlock.rowLength), rows.flatMap { $0 })
    }
}

/// Which field of assignments goes with each custom field of tasks (setting `0x24013C5`): two
/// lists, the first with fields of Project Server.
struct CompanionFields {
    private var others: [UInt8] = .le32(0), pairs: [UInt8] = []

    init() {}

    /// Nil if there is more to it than that.
    init?(_ bytes: Bytes?) {
        guard let bytes, let first = bytes.u32(0), first < bytes.count / 8, let second = bytes.u32(4 + 8 * first), 8 + 8 * (first + second) == bytes.count else { return nil }
        others = bytes.part(0, 4 + 8 * first).array
        pairs = bytes.part(8 + 8 * first, 8 * second).array
    }

    mutating func add(_ field: Int, _ companion: Int) {
        let pair = [UInt8].le32(field) + .le32(companion)
        if !stride(from: 0, to: pairs.count, by: 8).contains(where: { Array(pairs[$0..<($0 + 8)]) == pair }) { pairs += pair }
    }

    func bytes() -> [UInt8] { .joined(others, .le32(pairs.count / 8), pairs) }
}

/// The shape of each lookup list's entries (setting `0x240138C`): for every level what it is made of, how long and what comes after it.
struct LookupShapes {
    private var lists: [(guid: [UInt8], levels: [UInt8], tail: [UInt8])] = [(GUIDText.top, [], [])]
    private static let levelLength = 12

    init() {}

    /// Nil if there is more to it than that.
    init?(_ bytes: Bytes?) {
        guard let bytes, let count = bytes.u32(0) else { return nil }
        lists = []
        var at = 4
        for _ in 0..<min(count, bytes.count / 20) {
            guard let levels = bytes.u32(at + 16), levels < 100 else { return nil }
            let length = levels * LookupShapes.levelLength, tail = levels > 0 ? 6 : 0
            guard at + 20 + length + tail <= bytes.count else { return nil }
            lists.append((bytes.part(at, 16).array, bytes.part(at + 20, length).array, bytes.part(at + 20 + length, tail).array))
            at += 20 + length + tail
        }
        if lists.count != count || at != bytes.count { return nil }
    }

    /// Makes room for so many levels, new ones for any letters with a dot before the next.
    mutating func set(_ list: [UInt8], levels: Int) {
        let place = lists.firstIndex { $0.guid == list } ?? lists.count
        if place == lists.count { lists.append((list, [], [])) }
        while lists[place].levels.count < levels * LookupShapes.levelLength { lists[place].levels += .joined(.le32(3), .le32(0x2E), .le32(0)) }
        // Other values than the list's can be typed in, too.
        if lists[place].tail.isEmpty { lists[place].tail = [4, 1, 0, 0, 0, 0] }
    }

    mutating func remove(_ gone: Set<[UInt8]>) { lists.removeAll { gone.contains($0.guid) } }

    func bytes() -> [UInt8] { lists.reduce(into: .le32(lists.count)) { $0 += .joined($1.guid, .le32($1.levels.count / LookupShapes.levelLength), $1.levels, $1.tail) } }
}

/// All a file says of its custom fields besides the values of their lists.
struct CustomFieldSettings {
    static let calculations = 0x240_1390, companions = 0x240_13C5, shapes = 0x240_138C

    var tasks = CustomFieldBlock(), resources = CustomFieldBlock(), assignments = CustomFieldBlock()
    var companions = CompanionFields(), shapes = LookupShapes()
    /// The formulas, the roll-ups and the graphical indicators.
    var calculations = FieldCalculations()

    init() {}

    /// Nil if some of it isn't as in every file so far, so that it can't be written again.
    init?(_ file: MPPFile) {
        guard let companions = CompanionFields(file.settings[CustomFieldSettings.companions]), let shapes = LookupShapes(file.settings[CustomFieldSettings.shapes]),
              let calculations = FieldCalculations(file.settings[CustomFieldSettings.calculations]) else { return nil }
        tasks = CustomFieldBlock(file, .tasks)
        resources = CustomFieldBlock(file, .resources)
        assignments = CustomFieldBlock(file, .assignments)
        guard tasks.isWhole, resources.isWhole, assignments.isWhole else { return nil }
        self.companions = companions
        self.shapes = shapes
        self.calculations = calculations
    }

    /// The names and definitions of a field, by the table it is of.
    subscript(_ field: Int) -> CustomFieldBlock {
        get { field < CustomFieldID.resourceBase ? tasks : resources }
        set { if field < CustomFieldID.resourceBase { tasks = newValue } else { resources = newValue } }
    }

    var lists: [Int: [UInt8]] { tasks.lists.merging(resources.lists) { first, _ in first } }

    /// Defines a field that has a name, a formula or a list, for assignments too.
    mutating func define(_ field: Int, list: [UInt8]?) {
        guard let definition = CustomFieldDefinition(field) else { return }
        self[field].define(definition.row(list: list))
        guard let companion = definition.companion else { return }
        assignments.define(definition.row(ofAssignments: true, list: list))
        // Only tasks' fields are in this list.
        if field < CustomFieldID.resourceBase { companions.add(field, companion) }
    }

    mutating func remove(_ field: Int) {
        self[field].remove(field)
        if let companion = CustomFieldDefinition(field)?.companion { assignments.remove(companion) }
    }
}

/// The lookup lists of outline codes, from Project XML's `OutlineCodes`.
struct OutlineCodeWriter {
    /// A value of a list, by the list's GUID and its own.
    struct Entry: Hashable { var list: [UInt8], guid: [UInt8] }
    struct Value { var uid: Int, parent: Int, level: Int, name: String, description: String, entry: Entry }

    private(set) var lists: [Int: [UInt8]] = [:]
    private(set) var aliases: [Int: String] = [:]
    private(set) var values: [Value] = []
    private var numbers: [[UInt8]: Int] = [:]

    /// `known` has the numbers of the values that are in the file already, and `top` is that of the row above every list.
    init(_ definitions: [XMLItem], numbered known: [Entry: Int] = [:], under top: Int = 0) {
        var next = max(top, known.values.max() ?? 0) + 1
        for definition in definitions.flatMap({ $0.children(named: "OutlineCode") }) {
            guard let field = definition.int("FieldID"), CustomFieldID.field(field)?.kind == .outlineCode else { continue }
            let list = GUIDText.own(definition.string("Guid"))
            lists[field] = list
            if let alias = definition.string("Alias"), !alias.isEmpty { aliases[field] = alias }
            // Every value in the file has a number of its own, whichever list it is in.
            var uids: [Int: Int] = [:], above: [Int: Int] = [:], own: [(item: XMLItem, uid: Int, guid: [UInt8])] = []
            for item in definition.child("Values")?.children(named: "Value") ?? [] {
                let guid = GUIDText.own(item.string("FieldGUID")), id = item.int("ValueID") ?? -1
                guard numbers[guid] == nil else { continue }
                let uid = known[Entry(list: list, guid: guid)] ?? next
                next = max(next, uid + 1)
                numbers[guid] = uid
                uids[id] = uid
                above[id] = item.int("ParentValueID")
                own.append((item, uid, guid))
            }
            for (item, uid, guid) in own {
                var level = 1, parent = item.int("ParentValueID")
                while let up = parent, uids[up] != nil, level < 100 {
                    level += 1
                    parent = above[up]
                }
                values.append(Value(uid: uid, parent: item.int("ParentValueID").flatMap { uids[$0] } ?? top, level: level, name: item.text("Value") ?? "",
                                    description: item.text("Description") ?? "", entry: Entry(list: list, guid: guid)))
            }
        }
    }

    /// How many levels each list has.
    var levels: [[UInt8]: Int] { Dictionary(lists.values.map { ($0, 1) } + values.map { ($0.entry.list, $0.level) }, uniquingKeysWith: max) }

    /// The number the file gives the value with this GUID.
    func number(_ guid: [UInt8]) -> Int? { numbers[guid] }

    /// A row's codes: which field, and the value chosen for it.
    static func choices(_ items: [XMLItem], base: Int) -> [(field: Int, guid: [UInt8])] {
        items.compactMap { item in
            guard let field = item.int("FieldID"), CustomFieldID.field(field)?.kind == .outlineCode,
                  let guid = item.string("ValueGUID").flatMap(GUIDText.bytes) else { return nil }
            return (field - base, guid)
        }
    }

    /// What a field has for a value from its list.
    static func choice(_ uid: Int, _ guid: [UInt8]) -> [UInt8] { .joined([1, 7], .le32(uid), guid, .zeros(4)) }

    /// The top of every list, laid out as `map` says.
    static func top(_ map: FieldMap) -> RowBuilder {
        var top = RowBuilder(map)
        top.set(OutlineCodeField.alwaysOn, true)
        top.set(OutlineCodeField.parent, -1)
        top.set(OutlineCodeField.guid, bytes: GUIDText.own(nil))
        top.set(OutlineCodeField.list, bytes: GUIDText.top)
        top.set(OutlineCodeField.position, bytes: .le(0))
        return top
    }

    static func row(_ value: Value, _ map: FieldMap) -> RowBuilder {
        var out = RowBuilder(map)
        out.set(OutlineCodeField.alwaysOn, true)
        out.set(OutlineCodeField.isValue, true)
        out.set(OutlineCodeField.uid, value.uid)
        out.set(OutlineCodeField.level, value.level)
        out.set(OutlineCodeField.parent, value.parent)
        out.set(OutlineCodeField.guid, bytes: value.entry.guid)
        out.set(OutlineCodeField.type, 21)
        out.set(OutlineCodeField.list, bytes: value.entry.list)
        out.set(OutlineCodeField.name, bytes: .text(value.name))
        out.set(OutlineCodeField.description, value.description)
        return out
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
        lists = CustomFieldBlock(file, .tasks).lists
        lists.merge(CustomFieldBlock(file, .resources).lists) { first, _ in first }
        let table = file.outlineCodes
        for short in table.rows {
            guard let uid = short.int(OutlineCodeField.uid) else { continue }
            let row = table.row(short, uid: uid)
            guard let parent = row.int(OutlineCodeField.parent), let guid = row.guid(OutlineCodeField.guid), let list = row.guid(OutlineCodeField.list),
                  let value = row.own[OutlineCodeField.name] else { continue }
            values.append(Value(uid: uid, parent: parent, guid: guid, list: list, own: value, name: value.text(), description: row.text(OutlineCodeField.description) ?? ""))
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
