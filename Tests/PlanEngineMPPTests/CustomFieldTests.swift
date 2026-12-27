// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine
import XCTest
@testable import PlanEngineMPP

/// Names, lists, formulas and roll-ups of custom fields, in new files and in files that are saved over (docs/MPP.md, 4.5 and 5).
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

    /// The setting with formulas, roll-ups and indicators, made by hand: each field's flags, its formula and the criteria of its indicators for tasks,
    /// for summary tasks and for the project.
    private func calculations(_ fields: [(field: Int, flags: Int, formula: String?, criteria: [[UInt8]])]) -> [UInt8] {
        var index: [UInt8] = [], entries: [UInt8] = []
        for (field, flags, formula, criteria) in fields {
            // Project fills up the formula to eight bytes with whatever was there.
            var text = formula.map { [UInt8].text($0) } ?? []
            while text.count % 8 != 0 { text.append(0xCD) }
            var ends = Array(repeating: 36 + text.count, count: 4)
            for part in criteria { ends.append((ends.last ?? 0) + part.count) }
            index += .le32s(field, 8 + 8 * fields.count + entries.count)
            entries += .le32s(flags, 0xFFFF_FFFF)
            for end in ends { entries += .le32(end) }
            entries += text + criteria.flatMap { $0 }
        }
        return .joined(.le32(8 + index.count + entries.count), .le32(fields.count), index, entries)
    }

    /// An indicator for a value: which picture, and a test with one text.
    private func indicator(_ picture: Int, _ text: String) -> [UInt8] { .joined(.le32s(picture, 1001, 1), .le16(8), .text(text)) }

    private func calculations(_ data: Data) throws -> [Int: FieldCalculation] { try fields(data).calculations.calculations }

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
        project.resources[0].customValues[own[0]] = CustomValue("1")
        func isOn(_ data: Data) throws -> [[Bool?]] {
            let tasks = try MadeUpFile.rows(data, .tasks), people = try MadeUpFile.rows(data, .resources)
            return [1, 2].map { uid in [72, 73, 659, 969].map { tasks[uid]?.flag($0) } } + [[127, 128, 507].map { people[1]?.flag($0) }]
        }
        let file = try MadeUpFile(project)
        XCTAssertEqual(try isOn(file.data), [[true, false, true, true], [false, true, false, false], [true, false, true]])
        XCTAssertEqual(try isOn(over(file, plan())), [[false, false, false, false], [false, false, false, false], [false, false, false]])
    }

    // MARK: Formulas

    func testFormulasRollUpsAndIndicatorsComeBackAsTheyWere() throws {
        let person = CustomFieldID.resources(.number)[2]
        // A formula with indicators, a list, a roll-up with indicators for the project alone, and a formula of a person's field for summary tasks too.
        let made = calculations([
            (text1, 0x1F, "[MSPJ188743694] & \"!\"", [indicator(3, "Dig!"), [], []]), (text2, 0x1_002D, nil, [[], [], []]),
            (number1, 0x304D, nil, [[], [], indicator(12, "8")]), (person, 0x9D, "[MSPJ205520909]/60", [[], [], []]),
        ])
        let read = try XCTUnwrap(FieldCalculations(Bytes(made)))
        XCTAssertEqual(read.bytes(), made)
        XCTAssertEqual(read.calculations, [
            text1: try XCTUnwrap(FieldCalculation(formula: "[MSPJ188743694] & \"!\"", summaries: .none)), number1: try XCTUnwrap(FieldCalculation(formula: nil, summaries: .rollUp(.sum))),
            person: try XCTUnwrap(FieldCalculation(formula: "[MSPJ205520909]/60", summaries: .formula)),
        ])
        XCTAssertEqual(FieldCalculations(Bytes(FieldCalculations().bytes()))?.calculations, [:])
        // Something is missing or somewhere else, so it can't be written again.
        for cut in [1, 40, made.count - 20] { XCTAssertNil(FieldCalculations(Bytes(Array(made.dropLast(cut))))) }
        var moved = made
        moved[12] += 8
        XCTAssertNil(FieldCalculations(Bytes(moved)))
        XCTAssertNil(FieldCalculations(nil))
    }

    func testAChangedFormulaKeepsTheIndicators() throws {
        let sign = indicator(3, "9")
        var fields = try XCTUnwrap(FieldCalculations(Bytes(calculations([(text1, 0x1_002F, nil, [sign, sign, []]), (number1, 0x1F, "[MSPJ188743712]*2", [sign, [], []])]))))
        fields.set(number1, FieldCalculation(formula: "[MSPJ188743712]*20", summaries: .rollUp(.averageOfFirstLevel)))
        // Nobody chooses from a list where a formula says what the value is.
        fields.set(text1, FieldCalculation(formula: "\"A\"", summaries: .formula))
        fields.set(text2, FieldCalculation(formula: nil, summaries: .rollUp(.maximum)))
        XCTAssertEqual(fields.bytes(), calculations([
            (text1, 0x9F, "\"A\"", [sign, sign, []]), (text2, 0x4D, nil, [[], [], []]), (number1, 0x505F, "[MSPJ188743712]*20", [sign, [], []]),
        ]).withoutRests)
        for field in [text1, text2, number1] { fields.set(field, nil) }
        XCTAssertEqual(fields.bytes(), calculations([(text1, 0x0F, nil, [sign, sign, []]), (number1, 0x0F, nil, [sign, [], []])]))
    }

    /// The names of the fields become their numbers, as Project saves them, also those that people gave to custom fields.
    func testFormulasOfTasksAndPeopleInANewFile() throws {
        let cost = CustomFieldID.resources(.cost)[0], duration = CustomFieldID.tasks(.duration)[2]
        var project = plan([number1: "Pages"])
        project.customFields[0].formula = "[Work]/[Minutes Per Day]"
        project.customFields += [
            CustomField(fieldID: text1, name: "Text1", formula: "[name] & \" [Pages] \" & [pages]", summaries: .formula),
            CustomField(fieldID: duration, name: "Duration3", summaries: .rollUp(.sum)),
            CustomField(fieldID: cost, name: "Cost1", alias: "Bonus", formula: "[Cost]*[Max Units] + [Nothing Like That]"),
        ]
        project.resources[0].customValues[cost] = CustomValue("1250")
        let data = try MPPWriter.data(project, template: RoundTripTests.blank)
        XCTAssertEqual(try calculations(data), [
            number1: try XCTUnwrap(FieldCalculation(formula: "[MSPJ188743680]/[MSPJ37748765]", summaries: .none)),
            text1: try XCTUnwrap(FieldCalculation(formula: "[MSPJ188743694] & \" [Pages] \" & [MSPJ188743767]", summaries: .formula)),
            duration: try XCTUnwrap(FieldCalculation(formula: nil, summaries: .rollUp(.sum))),
            cost: try XCTUnwrap(FieldCalculation(formula: "[MSPJ205520908]*[MSPJ205520900] + [Nothing Like That]", summaries: .none)),
        ])
        // Every one of them is defined, for assignments as well.
        let now = try fields(data)
        XCTAssertEqual(now.tasks.fields, [text1, number1, duration])
        XCTAssertEqual(now.resources.fields, [cost])
        XCTAssertEqual(now.assignments.fields.count, 4)

        let after = try MPPReader.read(data).project
        XCTAssertEqual(after.customFields.map(\.fieldID), [text1, number1, duration, cost])
        XCTAssertEqual(after.customFields.map(\.alias), ["", "Pages", "", "Bonus"])
        XCTAssertEqual(after.customFields.map(\.summaries), [.formula, .none, .rollUp(.sum), .none])
        XCTAssertEqual(after.customFields.map { $0.formula.map { Formula.withNames($0) } }, [
            "[Name] & \" [Pages] \" & [Number1]", "[Work]/[Minutes Per Day]", nil, "[Cost]*[Max Units] + [Nothing Like That]",
        ])
        XCTAssertEqual(after.resources[0].customValues, [cost: CustomValue("1250")])
    }

    /// An .mpp file has the month first wherever it was saved. In Project's XML they are as that computer shows dates.
    func testDatesInFormulasHaveTheMonthFirst() throws {
        // The thirteenth of January can only be read one way.
        let formula = "IIf([MSPJ188744965]<#5/1/2026#, \"#5/1/2026#\", #1/13/2026#)"
        var project = plan()
        project.customFields = [CustomField(fieldID: text1, name: "Text1", formula: "IIf([Start]<#5/1/2026#, \"#5/1/2026#\", #13/1/2026#)")]
        project.reschedule()
        XCTAssertEqual(project.tasks[0].customValues[text1]?.value, "#5/1/2026#")
        let data = try MPPWriter.data(project, template: RoundTripTests.blank)
        XCTAssertEqual(try calculations(data)[text1]?.formula, formula)
        let read = try MPPReader.read(data).project
        XCTAssertEqual(read.customFields.map(\.formula), [formula])
        let xml = MSPDIWriter.data(read)
        XCTAssertTrue(String(decoding: xml, as: UTF8.self).contains("&lt;#2026-05-01#,"))
        for region in [Region.dayFirst, .monthFirst] {
            XCTAssertEqual(try MSPDIReader.read(xml, region: region).project.customFields.map(\.formula), [formula])
        }
    }

    func testDurationsOfLessThanNothing() throws {
        let fields = CustomFieldID.tasks(.duration), person = CustomFieldID.resources(.duration)[1]
        var project = plan()
        project.customFields = [CustomField(fieldID: fields[0], name: "Duration1", formula: "[Duration]-2*480")]
        project.tasks[0].customValues[fields[1]] = CustomValue("PT-1H-30M0S", durationFormat: 7)
        project.resources[0].customValues[person] = CustomValue("PT0H-6M0S", durationFormat: 7)
        project.reschedule()
        XCTAssertEqual(project.tasks[0].customValues[fields[0]]?.value, "PT-8H0M0S")
        let data = try MPPWriter.data(project, template: RoundTripTests.blank)
        for data in [data, try MPPWriter.data(project, over: data, template: RoundTripTests.blank)] {
            let read = try MPPReader.read(data).project
            XCTAssertEqual(read.tasks[0].customValues.mapValues(\.value), [fields[0]: "PT-8H0M0S", fields[1]: "PT-1H-30M0S"])
            XCTAssertEqual(read.resources[0].customValues.mapValues(\.value), [person: "PT0H-6M0S"])
        }
    }

    func testDurationsKeepTheirUnits() throws {
        // As Project XML numbers them: the plan's own, minutes, hours, days, elapsed and not, up to months, and days that are only estimated.
        let units = [-1, 3, 5, 7, 8, 9, 10, 11, 12, 39]
        var project = plan()
        for (index, unit) in units.enumerated() {
            project.tasks[0].customValues[CustomFieldID.tasks(.duration)[index]] = CustomValue("PT\(index + 1)H0M0S", durationFormat: unit)
            project.resources[0].customValues[CustomFieldID.resources(.duration)[index]] = CustomValue("PT\(index + 1)H30M0S", durationFormat: unit)
        }
        let data = try MPPWriter.data(project, template: RoundTripTests.blank)
        for data in [data, try MPPWriter.data(project, over: data, template: RoundTripTests.blank)] {
            let read = try MPPReader.read(data).project
            XCTAssertEqual(read.tasks[0].customValues, project.tasks[0].customValues)
            XCTAssertEqual(read.resources[0].customValues, project.resources[0].customValues)
        }
        // Another unit for the same length is a change, and one with none is in days.
        project.tasks[0].customValues = [CustomFieldID.tasks(.duration)[0]: CustomValue("PT1H0M0S", durationFormat: 5), CustomFieldID.tasks(.duration)[1]: CustomValue("PT2H0M0S")]
        let read = try MPPReader.read(MPPWriter.data(project, over: data, template: RoundTripTests.blank)).project
        XCTAssertEqual(read.tasks[0].customValues.sorted { $0.key < $1.key }.map(\.value.durationFormat), [5, 7])
    }

    /// Formulas can use them, as [Created].
    func testWhenPeopleAndTheirWorkWereAdded() throws {
        var project = plan()
        project.assignments = [Assignment(uid: 1, taskUID: 2, resourceUID: 1)]
        project.reschedule()
        project.tasks[0].passThrough.set("CreateDate", "2026-02-20T09:15:00", in: .task)
        project.resources[0].passThrough.set("CreationDate", "2026-02-21T10:30:00", in: .resource)
        project.assignments[0].passThrough.set("CreationDate", "2026-02-22T11:45:00", in: .assignment)
        let data = try MPPWriter.data(project, template: RoundTripTests.blank), read = try MPPReader.read(data).project
        XCTAssertEqual(read.tasks[0].passThrough.value("CreateDate"), "2026-02-20T09:15:00")
        XCTAssertEqual(read.resources[0].passThrough.value("CreationDate"), "2026-02-21T10:30:00")
        XCTAssertEqual(read.assignments[0].passThrough.value("CreationDate"), "2026-02-22T11:45:00")
        let again = try MPPReader.read(MPPWriter.data(read, over: data, template: RoundTripTests.blank)).project
        XCTAssertEqual(again.resources, read.resources)
        XCTAssertEqual(again.assignments, read.assignments)
    }

    // MARK: Saving over a file

    func testARenamedFieldKeepsItsListAndItsFormula() throws {
        var file = try MadeUpFile(plan([text1: "Region", number1: "Pages"], regions: ["North", "South"]))
        try file.addList(text1, regions, [(4, "North", guid(4)), (5, "South", guid(5))])
        let formula = calculations([(number1, 0x1F, "[MSPJ188743712]*2", [indicator(3, "9"), [], []])])
        file.setSetting(CustomFieldSettings.calculations, formula)
        var project = try MPPReader.read(file.data).project
        XCTAssertEqual(project.customFields.map(\.formula), [nil, "[MSPJ188743712]*2"])
        let same = try fields(over(file, project))
        XCTAssertEqual(same.tasks.bytes(), try fields(file.data).tasks.bytes())
        XCTAssertEqual(same.calculations.bytes(), formula)

        project.customFields[0].alias = "Area"
        project.customFields[1].alias = "Sheets"
        project.customFields.append(CustomField(fieldID: text2, name: "Text2", alias: "Paper"))
        let data = try over(file, project), now = try fields(data)
        XCTAssertEqual(names(now.tasks), [text1: "Area", text2: "Paper", number1: "Sheets"])
        XCTAssertEqual(now.tasks.lists, [text1: regions])
        XCTAssertEqual(now.calculations.bytes(), formula)
        XCTAssertEqual(try MadeUpFile.rows(data, .outlineCodes).keys.sorted(), [0, 4, 5])
        XCTAssertEqual(Set(try MPPReader.read(data).project.customFields.map(\.alias)), ["Area", "Paper", "Sheets"])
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

    /// Its unit is on the list. What stands in the task's own place for it then means nothing.
    func testADurationFromAListHasItsUnit() throws {
        let field = CustomFieldID.tasks(.duration)[0]
        var made = plan()
        made.tasks[0].customValues[field] = CustomValue("PT8H0M0S", durationFormat: 5)
        var file = try MadeUpFile(made)
        try file.addList(field, regions, [(4, "", guid(4))])
        try file.setOwn(.outlineCodes, 4, OutlineCodeField.name, .joined(.le32(48_000), [9, 0]))
        try file.setOwn(.tasks, 1, field - CustomFieldID.taskBase, OutlineCodeWriter.choice(4, guid(4)))
        XCTAssertEqual(try MPPReader.read(file.data).project.tasks[0].customValues[field], CustomValue("PT80H0M0S", durationFormat: 9))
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
        let formula = calculations([(number1, 0x1D, "[MSPJ188743712]*2", [[], [], []])])
        file.setSetting(CustomFieldSettings.calculations, formula)
        var other = plan([text1: "Client"], regions: ["North"])
        for index in other.tasks.indices { other.tasks[index].name += " something else" }
        var data = try over(file, other)
        XCTAssertEqual(names(try fields(data).tasks), [text1: "Client", text2: "Paper", number1: "Pages"])
        XCTAssertEqual(try fields(data).tasks.lists, [:])
        XCTAssertEqual(try MadeUpFile.rows(data, .outlineCodes).count, 1)
        XCTAssertEqual(try MadeUpFile.rows(data, .tasks)[1]?.own[text1 - CustomFieldID.taskBase]?.array, .text("North"))
        // Nobody would want its numbers worked out by a formula they never saw.
        XCTAssertEqual(try fields(data).calculations.bytes(), formula)
        other.tasks[0].customValues[number1] = CustomValue("5")
        data = try over(file, other)
        XCTAssertEqual(try calculations(data), [:])
        XCTAssertEqual(names(try fields(data).tasks), [text1: "Client", text2: "Paper"])
    }
}

private extension [UInt8] {
    /// The same with zeros where Project leaves whatever was there, as PlanEngine writes a new formula.
    var withoutRests: [UInt8] { map { $0 == 0xCD ? 0 : $0 } }
}
