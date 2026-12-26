// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PlanEngine
import XCTest
@testable import PlanEngineMPP

/// Names, lists and formulas of custom fields, in new files and in files that are saved over (docs/MPP.md, 4.5 and 5).
final class CustomFieldTests: XCTestCase {
    private let text1 = CustomFieldID.tasks(.text)[0], text2 = CustomFieldID.tasks(.text)[1], number1 = CustomFieldID.tasks(.number)[0]
    private let code1 = CustomFieldID.tasks(.outlineCode)[0], personCode = CustomFieldID.resources(.outlineCode)[1]
    private let regions = Array(repeating: UInt8(7), count: 16)

    private func guid(_ number: Int) -> [UInt8] { [UInt8].le32s(number, 1, 2, 3) }

    /// Three tasks and a person. `regions` has the first text field of each task.
    private func plan(_ names: [Int: String] = [:], regions: [String] = []) -> Project {
        var project = Project(name: "Brochure", startDate: WallTime(year: 2026, month: 3, day: 2, hour: 8))
        project.tasks = [PlanTask(uid: 1, name: "Draft"), PlanTask(uid: 2, name: "Check"), PlanTask(uid: 3, name: "Print")]
        for (index, region) in regions.enumerated() where !region.isEmpty { project.tasks[index].customValues[text1] = CustomValue(region) }
        project.resources = [Resource(uid: 1, name: "Ann")]
        project.customFields = names.sorted { $0.key < $1.key }.map { CustomField(fieldID: $0.key, name: CustomFieldID.name($0.key) ?? "", alias: $0.value) }
        project.reschedule()
        return project
    }

    /// A list of values for an outline code, each with its number, the one it is under and its text.
    private func setList(_ field: Int, alias: String, _ list: [UInt8], _ values: [(id: Int, under: Int, name: String)], in project: inout Project) {
        let codes = project.passThrough.elements("OutlineCodes").flatMap { $0.children(named: "OutlineCode") }.filter { $0.int("FieldID") != field }
        let own = XMLItem("OutlineCode", children: [
            .leaf("Guid", GUIDText.text(list)), .leaf("FieldID", field), .leaf("Alias", alias),
            XMLItem("Values", children: values.map { value in
                XMLItem("Value", children: [.leaf("ValueID", value.id), .leaf("FieldGUID", GUIDText.text(guid(value.id))), .leaf("Type", 21), .leaf("ParentValueID", value.under), .leaf("Value", value.name)])
            }),
        ])
        project.passThrough.set("OutlineCodes", [XMLItem("OutlineCodes", children: codes + [own])], in: .project)
    }

    private func over(_ file: MadeUpFile, _ project: Project) throws -> Data { try MPPWriter.data(project, over: file.data, template: RoundTripTests.blank) }
    private func fields(_ data: Data) throws -> CustomFieldSettings { try XCTUnwrap(CustomFieldSettings(MPPFile([UInt8](data)))) }
    private func names(_ block: CustomFieldBlock) -> [Int: String] { Dictionary(uniqueKeysWithValues: block.names.map { ($0.fieldID, $0.alias) }) }

    /// Formulas as a file has them, though nothing that Project could work out.
    private func formulas(_ ids: [Int]) -> [UInt8] { .joined(.le32(8 + 8 * ids.count + 4), .le32(ids.count), ids.flatMap { [UInt8].le32s($0, 8 + 8 * ids.count) }, .le32(0x1234_5678)) }

    // MARK: How they are kept

    func testDefinitionsComeBackAsTheyWere() throws {
        // Names in no order, one of them empty, and more in the two parts that aren't known.
        let texts = [UInt8].text("Region") + .text("") + .text("Colour")
        let entries = [UInt8].le32s(text2, 32, text1, 46, number1, 48), size = 8 + entries.count + texts.count
        let row = try XCTUnwrap(CustomFieldDefinition(text1)).row(list: regions)
        let bytes: [UInt8] = .joined(.le32(size), .le32(size), .le32(3), entries, texts, .le32s(12, 12, 0, 7), .le32s(8, 8, 0), .le32(1), .le32(88), row)
        var block = CustomFieldBlock(Bytes(bytes))
        XCTAssertTrue(block.isWhole)
        XCTAssertEqual(names(block), [text2: "Region", number1: "Colour"])
        XCTAssertEqual(block.lists, [text1: regions])
        XCTAssertEqual(block.bytes(), bytes)
        block.name(number1, "Colour")
        XCTAssertEqual(block.bytes(), bytes)
        block.name(number1, "Shade")
        block = CustomFieldBlock(Bytes(block.bytes()))
        XCTAssertTrue(block.isWhole)
        XCTAssertEqual(names(block), [text2: "Region", number1: "Shade"])
        // Something is missing, so it can't be written again.
        for cut in [1, 89, bytes.count - 20] { XCTAssertFalse(CustomFieldBlock(Bytes(Array(bytes.dropLast(cut)))).isWhole) }
        XCTAssertFalse(CustomFieldBlock(nil).isWhole)

        let shapes: [UInt8] = .joined(.le32(2), GUIDText.top, .le32(0), regions, .le32(1), .le32s(3, 0x2E, 0), [5, 1, 0, 0, 2, 0])
        XCTAssertEqual(LookupShapes(Bytes(shapes))?.bytes(), shapes)
        XCTAssertNil(LookupShapes(Bytes(shapes + [0])))
        let pairs = [UInt8].le32s(1, 5, 6, 1, 7, 8)
        XCTAssertEqual(CompanionFields(Bytes(pairs))?.bytes(), pairs)
        XCTAssertNil(CompanionFields(Bytes(Array(pairs.dropLast(4)))))
    }

    /// A field with a name, and the one of assignments that goes with it.
    func testAssignmentsHaveTheTypesOfTheirOwnFields() throws {
        func types(_ field: Int) throws -> [Int?] {
            let definition = try XCTUnwrap(CustomFieldDefinition(field))
            return [Bytes(definition.row(list: nil)).u32(4), Bytes(definition.row(ofAssignments: true, list: nil)).u32(4)]
        }
        XCTAssertEqual(try types(CustomFieldID.tasks(.duration)[2]), [3, 0x1D])
        XCTAssertEqual(try types(number1), [5, 5])
        XCTAssertEqual(try types(text1), [8, 8])
    }

    /// New files used to lose the lists of resources' outline codes.
    func testOutlineCodesOfTasksAndResourcesComeBack() throws {
        var project = plan()
        setList(code1, alias: "Part", regions, [(1, 0, "Text"), (2, 1, "Cover"), (3, 0, "Pictures")], in: &project)
        setList(personCode, alias: "Office", guid(99), [(4, 0, "Leeds"), (5, 0, "York")], in: &project)
        func choice(_ field: Int, _ value: Int) -> XMLItem { XMLItem("OutlineCode", children: [.leaf("FieldID", field), .leaf("ValueID", value), .leaf("ValueGUID", GUIDText.text(guid(value)))]) }
        project.tasks[0].passThrough.set("OutlineCode", [choice(code1, 2)], in: .task)
        project.resources[0].passThrough.set("OutlineCode", [choice(personCode, 5)], in: .resource)
        let after = try RoundTripTests.roundTrip(project).project
        let codes = after.passThrough.elements("OutlineCodes").flatMap { $0.children(named: "OutlineCode") }
        XCTAssertEqual(codes.map { $0.int("FieldID") }, [code1, personCode])
        XCTAssertEqual(codes.map { $0.string("Alias") }, ["Part", "Office"])
        XCTAssertEqual(codes.map { $0.child("Values")?.children(named: "Value").map { $0.string("Value") } }, [["Text", "Cover", "Pictures"], ["Leeds", "York"]])
        XCTAssertEqual(after.tasks[0].passThrough.elements("OutlineCode").first?.string("ValueGUID"), GUIDText.text(guid(2)))
        XCTAssertEqual(after.resources[0].passThrough.elements("OutlineCode").first?.string("ValueGUID"), GUIDText.text(guid(5)))
    }

    /// Project has the first flag, and no other, in fields of Project Server's own as well.
    func testFlag1IsEverywhereProjectHasIt() throws {
        let flags = CustomFieldID.tasks(.flag), own = CustomFieldID.resources(.flag)
        var project = plan()
        for index in 0...1 { project.tasks[index].customValues[flags[index]] = CustomValue("1") }
        project.resources[0].passThrough.set("ExtendedAttribute", [XMLItem("ExtendedAttribute", children: [.leaf("FieldID", own[0]), .leaf("Value", "1")])], in: .resource)
        func isOn(_ data: Data) throws -> [[Bool?]] {
            let tasks = try MadeUpFile.rows(data, .tasks), people = try MadeUpFile.rows(data, .resources)
            return [1, 2].map { uid in [72, 73, 659, 969].map { tasks[uid]?.flag($0) } } + [[127, 128, 507].map { people[1]?.flag($0) }]
        }
        let file = try MadeUpFile(project)
        XCTAssertEqual(try isOn(file.data), [[true, false, true, true], [false, true, false, false], [true, false, true]])
        XCTAssertEqual(try isOn(over(file, plan())), [[false, false, false, false], [false, false, false, false], [false, false, false]])
    }

    // MARK: Saving over a file

    func testARenamedFieldKeepsItsListAndItsFormula() throws {
        var file = try MadeUpFile(plan([text1: "Region", number1: "Pages"], regions: ["North", "South"]))
        try file.addList(text1, regions, [(4, "North", guid(4)), (5, "South", guid(5))])
        file.setSetting(CustomFieldSettings.formulas, formulas([number1]))
        var project = try MPPReader.read(file.data).project
        XCTAssertEqual(try fields(over(file, project)).tasks.bytes(), try fields(file.data).tasks.bytes())

        project.customFields = plan([text1: "Area", text2: "Paper"]).customFields
        let data = try over(file, project), now = try fields(data)
        XCTAssertEqual(names(now.tasks), [text1: "Area", text2: "Paper"])
        XCTAssertEqual(now.tasks.lists, [text1: regions])
        XCTAssertEqual(now.formulas, formulas([number1]))
        XCTAssertEqual(try MadeUpFile.rows(data, .outlineCodes).keys.sorted(), [0, 4, 5])
        XCTAssertEqual(try MPPReader.read(data).project.customFields.map(\.alias), ["Area", "Paper"])
    }

    func testAValueOnTheFieldsListIsAChoice() throws {
        var file = try MadeUpFile(plan([text1: "Region"], regions: ["North", "South", "South"]))
        try file.addList(text1, regions, [(4, "North", guid(4)), (5, "South", guid(5))])
        let field = text1 - CustomFieldID.taskBase
        try file.setOwn(.tasks, 1, field, OutlineCodeWriter.choice(4, guid(4)))
        var project = try MPPReader.read(file.data).project
        XCTAssertEqual(project.tasks.map { $0.customValues[text1]?.value }, ["North", "South", "South"])
        func own() throws -> [[UInt8]?] {
            let rows = try MadeUpFile.rows(over(file, project), .tasks)
            return [1, 2, 3].map { rows[$0]?.own[field]?.array }
        }
        // Typed in or chosen, what is there stays as it is.
        XCTAssertEqual(try own(), [OutlineCodeWriter.choice(4, guid(4)), .text("South"), .text("South")])
        for (index, value) in ["South", "North", "East"].enumerated() { project.tasks[index].customValues[text1] = CustomValue(value) }
        XCTAssertEqual(try own(), [OutlineCodeWriter.choice(5, guid(5)), OutlineCodeWriter.choice(4, guid(4)), .text("East")])
        project.tasks[0].customValues = [:]
        XCTAssertEqual(try own()[0], nil)
    }

    func testTheValuesOfAListKeepTheirNumbers() throws {
        var made = plan([text1: "Region"], regions: ["North"])
        setList(code1, alias: "Part", guid(90), [(1, 0, "Text"), (2, 1, "Cover"), (3, 0, "Pictures")], in: &made)
        var file = try MadeUpFile(made)
        try file.addList(text1, regions, [(4, "North", guid(4)), (5, "South", guid(5))])
        for (uid, number) in [(1, 1.0), (2, 2), (3, 3)] { try file.setOwn(.outlineCodes, uid, OutlineCodeField.position, .le(number)) }
        func list(_ data: Data) throws -> [String] {
            try MadeUpFile.rows(data, .outlineCodes).values.filter { $0.guid(OutlineCodeField.list) != GUIDText.top }.sorted { $0.int(OutlineCodeField.row) ?? 0 < $1.int(OutlineCodeField.row) ?? 0 }.map { row in
                "\(row.int(OutlineCodeField.uid) ?? -1) \(row.text(OutlineCodeField.name) ?? "") under \(row.int(OutlineCodeField.parent) ?? -1) at \(Int(row.double(OutlineCodeField.position) ?? -1))"
            }
        }
        var project = try MPPReader.read(file.data).project
        XCTAssertEqual(try list(over(file, project)), try list(file.data))
        // One goes, a new one comes first, and the numbers of the others are still theirs.
        setList(code1, alias: "Part", guid(90), [(9, 0, "Index"), (3, 0, "Pictures"), (1, 0, "Text")], in: &project)
        let data = try over(file, project)
        XCTAssertEqual(try list(data), ["6 Index under 0 at 1", "3 Pictures under 0 at 2", "1 Text under 0 at 3", "4 North under 0 at 1", "5 South under 0 at 2"])
        // The list goes with its field.
        project.passThrough.set("OutlineCodes", [], in: .project)
        let without = try over(file, project)
        XCTAssertEqual(try list(without), ["4 North under 0 at 1", "5 South under 0 at 2"])
        XCTAssertEqual(try fields(without).tasks.lists, [text1: regions])
    }

    /// Another plan in the place of the file's has fields of its own.
    func testAnotherPlanHasItsOwnFields() throws {
        var file = try MadeUpFile(plan([text1: "Region", text2: "Paper", number1: "Pages"], regions: ["North"]))
        try file.addList(text1, regions, [(4, "North", guid(4)), (5, "South", guid(5))])
        file.setSetting(CustomFieldSettings.formulas, formulas([number1]))
        var other = plan([text1: "Client"], regions: ["North"])
        for index in other.tasks.indices { other.tasks[index].name += " something else" }
        var data = try over(file, other)
        XCTAssertEqual(names(try fields(data).tasks), [text1: "Client", text2: "Paper", number1: "Pages"])
        XCTAssertEqual(try fields(data).tasks.lists, [:])
        XCTAssertEqual(try MadeUpFile.rows(data, .outlineCodes).count, 1)
        XCTAssertEqual(try MadeUpFile.rows(data, .tasks)[1]?.own[text1 - CustomFieldID.taskBase]?.array, .text("North"))
        // Nobody would want its numbers worked out by a formula they never saw.
        XCTAssertEqual(try fields(data).withFormulas, [number1])
        other.tasks[0].customValues[number1] = CustomValue("5")
        data = try over(file, other)
        XCTAssertEqual(try fields(data).withFormulas, [])
        XCTAssertEqual(names(try fields(data).tasks), [text1: "Client", text2: "Paper"])
    }
}
