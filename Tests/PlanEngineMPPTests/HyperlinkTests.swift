// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine
import XCTest
@testable import PlanEngineMPP

/// The links of tasks, resources and assignments, in new files and in files that are saved over (docs/MPP.md, 4.12 and 5).
final class HyperlinkTests: XCTestCase {
    private let photos = Hyperlink(text: "Site photos", address: "https://example.com/photos", subAddress: "north", screenTip: "Open the photos")
    private let chart = Hyperlink(text: "The roof", subAddress: "Gantt Chart!2"), path = Hyperlink(text: "Résumé 図", address: #"C:\Plans\Cure notes.docx"#)

    private func plan() -> Project {
        var project = Project(name: "Links", startDate: WallTime(year: 2027, month: 1, day: 4, hour: 8))
        project.tasks = [PlanTask(uid: 1, name: "Dig"), PlanTask(uid: 2, name: "Roof"), PlanTask(uid: 3, name: "Paint")]
        project.resources = [Resource(uid: 1, name: "Ann"), Resource(uid: 2, name: "Travel", type: .cost)]
        project.assignments = [Assignment(uid: 1, taskUID: 1, resourceUID: 1), Assignment(uid: 2, taskUID: 2, resourceUID: 2), Assignment(uid: 3, taskUID: 2, resourceUID: 1)]
        project.reschedule()
        return project
    }

    private func linked() -> Project {
        var project = plan()
        project.tasks[0].hyperlink = photos
        project.tasks[1].hyperlink = chart
        project.resources[1].hyperlink = path
        project.assignments[1].hyperlink = photos
        project.assignments[2].hyperlink = chart
        return project
    }

    private func links(_ project: Project) -> [[Hyperlink?]] { [project.tasks.map(\.hyperlink), project.resources.map(\.hyperlink), project.assignments.map(\.hyperlink)] }

    private typealias Place = (table: PlanTable, link: Int, flag: Int)
    private let places: [Place] = [(.tasks, TaskField.hyperlink, TaskField.hasHyperlink), (.resources, ResourceField.hyperlink, ResourceField.hasHyperlink),
                                   (.assignments, AssignmentField.hyperlink, AssignmentField.hasHyperlink)]

    /// The rows of a file that have a link, and those that say so.
    private func rows(_ data: Data, _ place: Place) throws -> (with: [Int], flagged: [Int]) {
        let rows = try MadeUpFile.rows(data, place.table)
        return (rows.filter { $0.value.own[place.link] != nil }.keys.sorted(), rows.filter { $0.value.flag(place.flag) == true }.keys.sorted())
    }

    // MARK: The value

    func testALinkIsLaidOutAsProjectDoes() {
        let bytes = HyperlinkBytes.bytes(Hyperlink(text: "Go", address: "a:b", screenTip: "Ü"))
        XCTAssertEqual(bytes, [
            80, 0, 0, 0, 0, 0, 1, 0x80, 4, 0, 0, 0,
            6, 0, 0, 0, 0, 0, 0, 0, 12, 0, 0, 0, 0x47, 0, 0x6F, 0, 0, 0,
            8, 0, 0, 0, 1, 0, 0, 0, 12, 0, 0, 0, 0x61, 0, 0x3A, 0, 0x62, 0, 0, 0,
            2, 0, 0, 0, 2, 0, 0, 0, 12, 0, 0, 0, 0, 0,
            4, 0, 0, 0, 3, 0, 0, 0, 12, 0, 0, 0, 0xDC, 0, 0, 0,
        ])
        for link in [photos, chart, path] { XCTAssertEqual(HyperlinkBytes.read(Bytes(HyperlinkBytes.bytes(link))), link) }
    }

    func testLinksThatAreNotKnownAreNotRead() {
        let bytes = HyperlinkBytes.bytes(photos)
        XCTAssertNil(HyperlinkBytes.read(.empty))
        XCTAssertNil(HyperlinkBytes.read(Bytes(Array(bytes.dropLast(2)))))
        XCTAssertNil(HyperlinkBytes.read(Bytes(HyperlinkBytes.bytes(Hyperlink(screenTip: "Only this")))))
        // One part more than there are, a longer text and another header.
        for (offset, value) in [(8, 5), (12, 60_000), (20, 16)] {
            var other = bytes
            other.put(.le16(value), at: offset)
            XCTAssertNil(HyperlinkBytes.read(Bytes(other)), "\(offset)")
        }
        // What Project leaves in the header says nothing, nor does a part of another kind.
        var other = bytes
        other.put([0xB0, 0x0E, 1, 0x80, 4, 0, 0x2B, 2], at: 4)
        XCTAssertEqual(HyperlinkBytes.read(Bytes(other)), photos)
        other.put(.le16(9), at: 16)
        XCTAssertEqual(HyperlinkBytes.read(Bytes(other)), Hyperlink(address: photos.address, subAddress: photos.subAddress, screenTip: photos.screenTip))
    }

    // MARK: A file

    func testLinksComeBackFromAFile() throws {
        let data = try MPPWriter.data(linked(), template: RoundTripTests.blank)
        XCTAssertEqual(links(try MPPReader.read(data).project), links(linked()))
        for (place, uids) in zip(places, [[1, 2], [2], [2, 3]]) {
            let found = try rows(data, place)
            XCTAssertEqual(found.with, uids)
            XCTAssertEqual(found.flagged, uids)
        }
        let none = try MPPWriter.data(plan(), template: RoundTripTests.blank)
        for place in places { XCTAssertTrue(try rows(none, place).with.isEmpty && rows(none, place).flagged.isEmpty) }
    }

    /// Project shows the address where a link has no text, and its XML says that is the text.
    func testALinkWithoutATextShowsItsAddress() throws {
        var file = try MadeUpFile(plan())
        try file.setOwn(.tasks, 1, TaskField.hyperlink, HyperlinkBytes.bytes(Hyperlink(address: "https://example.com/pour")))
        XCTAssertEqual(try MPPReader.read(file.data).project.tasks[0].hyperlink, Hyperlink(text: "example.com/pour", address: "https://example.com/pour"))
    }

    // MARK: Saving over

    func testAFilesOwnLinksStay() throws {
        var file = try MadeUpFile(linked()), own: [[UInt8]] = []
        for (place, uid) in zip(places, [1, 2, 2]) {
            var bytes = try XCTUnwrap(MadeUpFile.rows(file.data, place.table)[uid]?.own[place.link]?.array)
            bytes.put([0xB0, 0x0E, 1, 0x80, 4, 0, 0x2B, 2], at: 4)
            try file.setOwn(place.table, uid, place.link, bytes)
            own.append(bytes)
        }
        // One laid out in a way that isn't known, on a task that has none in the plan.
        try file.setOwn(.tasks, 3, TaskField.hyperlink, [1, 2, 3])
        try file.setFlag(.tasks, 3, TaskField.hasHyperlink, true)
        let read = try MPPReader.read(file.data).project
        XCTAssertNil(read.tasks[2].hyperlink)
        var project = read
        project.tasks[0].name = "Dig deeper"
        project.tasks[1].hyperlink?.address = "https://example.com/roof"
        project.assignments[2].hyperlink = nil
        let data = try MPPWriter.data(project, over: file.data, template: RoundTripTests.blank)
        for (index, uid) in [1, 2, 2].enumerated() { XCTAssertEqual(try MadeUpFile.rows(data, places[index].table)[uid]?.own[places[index].link]?.array, own[index]) }
        XCTAssertEqual(try MadeUpFile.rows(data, .tasks)[3]?.own[TaskField.hyperlink]?.array, [1, 2, 3])
        XCTAssertEqual(try rows(data, places[0]).flagged, [1, 2, 3])
        XCTAssertEqual(try MPPReader.read(data).project.tasks[1].hyperlink, Hyperlink(text: "The roof", address: "https://example.com/roof", subAddress: "Gantt Chart!2"))
        let assignments = try rows(data, places[2])
        XCTAssertEqual(assignments.with, [2])
        XCTAssertEqual(assignments.flagged, [2])
    }
}
