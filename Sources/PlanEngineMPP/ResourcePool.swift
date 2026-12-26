// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation

/// Another Microsoft Project file that a plan shares its resources with.
public struct LinkedPlan: Hashable, Sendable {
    /// Where the file was when Project last saved the plan, as Windows writes it: `C:\Plans\Pool.mpp`.
    public var path: String
    /// The way to it from the plan's own folder: `Pool.mpp` or `..\Shared\Pool.mpp`. Empty if there is none, as from another drive.
    public var relativePath: String

    public init(path: String, relativePath: String = "") {
        self.path = path
        self.relativePath = relativePath
    }

    /// What the file is called, without its folders.
    public var fileName: String { path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path }
}

/// A path as Windows keeps it in files: the class of a file moniker, then [MS-OSHARED] 2.3.7.8.
struct FileMoniker: Equatable {
    static let classID: [UInt8] = [3, 3, 0, 0, 0, 0, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46]

    /// How many steps up it starts, of which the first is from a file to its folder. 0 for a whole path.
    var up = 0
    /// After steps up it starts with a backslash.
    var path: String

    init(path: String) { self.path = path }

    /// A path from the folder of the file that has it.
    init(relativePath: String) {
        var rest = Substring(relativePath)
        up = 1
        while rest.hasPrefix("..\\") {
            rest = rest.dropFirst(3)
            up += 1
        }
        path = "\\" + rest
    }

    /// The moniker at `offset`, and where it ends.
    static func read(_ bytes: Bytes, at offset: Int) -> (moniker: FileMoniker, end: Int)? {
        guard bytes.part(offset, 16).array == classID, let up = bytes.u16(offset + 16), let length = bytes.u32(offset + 18), length <= 32_767,
              bytes.u16(offset + 24 + length) == 0xDEAD, let size = bytes.u32(offset + 46 + length) else { return nil }
        let plain = bytes.part(offset + 22, length).array.prefix { $0 != 0 }
        var moniker = FileMoniker(path: String(bytes: plain, encoding: .windowsCP1252) ?? String(decoding: plain, as: UTF8.self))
        moniker.up = up
        var end = offset + 50 + length
        if size > 0 {
            // The path in full; the one before is then its short form.
            guard let count = bytes.u32(end), count + 6 == size, bytes.u16(end + 4) == 3, end + size <= bytes.count else { return nil }
            moniker.path = bytes.text(end + 6, length: count)
            end += size
        }
        return (moniker, end)
    }

    var bytes: [UInt8] {
        let plain = [UInt8](path.data(using: .windowsCP1252, allowLossyConversion: true) ?? Data()) + [0]
        var out = FileMoniker.classID + .le16(up) + .le32(plain.count) + plain + .le16(server) + .le16(0xDEAD) + .zeros(20)
        if path.utf8.allSatisfy({ $0 < 128 }) { return out + .le32(0) }
        let full = [UInt8](Array.text(path).dropLast(2))
        out += .le32(full.count + 6) + .le32(full.count) + .le16(3) + full
        return out
    }

    /// Where the server and its share end in `\\server\share\Plans\Pool.mpp`.
    private var server: Int {
        guard path.hasPrefix("\\\\") else { return 0xFFFF }
        return 2 + path.dropFirst(2).split(separator: "\\", maxSplits: 2, omittingEmptySubsequences: false).prefix(2).joined(separator: "\\").utf16.count
    }
}

/// The settings that say which files a plan shares its resources with (docs/MPP.md 4.11).
enum ResourceSharing {
    /// `ProjectKey.sharing`: a plan that is a pool, one that uses a pool, neither, and one that uses a pool that wasn't open.
    private static let isPool = 1, usesPool = 2, usesClosedPool = 4

    static func read(_ settings: PropertyStream) -> (pool: LinkedPlan?, sharers: [LinkedPlan]) {
        let links = self.links(settings[ProjectKey.linkedPlans] ?? .empty)
        switch settings[ProjectKey.sharing]?.u16(0) {
        case isPool: return (nil, links)
        case usesPool, usesClosedPool:
            guard let path = settings[ProjectKey.pool].flatMap({ FileMoniker.read($0, at: 0)?.moniker.path }), !path.isEmpty else { return (links.first, []) }
            return (links.first { $0.path == path } ?? LinkedPlan(path: path), [])
        default: return (nil, [])
        }
    }

    /// Each linked file is there twice, first with its whole path.
    private static func links(_ list: Bytes) -> [LinkedPlan] {
        var out: [LinkedPlan] = [], at = 0
        while at < list.count {
            guard list[at] == FileMoniker.classID[0], let (moniker, end) = FileMoniker.read(list, at: at) else {
                at += 1
                continue
            }
            if moniker.up == 0 {
                if out.last?.path != moniker.path { out.append(LinkedPlan(path: moniker.path)) }
            } else if let last = out.last, last.relativePath.isEmpty {
                // The way there ends as the whole path does, where letters that a code page is needed for may be written out.
                let steps = moniker.path.split(separator: "\\").count
                let rest = moniker.path.utf8.allSatisfy { $0 < 128 } ? moniker.path.split(separator: "\\") : last.path.split(separator: "\\").suffix(steps)
                out[out.count - 1].relativePath = String(repeating: "..\\", count: moniker.up - 1) + rest.joined(separator: "\\")
            }
            at = end
        }
        return out
    }

    /// Makes the plan one that uses `pool`, as Project saves it when the pool isn't open. A pool stays one: Project doesn't let it use another.
    /// Gives whether it did.
    static func use(_ pool: LinkedPlan, in settings: inout PropertyStream) -> Bool {
        guard settings[ProjectKey.sharing]?.u16(0) != isPool, !pool.path.isEmpty, read(settings).pool != pool else { return false }
        let whole = FileMoniker(path: pool.path).bytes, way = pool.relativePath.isEmpty ? whole : FileMoniker(relativePath: pool.relativePath).bytes
        // How long it is, how many parts it has and where they start; one link; the GUID of the plan it goes to, which only Project knows;
        // what the other plan is to this one; its path; and the way there.
        var list: [UInt8] = .joined(.le32s(0, 4, 24), .le16(28), .le16(8), .le16(48), .le16(32), .le16(48 + whole.count), .le16(56), .le32(1), .zeros(16), .le16(4), .le16(4))
        list += whole + way
        list.put(.le32(list.count), at: 0)
        settings.set(ProjectKey.pool, whole, type: 0)
        settings.set(ProjectKey.linkedPlans, list, type: 0)
        settings.set(ProjectKey.sharing, .le16(usesClosedPool), type: 2)
        settings.set(ProjectKey.sawPool, .le16(0), type: 2)
        settings.set(ProjectKey.hasSharers, .le32(0), type: 4)
        settings.set(ProjectKey.hasLinkedPlans, .le32(1), type: 4)
        return true
    }

    /// What `Props14` repeats of it.
    static let repeated = [ProjectKey.sharing, ProjectKey.pool]
}
