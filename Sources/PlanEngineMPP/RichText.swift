// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation

/// Notes, which `.mpp` files hold as Rich Text Format. PlanEngine keeps the words.
enum RichText {
    private static let hidden: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "pict", "object", "header", "footer", "listtable", "listoverridetable",
        "generator", "fldinst", "themedata", "datastore",
    ]

    /// The text of a note; anything that isn't RTF is taken as it is.
    static func plain(_ bytes: Bytes) -> String {
        let all = bytes.array
        guard all.starts(with: Array("{\\rtf".utf8)) else {
            return bytes.count >= 2 && bytes[1] == 0 ? bytes.text() : PropertySet.string(bytes, codePage: 1252)
        }
        struct Group { var isHidden = false, skip = 1 }
        var out: [UInt16] = [], pending: [UInt8] = []
        var groups = [Group()]
        var page = 1252, at = 0, skipping = 0
        func flush() {
            guard !pending.isEmpty else { return }
            out += Array(Codepage.decode(pending, page).utf16)
            pending = []
        }
        func add(_ text: String) {
            flush()
            if !groups[groups.count - 1].isHidden { out += Array(text.utf16) }
        }
        func byte(_ value: UInt8) {
            if skipping > 0 { skipping -= 1 } else if !groups[groups.count - 1].isHidden { pending.append(value) }
        }
        loop: while at < all.count {
            let character = all[at]
            at += 1
            switch character {
            case 0: break loop
            case UInt8(ascii: "{"):
                flush()
                skipping = 0
                groups.append(groups[groups.count - 1])
            case UInt8(ascii: "}"):
                flush()
                skipping = 0
                if groups.count > 1 { groups.removeLast() }
                if groups.count == 1 { break loop }
            case 10, 13: continue
            case UInt8(ascii: "\\"):
                guard at < all.count else { break loop }
                let next = all[at]
                if !(next | 0x20 >= 97 && next | 0x20 <= 122) {
                    at += 1
                    switch next {
                    case UInt8(ascii: "'"):
                        if at + 2 <= all.count, let value = UInt8(String(decoding: all[at..<(at + 2)], as: UTF8.self), radix: 16) { byte(value) }
                        at = min(all.count, at + 2)
                    case UInt8(ascii: "*"): groups[groups.count - 1].isHidden = true
                    case UInt8(ascii: "~"): add("\u{A0}")
                    case UInt8(ascii: "_"): add("\u{2011}")
                    case 10, 13: add("\n")
                    default: byte(next)
                    }
                    continue
                }
                let start = at
                while at < all.count, all[at] | 0x20 >= 97, all[at] | 0x20 <= 122 { at += 1 }
                let word = String(decoding: all[start..<at], as: UTF8.self)
                let digits = at
                if at < all.count, all[at] == UInt8(ascii: "-") { at += 1 }
                while at < all.count, all[at] >= 48, all[at] <= 57, at - digits < 11 { at += 1 }
                let number = Int(String(decoding: all[digits..<at], as: UTF8.self))
                if at < all.count, all[at] == 32 { at += 1 }
                switch word {
                case "par", "line", "sect", "page", "row": add("\n")
                case "tab", "cell": add("\t")
                case "emdash": add("\u{2014}")
                case "endash": add("\u{2013}")
                case "bullet": add("\u{2022}")
                case "lquote": add("\u{2018}")
                case "rquote": add("\u{2019}")
                case "ldblquote": add("\u{201C}")
                case "rdblquote": add("\u{201D}")
                case "ansicpg": page = number ?? 1252
                case "uc": groups[groups.count - 1].skip = max(0, number ?? 1)
                case "u":
                    flush()
                    if let number, !groups[groups.count - 1].isHidden { out.append(UInt16(truncatingIfNeeded: number)) }
                    skipping = groups[groups.count - 1].skip
                case "bin": at = min(all.count, at + max(0, number ?? 0))
                default: if hidden.contains(word) { groups[groups.count - 1].isHidden = true }
                }
            default: byte(character)
            }
        }
        flush()
        var text = String(decoding: out, as: UTF16.self)
        // Every paragraph ends with \par, the last one too.
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// The note as Project writes one, with a closing NUL.
    static func bytes(_ text: String) -> [UInt8] {
        var out = "{\\rtf1\\ansi\\ansicpg1252\\deff0\\nouicompat\\deflang1033{\\fonttbl{\\f0\\fnil\\fcharset0 Segoe UI;}}\r\n"
            + "{\\*\\generator PlanEngine}\\viewkind4\\uc1 \r\n\\pard\\f0\\fs18 "
        for unit in text.replacingOccurrences(of: "\r\n", with: "\n").utf16 {
            switch unit {
            case 10, 13: out += "\\par\r\n"
            case 9: out += "\\tab "
            case 92, 123, 125: out += "\\" + String(UnicodeScalar(UInt8(unit)))
            case 32..<127: out += String(UnicodeScalar(UInt8(unit)))
            case 0..<32: continue
            default: out += "\\u\(Int16(bitPattern: unit))?"
            }
        }
        return Array((out + "\\par\r\n}\r\n").utf8) + [0]
    }
}
