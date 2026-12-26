// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import CryptoKit
import PlanEngine
import XCTest
@testable import PlanEngineMPP

/// Files that take a password to open (docs/MPP.md, 1.1 and 5).
final class ProtectionTests: XCTestCase {
    private let password = "Zoë 1"

    private func plan() -> Project {
        var project = Project(name: "Secret", startDate: WallTime(year: 2027, month: 1, day: 4, hour: 8))
        project.resources = [Resource(uid: 1, name: "Ann")]
        project.tasks = [PlanTask(uid: 1, name: "Dig", duration: .days(2)), PlanTask(uid: 2, name: "Pour", duration: .days(1))]
        project.tasks[1].predecessors = [Dependency(predecessorUID: 1)]
        project.assignments = [Assignment(uid: 1, taskUID: 1, resourceUID: 1)]
        project.reschedule()
        return project
    }

    private func error(_ data: Data, _ password: String?) -> MPPError? {
        do {
            _ = try MPPReader.read(data, password: password)
            return nil
        } catch { return error as? MPPError }
    }

    /// The description of a cipher with a password, as in [MS-OFFCRYPTO] 2.3.4.10.
    private func information(_ how: String, salt: String, lock: String, input: String, check: String, key: String, spins: Int = 100_000) -> [UInt8] {
        let office = "http://schemas.microsoft.com/office/2006"
        return [4, 0, 4, 0, 0x40, 0, 0, 0] + Array("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?><encryption xmlns="\(office)/encryption" xmlns:p="\(office)/keyEncryptor/password"><keyData \(how) saltValue="\(salt)"/>\
            <keyEncryptors><keyEncryptor uri="\(office)/keyEncryptor/password"><p:encryptedKey spinCount="\(spins)" \(how) saltValue="\(lock)" encryptedVerifierHashInput="\(input)" \
            encryptedVerifierHashValue="\(check)" encryptedKeyValue="\(key)"/></keyEncryptor></keyEncryptors></encryption>
            """.utf8)
    }

    // MARK: The password

    /// The example of [MS-OFFCRYPTO] 3.11. It doesn't say what the password is.
    func testMicrosoftsExampleOpens() throws {
        let example = information(#"saltSize="16" blockSize="16" keyBits="128" hashSize="20" cipherAlgorithm="AES" cipherChaining="ChainingModeCBC" hashAlgorithm="SHA-1""#,
                                  salt: "/a4iWqPyIvE2cUolJMKrIw==", lock: "pps6B1bmqCFXgopsm1rWnQ==", input: "JYU4Q0u2BhqzQA5D4J/voA==",
                                  check: "eB2jX5mvhBJ+9O7ffC+6X2Mydz2glHOXx0T9Pn6nK+w=", key: "2F86HG+xV3nGa27DElgqgw==")
        XCTAssertNoThrow(try Protection(example, password: "a"))
        for wrong in ["A", "", "aa", "b"] {
            XCTAssertThrowsError(try Protection(example, password: wrong)) { XCTAssertEqual($0 as? Protection.Failure, .wrongPassword) }
        }
    }

    private let project = #"saltSize="16" blockSize="16" keyBits="256" hashSize="64" cipherAlgorithm="AES" cipherChaining="ChainingModeCBC" hashAlgorithm="SHA512""#

    /// A key made up for this, 48 to 79. The numbers here were worked out by another program.
    private func madeUp(_ how: String? = nil, spins: Int = 100_000) -> [UInt8] {
        information(how ?? project, salt: "ICEiIyQlJicoKSorLC0uLw==", lock: "AAECAwQFBgcICQoLDA0ODw==", input: "anT9KZw78+hziw/XFdXAXw==",
                    check: "CGJ4cDMtRhx6nDmERR885IWiwwpCrKUWSnhLAPGtRCHgbkrEKoumvWrOAGCuzJv9+8CMiqs0B3WWZ1nEurPGIw==", key: "bCRlpNV5RvBvLJYAL0TwMnjSeeyquZpBoJlNa1dGbbM=", spins: spins)
    }

    func testEachTableIsEncipheredInPieces() throws {
        let protection = try Protection(madeUp(), password: password), data = .le32(4096) + (4..<4100).map { UInt8(truncatingIfNeeded: $0 * 7) }
        func folder(_ name: String, _ children: [CompoundFile.Node]) -> CompoundFile.Node {
            CompoundFile.Node(name: name, isStorage: true, classID: .zeros(16), state: 0, times: .zeros(16), data: [], children: children)
        }
        let streams = ["FixedData", "Fixed2Data", "Var2Data", "VarMeta", "Props"].map { CompoundFile.Node(name: $0, isStorage: false, classID: .zeros(16), state: 0, times: .zeros(16), data: data, children: []) }
        let empty = CompoundFile.Node(name: "FixedData", isStorage: false, classID: .zeros(16), state: 0, times: .zeros(16), data: [], children: [])
        var file = try CompoundFile([UInt8](RoundTripTests.blank))
        file.root.children = [folder(MPPFile.project, [folder("TBkndTask", streams), folder("TBkndLabel", [empty])]), folder(MPPFile.views, [folder("CV_iew", streams)])]
        let plain = file
        try protection.close(&file)
        func digest(_ path: String...) -> String { SHA256.hash(data: file.root.child(path[0])!.child(path[1])!.child(path[2])!.data).map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(digest(MPPFile.project, "TBkndTask", "FixedData"), "5615d7a243e0b46d9591a305f8fac77f837610cf9f6dccbfbaa3243ce83d95e8")
        XCTAssertEqual(digest(MPPFile.project, "TBkndTask", "Fixed2Data"), "386806ec9c7c8179101a542726809279d12692784309f538ed079f497aa82f4e")
        XCTAssertEqual(digest(MPPFile.project, "TBkndTask", "Var2Data"), "dc6fb6e2cf369a36626b73037d2d20430b366fc11c1d92a3a454e7973749aa71")
        XCTAssertEqual(digest(MPPFile.views, "CV_iew", "FixedData"), "eeb3fb2b292bcf4da6e0edf6e820af926d9113f05ec1bbaf03cc29aec72d6b0f")
        XCTAssertEqual(digest(MPPFile.views, "CV_iew", "Var2Data"), "c4b5b43ea2a84ca0bdb10bed8c92dcfe709dc52149668b94d323246a1b6da4de")
        // How long the values are and what the rows are stays readable, and settings are only turned over.
        XCTAssertEqual(file.stream(MPPFile.project, "TBkndTask", "VarMeta"), data)
        XCTAssertEqual(file.stream(MPPFile.project, "TBkndTask", "Props"), data.map { $0 ^ 0xFE })
        XCTAssertEqual(file.stream(MPPFile.project, "TBkndLabel", "FixedData"), [])
        XCTAssertEqual(PropertyStream(file.stream(MPPFile.front) ?? [])[ProjectKey.protection]?.array, [1])
        XCTAssertEqual(Protection.information(file), madeUp())
        XCTAssertEqual(try protection.open(&file), [])
        XCTAssertNil(Protection.information(file))
        for name in ["FixedData", "Fixed2Data", "Var2Data", "VarMeta", "Props"] { XCTAssertEqual(file.stream(MPPFile.project, "TBkndTask", name), plain.stream(MPPFile.project, "TBkndTask", name)) }
    }

    func testProtectionThatIsNotKnownIsNotGuessed() throws {
        for (one, other) in [("AES", "RC4"), ("CBC", "CFB"), ("SHA512", "MD5"), (#"keyBits="256""#, #"keyBits="40""#), (#"blockSize="16""#, #"blockSize="8""#)] {
            XCTAssertThrowsError(try Protection(madeUp(project.replacingOccurrences(of: one, with: other)), password: password)) { XCTAssertEqual($0 as? Protection.Failure, .unknown) }
        }
        // More rounds than Microsoft allows would only keep the reader busy.
        XCTAssertThrowsError(try Protection(madeUp(spins: 10_000_001), password: password)) { XCTAssertEqual($0 as? Protection.Failure, .unknown) }
        for bad in [[], Array(madeUp().dropFirst(8)), Array(madeUp().prefix(200)), [4, 0, 4, 0, 0x40, 0, 0, 0] + Array("<encryption/>".utf8)] {
            XCTAssertThrowsError(try Protection(bad, password: password)) { XCTAssertEqual($0 as? Protection.Failure, .unknown) }
        }
    }

    // MARK: A file

    func testAFileOpensWithItsPasswordOnly() throws {
        let data = try MPPWriter.data(plan(), password: password, template: RoundTripTests.blank)
        XCTAssertEqual(error(data, nil), .passwordProtected)
        for wrong in ["", "Zoe 1", "zoë 1", "Zoë", "Zoë 1 "] { XCTAssertEqual(error(data, wrong), .wrongPassword, wrong) }
        let back = try MPPReader.read(data, password: password)
        XCTAssertTrue(back.details.hasPassword)
        XCTAssertFalse(back.details.hasPasswordToChange)
        XCTAssertEqual(back.project.tasks.map(\.name), ["Dig", "Pour"])
        XCTAssertEqual(back.project.tasks.map(\.finish), plan().tasks.map(\.finish))
        // Nothing of it is there to read, but in the properties.
        for name in ["Dig", "Pour", "Ann"] { XCTAssertNil(Data([UInt8].text(name).dropLast(2)).withUnsafeBytes { data.range(of: Data($0)) }, name) }
        XCTAssertEqual(error(try MPPWriter.data(plan(), password: "", template: RoundTripTests.blank), nil), nil)
    }

    /// A keyboard can give a letter and its accent as one character or as two.
    func testAPasswordIsTheSameHoweverItWasTyped() throws {
        let parts = password.decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(parts.utf16), Array(password.utf16))
        for (one, other) in [(parts, password), (password, parts)] {
            XCTAssertNil(error(try MPPWriter.data(plan(), password: one, template: RoundTripTests.blank), other))
        }
    }

    func testEveryFileGetsAKeyOfItsOwn() throws {
        let files = try (0..<2).map { _ in try CompoundFile([UInt8](MPPWriter.data(plan(), password: password, template: RoundTripTests.blank))) }
        XCTAssertNotEqual(Protection.information(files[0]), Protection.information(files[1]))
        XCTAssertNotEqual(files[0].stream(MPPFile.project, "TBkndTask", "Var2Data"), files[1].stream(MPPFile.project, "TBkndTask", "Var2Data"))
    }

    func testAProtectedFileIsSavedOver() throws {
        let file = try MPPWriter.data(plan(), password: password, template: RoundTripTests.blank)
        var project = try MPPReader.read(file, password: password).project
        project.tasks[0].name = "Dig deeper"
        func over(_ original: String?, _ new: String?) throws -> Data { try MPPWriter.data(project, over: file, originalPassword: original, password: new, template: RoundTripTests.blank) }
        XCTAssertThrowsError(try over(nil, password)) { XCTAssertEqual($0 as? MPPError, .passwordProtected) }
        XCTAssertThrowsError(try over("other", password)) { XCTAssertEqual($0 as? MPPError, .wrongPassword) }
        for new in [password, "Other", nil] {
            let data = try over(password, new)
            XCTAssertEqual(try MPPReader.read(data, password: new).project.tasks.map(\.name), ["Dig deeper", "Pour"])
            XCTAssertEqual(error(data, nil), new == nil ? nil : .passwordProtected)
            XCTAssertEqual(error(data, password), new == "Other" ? .wrongPassword : nil)
        }
    }

    /// Project asks for the second password before it saves over a file; it hides nothing.
    func testAPasswordToChangeIsKept() throws {
        var file = try MadeUpFile(plan()), front = PropertyStream(.zeros(16))
        front.set(ProjectKey.protection, [2], type: 0)
        front.set(0x3540_0005, Array(1...40), type: 0)
        file.container.set([MPPFile.front], front.bytes())
        let read = try MPPReader.read(file.data)
        XCTAssertFalse(read.details.hasPassword)
        XCTAssertTrue(read.details.hasPasswordToChange)
        let data = try MPPWriter.data(read.project, over: file.data, template: RoundTripTests.blank)
        XCTAssertTrue(try MPPReader.read(data).details.hasPasswordToChange)
        XCTAssertEqual(PropertyStream(try CompoundFile([UInt8](data)).stream(MPPFile.front) ?? [])[0x3540_0005]?.array, Array(1...40))
    }

    /// A password can be right and the tables be closed in another way than Project's now. What comes out must not be taken for a plan.
    func testTablesThatWereClosedDifferentlyAreRefused() throws {
        var file = try CompoundFile([UInt8](MPPWriter.data(plan(), password: password, template: RoundTripTests.blank)))
        var front = PropertyStream(file.stream(MPPFile.front) ?? [])
        let text = String(decoding: Protection.information(file) ?? [], as: UTF8.self), salt = try XCTUnwrap(text.range(of: #"saltValue=""#)).upperBound
        let other = text[salt] == "A" ? "B" : "A"
        front.set(ProjectKey.cipher, Array(text.replacingCharacters(in: salt...salt, with: other).utf8), type: 0)
        file.set([MPPFile.front], front.bytes())
        XCTAssertEqual(error(Data(file.bytes()), password), .unknownProtection)
        XCTAssertEqual(error(Data(file.bytes()), "other"), .wrongPassword)
    }

    func testAProtectedFileThatIsCutOffIsRefused() throws {
        var file = try CompoundFile([UInt8](MPPWriter.data(plan(), password: password, template: RoundTripTests.blank)))
        let whole = file.stream(MPPFile.project, "TBkndTask", "Var2Data") ?? []
        for data in [Array(whole.dropLast()), Array(whole.prefix(4)), [255, 255, 255, 255] + whole.dropFirst(4), Array(whole.prefix(24))] {
            file.set([MPPFile.project, "TBkndTask", "Var2Data"], data)
            XCTAssertEqual(error(Data(file.bytes()), password), .damaged)
        }
    }
}
