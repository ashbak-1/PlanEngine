// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct XMLItemAttribute: Hashable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// A minimal XML element tree: enough to read Project XML, keep elements the
/// model does not own, and write them back.
public struct XMLItem: Hashable, Sendable {
    public var name: String
    public var attributes: [XMLItemAttribute]
    public var text: String
    public var children: [XMLItem]

    public init(_ name: String, text: String = "", children: [XMLItem] = [], attributes: [XMLItemAttribute] = []) {
        self.name = name
        self.text = text
        self.children = children
        self.attributes = attributes
    }

    public func child(_ name: String) -> XMLItem? {
        children.first { $0.name == name }
    }

    public func children(named name: String) -> [XMLItem] {
        children.filter { $0.name == name }
    }

    /// The trimmed text of the first child with this name.
    public func string(_ name: String) -> String? {
        guard let node = child(name) else { return nil }
        return node.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func int(_ name: String) -> Int? {
        guard let text = string(name), !text.isEmpty else { return nil }
        if let value = Int(text) { return value }
        if let value = Double(text), value.isFinite, abs(value) < 9.0e15 { return Int(value.rounded()) }
        return nil
    }

    public func double(_ name: String) -> Double? {
        guard let text = string(name), let value = Double(text), value.isFinite else { return nil }
        return value
    }

    /// A money field. Project XML holds money in cents (hundredths of the
    /// currency unit), as Microsoft Project 16 writes it; rates are the
    /// exception and are held per hour in currency units (SPEC 4.7).
    public func money(_ name: String) -> Double? {
        double(name).map { $0 / 100 }
    }

    public func bool(_ name: String) -> Bool? {
        guard let text = string(name)?.lowercased() else { return nil }
        switch text {
        case "1", "true": return true
        case "0", "false": return false
        default: return nil
        }
    }

    public func date(_ name: String) -> WallTime? {
        guard let text = string(name), !text.isEmpty else { return nil }
        return WallTime(iso8601: text)
    }

    // MARK: Building

    static func leaf(_ name: String, _ text: String) -> XMLItem {
        XMLItem(name, text: text)
    }

    static func leaf(_ name: String, _ value: Int) -> XMLItem {
        XMLItem(name, text: String(value))
    }

    static func leaf(_ name: String, _ value: Bool) -> XMLItem {
        XMLItem(name, text: value ? "1" : "0")
    }

    static func leaf(_ name: String, _ value: Double) -> XMLItem {
        XMLItem(name, text: XMLItem.numberText(value))
    }

    static func leaf(_ name: String, _ value: WallTime) -> XMLItem {
        XMLItem(name, text: value.iso8601)
    }

    static func numberText(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1.0e15 { return String(Int(value)) }
        return String(value)
    }

    // MARK: Writing

    /// The document with an XML declaration, indented two spaces per level.
    public func document() -> String {
        String(decoding: documentBytes(), as: UTF8.self)
    }

    func documentBytes() -> [UInt8] {
        var out: [UInt8] = []
        out.append(contentsOf: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n".utf8)
        write(into: &out, depth: 0)
        return out
    }

    private func write(into out: inout [UInt8], depth: Int) {
        let newline = UInt8(ascii: "\n"), open = UInt8(ascii: "<"), close = UInt8(ascii: ">"), slash = UInt8(ascii: "/")
        out.append(contentsOf: repeatElement(UInt8(ascii: " "), count: depth * 2))
        out.append(open)
        out.append(contentsOf: name.utf8)
        for attribute in attributes {
            out.append(UInt8(ascii: " "))
            out.append(contentsOf: attribute.name.utf8)
            out.append(contentsOf: "=\"".utf8)
            XMLItem.escape(attribute.value, attribute: true, into: &out)
            out.append(UInt8(ascii: "\""))
        }
        let hasText = !text.isEmpty && (children.isEmpty || !text.allSatisfy { $0.isWhitespace })
        if children.isEmpty && !hasText {
            out.append(contentsOf: [slash, close, newline])
            return
        }
        out.append(close)
        if hasText { XMLItem.escape(text, attribute: false, into: &out) }
        if !children.isEmpty {
            out.append(newline)
            for child in children { child.write(into: &out, depth: depth + 1) }
            out.append(contentsOf: repeatElement(UInt8(ascii: " "), count: depth * 2))
        }
        out.append(open)
        out.append(slash)
        out.append(contentsOf: name.utf8)
        out.append(close)
        out.append(newline)
    }

    static func escape(_ text: String, attribute: Bool, into out: inout [UInt8]) {
        // Nearly every value is plain: nothing below "0" but punctuation, no markup, no U+FFFE or U+FFFF.
        let plain = text.utf8.allSatisfy { byte in
            byte >= 0x20 && byte != 0x26 && byte != 0x3C && byte != 0x3E && byte != 0x22 && byte != 0xEF
        }
        if plain {
            out.append(contentsOf: text.utf8)
            return
        }
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out.append(contentsOf: "&amp;".utf8)
            case "<": out.append(contentsOf: "&lt;".utf8)
            case ">": out.append(contentsOf: "&gt;".utf8)
            case "\"" where attribute: out.append(contentsOf: "&quot;".utf8)
            case "\n" where attribute: out.append(contentsOf: "&#10;".utf8)
            case "\r": out.append(contentsOf: "&#13;".utf8)
            default:
                // XML 1.0 allows tab, line feed and carriage return below 0x20; drop the rest.
                if scalar.value < 0x20 && scalar != "\t" && scalar != "\n" { continue }
                if scalar.value == 0xFFFE || scalar.value == 0xFFFF { continue }
                out.append(contentsOf: UTF8.encode(scalar)!)
            }
        }
    }

    // MARK: Reading

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case notWellFormed(line: Int, message: String)
        case empty

        public var description: String {
            switch self {
            case let .notWellFormed(line, message): return "The XML is not well formed (line \(line)): \(message)"
            case .empty: return "The file has no XML element."
            }
        }
    }

    /// Parses a document into its root element. Namespace prefixes are removed
    /// from element names. External entities are never resolved.
    ///
    /// Plain UTF-8 without a document type, which is what Project writes, is read
    /// directly; anything else goes to Foundation's parser.
    public static func parse(_ data: Data) throws -> XMLItem {
        if let root = try data.withUnsafeBytes({ raw -> XMLItem? in
            var reader = XMLBytes(raw.bindMemory(to: UInt8.self))
            let root = reader.document()
            if reader.hasContentAfterRoot {
                throw ParseError.notWellFormed(line: reader.line, message: "there is more after the end of the document")
            }
            return root
        }) { return root }
        return try parseWithFoundation(data)
    }

    /// The slower general parser, which also reports what is wrong and on which line.
    static func parseWithFoundation(_ data: Data) throws -> XMLItem {
        let parser = XMLParser(data: data)
        let builder = TreeBuilder()
        parser.delegate = builder
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        if !parser.parse() {
            let message = parser.parserError.map { String(describing: $0) } ?? "unknown error"
            throw ParseError.notWellFormed(line: parser.lineNumber, message: message)
        }
        guard let root = builder.root else { throw ParseError.empty }
        return root
    }
}

private final class TreeBuilder: NSObject, XMLParserDelegate {
    var stack: [XMLItem] = []
    var root: XMLItem?

    static func localName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") { return String(name[name.index(after: colon)...]) }
        return name
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let attributes = attributeDict
            .map { XMLItemAttribute(name: $0.key, value: $0.value) }
            .sorted { $0.name < $1.name }
        stack.append(XMLItem(TreeBuilder.localName(elementName), attributes: attributes))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !stack.isEmpty else { return }
        stack[stack.count - 1].text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard !stack.isEmpty else { return }
        stack[stack.count - 1].text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard var node = stack.popLast() else { return }
        if !node.children.isEmpty, node.text.allSatisfy({ $0.isWhitespace }) {
            node.text = ""
        }
        if stack.isEmpty {
            root = node
        } else {
            stack[stack.count - 1].children.append(node)
        }
    }
}

/// An element the model does not own, kept with where it sat among its
/// siblings so the writer can put it back in schema order (SPEC 4.1).
public struct PassThrough: Hashable, Sendable {
    public var node: XMLItem
    /// Position in the schema's sequence; fractional for elements the schema
    /// does not list, placed just after the element that preceded them.
    public var order: Double

    public init(node: XMLItem, order: Double) {
        self.node = node
        self.order = order
    }
}

/// The order the schema gives an element's children, with each name's position.
struct SchemaSequence: ExpressibleByArrayLiteral, Sendable {
    let names: [String]
    private let positions: [String: Int]

    init(arrayLiteral elements: String...) {
        names = elements
        positions = Dictionary(elements.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    var count: Int { names.count }
    func position(of name: String) -> Int? { positions[name] }
}

enum SchemaOrder {
    /// Splits an element's children into those the model reads (`owned`),
    /// those that are dropped (`dropped`) and the rest, which are kept.
    static func keep(_ element: XMLItem, order: SchemaSequence, owned: Set<String>, dropped: Set<String> = []) -> [PassThrough] {
        var kept: [PassThrough] = []
        var last = -1.0
        for child in element.children {
            if let position = order.position(of: child.name) {
                last = Double(position)
            } else {
                last += 0.001
            }
            if owned.contains(child.name) || dropped.contains(child.name) { continue }
            kept.append(PassThrough(node: child, order: last))
        }
        return kept
    }

    /// Owned children plus kept ones, in schema order. Elements with the same
    /// position keep the order they were given in.
    static func merge(_ owned: [XMLItem], _ kept: [PassThrough], order: SchemaSequence) -> [XMLItem] {
        var places: [(order: Double, source: Int)] = []
        places.reserveCapacity(owned.count + kept.count)
        for node in owned { places.append((Double(order.position(of: node.name) ?? order.count), places.count)) }
        for item in kept { places.append((item.order, places.count)) }
        places.sort { $0.order != $1.order ? $0.order < $1.order : $0.source < $1.source }
        return places.map { $0.source < owned.count ? owned[$0.source] : kept[$0.source - owned.count].node }
    }
}
