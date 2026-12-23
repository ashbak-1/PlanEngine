// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// Reads a UTF-8 XML document straight from its bytes. It gives up (`nil`) on
/// anything out of the ordinary, such as another encoding, a document type or
/// text that is not well formed, and `XMLItem.parse` then uses Foundation's parser.
struct XMLBytes {
    private let bytes: UnsafeBufferPointer<UInt8>
    private var at = 0
    /// Element names repeat thousands of times: each is made into a string once.
    private var names: [UInt64: [(range: Range<Int>, name: String)]] = [:]

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
    }

    private static let maxDepth = 200
    /// Something follows the root element. Foundation's parser on Linux ignores
    /// that, so `XMLItem.parse` reports it itself.
    private(set) var hasContentAfterRoot = false
    var line: Int { 1 + bytes[..<at].lazy.filter { $0 == UInt8(ascii: "\n") }.count }

    mutating func document() -> XMLItem? {
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { at = 3 }
        if starts(with: "<?xml") {
            let start = at
            guard skip(past: "?>") else { return nil }
            let declaration = String(decoding: bytes[start..<at], as: UTF8.self).lowercased()
            if let encoding = declaration.firstRange(of: "encoding") {
                let value = declaration[encoding.upperBound...].drop { $0 == "=" || $0 == " " || $0 == "\"" || $0 == "'" }
                guard value.hasPrefix("utf-8") || value.hasPrefix("us-ascii") else { return nil }
            }
        }
        guard isUTF8(), misc(), at < bytes.count, bytes[at] == UInt8(ascii: "<"),
              let root = element(depth: 0), misc() else { return nil }
        hasContentAfterRoot = at < bytes.count
        return hasContentAfterRoot ? nil : root
    }

    /// Whether every byte belongs to valid UTF-8, so the pieces can be decoded unchecked.
    private func isUTF8() -> Bool {
        guard let first = bytes.firstIndex(where: { $0 >= 0x80 }) else { return true }
        var rest = bytes[first...].makeIterator()
        var parser = Unicode.UTF8.ForwardParser()
        while true {
            switch parser.parseScalar(from: &rest) {
            case .valid: continue
            case .emptyInput: return true
            case .error: return false
            }
        }
    }

    // MARK: Pieces

    /// White space, comments and processing instructions outside the root.
    private mutating func misc() -> Bool {
        while true {
            skipSpace()
            if starts(with: "<!--") {
                guard comment() else { return false }
            } else if starts(with: "<?") {
                guard skip(past: "?>") else { return false }
            } else {
                return true
            }
        }
    }

    private mutating func element(depth: Int) -> XMLItem? {
        guard depth < XMLBytes.maxDepth else { return nil }
        at += 1
        let nameStart = at
        guard let name = readName() else { return nil }
        let nameRange = nameStart..<at
        var item = XMLItem(name)
        while true {
            let before = at
            skipSpace()
            guard at < bytes.count else { return nil }
            if bytes[at] == UInt8(ascii: "/") {
                guard at + 1 < bytes.count, bytes[at + 1] == UInt8(ascii: ">") else { return nil }
                at += 2
                return finish(item)
            }
            if bytes[at] == UInt8(ascii: ">") {
                at += 1
                break
            }
            guard at > before, let attribute = attribute(),
                  !item.attributes.contains(where: { $0.name == attribute.name }) else { return nil }
            item.attributes.append(attribute)
        }
        while at < bytes.count {
            if bytes[at] != UInt8(ascii: "<") {
                let start = at
                var plain = true
                while at < bytes.count, bytes[at] != UInt8(ascii: "<") {
                    if bytes[at] == UInt8(ascii: "&") || bytes[at] == 13 || bytes[at] == UInt8(ascii: "]")
                        || (bytes[at] < 0x20 && bytes[at] != 10 && bytes[at] != 9) { plain = false }
                    at += 1
                }
                // The white space between child elements is layout, not text.
                if !item.children.isEmpty || (at + 1 < bytes.count && bytes[at + 1] != UInt8(ascii: "/")), isSpace(start..<at) { continue }
                guard let text = text(start..<at, plain: plain, attribute: false) else { return nil }
                item.text += text
                continue
            }
            guard at + 1 < bytes.count else { return nil }
            switch bytes[at + 1] {
            case UInt8(ascii: "/"):
                at += 2
                guard at + nameRange.count < bytes.count else { return nil }
                for offset in 0..<nameRange.count where bytes[at + offset] != bytes[nameRange.lowerBound + offset] { return nil }
                at += nameRange.count
                skipSpace()
                guard at < bytes.count, bytes[at] == UInt8(ascii: ">") else { return nil }
                at += 1
                return finish(item)
            case UInt8(ascii: "!"):
                if starts(with: "<!--") {
                    guard comment() else { return nil }
                } else if starts(with: "<![CDATA[") {
                    let start = at + 9
                    guard skip(past: "]]>") else { return nil }
                    item.text += String(decoding: bytes[start..<(at - 3)], as: UTF8.self)
                } else {
                    return nil
                }
            case UInt8(ascii: "?"):
                guard skip(past: "?>") else { return nil }
            default:
                guard let child = element(depth: depth + 1) else { return nil }
                item.children.append(child)
            }
        }
        return nil
    }

    private func finish(_ item: XMLItem) -> XMLItem {
        var item = item
        if item.attributes.count > 1 { item.attributes.sort { $0.name < $1.name } }
        if !item.children.isEmpty, !item.text.isEmpty, item.text.allSatisfy({ $0.isWhitespace }) { item.text = "" }
        return item
    }

    private mutating func attribute() -> XMLItemAttribute? {
        let start = at
        guard readName() != nil else { return nil }
        // An attribute keeps its prefix (`xmlns:xsi`).
        let name = String(decoding: bytes[start..<at], as: UTF8.self)
        skipSpace()
        guard at < bytes.count, bytes[at] == UInt8(ascii: "=") else { return nil }
        at += 1
        skipSpace()
        guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") || bytes[at] == UInt8(ascii: "'") else { return nil }
        let quote = bytes[at]
        at += 1
        let valueStart = at
        while at < bytes.count, bytes[at] != quote {
            if bytes[at] == UInt8(ascii: "<") { return nil }
            at += 1
        }
        guard at < bytes.count, let value = text(valueStart..<at, plain: false, attribute: true) else { return nil }
        at += 1
        return XMLItemAttribute(name: name, value: value)
    }

    /// Reads a name and returns it without its namespace prefix.
    private mutating func readName() -> String? {
        let start = at
        var local = at
        var hash: UInt64 = 14_695_981_039_346_656_037
        while at < bytes.count {
            let byte = bytes[at]
            let letter = (byte | 0x20) &- UInt8(ascii: "a") < 26
            guard letter || byte >= 0x80 || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ":")
                || (at > start && (byte &- UInt8(ascii: "0") < 10 || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "."))) else { break }
            if byte == UInt8(ascii: ":") {
                local = at + 1
                hash = 14_695_981_039_346_656_037
            } else {
                hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
            }
            at += 1
        }
        guard at > local else { return nil }
        let range = local..<at
        if let known = names[hash] {
            for entry in known where entry.range.count == range.count
                && (0..<range.count).allSatisfy({ bytes[entry.range.lowerBound + $0] == bytes[range.lowerBound + $0] }) {
                return entry.name
            }
        }
        let name = String(decoding: bytes[range], as: UTF8.self)
        names[hash, default: []].append((range, name))
        return name
    }

    /// The text in a range with its entities replaced and line ends made plain.
    private func text(_ range: Range<Int>, plain: Bool, attribute: Bool) -> String? {
        if plain { return String(decoding: bytes[range], as: UTF8.self) }
        var out: [UInt8] = []
        out.reserveCapacity(range.count)
        var index = range.lowerBound
        while index < range.upperBound {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "&"):
                guard let end = bytes[index..<range.upperBound].firstIndex(of: UInt8(ascii: ";")), end - index <= 12,
                      let scalar = XMLBytes.entity(String(decoding: bytes[(index + 1)..<end], as: UTF8.self)) else { return nil }
                out.append(contentsOf: UTF8.encode(scalar)!)
                index = end + 1
                continue
            case 13:
                // CR LF and a lone CR both read as one line feed.
                out.append(attribute ? 32 : 10)
                index += index + 1 < range.upperBound && bytes[index + 1] == 10 ? 2 : 1
                continue
            case 10, 9:
                out.append(attribute ? 32 : byte)
            case 0..<0x20:
                return nil
            case UInt8(ascii: "]") where !attribute && index + 2 < range.upperBound && bytes[index + 1] == byte
                && bytes[index + 2] == UInt8(ascii: ">"):
                return nil
            default:
                out.append(byte)
            }
            index += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func entity(_ name: String) -> Unicode.Scalar? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            guard name.hasPrefix("#") else { return nil }
            let digits = name.dropFirst()
            let value = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            guard let value, value >= 0x20 || value == 9 || value == 10 || value == 13, value != 0xFFFE, value != 0xFFFF else { return nil }
            return Unicode.Scalar(value)
        }
    }

    // MARK: Moving along

    private mutating func skipSpace() {
        while at < bytes.count, bytes[at] == 32 || bytes[at] == 10 || bytes[at] == 13 || bytes[at] == 9 { at += 1 }
    }

    private func isSpace(_ range: Range<Int>) -> Bool {
        for index in range where !(bytes[index] == 32 || bytes[index] == 10 || bytes[index] == 13 || bytes[index] == 9) { return false }
        return true
    }

    private func starts(with text: StaticString) -> Bool {
        let count = text.utf8CodeUnitCount
        guard at + count <= bytes.count else { return false }
        for offset in 0..<count where bytes[at + offset] != text.utf8Start[offset] { return false }
        return true
    }

    private mutating func skip(past text: StaticString) -> Bool {
        while at < bytes.count {
            if bytes[at] == text.utf8Start[0], starts(with: text) {
                at += text.utf8CodeUnitCount
                return true
            }
            at += 1
        }
        return false
    }

    private mutating func comment() -> Bool {
        at += 4
        while at < bytes.count {
            if starts(with: "--") {
                at += 2
                guard at < bytes.count, bytes[at] == UInt8(ascii: ">") else { return false }
                at += 1
                return true
            }
            at += 1
        }
        return false
    }
}
