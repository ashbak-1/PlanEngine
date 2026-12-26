// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine

/// The hyperlink of a task, a resource or an assignment, as its row has it (docs/MPP.md, 4.12).
enum HyperlinkBytes {
    private static let header = 12, places: [WritableKeyPath<Hyperlink, String>] = [\.text, \.address, \.subAddress, \.screenTip]

    /// Nil for one that is laid out in another way. In a file that is saved over it stays.
    static func read(_ bytes: Bytes) -> Hyperlink? {
        guard let count = bytes.u16(8) else { return nil }
        var link = Hyperlink(), at = header
        for _ in 0..<count {
            guard let length = bytes.u32(at), let number = bytes.u32(at + 4), bytes.u32(at + 8) == header, length <= bytes.count - at - header else { return nil }
            if places.indices.contains(number) { link[keyPath: places[number]] = bytes.part(at + header, length).text() }
            at += header + length
        }
        return link.isEmpty ? nil : link
    }

    static func bytes(_ link: Hyperlink) -> [UInt8] {
        let parts = places.enumerated().flatMap { number, place -> [UInt8] in
            let text = [UInt8].text(link[keyPath: place])
            return .le32(text.count) + .le32(number) + .le32(header) + text
        }
        return .le32(header + parts.count) + .le16(0) + .le16(0x8001) + .le16(places.count) + .le16(0) + parts
    }
}

/// What Project shows while the pointer rests on a link, by the unique numbers of the rows. Its XML has no place for it.
struct ScreenTips {
    var tasks: [Int: String] = [:], resources: [Int: String] = [:], assignments: [Int: String] = [:]

    func add(to project: inout Project) {
        func add<Row: Identifiable>(_ tips: [Int: String], _ rows: WritableKeyPath<Project, [Row]>, _ link: WritableKeyPath<Row, Hyperlink?>) where Row.ID == Int {
            guard !tips.isEmpty else { return }
            for index in project[keyPath: rows].indices {
                if let tip = tips[project[keyPath: rows][index].id] { project[keyPath: rows][index][keyPath: link]?.screenTip = tip }
            }
        }
        add(tasks, \.tasks, \.hyperlink)
        add(resources, \.resources, \.hyperlink)
        add(assignments, \.assignments, \.hyperlink)
    }
}
