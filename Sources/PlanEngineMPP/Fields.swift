// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import PlanEngine

/// Field numbers. Project numbers its fields the same way in its files as in its own
/// programming interface: a task field here is `PjField` less 188743680, a resource field
/// less 205520896. Those Microsoft doesn't publish were found by changing one value at a
/// time in Project and comparing the files (docs/MPP.md).
enum TaskField {
    static let work = 0, actualWork = 2, remainingWork = 4, cost = 5, actualCost = 7, fixedCost = 8, remainingCost = 10
    static let name = 14, notes = 15, hasNotes = 199, wbs = 16, constraintType = 17, constraintDate = 18, levelingDelay = 20
    static let id = 23, milestone = 24, priority = 25, subproject = 26, actualDuration = 28, duration = 29, remainingDuration = 31
    static let percentComplete = 32, percentWorkComplete = 33, start = 35, finish = 36, earlyStart = 37, earlyFinish = 38
    static let lateStart = 39, lateFinish = 40, actualStart = 41, actualFinish = 42, uid = 86, summary = 92, created = 93
    static let resume = 99, stop = 100, hideBar = 109, contact = 112, type = 128, recurring = 129, effortDriven = 132, rollup = 82
    static let critical = 19, freeSlack = 21, startSlack = 438, finishSlack = 439
    static let parent = 160, durationUnits = 181, fixedCostAccrual = 200, subprojectReadOnly = 246, outlineLevel = 249
    static let levelingCanSplit = 252, levelAssignments = 253, preleveledStart = 369, preleveledFinish = 370
    /// `estimated` is a flag of Project 2010's; since then the duration's unit says so.
    static let estimated = 396, calendar = 401, ignoresResourceCalendar = 399, deadline = 437
    static let physicalPercentComplete = 1119, earnedValueMethod = 1122, guid = 1143, calendarGUID = 1144, parentGUID = 1151
    /// What puts the tasks in order: a number between those of its neighbours where one was put in.
    static let position = 1145
    /// What levelling did: moved or stopped the task, and moved what is left of it.
    static let isLeveled = 378, isRestLeveled = 388
    /// What is left goes on at a date of its own, not as soon as it can.
    static let resumesByDate = 382
    static let hasStops = 456, hasNoStops = 386
    /// Project's own notes on the row: what it has been given and what to work out again.
    static let state = 201
    static let active = 1279, manual = 1280, manualStart = 1283, manualFinish = 1284, manualDuration = 1288, manualDurationUnits = 1289
    /// Whether the outline shows the task, which it doesn't under one that is closed, and whether the task itself is closed.
    static let isShown = 210, isClosed = 211
    /// On in every task a current version of Project saves; what they say isn't known. Versions before 365 don't have the last one.
    static let alwaysOn = [453, 479, 1408]
    /// On where Flag1 is, in every file.
    static let copiesOfFlag1 = [659, 969]
    /// Only in Project 2010, where it is the same as `resume`.
    static let resumesNoEarlierThan = 101
    /// The number a recurring task's series has in the file, on its summary task and on each occurrence, and on the summary task
    /// what they are made from. The flags are on there and nowhere else.
    static let series = 202, recurrence = 203, isSeries = [204, 455]
    static let hyperlink = 215, hasHyperlink = 231

    private static func custom(_ kind: CustomFieldKind) -> [Int] { CustomFieldID.tasks(kind).map { $0 - CustomFieldID.taskBase } }
    static let texts = custom(.text), numbers = custom(.number), dates = custom(.date), flags = custom(.flag), costs = custom(.cost)
    static let durations = custom(.duration), starts = custom(.start), finishes = custom(.finish), outlineCodes = custom(.outlineCode)
    /// The unit each of `durations` is shown in, numbered as in Project XML.
    static let customUnits = Array(183...185) + Array(337...343)

    struct Baseline { var start, finish, duration, units, work, cost: Int }
    static let baselines: [Baseline] = [Baseline(start: 43, finish: 44, duration: 27, units: 179, work: 1, cost: 6)]
        + [482, 493, 504, 515, 526, 544, 555, 566, 577, 588].map {
            Baseline(start: $0, finish: $0 + 1, duration: $0 + 5, units: $0 + 6, work: $0 + 3, cost: $0 + 2)
        }
}

enum ResourceField {
    static let id = 0, name = 1, initials = 2, group = 3, maxUnits = 4, standardRate = 6, overtimeRate = 7, code = 10
    static let actualCost = 11, cost = 12, work = 13, costPerUse = 18, accrueAt = 19, remainingCost = 21, notes = 20, hasNotes = 84, uid = 27, email = 35
    /// How the resource's own rates are shown, numbered as in Project XML. All bits on in files that began in an older version of Project: by the hour.
    static let standardRateFormat = 70, overtimeRateFormat = 71
    static let isOverallocated = 25, peakUnits = 26
    static let calendar = 56, rateTables = 61, canLevel = 163, availability = 276, isWork = 298, materialLabel = 299
    static let guid = 728, calendarGUID = 729, position = 730, created = 726, bookingType = 699, isCost = 735
    /// Whether *Resource Usage* hides its assignments.
    static let isClosed = 93
    static let hyperlink = 136, hasHyperlink = 149
    /// On in the blank plan. Most resources typed into Project have the first and most of those from XML the second; what they say isn't known.
    static let alwaysOn = [316, 736]
    /// On where Flag1 is, in every file.
    static let copiesOfFlag1 = [507]

    private static func custom(_ kind: CustomFieldKind) -> [Int] { CustomFieldID.resources(kind).map { $0 - CustomFieldID.resourceBase } }
    static let texts = custom(.text), numbers = custom(.number), dates = custom(.date), flags = custom(.flag), costs = custom(.cost)
    static let durations = custom(.duration), starts = custom(.start), finishes = custom(.finish), outlineCodes = custom(.outlineCode)
    /// The unit each of `durations` is shown in, numbered as in Project XML.
    static let customUnits = Array(120...122) + Array(245...251)

    static let baselines: [(work: Int, cost: Int)] = [(15, 17)] + (0..<10).map { (342 + 10 * $0, 343 + 10 * $0) }
}

enum AssignmentField {
    static let uid = 0, task = 1, resource = 2, units = 7, work = 8, overtimeWork = 9, actualWork = 10, regularWork = 11
    static let remainingWork = 12, start = 20, finish = 21, actualStart = 22, actualFinish = 23, resume = 24, delay = 25
    /// `rateScale` is the unit of time in which so much of a material is used: 3 for days, 4 for weeks.
    static let marks = 81, rateScale = 270
    static let cost = 26, actualCost = 28, remainingCost = 29, contour = 39, percentWorkComplete = 43, remainingSpread = 49
    static let actualSpread = 50, actualOvertimeSpread = 51, workingWindows = 87, rateTable = 80, levelingDelay = 145, stop = 264, notes = 71
    static let created = 634, guid = 636, taskGUID = 637, resourceGUID = 638
    static let hyperlink = 150, hasHyperlink = 157
    /// Both say whether levelling stops it.
    static let levelingStops = [258, 265]
    /// Whether its task's row, and its resource's, are open so that *Task Usage* and *Resource Usage* show it.
    static let isShownByTask = 83, isShownByResource = 84
    /// On in every assignment a current version of Project saves; what they say isn't known.
    static let alwaysOn = [269, 280, 643, 664]
    /// Whether it is money on a task that lasts, and whether an amount was given.
    static let isTimedCost = 651, hasAmount = 644
    /// How fast money is spent, and until when. One rate of 0 where it is somebody's.
    static let spending = 652
    static let isStarted = 41, isFinished = 42
    /// On in every assignment of a resource, and off in one for nobody.
    static let isSomeone = 773

    static let baselines: [(start: Int, finish: Int, work: Int, cost: Int)] = [(146, 147, 16, 32)]
        + (0..<10).map { (295 + 9 * $0, 296 + 9 * $0, 289 + 9 * $0, 290 + 9 * $0) }
}

/// Links, calendars and the values of outline codes have their fields numbered too, though Microsoft publishes none of them.
enum LinkField {
    static let uid = 0, from = 2, to = 5, type = 7, lag = 9, lagUnits = 10, guid = 21, fromGUID = 22, toGUID = 23
}

enum CalendarField {
    static let isBase = 0, name = 1, base = 6, resource = 7, hours = 8, uid = 9
    static let guid = 27, resourceGUID = 28, baseGUID = 29, isBuiltIn = 34
}

enum OutlineCodeField {
    static let row = 0, uid = 1, description = 8, level = 11, parent = 13, guid = 19, type = 21, name = 22, position = 23, list = 25
    /// On in every row, and in every one but the top of all lists; what they say isn't known.
    static let alwaysOn = 4, isValue = 6
}
