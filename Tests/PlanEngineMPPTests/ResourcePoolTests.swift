// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine
import XCTest
@testable import PlanEngineMPP

/// Which files a plan shares its resources with (docs/MPP.md, 4.11 and 5).
final class ResourcePoolTests: XCTestCase {
    private let start = WallTime(year: 2027, month: 1, day: 4, hour: 8)
    private let pool = LinkedPlan(path: "C:\\Plans\\Shared\\Pool.mpp", relativePath: "..\\Shared\\Pool.mpp")

    private func plan() -> Project {
        var project = Project(name: "Sharer", startDate: start)
        project.resources = [Resource(uid: 1, name: "Ann"), Resource(uid: 2, name: "Bob")]
        project.tasks = [PlanTask(uid: 1, name: "Dig", duration: .days(2)), PlanTask(uid: 2, name: "Pour", duration: .days(1))]
        project.assignments = [Assignment(uid: 1, taskUID: 1, resourceUID: 1)]
        project.reschedule()
        return project
    }

    private func details(_ pool: LinkedPlan?) -> MPPDetails {
        var details = MPPDetails()
        details.resourcePool = pool
        return details
    }

    private func settings(_ data: Data) throws -> PropertyStream { try MPPFile([UInt8](data)).settings }

    /// The settings about sharing, by their number.
    private func sharing(_ data: Data) throws -> [Int: [UInt8]] {
        let keys: Set = [ProjectKey.pool, ProjectKey.sharing, ProjectKey.sawPool, ProjectKey.linkedPlans, ProjectKey.hasSharers, ProjectKey.hasLinkedPlans]
        return Dictionary(uniqueKeysWithValues: try settings(data).items.filter { keys.contains($0.key) }.map { ($0.key, $0.data) })
    }

    /// A list of links as Project writes it for one, and as it may for more: only that the paths follow one another is relied on.
    private func list(_ kind: Int, _ links: [(path: String, way: FileMoniker)]) -> [UInt8] {
        var out: [UInt8] = .joined(.le32s(0, 1 + 3 * links.count, 12 + 12 * links.count), .zeros(12 * links.count), .le32(links.count))
        for (path, way) in links { out += .zeros(16) + .le16(kind) + .le16(kind) + FileMoniker(path: path).bytes + way.bytes }
        out.put(.le32(out.count), at: 0)
        return out
    }

    // MARK: Paths

    func testAPathIsLaidOutAsWindowsDoes() {
        XCTAssertEqual(FileMoniker(path: "C:\\A.mpp").bytes,
                       .joined(FileMoniker.classID, [0, 0, 9, 0, 0, 0], Array("C:\\A.mpp".utf8), [0, 0xFF, 0xFF, 0xAD, 0xDE], .zeros(24)))
        XCTAssertEqual(FileMoniker(relativePath: "..\\B\\A.mpp").bytes,
                       .joined(FileMoniker.classID, [2, 0, 9, 0, 0, 0], Array("\\B\\A.mpp".utf8), [0, 0xFF, 0xFF, 0xAD, 0xDE], .zeros(24)))
        // Letters that depend on the code page are written in full as well.
        XCTAssertEqual(FileMoniker(path: "D:\\Zoë\\図.mpp").bytes,
                       .joined(FileMoniker.classID, [0, 0, 13, 0, 0, 0], Array("D:\\Zo".utf8), [0xEB, 0x5C, 0x3F], Array(".mpp".utf8), [0, 0xFF, 0xFF, 0xAD, 0xDE], .zeros(20),
                               .le32(30), .le32(24), .le16(3), Array([UInt8].text("D:\\Zoë\\図.mpp").dropLast(2))))
        // Where the server and its share end.
        let far = "\\\\server\\plans\\2027\\A.mpp"
        XCTAssertEqual(Bytes(FileMoniker(path: far).bytes).u16(22 + far.count + 1), "\\\\server\\plans".count)
    }

    func testPathsComeBack() {
        for path in ["C:\\Plans\\Pool.mpp", "D:\\Zoë\\図.mpp", "\\\\server\\plans\\2027\\Pool.mpp", "X"] {
            let bytes = FileMoniker(path: path).bytes, read = FileMoniker.read(Bytes([9, 9] + bytes + [7]), at: 2)
            XCTAssertEqual(read?.moniker, FileMoniker(path: path))
            XCTAssertEqual(read?.end, 2 + bytes.count)
        }
        XCTAssertEqual(FileMoniker(relativePath: "..\\..\\A\\B.mpp").up, 3)
        XCTAssertEqual(FileMoniker(relativePath: "..\\..\\A\\B.mpp").path, "\\A\\B.mpp")
        // Project writes the short form of a path first, and then all of it.
        let short = Array("C:\\RESOUR~1.MPP".utf8) + [0], full = Array([UInt8].text("C:\\Resource pool.mpp").dropLast(2))
        let both: [UInt8] = .joined(FileMoniker.classID, .le16(0), .le32(short.count), short, .le16(0xFFFF), .le16(0xDEAD), .zeros(20), .le32(full.count + 6), .le32(full.count), .le16(3), full)
        XCTAssertEqual(FileMoniker.read(Bytes(both), at: 0)?.moniker.path, "C:\\Resource pool.mpp")
        XCTAssertEqual(FileMoniker.read(Bytes(both), at: 0)?.end, both.count)
    }

    func testPathsThatAreCutOffAreNotRead() {
        for path in ["C:\\Plans\\Pool.mpp", "D:\\Zoë\\図.mpp"] {
            let bytes = FileMoniker(path: path).bytes
            for count in bytes.indices { XCTAssertTrue(FileMoniker.read(Bytes(Array(bytes.prefix(count))), at: 0) == nil, "\(path) \(count)") }
        }
        var other = FileMoniker(path: "C:\\A.mpp").bytes
        other[0] = 4
        XCTAssertTrue(FileMoniker.read(Bytes(other), at: 0) == nil)
        // A length that goes past everything.
        var long = FileMoniker(path: "C:\\A.mpp").bytes
        long.put(.le32(0xFFFF_FFFF), at: 18)
        XCTAssertTrue(FileMoniker.read(Bytes(long), at: 0) == nil)
    }

    func testAFilesNameIsWithoutItsFolders() {
        XCTAssertEqual(pool.fileName, "Pool.mpp")
        XCTAssertEqual(LinkedPlan(path: "Pool.mpp").fileName, "Pool.mpp")
        XCTAssertEqual(LinkedPlan(path: "").fileName, "")
    }

    // MARK: In a new file

    func testANewFileUsesThePool() throws {
        var blank = try CompoundFile([UInt8](RoundTripTests.blank)), front = PropertyStream(.zeros(16))
        front.set(ProjectKey.sharing, .le16(3), type: 2)
        front.set(ProjectKey.fileName, .text("Blank.mpp"), type: 0)
        blank.root.children.append(CompoundFile.Node(name: "Props14", isStorage: false, classID: .zeros(16), state: 0, times: .zeros(16), data: front.bytes(), children: []))
        let data = try MPPWriter.data(plan(), details: details(pool), template: Data(blank.bytes())), sharing = try sharing(data)
        XCTAssertEqual(sharing[ProjectKey.sharing], [4, 0])
        XCTAssertEqual(sharing[ProjectKey.sawPool], [0, 0])
        XCTAssertEqual(sharing[ProjectKey.hasSharers], [0, 0, 0, 0])
        XCTAssertEqual(sharing[ProjectKey.hasLinkedPlans], [1, 0, 0, 0])
        let whole = FileMoniker(path: pool.path).bytes, list = Bytes(try XCTUnwrap(sharing[ProjectKey.linkedPlans]))
        XCTAssertEqual(sharing[ProjectKey.pool], whole)
        // Its length, four parts from 24 on, and where the other three are.
        XCTAssertEqual((0..<3).map { list.u32(4 * $0) }, [list.count, 4, 24])
        XCTAssertEqual((6..<12).map { list.u16(2 * $0) }, [28, 8, 48, 32, 48 + whole.count, 56])
        XCTAssertEqual(list.part(24, 24).array, .joined(.le32(1), .zeros(16), [4, 0, 4, 0]))
        XCTAssertEqual(list.tail(48).array, whole + FileMoniker(relativePath: "..\\Shared\\Pool.mpp").bytes)
        // The file's own properties say it again.
        let again = PropertyStream(try CompoundFile([UInt8](data)).stream("Props14") ?? [])
        XCTAssertEqual(again.items.map(\.key), [ProjectKey.sharing, ProjectKey.fileName, ProjectKey.pool])
        XCTAssertEqual(again[ProjectKey.sharing]?.array, [4, 0])
        XCTAssertEqual(again[ProjectKey.pool]?.array, whole)
        XCTAssertEqual(again[ProjectKey.fileName]?.text(), "Project.mpp")
        let back = try MPPReader.read(data)
        XCTAssertEqual(back.details.resourcePool, pool)
        XCTAssertEqual(back.details.poolSharers, [])
        XCTAssertEqual(back.project.resources.map(\.name), ["Ann", "Bob"])
    }

    func testAPoolOnAnotherDriveHasNoWayToIt() throws {
        let far = LinkedPlan(path: "\\\\server\\plans\\Zoë.mpp")
        let data = try MPPWriter.data(plan(), details: details(far), template: RoundTripTests.blank)
        XCTAssertEqual(try MPPReader.read(data).details.resourcePool, far)
    }

    func testAPlanOnItsOwnHasNoPool() throws {
        for own in [nil, LinkedPlan(path: "")] {
            let data = try MPPWriter.data(plan(), details: details(own), template: RoundTripTests.blank)
            XCTAssertNil(try MPPReader.read(data).details.resourcePool)
            XCTAssertNil(try sharing(data)[ProjectKey.pool])
        }
    }

    // MARK: In a file that is saved over

    /// A plan that Project saved while its pool was open.
    private func sharer(_ pool: LinkedPlan, state: Int = 2) throws -> Data {
        var file = try MadeUpFile(plan())
        file.setSetting(ProjectKey.sharing, .le16(state))
        file.setSetting(ProjectKey.sawPool, .le16(1))
        file.setSetting(ProjectKey.pool, FileMoniker(path: pool.path).bytes)
        file.setSetting(ProjectKey.linkedPlans, list(4, [(pool.path, FileMoniker(relativePath: pool.relativePath))]))
        file.setSetting(ProjectKey.hasSharers, .le32(0))
        file.setSetting(ProjectKey.hasLinkedPlans, .le32(1))
        return file.data
    }

    func testTheFilesOwnPoolStaysAsItWas() throws {
        let file = try sharer(pool), original = try MPPReader.read(file)
        XCTAssertEqual(original.details.resourcePool, pool)
        var project = original.project
        project.tasks[0].duration = .days(4)
        project.reschedule()
        // Also when the program that saves it doesn't know of the pool.
        for pool in [original.details.resourcePool, nil] {
            XCTAssertEqual(try sharing(MPPWriter.data(project, details: details(pool), over: file, template: RoundTripTests.blank)), try sharing(file))
        }
    }

    func testAnotherPoolTakesItsPlace() throws {
        let file = try sharer(pool), other = LinkedPlan(path: "D:\\People.mpp", relativePath: "People.mpp")
        let data = try MPPWriter.data(plan(), details: details(other), over: file, template: RoundTripTests.blank)
        XCTAssertEqual(try MPPReader.read(data).details.resourcePool, other)
        XCTAssertEqual(try sharing(data)[ProjectKey.sharing], [4, 0])
        XCTAssertEqual(try sharing(data)[ProjectKey.sawPool], [0, 0])
    }

    func testAPoolStaysOne() throws {
        let sharers = [("C:\\Plans\\House.mpp", "House.mpp"), ("C:\\Plans\\Zoë\\Garden 図.mpp", "Zoë\\Garden 図.mpp"), ("E:\\Shed.mpp", "")]
        var file = try MadeUpFile(plan())
        file.setSetting(ProjectKey.sharing, .le16(1))
        file.setSetting(ProjectKey.linkedPlans, list(2, sharers.map { ($0.0, $0.1.isEmpty ? FileMoniker(path: $0.0) : FileMoniker(relativePath: $0.1)) }))
        let original = try MPPReader.read(file.data)
        XCTAssertNil(original.details.resourcePool)
        XCTAssertEqual(original.details.poolSharers, sharers.map { LinkedPlan(path: $0.0, relativePath: $0.1) })
        let data = try MPPWriter.data(original.project, details: details(pool), over: file.data, template: RoundTripTests.blank)
        XCTAssertEqual(try sharing(data), try sharing(file.data))
        // A new file isn't anybody's pool.
        XCTAssertEqual(try MPPReader.read(MPPWriter.data(original.project, details: original.details, template: RoundTripTests.blank)).details.poolSharers, [])
    }

    func testAPlanThatLeftItsPoolHasNone() throws {
        let file = try sharer(pool, state: 3)
        XCTAssertNil(try MPPReader.read(file).details.resourcePool)
        let data = try MPPWriter.data(plan(), details: details(pool), over: file, template: RoundTripTests.blank)
        XCTAssertEqual(try MPPReader.read(data).details.resourcePool, pool)
    }

    /// On a computer with another code page the way to a file isn't readable, but the file's whole path is.
    func testTheWayThereIsReadByTheWholePath() throws {
        var file = try MadeUpFile(plan())
        let path = "C:\\Планы\\Общие\\Люди.mpp"
        var way = FileMoniker(relativePath: "Zoe\\Pool.mpp").bytes
        way.replaceSubrange(23..<26, with: [0xCE, 0xE1, 0xF9])
        file.setSetting(ProjectKey.sharing, .le16(4))
        file.setSetting(ProjectKey.pool, FileMoniker(path: path).bytes)
        file.setSetting(ProjectKey.linkedPlans, .joined(.zeros(48), FileMoniker(path: path).bytes, way))
        XCTAssertEqual(try MPPReader.read(file.data).details.resourcePool, LinkedPlan(path: path, relativePath: "Общие\\Люди.mpp"))
    }
}
