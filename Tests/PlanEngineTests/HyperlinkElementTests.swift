// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// The links of tasks, resources and assignments in Project XML (SPEC 4.4 and 4.7).
final class HyperlinkElementTests: XCTestCase {
    func testLinksAreReadAndWritten() throws {
        var project = Project(name: "Links", startDate: at(4, 8))
        project.tasks = [PlanTask(uid: 1, name: "Dig"), PlanTask(uid: 2, name: "Roof")]
        project.resources = [Resource(uid: 1, name: "Ann")]
        project.assignments = [Assignment(uid: 1, taskUID: 1, resourceUID: 1)]
        project.tasks[0].hyperlink = Hyperlink(text: "Photos & plans", address: "https://example.com/a?b=1&c=2", subAddress: "north", screenTip: "Open")
        project.resources[0].hyperlink = Hyperlink(address: "https://example.com/ann")
        project.assignments[0].hyperlink = Hyperlink(text: "Here", subAddress: "Gantt Chart!2")
        project.reschedule()
        let root = try XMLItem.parse(MSPDIWriter.data(project)), back = MSPDIReader.read(root).project
        func values(_ list: String, _ row: String) -> [[String?]] {
            (root.child(list)?.children(named: row) ?? []).filter { $0.int("UID") ?? 0 > 0 && $0.int("ResourceUID") != -65535 }.map { node in Hyperlink.elements.map { node.text($0) } }
        }
        XCTAssertEqual(values("Tasks", "Task"), [["Photos & plans", "https://example.com/a?b=1&c=2", "north"], [nil, nil, nil]])
        XCTAssertEqual(values("Resources", "Resource"), [["example.com/ann", "https://example.com/ann", nil]])
        XCTAssertEqual(values("Assignments", "Assignment"), [["Here", nil, "Gantt Chart!2"]])
        // There is no element for what shows while the pointer rests on it.
        XCTAssertEqual(back.tasks.map(\.hyperlink), [Hyperlink(text: "Photos & plans", address: "https://example.com/a?b=1&c=2", subAddress: "north"), nil])
        XCTAssertEqual(back.resources[0].hyperlink, Hyperlink(text: "example.com/ann", address: "https://example.com/ann"))
        XCTAssertEqual(back.assignments[0].hyperlink, project.assignments[0].hyperlink)
        XCTAssertTrue(back.tasks[0].passThrough.elements("Hyperlink").isEmpty)
    }

    func testWhatIsShownForALink() {
        for (address, shown) in [
            ("https://www.example.com/photos/", "www.example.com/photos"), ("HTTP://example.com", "example.com"), ("ftp://example.com/x", "example.com/x"), ("file:///C:/Plans/a.docx", "C:/Plans/a.docx"),
            ("mailto:ann@example.com", "mailto:ann@example.com"), (#"C:\Plans\a.docx"#, #"C:\Plans\a.docx"#), (#"\\server\share\a.docx"#, #"\\server\share\a.docx"#), ("", "Gantt Chart!2"),
        ] {
            XCTAssertEqual(Hyperlink(address: address, subAddress: "Gantt Chart!2").shownText, shown)
        }
        XCTAssertEqual(Hyperlink(text: "Here", address: "https://example.com").shownText, "Here")
        XCTAssertTrue(Hyperlink(screenTip: "Only this").isEmpty)
    }
}
