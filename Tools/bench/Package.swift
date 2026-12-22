// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "bench",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "PlanEngine", path: "../..")],
    targets: [.executableTarget(name: "bench", dependencies: ["PlanEngine"])]
)
