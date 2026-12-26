// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation

/// The document details Windows shows for a file (author, subject and so on), in the
/// property set format published in [MS-OLEPS].
struct PropertySet {
    struct Section {
        var format: [UInt8]
        /// Each property's number and its bytes, starting with its type.
        var values: [(id: Int, data: [UInt8])]
        var codePage: Int
    }

    private var header: [UInt8]
    var sections: [Section] = []

    // Properties of the two sections Project writes.
    static let title = 2, subject = 3, author = 4, keywords = 5, comments = 6
    static let lastAuthor = 8, revision = 9, printed = 11, created = 12, saved = 13
    static let thumbnail = 17
    static let category = 2, manager = 14, company = 15
    /// Headings and what goes under them.
    static let contents: Set<Int> = [12, 13]

    init?(_ stream: [UInt8]?) {
        guard let stream, stream.count >= 48, Bytes(stream).u16(0) == 0xFFFE else { return nil }
        let bytes = Bytes(stream)
        header = bytes.part(0, 24).array
        for index in 0..<min(4, bytes.u32(24) ?? 0) {
            guard let start = bytes.u32(28 + index * 20 + 16), let size = bytes.u32(start), let count = bytes.u32(start + 4) else { continue }
            let part = bytes.part(start, size)
            let places = (0..<min(count, 4096)).compactMap { at -> (Int, Int)? in
                guard let id = part.u32(8 + at * 8), let offset = part.u32(12 + at * 8) else { return nil }
                return (id, offset)
            }
            let ends = places.map(\.1).sorted() + [size]
            var section = Section(format: bytes.part(28 + index * 20, 16).array, values: [], codePage: 1252)
            for (id, offset) in places {
                let end = ends.first { $0 > offset } ?? size
                section.values.append((id, part.part(offset, end - offset).array))
            }
            if let page = section.values.first(where: { $0.id == 1 }) { section.codePage = Bytes(page.data).u16(4) ?? 1252 }
            sections.append(section)
        }
    }

    func text(_ id: Int, section: Int = 0) -> String? {
        guard section < sections.count, let value = sections[section].values.first(where: { $0.id == id }) else { return nil }
        let text = PropertySet.text(Bytes(value.data), codePage: sections[section].codePage)
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func text(_ value: Bytes, codePage: Int) -> String? {
        guard let type = value.u32(0), let count = value.u32(4) else { return nil }
        switch type {
        case 0x1F: return value.text(8, length: count * 2)
        case 0x1E: return string(value.part(8, count), codePage: codePage)
        case 0x0B: return value.u16(4) == 0 ? "No" : "Yes"
        case 0x03: return value.i32(4).map(String.init)
        case 0x05: return value.double(4).map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int($0)) : String($0) }
        default: return nil
        }
    }

    static func string(_ bytes: Bytes, codePage: Int) -> String {
        if codePage == 1200 { return bytes.text() }
        let list = Array(bytes.array.prefix { $0 != 0 })
        if codePage == 65001 { return String(decoding: list, as: UTF8.self) }
        return Codepage.decode(list, codePage)
    }

    /// The user's own properties by name, from the section that holds them. Ones linked to the
    /// plan's content ("% Complete", "Cost") are Project's: each has a twin that says what it
    /// is linked to.
    var custom: [String: String] {
        let known = Set(sections.dropFirst().first?.values.map(\.id) ?? [])
        return customNames.reduce(into: [:]) { out, own in
            if !known.contains(own.id | PropertySet.link), let value = text(own.id, section: 1) { out[own.name] = value }
        }
    }

    /// Added to a property's number for its twin.
    private static let link = 0x100_0000

    private var customNames: [(id: Int, name: String)] {
        guard sections.count > 1, let names = sections[1].values.first(where: { $0.id == 0 }) else { return [] }
        let page = sections[1].codePage, bytes = Bytes(names.data)
        var out: [(id: Int, name: String)] = [], at = 4
        for _ in 0..<min(bytes.u32(0) ?? 0, 4096) {
            guard let id = bytes.u32(at), let count = bytes.u32(at + 4) else { break }
            let length = page == 1200 ? count * 2 : count
            let name = PropertySet.string(bytes.part(at + 8, length), codePage: page)
            at += 8 + (page == 1200 ? (length + 3) / 4 * 4 : length)
            if !name.isEmpty { out.append((id, name)) }
        }
        return out
    }

    // MARK: Writing

    mutating func set(_ id: Int, _ text: String?, section: Int = 0) {
        guard section < sections.count else { return }
        sections[section].values.removeAll { $0.id == id }
        guard let text, !text.isEmpty else { return }
        sections[section].values.append((id, PropertySet.value(text)))
    }

    mutating func remove(_ ids: Set<Int>, section: Int = 0) {
        guard section < sections.count else { return }
        sections[section].values.removeAll { ids.contains($0.id) }
    }

    /// Changes a date there is: hundreds of nanoseconds since 1601.
    mutating func set(_ id: Int, date: Date, section: Int = 0) {
        guard section < sections.count, let index = sections[section].values.firstIndex(where: { $0.id == id }) else { return }
        let ticks = Int((date.timeIntervalSince1970 + 11_644_473_600) * 10_000_000)
        sections[section].values[index].data = .le32s(0x40, ticks & 0xFFFF_FFFF, ticks >> 32)
    }

    private static func value(_ text: String) -> [UInt8] {
        [UInt8].le32s(0x1F, text.utf16.count + 1) + [UInt8].text(text)
    }

    /// Replaces the user's own properties. `keepsOthers` leaves those that `custom` doesn't have, such as dates, and one with the
    /// same value stays a number or a yes or no. Project's own go: it makes them again whenever it saves.
    mutating func setCustom(_ values: [String: String], keepsOthers: Bool = false) {
        var all: [(name: String, data: [UInt8], link: [UInt8]?)] = []
        if keepsOthers, sections.count > 1 {
            let old = custom, page = sections[1].codePage, own = Dictionary(sections[1].values.map { ($0.id, $0.data) }, uniquingKeysWith: { first, _ in first })
            // The new section has its text as UTF-16.
            func converted(_ data: [UInt8]) -> [UInt8] {
                Bytes(data).u32(0) == 0x1E ? PropertySet.value(PropertySet.text(Bytes(data), codePage: page) ?? "") : data
            }
            for (id, name) in customNames {
                guard let data = own[id] else { continue }
                if let link = own[id | PropertySet.link] {
                    if PropertySet.text(Bytes(link), codePage: page) != name { all.append((name, converted(data), converted(link))) }
                } else if old[name] == values[name] {
                    all.append((name, converted(data), nil))
                }
            }
        }
        let there = Set(all.map(\.name))
        for name in values.keys.sorted() where !there.contains(name) { all.append((name, PropertySet.value(values[name] ?? ""), nil)) }
        if sections.count > 1 { sections.removeSubrange(1...) }
        guard !all.isEmpty, !sections.isEmpty else { return }
        // {D5CDD505-2E9C-101B-9397-08002B2CF9AE}
        let format: [UInt8] = [0x05, 0xD5, 0xCD, 0xD5, 0x9C, 0x2E, 0x1B, 0x10, 0x93, 0x97, 0x08, 0x00, 0x2B, 0x2C, 0xF9, 0xAE]
        var names: [UInt8] = .le32(all.count)
        var section = Section(format: format, values: [], codePage: 1200)
        for (index, own) in all.enumerated() {
            let text = [UInt8].text(own.name)
            names += [UInt8].le32s(index + 2, text.count / 2) + text
            names += [UInt8](repeating: 0, count: (4 - text.count % 4) % 4)
            section.values.append((index + 2, own.data))
            if let link = own.link { section.values.append((index + 2 | PropertySet.link, link)) }
        }
        section.values.insert((0, names), at: 0)
        section.values.insert((1, .le32(2) + .le32(1200)), at: 1)
        sections.append(section)
    }

    func bytes() -> [UInt8] {
        var out = header + .le32(sections.count)
        var parts: [[UInt8]] = []
        var start = 28 + sections.count * 20
        for section in sections {
            var index: [UInt8] = [], data: [UInt8] = []
            for value in section.values {
                index += [UInt8].le32s(value.id, 8 + section.values.count * 8 + data.count)
                data += value.data
                data += [UInt8](repeating: 0, count: (4 - data.count % 4) % 4)
            }
            let part = [UInt8].le32s(8 + index.count + data.count, section.values.count) + index + data
            out += section.format + .le32(start)
            start += part.count
            parts.append(part)
        }
        return out + parts.flatMap { $0 }
    }
}

/// Text in the older single-byte and double-byte Windows alphabets.
enum Codepage {
    static func decode(_ bytes: [UInt8], _ page: Int) -> String {
        if bytes.allSatisfy({ $0 < 0x80 }) { return String(decoding: bytes, as: UTF8.self) }
        let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringConvertWindowsCodepageToEncoding(UInt32(page)))
        if encoding != UInt(kCFStringEncodingInvalidId), let text = String(bytes: bytes, encoding: String.Encoding(rawValue: encoding)) { return text }
        return String(bytes: bytes, encoding: .windowsCP1252) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }
}
