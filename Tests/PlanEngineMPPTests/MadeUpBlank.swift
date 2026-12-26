// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import Foundation
@testable import PlanEngineMPP

/// A blank plan made up for these tests, with the tables and settings the writer fills in and
/// nothing of Project's own: no plan saved by Project can be in this repository. Project
/// itself couldn't open it, as it has no views. The kinds of field and the block each is in are
/// those of a current version of Project (docs/MPP.md); where each is kept there is made up here.
enum MadeUpBlank {
    private enum Kind: Int { case long = 3, short = 2, double = 101, guid = 72 }

    /// The fields of one block of a row: the flags, the values of fixed length in their order, and those kept by themselves.
    private struct Block {
        var flags = "", fixed: [(kind: Kind, fields: String)] = [], own = ""
        /// Kept by themselves too, but two bytes long.
        var ownShorts = ""
    }

    private static let tasks = [
        Block(flags: "19 24 34 71-82 92 98 109 129 131-133 158-159 194 199 204 210-212 222-223 231-232 246-247 252-253 292-301 376-382 386 388 399 436 453 455-456 459-479",
              fixed: [(.long, "18 20-21 23 28-29 31 35-42 86 93 99-100 160 201 387 401 437-439"), (.short, "17 25 32-33 128 178 181 200 249"), (.double, "0 2 4-5 7-8 10 171-172 480")],
              own: "0-480", ownShorts: "147-148 152 179 183-185 202 337-343"),
        Block(flags: "659-698 969-1008 1279-1280 1293 1332 1381-1385 1408 1419 1424-1426 1431-1432 1436",
              fixed: [(.long, "1250 1255 1283-1284 1288"), (.short, "1173 1289"), (.double, "1145"), (.guid, "1143 1151")],
              own: "481-1441", ownShorts: "488 499 510 521 532 550 561 572 583 594 649-658 899-908 1119 1122 1147"),
    ]
    private static let resources = [
        Block(flags: "25 34 81-82 84 93 126-135 149 158 163 195-204 298 315-337 339",
              fixed: [(.long, "0 27 56-58"), (.short, "19 70-71 272"), (.double, "4 6-7 11-14 16 18 21-22 26 38-40 47-49")],
              own: "0-340", ownShorts: "35 120-122 245-251"),
        Block(flags: "445 506-545 686 691 696 735-736 752 800 841 843 877 881-882", fixed: [(.double, "730"), (.guid, "728-729")], own: "341-882", ownShorts: "496-505 699 878 880"),
    ]
    private static let assignments = [
        Block(flags: "40-42 68 70 72-73 75-76 78 83-84 122-132 141 157 188-197 258 265 269 277 280 284-285",
              fixed: [(.long, "0-2 20-21 24-25 81 145 264"), (.short, "55 80 270"), (.double, "7-8 10-12 26 28-29")], own: "0-286", ownShorts: "22 116-118 238-244"),
        Block(flags: "441-460 643-644 651 664 725-726 770-771 773", fixed: [(.guid, "636-638")], own: "287-773", ownShorts: "431-440 605 609"),
    ]
    private static let calendars = [Block(flags: "0 11 23", fixed: [(.long, "6-7 9")], own: "1 8 19"), Block(flags: "25 34", fixed: [(.guid, "27-29")], own: "26 30 35-39")]
    private static let links = [Block(flags: "8 16", fixed: [(.long, "0 2 5"), (.short, "7"), (.long, "9"), (.short, "10")]), Block(flags: "28", fixed: [(.guid, "21-23")])]
    private static let outlineCodes = [Block(flags: "2-6", fixed: [(.long, "0-1"), (.short, "11"), (.long, "13")], own: "8"),
                                       Block(flags: "33", fixed: [(.guid, "19"), (.short, "21"), (.guid, "25")], own: "22-23 27-28 30-32")]
    /// Project 2010's order.
    private static let olderCalendars = [Block(flags: "0 11 23", fixed: [(.long, "9 6-7")], own: "1 8 19"), calendars[1]]
    private static let olderLinks = [Block(flags: "8 16", fixed: [(.long, "0 2 5"), (.short, "7 10"), (.long, "9")]), links[1]]

    private static func numbers(_ text: String) -> [Int] {
        text.split(separator: " ").flatMap { part -> [Int] in
            let ends = part.split(separator: "-").compactMap { Int($0) }
            return Array(ends[0]...ends[ends.count - 1])
        }
    }

    /// A table's map, where it has each field of fixed length, and how much of a row those take.
    private struct Map { var bytes: [UInt8] = [], places: [Int: (block: Int, offset: Int)] = [:], lengths = [0, 0], counts = [0, 0] }

    /// `limit` is the first field an older version doesn't have.
    private static func map(_ blocks: [Block], limit: Int = .max) -> Map {
        var out = Map(), known: Set<Int> = []
        for (block, fields) in blocks.enumerated() {
            func add(_ field: Int, _ kind: Int, _ offset: Int = 65535) {
                guard field < limit, known.insert(field).inserted else { return }
                out.bytes += .joined(.zeros(4), .le16(offset), .zeros(6), .le32(field), .zeros(4), .le16(kind), .zeros(6))
                out.counts[block] += 1
            }
            for field in numbers(fields.flags) { add(field, FieldMap.flag) }
            for part in fields.fixed {
                for field in numbers(part.fields) {
                    out.places[field] = (block, out.lengths[block])
                    add(field, part.kind.rawValue, out.lengths[block])
                    out.lengths[block] += [.long: 4, .short: 2, .double: 8, .guid: 16][part.kind]!
                }
            }
            for field in numbers(fields.ownShorts) { add(field, 2) }
            for field in numbers(fields.own) { add(field, 8) }
        }
        return out
    }

    /// `isOlder` for one as an older version of Project lays it out: without the newest fields, and with those of links and calendars in another order.
    static func data(isOlder: Bool = false) -> Data {
        func folder(_ name: String, _ children: [CompoundFile.Node]) -> CompoundFile.Node {
            CompoundFile.Node(name: name, isStorage: true, classID: .zeros(16), state: 0, times: .zeros(16), data: [], children: children)
        }
        func stream(_ name: String, _ data: [UInt8]) -> CompoundFile.Node {
            CompoundFile.Node(name: name, isStorage: false, classID: .zeros(16), state: 0, times: .zeros(16), data: data, children: [])
        }
        /// A table with `front` of the places Project keeps at the front, then rows with these values and all else 0.
        func table(_ name: String, _ map: Map, front: Int = 0, rows: [[Int: Int]] = [], custom: Bool = false) -> CompoundFile.Node {
            var blocks = [(flags: [UInt8](), data: [UInt8]()), (flags: [UInt8](), data: [UInt8]())]
            func add(_ data: [[UInt8]], isPlace: Bool = false) {
                for block in 0..<2 {
                    blocks[block].flags += .le32(isPlace && block == 0 ? 4 : 0) + .le32(blocks[block].data.count) + .zeros(map.counts[block] / 8 + 1)
                    blocks[block].data += data[block]
                }
            }
            for number in 0..<front { add([.le32(number | 0xFFFF_0000) + .zeros(12), .zeros(map.lengths[1])], isPlace: true) }
            for values in rows {
                var row = map.lengths.map { [UInt8].zeros($0) }
                for (field, value) in values {
                    let place = map.places[field]!
                    row[place.block].put(.le32(value), at: place.offset)
                }
                add(row)
            }
            func header(_ length: Int) -> [UInt8] { .joined(.le32(0xFADF_ADBA), .le32(4), .le32(front + rows.count), .le32(length)) }
            return folder(name, [
                stream("FixedMeta", header(blocks[0].data.count) + blocks[0].flags), stream("FixedData", blocks[0].data),
                stream("Fixed2Meta", header(blocks[1].data.count) + blocks[1].flags), stream("Fixed2Data", blocks[1].data),
                stream("VarMeta", .zeros(24)), stream("Var2Data", []),
            ] + (custom ? [stream("Props", PropertyStream(.zeros(16)).bytes())] : []))
        }

        let task = map(tasks, limit: isOlder ? 1337 : .max), resource = map(resources, limit: isOlder ? 802 : .max), assignment = map(assignments)
        let link = map(isOlder ? olderLinks : links), calendar = map(isOlder ? olderCalendars : calendars), code = map(outlineCodes)
        let tables = [
            table("TBkndTask", task, front: 3, rows: [[86: 0], [86: 1, 23: 1], [86: 2, 23: 2]], custom: true),
            table("TBkndRsc", resource, front: 3, rows: [[27: 0]], custom: true),
            table("TBkndAssn", assignment, rows: [[0: 1, 1: 2]], custom: true),
            table("TBkndCons", link, rows: [[0: 1, 2: 1, 5: 2]]),
            table("TBkndCal", calendar, front: 4, rows: [[9: 1, 6: 0, 7: -1], [9: 2, 6: 1, 7: 0]]),
            table("TBkndOutlCode", code, front: 3),
        ]
        var settings = PropertyStream(.zeros(16))
        for (key, map) in [(ProjectKey.taskMap, task), (ProjectKey.resourceMap, resource), (ProjectKey.calendarMap, calendar),
                           (ProjectKey.assignmentMap, assignment), (ProjectKey.linkMap, link), (ProjectKey.outlineCodeMap, code)] { settings.set(key, map.bytes, type: 1) }
        for key in [ProjectKey.scheduleFromStart, ProjectKey.currencyPosition, ProjectKey.currencyDigits, ProjectKey.durationUnit, ProjectKey.workUnit,
                    ProjectKey.splitsInProgress, ProjectKey.autolink, ProjectKey.startTime, ProjectKey.finishTime, ProjectKey.firstWeekday,
                    ProjectKey.fiscalStartMonth, ProjectKey.taskType, ProjectKey.effortDriven, ProjectKey.multipleCriticalPaths, ProjectKey.linksWin,
                    ProjectKey.fiscalYearByStart, ProjectKey.entersActualCosts, ProjectKey.spreadsActualCost, ProjectKey.estimated,
                    ProjectKey.daysPerMonth, ProjectKey.earnedValueMethod, ProjectKey.earnedValueBaseline, ProjectKey.newTasksManual] {
            settings.set(key, .le16(0), type: 2)
        }
        for key in [ProjectKey.criticalSlack, ProjectKey.minutesPerDay, ProjectKey.minutesPerWeek] { settings.set(key, .le32(0), type: 3) }
        for number in [1, 2, 3, 4, 5, 8] { for kind in [0x1_0000, 0x80_0000, 0x100_0000, 0x200_0000] { settings.set(kind + number, .le32(0), type: 3) } }
        for key in [CustomFieldSettings.calculations, CustomFieldSettings.companions, CustomFieldSettings.shapes] { settings.set(key, [], type: 1) }

        var file = try! CompoundFile(CompoundFile.empty.bytes())
        file.root.children = [folder(MPPFile.project, tables + [stream("Props", settings.bytes())])]
        return Data(file.bytes())
    }
}

extension CompoundFile {
    /// A container with nothing in it: a header, its table and its directory.
    static var empty: CompoundFile {
        var header: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + .zeros(16)
        header += .joined(.le16(0x3E), .le16(3), .le16(0xFFFE), .le16(9), .le16(6), .zeros(10))
        header += .joined(.le32(1), .le32(0), .le32(0), .le32(4096), .le32(0xFFFF_FFFE), .le32(0), .le32(0xFFFF_FFFE), .le32(0))
        let unused: [UInt8] = [UInt8](repeating: 255, count: 108 * 4)
        header += .joined(.le32(1), unused)
        var directory: [UInt8] = .text("Root Entry")
        let kind: [UInt8] = [5, 1], links: [UInt8] = [UInt8](repeating: 255, count: 12)
        directory += .zeros(64 - directory.count)
        directory += .joined(.le16(22), kind, links, .zeros(36), .le32(0xFFFF_FFFE), .zeros(8))
        directory += .zeros(512 - directory.count)
        let free: [UInt8] = [UInt8](repeating: 255, count: 504)
        let table: [UInt8] = .joined(.le32(0xFFFF_FFFE), .le32(0xFFFF_FFFD), free)
        return try! CompoundFile(header + directory + table)
    }
}
