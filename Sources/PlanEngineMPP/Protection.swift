// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import CommonCrypto
import Foundation
import PlanEngine

/// The cipher of a plan with a password to open it: [MS-OFFCRYPTO]'s agile encryption, which Project uses for each
/// table by itself (docs/MPP.md 1.1). The ciphers and hashes are the operating system's.
struct Protection {
    /// What the file says of it, with the key as only the password opens it.
    let information: [UInt8]
    private let key: [UInt8], salt: [UInt8], hash: Hash

    enum Failure: Error { case unknown, wrongPassword, damaged }

    private enum Hash: String {
        case sha1 = "SHA1", sha256 = "SHA256", sha384 = "SHA384", sha512 = "SHA512"

        var length: Int {
            switch self {
            case .sha1: return Int(CC_SHA1_DIGEST_LENGTH)
            case .sha256: return Int(CC_SHA256_DIGEST_LENGTH)
            case .sha384: return Int(CC_SHA384_DIGEST_LENGTH)
            case .sha512: return Int(CC_SHA512_DIGEST_LENGTH)
            }
        }

        func write(_ data: UnsafeRawBufferPointer, to out: UnsafeMutablePointer<UInt8>) {
            switch self {
            case .sha1: CC_SHA1(data.baseAddress, CC_LONG(data.count), out)
            case .sha256: CC_SHA256(data.baseAddress, CC_LONG(data.count), out)
            case .sha384: CC_SHA384(data.baseAddress, CC_LONG(data.count), out)
            case .sha512: CC_SHA512(data.baseAddress, CC_LONG(data.count), out)
            }
        }

        func callAsFunction(_ data: [UInt8]) -> [UInt8] {
            [UInt8](unsafeUninitializedCapacity: length) { out, count in
                data.withUnsafeBytes { write($0, to: out.baseAddress!) }
                count = length
            }
        }
    }

    /// 2.3.4.13: what the password's hash is made into, for the two values that check it and for the key itself.
    private enum Block {
        static let input: [UInt8] = [0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79]
        static let check: [UInt8] = [0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E]
        static let key: [UInt8] = [0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6]
    }

    // MARK: The password

    /// How a file is protected, opened with its password.
    init(_ information: [UInt8], password: String) throws {
        // Version 4.4 and what always follows it.
        guard information.starts(with: [4, 0, 4, 0, 0x40, 0, 0, 0]), let root = try? XMLItem.parse(Data(information.dropFirst(8))), let data = root.child("keyData"),
              let lock = root.child("keyEncryptors")?.children(named: "keyEncryptor").lazy.compactMap({ $0.child("encryptedKey") }).first else { throw Failure.unknown }
        func value(_ item: XMLItem, _ name: String) -> String? { item.attributes.first { $0.name == name }?.value }
        func number(_ item: XMLItem, _ name: String, _ range: ClosedRange<Int>) throws -> Int {
            guard let number = value(item, name).flatMap({ Int($0) }), range.contains(number) else { throw Failure.unknown }
            return number
        }
        func bytes(_ item: XMLItem, _ name: String) throws -> [UInt8] {
            guard let data = value(item, name).flatMap({ Data(base64Encoded: $0) }), !data.isEmpty else { throw Failure.unknown }
            return [UInt8](data)
        }
        func hash(_ item: XMLItem) throws -> Hash {
            guard value(item, "cipherAlgorithm") == "AES", value(item, "cipherChaining") == "ChainingModeCBC", value(item, "blockSize") == "16",
                  let hash = value(item, "hashAlgorithm").flatMap({ Hash(rawValue: $0.replacingOccurrences(of: "-", with: "")) }) else { throw Failure.unknown }
            return hash
        }
        func length(_ item: XMLItem) throws -> Int {
            let bits = try number(item, "keyBits", 128...256)
            guard bits % 64 == 0 else { throw Failure.unknown }
            return bits / 8
        }
        self.information = information
        self.hash = try hash(data)
        salt = try bytes(data, "saltValue")
        let locks = try hash(lock), size = try length(lock), saltSize = try number(lock, "saltSize", 1...65_536), lockSalt = try bytes(lock, "saltValue")
        let start = Protection.fitted(lockSalt, 16), spins = try number(lock, "spinCount", 0...10_000_000)
        let input = try bytes(lock, "encryptedVerifierHashInput"), check = try bytes(lock, "encryptedVerifierHashValue"), closed = try bytes(lock, "encryptedKeyValue")
        // What was typed can have accents apart from their letters. To Swift that is the same text.
        let typed = Array(password.utf16), usual = Array(password.precomposedStringWithCanonicalMapping.utf16)
        for letters in typed == usual ? [usual] : [usual, typed] {
            let stretched = Protection.stretched(letters, salt: lockSalt, times: spins, locks)
            func opened(_ value: [UInt8], _ block: [UInt8]) throws -> [UInt8] {
                guard let out = Protection.cipher(kCCDecrypt, value, key: Protection.fitted(locks(stretched + block), size), start: start) else { throw Failure.unknown }
                return out
            }
            if try locks(Array(opened(input, Block.input).prefix(saltSize))) == Array(opened(check, Block.check).prefix(locks.length)) {
                key = Array(try opened(closed, Block.key).prefix(try length(data)))
                return
            }
        }
        throw Failure.wrongPassword
    }

    /// A new key for a file, which `password` opens. It is protected as Project does it now.
    init(password: String) throws {
        func random(_ count: Int) throws -> [UInt8] {
            var out = [UInt8].zeros(count)
            guard CCRandomGenerateBytes(&out, count) == kCCSuccess else { throw Failure.unknown }
            return out
        }
        let lockSalt = try random(16), input = try random(16), spins = 100_000
        key = try random(32)
        salt = try random(16)
        hash = .sha512
        let stretched = Protection.stretched(Array(password.precomposedStringWithCanonicalMapping.utf16), salt: lockSalt, times: spins, hash), hash = self.hash
        func closed(_ value: [UInt8], _ block: [UInt8]) throws -> String {
            guard let out = Protection.cipher(kCCEncrypt, value, key: Protection.fitted(hash(stretched + block), 32), start: lockSalt) else { throw Failure.unknown }
            return Data(out).base64EncodedString()
        }
        let office = "http://schemas.microsoft.com/office/2006"
        let how = #"saltSize="16" blockSize="16" keyBits="256" hashSize="64" cipherAlgorithm="AES" cipherChaining="ChainingModeCBC" hashAlgorithm="SHA512""#
        let text = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>\r
            <encryption xmlns="\(office)/encryption" xmlns:p="\(office)/keyEncryptor/password" xmlns:c="\(office)/keyEncryptor/certificate">\
            <keyData \(how) saltValue="\(Data(salt).base64EncodedString())"/>\
            <keyEncryptors><keyEncryptor uri="\(office)/keyEncryptor/password">\
            <p:encryptedKey spinCount="\(spins)" \(how) saltValue="\(Data(lockSalt).base64EncodedString())" encryptedVerifierHashInput="\(try closed(input, Block.input))" \
            encryptedVerifierHashValue="\(try closed(hash(input), Block.check))" encryptedKeyValue="\(try closed(key, Block.key))"/>\
            </keyEncryptor></keyEncryptors></encryption>
            """
        information = [4, 0, 4, 0, 0x40, 0, 0, 0] + Array(text.utf8)
    }

    /// 2.3.4.11: the hash of the password, hashed again so often that guessing takes long.
    private static func stretched(_ password: [UInt16], salt: [UInt8], times: Int, _ hash: Hash) -> [UInt8] {
        var turn = .le32(0) + hash(salt + password.flatMap { [UInt8].le16(Int($0)) }), next = [UInt8].zeros(hash.length)
        for count in 0..<UInt32(times) {
            turn.withUnsafeMutableBytes { bytes in
                bytes.storeBytes(of: count.littleEndian, as: UInt32.self)
                next.withUnsafeMutableBufferPointer { out in
                    hash.write(UnsafeRawBufferPointer(bytes), to: out.baseAddress!)
                    UnsafeMutableRawBufferPointer(rebasing: bytes[4...]).copyMemory(from: UnsafeRawBufferPointer(out))
                }
            }
        }
        return Array(turn.dropFirst(4))
    }

    /// 2.3.4.11 and 2.3.4.12: a hash as long as a key or a block has to be.
    private static func fitted(_ hash: [UInt8], _ length: Int) -> [UInt8] {
        Array(hash.prefix(length)) + [UInt8](repeating: 0x36, count: max(0, length - hash.count))
    }

    private static func cipher(_ operation: Int, _ data: [UInt8], key: [UInt8], start: [UInt8]) -> [UInt8]? {
        guard data.count % kCCBlockSizeAES128 == 0, start.count == kCCBlockSizeAES128 else { return nil }
        var isDone = false
        let out = [UInt8](unsafeUninitializedCapacity: data.count) { out, count in
            isDone = CCCrypt(CCOperation(operation), CCAlgorithm(kCCAlgorithmAES), 0, key, key.count, start, data, data.count, out.baseAddress, data.count, &count) == kCCSuccess
        }
        return isDone && out.count == data.count ? out : nil
    }

    // MARK: The file

    /// The streams of a table that are enciphered, by the number each has in the start values of its pieces.
    private static let streams = ["FixedData": 1, "Var2Data": 3, "Fixed2Data": 4]
    /// The tables, by theirs.
    private static let tables = [
        "TBkndTask": 0x14, "TBkndRsc": 0x15, "TBkndCal": 0x16, "TBkndAssn": 0x17, "TBkndCons": 0x18, "TBkndOutlCode": 0x19, "TBkndBoardColumn": 0xD9, "TBkndSprint": 0xDB,
        "CV_iew": 0x23, "CTable": 0x24, "CFilter": 0x26, "CReport": 0x2A, "CEdl": 0x40, "CMap": 0x6B, "CGrouping": 0xA2, "CDrawing": 0xD0,
    ]
    /// A resource pool has more tables of assignments, `TBkndAssn2` and so on, all with the number of the first.
    private static func number(_ table: String) -> Int? {
        tables[table.hasPrefix("TBkndAssn") ? String(table.prefix { !("0"..."9").contains($0) }) : table]
    }
    /// Project turns some bits of these over, before they are enciphered or without.
    private static func turned(_ bytes: [UInt8]) -> [UInt8] { bytes.map { $0 ^ 0xFE } }

    /// What a file says of its protection, if it takes a password to open.
    static func information(_ container: CompoundFile) -> [UInt8]? { PropertyStream(container.stream(MPPFile.front) ?? [])[ProjectKey.cipher]?.array }

    /// Opens the plan and its views. Gives the tables that stay closed because their number isn't known.
    func open(_ container: inout CompoundFile) throws -> Set<String> {
        var closed: Set<String> = []
        try eachStream(of: &container) { table, name, data in
            guard let stream = Protection.streams[name] else { return Protection.turned(data) }
            guard !data.isEmpty else { return data }
            guard let number = Protection.number(table) else {
                closed.insert(table)
                return data
            }
            let bytes = Bytes(data)
            guard let size = bytes.u32(0), bytes.u32(4) == 0, size <= data.count - 8, let out = pieces(kCCDecrypt, bytes.tail(8), number, stream) else { throw Failure.damaged }
            guard stream == 3 else { return Protection.turned(Array(out.prefix(size))) }
            // It starts with the length of its first value. Opened in another way than it was closed, that is nonsense.
            guard size == 0 || Bytes(out).u32(0).map({ $0 <= size - 4 }) ?? false else { throw Failure.unknown }
            return Array(out.prefix(size))
        }
        mark(&container) { front, protection in
            front.remove([ProjectKey.cipher])
            protection &= ~1
        }
        return closed
    }

    /// Closes them, but for the tables that still are.
    func close(_ container: inout CompoundFile, except closed: Set<String> = []) throws {
        try eachStream(of: &container) { table, name, data in
            guard let stream = Protection.streams[name] else { return Protection.turned(data) }
            guard !data.isEmpty, !closed.contains(table) else { return data }
            guard let number = Protection.number(table) else { throw Failure.unknown }
            let plain = (stream == 3 ? data : Protection.turned(data)) + .zeros((16 - data.count % 16) % 16)
            guard let out = pieces(kCCEncrypt, Bytes(plain), number, stream) else { throw Failure.unknown }
            return .le32(data.count) + .le32(0) + out
        }
        mark(&container) { front, protection in
            front.set(ProjectKey.cipher, information, type: 0)
            protection |= 1
        }
    }

    private func mark(_ container: inout CompoundFile, _ change: (_ front: inout PropertyStream, _ protection: inout UInt8) -> Void) {
        var front = PropertyStream(container.stream(MPPFile.front) ?? .zeros(16)), protection = front[ProjectKey.protection]?[0] ?? 0
        change(&front, &protection)
        front.set(ProjectKey.protection, [protection], type: 0)
        container.set([MPPFile.front], front.bytes())
    }

    /// The plan's and the views' settings, and the enciphered streams of their tables. What lies deeper, such as macros
    /// and objects in a chart, which can be plans themselves, stays as it is.
    private func eachStream(of container: inout CompoundFile, _ change: (_ table: String, _ name: String, _ data: [UInt8]) throws -> [UInt8]) throws {
        func go(_ folder: inout CompoundFile.Node, isTable: Bool) throws {
            for index in folder.children.indices {
                let node = folder.children[index]
                if node.isStorage {
                    if !isTable { try go(&folder.children[index], isTable: true) }
                } else if node.name == "Props" || Protection.streams[node.name] != nil {
                    folder.children[index].data = try change(folder.name, node.name, node.data)
                }
            }
        }
        for index in container.root.children.indices where [MPPFile.project, MPPFile.views].contains(container.root.children[index].name) {
            try go(&container.root.children[index], isTable: false)
        }
    }

    /// Every 4,096 bytes are enciphered by themselves, from a start value made of the piece's number, the stream's and the table's.
    private func pieces(_ operation: Int, _ data: Bytes, _ table: Int, _ stream: Int) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(data.count)
        for (number, at) in stride(from: 0, to: data.count, by: 4096).enumerated() {
            let start = Protection.fitted(hash(salt + .le32(number) + .le32(stream << 16 | table)), 16)
            guard let piece = Protection.cipher(operation, data.part(at, 4096).array, key: key, start: start) else { return nil }
            out += piece
        }
        return out
    }
}
