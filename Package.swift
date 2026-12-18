// swift-tools-version: 5.9
// PlanKit: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PackageDescription

let package = Package(
    name: "PlanKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "PlanKit", targets: ["PlanKit"]),
    ],
    targets: [
        // Model, Project XML, calendars, scheduler, CSV and chart geometry. Plain Swift and Foundation.
        .target(name: "PlanKit"),
        .testTarget(name: "PlanKitTests", dependencies: ["PlanKit"]),
    ]
)
