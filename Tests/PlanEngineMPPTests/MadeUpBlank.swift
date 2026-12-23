// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation
@testable import PlanEngineMPP

/// A blank plan made up for these tests, with the tables and settings the writer fills in and
/// nothing of Project's own: no plan saved by Project can be in this repository. Project
/// itself couldn't open it, as it has no views. The kinds of field are those of a current
/// version of Project (docs/MPP.md); where each is kept in a row is made up here.
enum MadeUpBlank {
    /// Fields by how they are held. Any other is kept by itself, of any length.
    private struct Kinds { var flags, longs, shorts, doubles, guids, looseShorts: String }

    private static let tasks = Kinds(
        flags: "19 24 34 71-82 92 98 109 129 131-133 158-159 194 199 204 210-212 222-223 231-232 246-247 252-253 292-301 376-382 386 388 399 436 453 455-456 459-479 659-698 969-1008 1279-1280 1293 1332 1381-1385 1408 1419 1424-1426 1431-1432 1436",
        longs: "18 20-21 23 28-29 31 35-42 86 93 99-100 160 201 387 401 437-439 1250 1255 1283-1284 1288",
        shorts: "17 25 32-33 128 178 181 200 249 1173 1289", doubles: "0 2 4-5 7-8 10 171-172 480 1145", guids: "1143 1151",
        looseShorts: "147-148 152 179 183-185 202 337-343 488 499 510 521 532 550 561 572 583 594 649-658 899-908 1119 1122 1147")
    private static let resources = Kinds(
        flags: "25 34 81-82 84 93 126-135 149 158 163 195-204 298 315-337 339 445 506-545 686 691 696 735-736 752 800 841 843 877 881-882",
        longs: "0 27 56-58", shorts: "19 70-71 272", doubles: "4 6-7 11-14 16 18 21-22 26 38-40 47-49 730", guids: "728-729",
        looseShorts: "35 120-122 245-251 496-505 699 878 880")
    private static let links = Kinds(flags: "0 11 23 25 34", longs: "", shorts: "", doubles: "", guids: "", looseShorts: "")
    private static let assignments = Kinds(
        flags: "40-42 68 70 72-73 75-76 78 83-84 122-132 141 157 188-197 258 265 269 277 280 284-285 441-460 643-644 651 664 725-726 770-771 773",
        longs: "0-2 20-21 24-25 81 145 264", shorts: "55 80 270", doubles: "7-8 10-12 26 28-29", guids: "636-638",
        looseShorts: "22 116-118 238-244 431-440 605 609")
    private static let calendars = Kinds(flags: "8 16 28", longs: "", shorts: "", doubles: "", guids: "", looseShorts: "")

    private static func numbers(_ text: String) -> [Int] {
        text.split(separator: " ").flatMap { part -> [Int] in
            let ends = part.split(separator: "-").compactMap { Int($0) }
            return Array(ends[0]...ends[ends.count - 1])
        }
    }

    /// A table's map, and how much of a row its fixed-length fields take.
    private static func map(_ kinds: Kinds, from start: Int = 0) -> (bytes: [UInt8], places: [Int: Int], length: Int) {
        var bytes: [UInt8] = [], places: [Int: Int] = [:], at = start, known: Set<Int> = []
        func add(_ field: Int, _ kind: Int, _ offset: Int) {
            bytes += .joined(.zeros(4), .le16(offset), .zeros(6), .le32(field), .zeros(4), .le16(kind), .zeros(6))
            known.insert(field)
        }
        for field in numbers(kinds.flags) { add(field, FieldMap.flag, 65535) }
        for (text, kind, length) in [(kinds.longs, 3, 4), (kinds.shorts, 2, 2), (kinds.doubles, 101, 8), (kinds.guids, 72, 16)] {
            for field in numbers(text) {
                add(field, kind, at)
                places[field] = at
                at += length
            }
        }
        for field in numbers(kinds.looseShorts) { add(field, 2, 65535) }
        for field in 0..<1500 where !known.contains(field) { add(field, 8, 65535) }
        return (bytes, places, at)
    }

    static func data() -> Data {
        func folder(_ name: String, _ children: [CompoundFile.Node]) -> CompoundFile.Node {
            CompoundFile.Node(name: name, isStorage: true, classID: .zeros(16), state: 0, times: .zeros(16), data: [], children: children)
        }
        func stream(_ name: String, _ data: [UInt8]) -> CompoundFile.Node {
            CompoundFile.Node(name: name, isStorage: false, classID: .zeros(16), state: 0, times: .zeros(16), data: data, children: [])
        }
        func table(_ name: String, flags: (Int, Int), rows: [([UInt8], [UInt8])], custom: Bool = false) -> CompoundFile.Node {
            var one: [UInt8] = [], two: [UInt8] = [], first: [UInt8] = [], second: [UInt8] = []
            for row in rows {
                one += .zeros(4) + .le32(first.count) + .zeros(flags.0 - 8)
                two += .zeros(4) + .le32(second.count) + .zeros(flags.1 - 8)
                first += row.0
                second += row.1
            }
            func header(_ length: Int) -> [UInt8] { .joined(.le32(0xFADF_ADBA), .le32(4), .le32(rows.count), .le32(length)) }
            return folder(name, [
                stream("FixedMeta", header(first.count) + one), stream("FixedData", first),
                stream("Fixed2Meta", header(second.count) + two), stream("Fixed2Data", second),
                stream("VarMeta", .zeros(24)), stream("Var2Data", []),
            ] + (custom ? [stream("Props", PropertyStream(.zeros(16)).bytes())] : []))
        }
        func row(_ map: (bytes: [UInt8], places: [Int: Int], length: Int), _ values: [Int: Int]) -> ([UInt8], [UInt8]) {
            var out = [UInt8].zeros(max(100, map.length))
            for (field, value) in values { out.put(.le32(value), at: map.places[field]!) }
            return (out, .zeros(48))
        }
        // The places Project keeps at the front of its tables.
        func front(_ count: Int) -> [([UInt8], [UInt8])] { (0..<count).map { (.le32($0 | 0xFFFF_0000) + .zeros(12), .zeros(16)) } }

        let task = map(tasks), resource = map(resources), assignment = map(assignments), link = map(links), calendar = map(calendars)
        let tables = [
            table("TBkndTask", flags: (47, 92), rows: front(3) + [row(task, [86: 0]), row(task, [86: 1, 23: 1]), row(task, [86: 2, 23: 2])], custom: true),
            table("TBkndRsc", flags: (37, 50), rows: front(3) + [row(resource, [27: 0])], custom: true),
            table("TBkndAssn", flags: (34, 53), rows: [row(assignment, [0: 1, 1: 2])], custom: true),
            table("TBkndCons", flags: (10, 9), rows: [(.joined(.le32(1), .le32(1), .le32(2), .zeros(8)), .zeros(48))]),
            table("TBkndCal", flags: (10, 9), rows: front(4) + [(.joined(.le32(0), .le32(-1), .le32(1)), .zeros(48)), (.joined(.le32(1), .le32(0), .le32(2)), .zeros(48))]),
            table("TBkndOutlCode", flags: (10, 10), rows: front(3)),
        ]
        var settings = PropertyStream(.zeros(16))
        for (key, map) in [(ProjectKey.taskMap, task), (ProjectKey.resourceMap, resource), (ProjectKey.linkMap, link),
                           (ProjectKey.assignmentMap, assignment), (131_096, calendar)] { settings.set(key, map.bytes, type: 1) }
        for key in [ProjectKey.scheduleFromStart, ProjectKey.currencyPosition, ProjectKey.currencyDigits, ProjectKey.durationUnit, ProjectKey.workUnit,
                    ProjectKey.splitsInProgress, ProjectKey.autolink, ProjectKey.startTime, ProjectKey.finishTime, ProjectKey.firstWeekday,
                    ProjectKey.fiscalStartMonth, ProjectKey.taskType, ProjectKey.effortDriven, ProjectKey.multipleCriticalPaths, ProjectKey.linksWin,
                    ProjectKey.fiscalYearByStart, ProjectKey.entersActualCosts, ProjectKey.spreadsActualCost, ProjectKey.estimated,
                    ProjectKey.daysPerMonth, ProjectKey.earnedValueMethod, ProjectKey.earnedValueBaseline, ProjectKey.newTasksManual] {
            settings.set(key, .le16(0), type: 2)
        }
        for key in [ProjectKey.criticalSlack, ProjectKey.minutesPerDay, ProjectKey.minutesPerWeek] { settings.set(key, .le32(0), type: 3) }
        for number in [1, 2, 3, 4, 5, 8] { for kind in [0x1_0000, 0x80_0000, 0x100_0000, 0x200_0000] { settings.set(kind + number, .le32(0), type: 3) } }
        settings.set(0x240_138C, [], type: 1)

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
