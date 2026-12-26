// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// The definitions of custom fields and the names of fields in formulas (SPEC 5.12).
final class CustomFieldDefinitionTests: XCTestCase {
    private let task = CustomFieldID.taskBase, person = CustomFieldID.resourceBase, project = FieldOwner.project.base

    func testFieldsByNameAndByNumber() {
        for (field, name) in [
            (task + 14, "Name"), (task + 32, "% Complete"), (task + 1286, "Finish"), (task + 546, "Baseline6 Cost"), (task + 1330, "Baseline10 Finish"), (task + 1196, "Baseline3 Deliverable Finish"),
            (task + 87, "Number1"), (task + 416, "Outline Code1"), (person + 4, "Max Units"), (person + 438, "Baseline10 Start"), (person + 768, "Baseline3 Budget Work"), (person + 8, "Text1"),
            (project + 69, "Status Date"),
        ] {
            XCTAssertEqual(FieldNames.name(field), name)
            XCTAssertEqual(FieldNames.number(name.uppercased(), of: FieldOwner(field)!), field, name)
        }
        // Tasks have two fields for some names. Project puts the second into formulas.
        XCTAssertEqual(FieldNames.name(task + 36), "Finish")
        XCTAssertEqual(FieldNames.name(task + 27), "Baseline Duration")
        XCTAssertEqual(FieldNames.number("Baseline Duration", of: .task), task + 1301)
        // The same name is another field's for a person, and everybody can use the project's.
        XCTAssertEqual(FieldNames.number("Work", of: .task), task)
        XCTAssertEqual(FieldNames.number("Work", of: .resource), person + 13)
        XCTAssertEqual(FieldNames.number("Current Date", of: .resource), project + 99)
        XCTAssertNil(FieldNames.number("Max Units", of: .task))
        XCTAssertNil(FieldNames.name(task + 3000))
        XCTAssertNil(FieldOwner(0x0F40_0001))
        let aliases = [task + 87: "Pages", person + 8: "Office", person + 9: "Name"]
        XCTAssertEqual(FieldNames.number("pages", of: .task, aliases: aliases), task + 87)
        XCTAssertNil(FieldNames.number("Pages", of: .resource, aliases: aliases))
        XCTAssertEqual(FieldNames.number("Name", of: .resource, aliases: aliases), person + 1, "a field's own name comes first")
    }

    func testFormulasWithNamesAndWithNumbers() {
        let shown = #"IIf([Finish]>[Status Date],"[Late]: ""[Name]""",[Text3] & [Unknown])"#
        let saved = #"IIf([MSPJ188744966]>[MSPJ37748805],"[Late]: ""[Name]""",[MSPJ188743737] & [Unknown])"#
        XCTAssertEqual(Formula.withNumbers(shown, of: .task), saved)
        XCTAssertEqual(Formula.withNames(saved), shown)
        XCTAssertEqual(Formula.withNumbers(saved, of: .task), saved)
        XCTAssertEqual(Formula.withNumbers("[ reason ]+[Text4", of: .task, aliases: [task + 57: "Reason"]), "[MSPJ188743737]+[Text4")
        XCTAssertEqual(Formula.withNames("[MSPJ999]+[MSPJx]"), "[MSPJ999]+[MSPJx]")
        // Both numbers of a field with two are the same formula.
        XCTAssertEqual(Formula.withNumbers("[MSPJ188743716]", for: task + 87, in: Project(startDate: at(2, 8))), "[MSPJ188744966]")
    }

    /// Definitions stay as Project wrote them but for what changes, which goes where Project looks for it.
    func testDefinitionsInProjectXML() throws {
        let guid = "000039B7-8BBE-4CEB-82C4-FA8C0B4000AF"
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?><Project xmlns="http://schemas.microsoft.com/project"><StartDate>2026-03-02T08:00:00</StartDate><ExtendedAttributes>
            <ExtendedAttribute><FieldID>188743767</FieldID><FieldName>Number1</FieldName><CFType>5</CFType><Guid>\(guid)</Guid><ElemType>20</ElemType><MaxMultiValues>1</MaxMultiValues><UserDef>1</UserDef>\
            <Alias>Pages</Alias><SecondaryPID>255869028</SecondaryPID><AutoRollDown>1</AutoRollDown><DefaultGuid>00000000-0000-0000-0000-000000000000</DefaultGuid><RollupType>3</RollupType>\
            <CalculationType>1</CalculationType><Formula>[MSPJ188743715]+1</Formula><ValuelistSortOrder>0</ValuelistSortOrder></ExtendedAttribute>
            <ExtendedAttribute><FieldID>205520904</FieldID><FieldName>Text1</FieldName><Alias>Office</Alias></ExtendedAttribute>
            </ExtendedAttributes></Project>
            """
        var plan = try MSPDIReader.read(Data(xml.utf8)).project
        XCTAssertEqual(plan.customFields, [
            CustomField(fieldID: task + 87, name: "Number1", alias: "Pages", formula: "[MSPJ188743715]+1", summaries: .rollUp(.sum)),
            CustomField(fieldID: person + 8, name: "Text1", alias: "Office"),
        ])
        func definitions() -> [XMLItem] { MSPDIWriter.element(plan).child("ExtendedAttributes")?.children(named: "ExtendedAttribute") ?? [] }
        let before = definitions()
        XCTAssertEqual(before.first?.string("Formula"), "[MSPJ188743715]+1", "as it was, though another number is the same field")
        XCTAssertEqual(before.first?.children.count, 15)

        plan.customFields[0].formula = "[Start]+[Office]"
        plan.customFields[0].summaries = .formula
        plan.customFields[1].formula = "[Name] & [office]"
        plan.customFields[1].alias = ""
        plan.customFields.append(CustomField(fieldID: task + 72, name: "Flag1", summaries: .rollUp(.minimum)))
        let after = definitions()
        XCTAssertEqual(after[0].children.map(\.name), before[0].children.map(\.name).filter { $0 != "RollupType" })
        XCTAssertEqual(after[0].string("Formula"), "[MSPJ188744965]+[Office]", "Office is a person's field")
        XCTAssertEqual(after[0].string("CalculationType"), "2")
        XCTAssertEqual(after[0].string("Guid"), guid)
        XCTAssertEqual(after[1].children.map(\.name), ["FieldID", "FieldName", "Formula"])
        XCTAssertEqual(after[1].string("Formula"), "[MSPJ205520897] & [office]")
        XCTAssertEqual(after[2].children.map { "\($0.name) \($0.text)" }, ["FieldID 188743752", "FieldName Flag1", "RollupType 1", "CalculationType 1"])
        XCTAssertEqual(try MSPDIReader.read(Data(MSPDIWriter.xml(plan).utf8)).project.customFields.map(\.summaries), [.formula, .none, .rollUp(.minimum)])
        plan.customFields[0].formula = nil
        plan.customFields[0].summaries = .none
        XCTAssertEqual(definitions()[0].children.map(\.name), before[0].children.map(\.name).filter { !["RollupType", "CalculationType", "Formula"].contains($0) })
    }

    func testPeoplesValuesInProjectXML() throws {
        var plan = Project(startDate: at(2, 8))
        let ann = plan.addResource(name: "Ann")
        plan.resources[0].customValues = [person + 117: CustomValue("PT8H0M0S", durationFormat: 7), person + 8: CustomValue(" York")]
        let xml = MSPDIWriter.xml(plan), back = try MSPDIReader.read(Data(xml.utf8)).project
        XCTAssertEqual(back.resources.first { $0.uid == ann }?.customValues, plan.resources[0].customValues)
        XCTAssertEqual(back.resources.first { $0.uid == ann }?.passThrough.elements("ExtendedAttribute"), [])
        XCTAssertEqual(xml.components(separatedBy: "<ExtendedAttribute>").count - 1, 2)
    }
}
