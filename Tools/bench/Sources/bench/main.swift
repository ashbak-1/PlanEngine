// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.
//
// swift run -c release --package-path Tools/bench bench [file.xml ...]
// Times reading, rescheduling and writing. Without files it builds chained plans.

import Foundation
import PlanEngine

/// Tasks under a summary per ten rows, linked to earlier ones, one person each.
func chainedPlan(_ count: Int) -> Project {
    var state: UInt64 = 42
    func random(_ n: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(n))
    }
    var project = Project(startDate: WallTime(year: 2026, month: 1, day: 5, hour: 8))
    for uid in 1...20 { project.resources.append(Resource(uid: uid, name: "Person \(uid)")) }
    var leaves: [Int] = []
    for uid in 1...count {
        let isSummary = uid % 10 == 1
        var task = PlanTask(uid: uid, name: "Task \(uid)")
        task.outlineLevel = isSummary ? 1 : 2
        task.duration = PlanDuration(minutes: 480 * (1 + random(10)), unit: .days)
        if !isSummary {
            for back in Set([1 + random(60), 1 + random(60)]) where back <= leaves.count {
                task.predecessors.append(Dependency(predecessorUID: leaves[leaves.count - back]))
            }
            leaves.append(uid)
            project.assignments.append(Assignment(uid: uid, taskUID: uid, resourceUID: 1 + uid % 20,
                                                  units: 1, work: task.duration.minutes))
        }
        project.tasks.append(task)
    }
    return project
}

func milliseconds(_ duration: Duration) -> String {
    let (seconds, attoseconds) = duration.components
    return String(format: "%8.1f ms", Double(seconds) * 1000 + Double(attoseconds) / 1e15)
}

func measure(_ name: String, _ xml: Data) throws {
    let clock = ContinuousClock()
    func median(_ runs: Int, _ body: () throws -> Void) rethrows -> Duration {
        try (0..<runs).map { _ in try clock.measure(body) }.sorted()[runs / 2]
    }
    var project = try MSPDIReader.read(xml).project
    let read = try median(5) { _ = try MSPDIReader.read(xml) }
    let schedule = median(15) { project.reschedule() }
    let write = median(5) { _ = MSPDIWriter.data(project) }
    let level = median(3) { project.levelResources() }
    print("\(name): \(project.tasks.count) tasks  read \(milliseconds(read))  reschedule \(milliseconds(schedule))"
        + "  write \(milliseconds(write))  level \(milliseconds(level))")
}

let files = CommandLine.arguments.dropFirst()
if files.first == "--loop" {
    // For a profiler: bench --loop 10 reschedules 5,000 tasks for ten seconds.
    var project = chainedPlan(5_000)
    let end = ContinuousClock.now + .seconds(files.dropFirst().first.flatMap(Int.init) ?? 10)
    while ContinuousClock.now < end { project.reschedule() }
} else if files.first == "--level" {
    // The same for levelling.
    let plan = chainedPlan(5_000)
    let end = ContinuousClock.now + .seconds(files.dropFirst().first.flatMap(Int.init) ?? 10)
    var times: [Duration] = []
    while ContinuousClock.now < end { var project = plan; times.append(ContinuousClock().measure { project.levelResources() }) }
    times.sort()
    print("level: \(times.count) times, fastest \(milliseconds(times[0])), median \(milliseconds(times[times.count / 2]))")
} else if files.isEmpty {
    for count in [1_000, 5_000, 10_000, 20_000] { try measure("chained", MSPDIWriter.data(chainedPlan(count))) }
} else {
    for path in files { try measure((path as NSString).lastPathComponent, Data(contentsOf: URL(fileURLWithPath: path))) }
}
