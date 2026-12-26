// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation
import PlanEngine

/// Brings what the views remember of a plan's rows and dates up to date (docs/MPP.md 4.8). All
/// else in them stays as it is: tables, filters, groups, styles, page setup and reports.
struct ViewWriter {
    /// The rows the views may still name, by unique number: none of the blank plan's.
    let kept: KeptRows
    let isSavingOver: Bool
    /// The plan's tasks, and those on the Timeline with their GUIDs.
    let tasks: [Int], timeline: [(uid: Int, guid: String)]
    let resources: [Int]
    /// The view whose timeline a task is added to, and the tasks that were on one already.
    let mainTimeline: Int?, wasOnTimeline: Set<Int>
    /// The first and last day of the plan, counted as the file does.
    let days: ClosedRange<Int>

    /// Numbers of a view's settings.
    private enum ViewKey {
        /// 37 bytes: whose rows it shows in the upper half of the number at 8, where a chart was scrolled to at 31.
        static let kind = 0x2240_0007
        /// How single cells and bars look, and the length of each entry, which starts with its row's number.
        static let looks = [(key: 0x2240_000C, length: 44), (key: 0x2240_0031, length: 44), (key: 0x2240_000D, length: 71)]
        /// The Network Diagram's boxes.
        static let boxes = 0x2240_001B
        /// The Calendar's tasks, and six bytes for each.
        static let calendarTasks = 0x2240_0010, calendarPlaces = 0x2240_000F
    }

    /// Numbers of a sheet's state.
    private enum SheetKey {
        static let columns = 0x2640_0017, firstRow = 0x2640_0036, path = 0x2640_0031
        /// The rows it drew last, where each is on the screen, and the row on each line.
        static let drawnRows = 0x2640_0035, layout = 0x2640_003D, linesRows = 0x2640_0024
        /// Between which days the chart beside it was drawn, and where it was scrolled to.
        static let span = [0x2640_002A, 0x2640_002B], scroll = 0x2640_002D
    }

    private static let resourceClass = 0x0C40, taskClass = 0x0B40
    private static let day = 14_400

    // MARK: Views

    /// A value of a view, or nil where it stays as it is.
    func view(_ uid: Int, field: Int, _ data: [UInt8]) -> [UInt8]? {
        if field == ViewStorage.timelineField { return timeline(data, isMain: uid == mainTimeline) }
        guard field == ViewStorage.settingsField else { return nil }
        var view = PropertyStream(data)
        guard view.isWhole else { return nil }
        let before = view.items, kind = view[ViewKey.kind] ?? .empty

        /// Whether the plan still has the row; those of assignments have a number of their own kind.
        func stays(_ row: Int) -> Bool {
            if row >= 0x10_0000 { return kept.assignments[row & 0xF_FFFF] != nil }
            switch kind.u16(10) {
            case ViewWriter.taskClass: return hasTask(row)
            case ViewWriter.resourceClass: return hasResource(row)
            default: return hasTask(row) || hasResource(row)
            }
        }
        /// Drops the entries of rows that are gone, and the list with the last of them, as Project does.
        func tidy(_ key: Int, _ length: Int) {
            guard let entries = view[key], entries.count % length == 0 else { return }
            let own = entries.pieces(length).filter { stays($0.u32(0) ?? 0) }
            if own.isEmpty { view.remove([key]) } else { view.set(key, own.flatMap(\.array)) }
        }
        for (key, length) in ViewKey.looks { tidy(key, length) }
        let count = view[ViewKey.boxes]?.count
        tidy(ViewKey.boxes, 20)
        if let boxes = view[ViewKey.boxes], boxes.count != count {
            // Each box has its place in the order of all.
            let own = boxes.pieces(20)
            var out = own.map(\.array)
            for (place, index) in own.indices.sorted(by: { own[$0].u32(12) ?? 0 < own[$1].u32(12) ?? 0 }).enumerated() { out[index].put(.le32(place), at: 12) }
            view.set(ViewKey.boxes, out.flatMap { $0 })
        }
        if let numbers = view[ViewKey.calendarTasks], let places = view[ViewKey.calendarPlaces], numbers.count / 4 == places.count / 6 {
            let own = zip(numbers.pieces(4), places.pieces(6)).filter { number, _ in number.u32(0) == 0 || stays(number.u32(0) ?? 0) }
            view.set(ViewKey.calendarTasks, own.flatMap { $0.0.array })
            view.set(ViewKey.calendarPlaces, own.flatMap { $0.1.array })
        }
        if let text = view[ViewStorage.timelineSetting], let new = timeline(text.array, isMain: uid == mainTimeline) { view.set(ViewStorage.timelineSetting, new) }
        // The Calendar has a day there, a chart a moment. Neither has anything before it is first shown.
        if kind.count >= 35, let moment = kind.u32(31), moment > 0 {
            let isCalendar = view[ViewKey.calendarTasks] != nil, old = isCalendar ? moment >> 16 : moment / ViewWriter.day
            if let new = scroll(from: old, isCalendar: isCalendar) {
                var bytes = kind.array
                bytes.put(isCalendar ? .le32(new << 16) : .le32(new * ViewWriter.day), at: 31)
                view.set(ViewKey.kind, bytes)
            }
        }
        return view.items == before ? nil : view.bytes()
    }

    /// Whether the file has a row that the plan has too, or an extra line that stays.
    private func hasTask(_ uid: Int) -> Bool { kept.tasks[uid] != nil || kept.extraTasks.contains(uid) }
    private func hasResource(_ uid: Int) -> Bool { kept.resources[uid] != nil || kept.extraResources.contains(uid) }

    /// The day a chart opens at, or nil if it can stay where it was scrolled to. Project opens it there, and that may be nowhere near the plan.
    private func scroll(from day: Int, isCalendar: Bool) -> Int? {
        if isSavingOver, (days.lowerBound - 60...days.upperBound).contains(day) { return nil }
        // The Calendar's weeks start on a Sunday, as the first day of all was.
        return max(2, isCalendar ? days.lowerBound - (days.lowerBound - 1) % 7 : days.lowerBound - 3)
    }

    // MARK: The Timeline

    /// Its XML with the plan's tasks on it. What was given to a task that stays, such as its colour or its place, stays with it.
    private func timeline(_ data: [UInt8], isMain: Bool) -> [UInt8]? {
        let text = Bytes(data).text()
        guard text.contains("<TLViewData") else { return nil }
        struct Item { var text: String, uid: Int?, isShown: Bool }
        func attribute(_ name: String, _ item: String) -> String? {
            guard let from = item.range(of: " \(name)=\"")?.upperBound, let to = item[from...].firstIndex(of: "\"") else { return nil }
            return String(item[from..<to])
        }
        // Callouts, places and tasks. A task shown as a bar is in the last two.
        let lists: [(name: String, tag: String, range: Range<String.Index>, items: [Item])] = [("fltSet", "ft"), ("mlSet", "m"), ("tskSet", "t")].compactMap { name, tag in
            guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>"), open.upperBound <= close.lowerBound else { return nil }
            let range = open.upperBound..<close.lowerBound
            let items = text[range].components(separatedBy: "/>").filter { $0.contains("<\(tag) ") }.map { part -> Item in
                // The pattern for new ones has no task, and those of inserted projects are none of the plan's own.
                let isOwn = (attribute("uidSrc", part) ?? "0") == "0", uid = attribute("uid", part).flatMap(Int.init)
                return Item(text: part + "/>", uid: isOwn && uid != 0xFFFF_FFFF ? uid : nil, isShown: attribute("onTL", part) == "1")
            }
            return (name, tag, range, items)
        }
        let shown = Set(timeline.map(\.uid)), shownHere = Set(lists.flatMap(\.items).filter(\.isShown).compactMap(\.uid))
        let new = isMain ? timeline.filter { !wasOnTimeline.contains($0.uid) } : [], added = Set(new.map(\.uid))
        let guids = Dictionary(timeline.map { ($0.uid, $0.guid) }, uniquingKeysWith: { first, _ in first })
        let bar = text.contains(" barid=") ? " barid=\"\(text.contains("<tl id=\"1\"") ? 1 : 0)\"" : ""
        var out = text
        for list in lists.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            var items = list.items.filter { item in
                guard let uid = item.uid else { return true }
                // One that is not on it now can still be remembered.
                return kept.tasks[uid] != nil && !added.contains(uid) && (shown.contains(uid) || !shownHere.contains(uid))
            }.map { item -> String in
                guard let uid = item.uid, let guid = guids[uid], let own = attribute("id", item.text), own != "{\(guid)}" else { return item.text }
                return item.text.replacingOccurrences(of: " id=\"\(own)\"", with: " id=\"{\(guid)}\"")
            }
            if list.tag != "ft" { items += new.map { "<\(list.tag) id=\"{\($0.guid)}\" uid=\"\($0.uid)\" onTL=\"1\"\(bar)/>" } }
            out.replaceSubrange(list.range, with: items.joined())
        }
        return .text(out)
    }

    // MARK: Sheets

    /// The state a view's sheet was left in.
    func sheet(_ data: [UInt8]) -> [UInt8]? {
        var sheet = PropertyStream(data)
        guard sheet.isWhole else { return nil }
        let before = sheet.items
        if isSavingOver {
            // Project draws them again.
            sheet.remove([SheetKey.drawnRows, SheetKey.layout, SheetKey.linesRows])
            if let row = sheet[SheetKey.firstRow]?.u32(0), row > 0 {
                let isResources = sheet[SheetKey.columns]?.u16(2) == ViewWriter.resourceClass
                let stays = row >= 0x10_0000 ? kept.assignments[row & 0xF_FFFF] != nil && row < 0x20_0000 : isResources ? hasResource(row) : hasTask(row)
                if !stays { sheet.set(SheetKey.firstRow, .le32((isResources ? resources : tasks).first ?? 0)) }
            }
        } else {
            ViewWriter.hidePath(&sheet)
            ViewWriter.draw(tasks, in: &sheet)
        }
        if let moment = sheet[SheetKey.scroll]?.u32(0), moment > 0, let new = scroll(from: moment / ViewWriter.day, isCalendar: false) {
            let shift = (new - moment / ViewWriter.day) * ViewWriter.day
            for key in SheetKey.span + [SheetKey.scroll] { if let old = sheet[key]?.u32(0), old > 0 { sheet.set(key, .le32(max(ViewWriter.day, old + shift))) } }
        }
        return sheet.items == before ? nil : sheet.bytes()
    }

    /// The sheet's state names the file it was saved in. That is the blank plan's place on
    /// someone's disk: the same length again, without saying where.
    private static func hidePath(_ sheet: inout PropertyStream) {
        guard let place = sheet[SheetKey.path] else { return }
        let text = place.text(), path = text.prefix { $0 != "!" }
        guard path.lowercased().hasSuffix(".mpp"), path.utf16.count > 7 else { return }
        let plain = "C:\\" + String(repeating: "_", count: path.utf16.count - 7) + ".mpp"
        sheet.set(SheetKey.path, Array([UInt8].text(plain).dropLast(2)) + place.tail(plain.utf16.count * 2).array)
    }

    /// The rows a sheet last drew, which Project draws again when it opens the file.
    private static func draw(_ tasks: [Int], in sheet: inout PropertyStream) {
        guard let rows = sheet[SheetKey.drawnRows], let layout = sheet[SheetKey.layout], let old = layout.u32(0), old < layout.count / 4 else { return }
        let height = layout.u16(4 + (old + 1) * 4).flatMap { $0 > 0 ? $0 : nil } ?? 42
        let uids = tasks.flatMap { [UInt8].le32($0) }
        sheet.set(SheetKey.drawnRows, uids + rows.tail(old * 4).array)
        sheet.set(SheetKey.layout, .joined(.le32(tasks.count), (0...tasks.count).flatMap { [UInt8].le32($0 * height) }, layout.tail(4 + (old + 1) * 4).array))
        if let painted = sheet[SheetKey.linesRows] {
            sheet.set(SheetKey.linesRows, uids + [UInt8](repeating: 255, count: max(0, painted.count - uids.count)))
        }
    }
}

private extension Bytes {
    /// The bytes in pieces of one length.
    func pieces(_ length: Int) -> [Bytes] { (0..<count / length).map { part($0 * length, length) } }
}
