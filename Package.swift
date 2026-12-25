// swift-tools-version: 5.9
// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PackageDescription

let package = Package(
    name: "PlanEngine",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),  // iPadOS: Swift packages have no name of its own for it.
    ],
    products: [
        .library(name: "PlanEngine", targets: ["PlanEngine"]),
        .library(name: "PlanEngineMPP", targets: ["PlanEngineMPP"]),
    ],
    targets: [
        // Model, Project XML, calendars, scheduler and CSV. Plain Swift and Foundation.
        .target(name: "PlanEngine"),
        // Microsoft Project's own files (.mpp, Project 2010 and later).
        .target(name: "PlanEngineMPP", dependencies: ["PlanEngine"]),
        // Unpacks Microsoft Project's results for the tests; no part of either library.
        .target(name: "ResultFiles", path: "Tests/ResultFiles"),
        .testTarget(name: "PlanEngineTests", dependencies: ["PlanEngine", "ResultFiles"]),
        .testTarget(name: "PlanEngineMPPTests", dependencies: ["PlanEngineMPP", "ResultFiles"]),
    ]
)
