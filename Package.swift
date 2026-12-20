// swift-tools-version: 5.9
// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PackageDescription

let package = Package(
    name: "PlanEngine",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "PlanEngine", targets: ["PlanEngine"]),
    ],
    targets: [
        // Model, Project XML, calendars, scheduler, CSV and chart geometry. Plain Swift and Foundation.
        .target(name: "PlanEngine"),
        .testTarget(name: "PlanEngineTests", dependencies: ["PlanEngine"]),
    ]
)
