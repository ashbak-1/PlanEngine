// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import Foundation

/// The repository's Conformance folder, for the tests of both libraries.
public enum ResultFiles {
    /// Project's results are kept as archives (Tools/conformance/results.py); they are unpacked here the first
    /// time a test asks. The tests stop when that fails: without results they would pass having compared nothing.
    public static let root: URL = {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #if os(macOS) || os(Linux)
        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        unpack.arguments = ["python3", repository.appendingPathComponent("Tools/conformance/results.py").path, "unpack"]
        do { try unpack.run() } catch { fatalError("Can't unpack Project's results: \(error)") }
        unpack.waitUntilExit()
        if unpack.terminationStatus != 0 { fatalError("Can't unpack Project's results: Tools/conformance/results.py failed (it needs Python 3).") }
        #endif
        return repository.appendingPathComponent("Conformance")
    }()
}
