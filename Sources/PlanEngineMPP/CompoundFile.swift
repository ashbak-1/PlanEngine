// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// The container `.mpp` files are saved in: Microsoft's Compound File Binary format, as
/// published in [MS-CFB]. A small file system of storages (folders) and streams (files).
struct CompoundFile {
    struct Node {
        var name: String
        var isStorage: Bool
        var classID: [UInt8]
        var state: Int
        /// Creation and modification times, kept as they are.
        var times: [UInt8]
        var data: [UInt8]
        var children: [Node]

        func child(_ name: String) -> Node? { children.first { $0.name == name } }
    }

    enum Failure: Error { case notCompoundFile, damaged }

    var root: Node

    private static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    private static let free = 0xFFFF_FFFF, endOfChain = 0xFFFF_FFFE, tableSector = 0xFFFF_FFFD, listSector = 0xFFFF_FFFC
    private static let largest = 0xFFFF_FFFA
    private static let smallStream = 4096

    static func isCompoundFile(_ bytes: [UInt8]) -> Bool { bytes.starts(with: signature) }

    // MARK: Reading

    init(_ file: [UInt8]) throws {
        guard CompoundFile.isCompoundFile(file) else { throw Failure.notCompoundFile }
        let bytes = Bytes(file)
        guard let shift = bytes.u16(0x1E), shift == 9 || shift == 12, let firstDirectory = bytes.u32(0x30),
              let firstMini = bytes.u32(0x3C), let firstList = bytes.u32(0x44) else { throw Failure.damaged }
        let size = 1 << shift
        let sectors = max(0, file.count / size)
        func sector(_ index: Int) -> Bytes { bytes.part((index + 1) * size, size) }

        // The sectors that hold the allocation table: 109 in the header, the rest in a chain.
        var tableSectors: [Int] = []
        for at in 0..<109 { if let index = bytes.u32(0x4C + at * 4), index <= CompoundFile.largest { tableSectors.append(index) } }
        var list = firstList, guardCount = 0
        while list <= CompoundFile.largest, guardCount <= sectors {
            let part = sector(list)
            for at in 0..<(size / 4 - 1) { if let index = part.u32(at * 4), index <= CompoundFile.largest { tableSectors.append(index) } }
            list = part.u32(size - 4) ?? CompoundFile.endOfChain
            guardCount += 1
        }
        guard tableSectors.count <= sectors + 1 else { throw Failure.damaged }
        var table: [Int] = []
        table.reserveCapacity(tableSectors.count * size / 4)
        for index in tableSectors {
            let part = sector(index)
            for at in 0..<(size / 4) { table.append(part.u32(at * 4) ?? CompoundFile.free) }
        }
        func chain(from start: Int, in table: [Int]) throws -> [Int] {
            var out: [Int] = [], next = start
            while next <= CompoundFile.largest {
                guard next < table.count, out.count <= table.count else { throw Failure.damaged }
                out.append(next)
                next = table[next]
            }
            return out
        }
        func stream(from start: Int, length: Int?) throws -> [UInt8] {
            var out: [UInt8] = []
            for index in try chain(from: start, in: table) {
                if let length, out.count >= length { break }
                out += sector(index).array
            }
            if let length, out.count > length { out.removeLast(out.count - length) }
            return out
        }

        struct Entry { var node: Node; var left: Int, right: Int, child: Int, start: Int, length: Int }
        let directory = Bytes(try stream(from: firstDirectory, length: nil))
        var entries: [Entry] = []
        for index in 0..<(directory.count / 128) {
            let part = directory.part(index * 128, 128)
            let kind = part[0x42] ?? 0
            let nameLength = max(0, min(64, part.u16(0x40) ?? 0) - 2)
            let node = Node(name: part.text(0, length: nameLength), isStorage: kind != 2, classID: part.part(0x50, 16).array,
                            state: part.u32(0x60) ?? 0, times: part.part(0x64, 16).array, data: [], children: [])
            entries.append(Entry(node: node, left: part.u32(0x44) ?? CompoundFile.free, right: part.u32(0x48) ?? CompoundFile.free,
                                 child: kind == 2 || kind == 0 ? CompoundFile.free : part.u32(0x4C) ?? CompoundFile.free,
                                 start: part.u32(0x74) ?? CompoundFile.endOfChain, length: part.u32(0x78) ?? 0))
        }
        guard let first = entries.first else { throw Failure.damaged }
        let small = Bytes(try stream(from: first.start, length: first.length))
        let miniTable = Bytes(try stream(from: firstMini, length: nil))
        let miniChain = (0..<(miniTable.count / 4)).map { miniTable.u32($0 * 4) ?? CompoundFile.free }

        var seen = Set<Int>()
        func build(_ index: Int, depth: Int) throws -> Node {
            var node = entries[index].node
            if !node.isStorage {
                let entry = entries[index]
                if entry.length > file.count { throw Failure.damaged }
                if entry.length == 0 { return node }
                if entry.length < CompoundFile.smallStream {
                    var data: [UInt8] = []
                    for part in try chain(from: entry.start, in: miniChain) {
                        if data.count >= entry.length { break }
                        data += small.part(part * 64, 64).array
                    }
                    if data.count > entry.length { data.removeLast(data.count - entry.length) }
                    node.data = data
                } else {
                    node.data = try stream(from: entry.start, length: entry.length)
                }
                return node
            }
            guard depth < 16 else { throw Failure.damaged }
            // The children are a binary tree by name; in order is enough.
            var pending = [entries[index].child]
            while let next = pending.popLast() {
                guard next < entries.count, seen.insert(next).inserted else { continue }
                pending += [entries[next].left, entries[next].right]
                node.children.append(try build(next, depth: depth + 1))
            }
            node.children.sort { CompoundFile.precedes($0.name, $1.name) }
            return node
        }
        root = try build(0, depth: 0)
    }

    /// A stream's bytes by the names on the way to it.
    func stream(_ path: String...) -> [UInt8]? {
        var node: Node? = root
        for name in path { node = node?.child(name) }
        guard let node, !node.isStorage else { return nil }
        return node.data
    }

    /// Replaces a stream, or adds it to a storage that is there.
    mutating func set(_ path: [String], _ data: [UInt8]) {
        func put(_ node: inout Node, _ rest: ArraySlice<String>) {
            guard let name = rest.first else { return }
            if let index = node.children.firstIndex(where: { $0.name == name }) {
                if rest.count == 1 { node.children[index].data = data } else { put(&node.children[index], rest.dropFirst()) }
            } else if rest.count == 1 {
                node.children.append(Node(name: name, isStorage: false, classID: Array(repeating: 0, count: 16), state: 0,
                                          times: Array(repeating: 0, count: 16), data: data, children: []))
            }
        }
        put(&root, path[...])
    }

    // MARK: Writing

    /// [MS-CFB] 2.6.4: shorter names first, then by upper-case UTF-16.
    static func precedes(_ a: String, _ b: String) -> Bool {
        let one = Array(a.utf16), two = Array(b.utf16)
        if one.count != two.count { return one.count < two.count }
        return Array(a.uppercased().utf16).lexicographicallyPrecedes(Array(b.uppercased().utf16))
    }

    /// The file, with 512-byte sectors as Project writes it.
    func bytes() -> [UInt8] {
        struct Entry { var node: Node; var left = CompoundFile.free, right = CompoundFile.free, child = CompoundFile.free
            var start = CompoundFile.endOfChain, length = 0, isRed = false }
        let size = 512
        var entries = [Entry(node: root)]
        func add(_ nodes: [Node]) -> Int {
            // A balanced tree: the middle name on top. Nodes on an unfinished last level are
            // red, so every way down passes as many black ones.
            guard !nodes.isEmpty else { return CompoundFile.free }
            let sorted = nodes.sorted { CompoundFile.precedes($0.name, $1.name) }
            let first = entries.count
            for node in sorted { entries.append(Entry(node: node)) }
            var levels = 0
            while (1 << (levels + 1)) - 1 <= sorted.count { levels += 1 }
            func link(_ low: Int, _ high: Int, _ level: Int) -> Int {
                guard low <= high else { return CompoundFile.free }
                let middle = (low + high) / 2
                entries[first + middle].isRed = level >= levels
                entries[first + middle].left = link(low, middle - 1, level + 1)
                entries[first + middle].right = link(middle + 1, high, level + 1)
                return first + middle
            }
            let top = link(0, sorted.count - 1, 0)
            for (offset, node) in sorted.enumerated() where node.isStorage {
                entries[first + offset].child = add(node.children)
            }
            return top
        }
        entries[0].child = add(root.children)

        var sectors: [UInt8] = []
        var table: [Int] = []
        func store(_ data: [UInt8]) -> Int {
            guard !data.isEmpty else { return CompoundFile.endOfChain }
            let start = table.count, count = (data.count + size - 1) / size
            for index in 0..<count { table.append(index == count - 1 ? CompoundFile.endOfChain : start + index + 1) }
            sectors += data
            sectors += [UInt8](repeating: 0, count: count * size - data.count)
            return start
        }
        var small: [UInt8] = []
        var miniTable: [Int] = []
        for index in entries.indices where !entries[index].node.isStorage {
            let data = entries[index].node.data
            entries[index].length = data.count
            if data.isEmpty { continue }
            if data.count >= CompoundFile.smallStream {
                entries[index].start = store(data)
            } else {
                let start = miniTable.count, count = (data.count + 63) / 64
                for part in 0..<count { miniTable.append(part == count - 1 ? CompoundFile.endOfChain : start + part + 1) }
                small += data
                small += [UInt8](repeating: 0, count: count * 64 - data.count)
                entries[index].start = start
            }
        }
        entries[0].length = small.count
        entries[0].start = store(small)
        let miniStart = store(miniTable.flatMap { [UInt8].le32($0) } + [UInt8](repeating: 255, count: (128 - miniTable.count % 128) % 128 * 4))
        let miniSectors = (miniTable.count + 127) / 128

        var directory: [UInt8] = []
        for (index, entry) in entries.enumerated() {
            var name = entry.node.name.utf16.prefix(31).flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }
            let nameLength = name.count + 2
            name += [UInt8](repeating: 0, count: 64 - name.count)
            directory += name + .le16(nameLength) + [index == 0 ? 5 : entry.node.isStorage ? 1 : 2, entry.isRed ? 0 : 1]
            directory += .le32(entry.left) + .le32(entry.right) + .le32(entry.child)
            directory += entry.node.classID + .le32(entry.node.state) + entry.node.times
            directory += .le32(entry.node.isStorage && index != 0 ? 0 : entry.start) + .le32(entry.length) + .le32(0)
        }
        while directory.count % size != 0 {
            directory += [UInt8](repeating: 0, count: 68) + [UInt8](repeating: 255, count: 12) + [UInt8](repeating: 0, count: 48)
        }
        let directoryStart = store(directory)

        // The table holds itself and the list of its own sectors beyond 109.
        var tableCount = 0, listCount = 0
        while true {
            let total = table.count + tableCount + listCount
            let needed = (total + 127) / 128, lists = needed > 109 ? (needed - 109 + 126) / 127 : 0
            if needed == tableCount && lists == listCount { break }
            tableCount = needed
            listCount = lists
        }
        let tableStart = table.count, listStart = tableStart + tableCount
        table += Array(repeating: CompoundFile.tableSector, count: tableCount) + Array(repeating: CompoundFile.listSector, count: listCount)
        while table.count % 128 != 0 { table.append(CompoundFile.free) }
        for value in table { sectors += .le32(value) }
        let places = (0..<tableCount).map { tableStart + $0 }
        for list in 0..<listCount {
            var part = places.dropFirst(109 + list * 127).prefix(127).flatMap { [UInt8].le32($0) }
            part += [UInt8](repeating: 255, count: 508 - part.count)
            sectors += part + .le32(list == listCount - 1 ? CompoundFile.endOfChain : listStart + list + 1)
        }

        var header = CompoundFile.signature + [UInt8](repeating: 0, count: 16)
        header += .le16(0x3E) + .le16(3) + .le16(0xFFFE) + .le16(9) + .le16(6) + [UInt8](repeating: 0, count: 10)
        header += .le32(tableCount) + .le32(directoryStart) + .le32(0) + .le32(CompoundFile.smallStream)
        header += .le32(miniStart) + .le32(miniSectors)
        header += .le32(listCount > 0 ? listStart : CompoundFile.endOfChain) + .le32(listCount)
        for index in 0..<109 { header += .le32(index < tableCount ? places[index] : CompoundFile.free) }
        return header + sectors
    }
}
