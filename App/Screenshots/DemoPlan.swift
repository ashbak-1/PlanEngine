// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanEngine.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import PlanEngine

/// A made-up office fit-out plan that exercises every feature on screen.
enum DemoPlan {
    static func make() -> (project: Project, task: Int, resource: Int) {
        var p = Project(name: "Office Fit-out", startDate: WallTime(year: 2026, month: 3, day: 2, hour: 8))
        p.calendars[0].exceptions = [
            .holiday("Good Friday", on: WallTime(year: 2026, month: 4, day: 3)),
            .holiday("Easter Monday", on: WallTime(year: 2026, month: 4, day: 6)),
        ]

        func task(_ name: String, _ days: Double, level: Int, after: [Int] = [],
                  type: LinkType = .finishToStart, lag: Double = 0) -> Int {
            let uid = p.nextTaskUID
            var item = PlanTask(uid: uid, name: name, outlineLevel: level,
                                duration: .days(days, sizes: p.unitSizes), start: p.startDate)
            item.predecessors = after.map { Dependency(predecessorUID: $0, type: type, lag: .days(lag, sizes: p.unitSizes)) }
            p.tasks.append(item)
            return uid
        }

        _ = task("Planning", 1, level: 1)
        let survey = task("Site survey", 2, level: 2)
        let design = task("Design sign-off", 3, level: 2, after: [survey])
        let permits = task("Permits approved", 0, level: 2, after: [design])
        let build = task("Build", 1, level: 1)
        let strip = task("Strip out", 4, level: 2, after: [permits])
        let electrical = task("Electrical rough-in", 5, level: 2, after: [strip])
        let partitions = task("Partitions", 6, level: 2, after: [electrical], type: .startToStart, lag: 2)
        let carpet = task("Carpet", 3, level: 2, after: [partitions])
        let furniture = task("Furniture delivery", 2, level: 2)
        let handover = task("Handover", 0, level: 1, after: [carpet, furniture])
        p.reschedule()

        let priya = p.addResource(name: "Priya Shah")
        let ben = p.addResource(name: "Ben Ortiz")
        let mia = p.addResource(name: "Mia Chen")
        let carpetTiles = p.addResource(name: "Carpet tiles", type: .material)
        let fees = p.addResource(name: "Council fees", type: .cost)
        for (uid, rate) in [(priya, 95.0), (ben, 80.0), (mia, 70.0), (carpetTiles, 45.0)] {
            var details = p.resource(uid: uid)!
            details.standardRate = rate
            if uid == carpetTiles { details.materialLabel = "m²" }
            p.updateResource(details)
        }
        p.assign(resource: priya, to: survey)
        p.assign(resource: priya, to: design)
        if let fee = p.assign(resource: fees, to: permits) { p.setCostAmount(fee, 1200) }
        p.assign(resource: mia, to: strip)
        p.assign(resource: ben, to: electrical)
        p.assign(resource: mia, to: partitions)
        p.assign(resource: mia, to: carpet)
        p.assign(resource: carpetTiles, to: carpet, units: 120)
        p.assign(resource: mia, to: furniture)
        p.addResourceException(ben, CalendarException(name: "Annual leave",
                                                      firstDay: WallTime(year: 2026, month: 3, day: 23).dayIndex,
                                                      lastDay: WallTime(year: 2026, month: 3, day: 25).dayIndex))
        p.updateTask(build) { $0.fixedCost = 2500 }
        p.updateTask(handover) { $0.deadline = WallTime(year: 2026, month: 4, day: 17, hour: 17) }

        p.setBaseline(0)
        // Since the baseline: progress, a longer rough-in and a manual delivery.
        p.setPercentComplete(survey, 100)
        p.setPercentComplete(design, 60)
        p.setDuration(electrical, .days(7, sizes: p.unitSizes))
        p.setManual(furniture, true)
        // Mia is booked on the delivery while she lays carpet: an over-allocation to level.
        p.setManualStart(furniture, WallTime(year: 2026, month: 3, day: 26, hour: 8))
        return (p, electrical, mia)
    }
}
