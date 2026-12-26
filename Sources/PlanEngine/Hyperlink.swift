// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

/// A link from a task, a resource or an assignment to something outside the plan, or to a place in it (SPEC 4.4).
/// Microsoft Project has one for each.
public struct Hyperlink: Hashable, Sendable {
    /// What Project shows for it.
    public var text: String
    /// A web address, the path of a file, or empty for a place in the plan itself.
    public var address: String
    /// The place in what it leads to, such as a heading. In the plan itself a view and a task's ID: `Gantt Chart!7`.
    public var subAddress: String
    /// What Project shows while the pointer rests on it. Project XML has no place for it.
    public var screenTip: String

    public init(text: String = "", address: String = "", subAddress: String = "", screenTip: String = "") {
        self.text = text
        self.address = address
        self.subAddress = subAddress
        self.screenTip = screenTip
    }

    public var isEmpty: Bool { text.isEmpty && address.isEmpty && subAddress.isEmpty }

    /// Its text, or what Project shows where there is none: the address, without the start every web address has.
    public var shownText: String {
        guard text.isEmpty else { return text }
        let start = ["https://", "http://"].first { address.lowercased().hasPrefix($0) }
        return address.isEmpty ? subAddress : String(address.dropFirst(start?.count ?? 0))
    }
}

extension Hyperlink {
    static let elements = ["Hyperlink", "HyperlinkAddress", "HyperlinkSubAddress"]

    /// The link in the elements of a task, a resource or an assignment.
    init?(_ node: XMLItem) {
        self.init(text: node.text(Hyperlink.elements[0]) ?? "", address: node.text(Hyperlink.elements[1]) ?? "", subAddress: node.text(Hyperlink.elements[2]) ?? "")
        if isEmpty { return nil }
    }

    package var elements: [XMLItem] { zip(Hyperlink.elements, [shownText, address, subAddress]).filter { !$1.isEmpty }.map { XMLItem.leaf($0, $1) } }
}
