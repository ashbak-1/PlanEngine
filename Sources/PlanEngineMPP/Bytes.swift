// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation
import PlanEngine

/// Part of a file's bytes. Reads are little-endian and give nil past the end, so a
/// damaged file never takes the reader out of bounds.
struct Bytes {
    private let all: [UInt8]
    private let from: Int
    let count: Int

    init(_ bytes: [UInt8]) {
        all = bytes
        from = 0
        count = bytes.count
    }

    private init(all: [UInt8], from: Int, count: Int) {
        self.all = all
        self.from = from
        self.count = count
    }

    static let empty = Bytes([])

    subscript(_ offset: Int) -> UInt8? {
        offset >= 0 && offset < count ? all[from + offset] : nil
    }

    /// The bytes from `offset`, as many of `length` as there are.
    func part(_ offset: Int, _ length: Int) -> Bytes {
        guard offset >= 0, offset < count, length > 0 else { return .empty }
        return Bytes(all: all, from: from + offset, count: min(length, count - offset))
    }

    func tail(_ offset: Int) -> Bytes { part(offset, count - offset) }

    var array: [UInt8] { Array(all[from..<(from + count)]) }

    func u16(_ offset: Int) -> Int? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        let at = from + offset
        return Int(all[at]) | Int(all[at + 1]) << 8
    }

    func u32(_ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let at = from + offset
        return Int(all[at]) | Int(all[at + 1]) << 8 | Int(all[at + 2]) << 16 | Int(all[at + 3]) << 24
    }

    func i32(_ offset: Int) -> Int? {
        u32(offset).map { Int(Int32(truncatingIfNeeded: $0)) }
    }

    /// A number, or nil for one that is not a number (Project's own "no value" is a small negative).
    func double(_ offset: Int) -> Double? {
        guard let low = u32(offset), let high = u32(offset + 4) else { return nil }
        let value = Double(bitPattern: UInt64(low) | UInt64(high) << 32)
        return value.isFinite ? value : nil
    }

    func bit(_ index: Int) -> Bool? {
        guard index >= 0, let byte = self[index / 8] else { return nil }
        return byte >> (index % 8) & 1 == 1
    }

    /// UTF-16 up to the first NUL, or to the end.
    func text(_ offset: Int = 0, length: Int? = nil) -> String {
        var units: [UInt16] = []
        var at = offset
        let end = min(count, length.map { offset + $0 } ?? count)
        while at + 2 <= end, let unit = u16(at), unit != 0 {
            units.append(UInt16(unit))
            at += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// Dates as `.mpp` files hold them: tenths of a minute into the day, then days since
/// 31 December 1983.
enum MPPDate {
    static let epoch = WallTime.dayIndex(year: 1983, month: 12, day: 31)

    static func read(_ bytes: Bytes, _ offset: Int = 0) -> WallTime? {
        guard let tenths = bytes.u16(offset), let days = bytes.u16(offset + 2), days > 1, days < 65535 else { return nil }
        return WallTime(day: epoch + days, minuteOfDay: tenths == 65535 ? 0 : tenths / 10)
    }

    /// The whole-number form in rate and availability tables: tenths of a minute since 1983.
    static func readTenths(_ tenths: Int) -> WallTime {
        WallTime(minutes: epoch * 1440 + tenths / 10)
    }

    static func tenths(_ time: WallTime) -> Int { (time.minutes - epoch * 1440) * 10 }

    static func bytes(_ time: WallTime?) -> [UInt8] {
        guard let time else { return [255, 255, 255, 255] }
        let days = time.dayIndex - epoch, tenths = time.minuteOfDay * 10
        guard days > 1, days < 65535 else { return [255, 255, 255, 255] }
        return [UInt8(tenths & 255), UInt8(tenths >> 8), UInt8(days & 255), UInt8(days >> 8)]
    }

    static func day(_ index: Int) -> Int { min(65534, max(2, index - epoch)) }
}

/// Bytes to write, little-endian.
extension Array where Element == UInt8 {
    static func le16(_ value: Int) -> [UInt8] { [UInt8(value & 255), UInt8(value >> 8 & 255)] }

    static func le32(_ value: Int) -> [UInt8] {
        [UInt8(value & 255), UInt8(value >> 8 & 255), UInt8(value >> 16 & 255), UInt8(value >> 24 & 255)]
    }

    static func le32s(_ values: Int...) -> [UInt8] { values.flatMap { le32($0) } }

    static func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }

    /// The parts one after another.
    static func joined(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    static func le(_ value: Double) -> [UInt8] {
        let bits = value.bitPattern
        return (0..<8).map { UInt8(truncatingIfNeeded: bits >> (8 * $0)) }
    }

    /// UTF-16 with a closing NUL.
    static func text(_ value: String) -> [UInt8] {
        var out: [UInt8] = []
        for unit in value.utf16 { out += [UInt8(unit & 255), UInt8(unit >> 8)] }
        return out + [0, 0]
    }

    /// Writes `bytes` over those at `offset`, making room if need be.
    mutating func put(_ bytes: [UInt8], at offset: Int) {
        if count < offset + bytes.count { append(contentsOf: repeatElement(0, count: offset + bytes.count - count)) }
        replaceSubrange(offset..<(offset + bytes.count), with: bytes)
    }

    /// The bytes with every `old` made `new`, as long as it is.
    func replacing(_ old: [UInt8], with new: [UInt8]) -> [UInt8] {
        guard let first = old.first, old.count == new.count, old != new else { return self }
        var out = self, at = 0
        while at + old.count <= count {
            if self[at] == first, self[at..<(at + old.count)].elementsEqual(old) {
                out.replaceSubrange(at..<(at + old.count), with: new)
                at += old.count
            } else {
                at += 1
            }
        }
        return out
    }

    mutating func setBit(_ index: Int, _ on: Bool) {
        let byte = index / 8
        guard index >= 0, byte < count else { return }
        if on { self[byte] |= 1 << (index % 8) } else { self[byte] &= ~(1 << (index % 8)) }
    }
}
