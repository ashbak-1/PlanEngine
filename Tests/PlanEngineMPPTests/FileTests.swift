// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import XCTest
import PlanEngine
@testable import PlanEngineMPP

/// The parts of an `.mpp` file one by one, and what is done with files that aren't good ones.
final class FileTests: XCTestCase {
    private func moment(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 3) -> WallTime {
        WallTime(year: 2026, month: month, day: day, hour: hour, minute: minute)
    }

    // MARK: The container

    func testContainerKeepsStreamsOfEverySize() throws {
        var file = CompoundFile.empty
        // Around the sizes at which streams change place, and enough of them that the
        // table of sectors needs a table of its own (over 109 sectors of 128).
        let sizes = [0, 1, 63, 64, 65, 511, 512, 4095, 4096, 4097, 100_000, 8_000_000]
        let storage = CompoundFile.Node(name: "   114", isStorage: true, classID: Array(1...16), state: 7, times: .zeros(16), data: [], children: [])
        file.root.children = [storage]
        for size in sizes { file.set(["   114", "S\(size)"], (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ size) }) }
        for number in 0..<60 { file.set(["\u{5}N\(number)"], [UInt8(number)]) }
        let again = try CompoundFile(file.bytes())
        for size in sizes { XCTAssertEqual(again.stream("   114", "S\(size)"), file.stream("   114", "S\(size)"), "\(size) bytes") }
        for number in 0..<60 { XCTAssertEqual(again.stream("\u{5}N\(number)"), [UInt8(number)]) }
        XCTAssertEqual(again.root.child("   114")?.classID, Array(1...16))
        XCTAssertEqual(again.root.child("   114")?.state, 7)
        XCTAssertEqual(again.bytes(), file.bytes())
    }

    func testPropertiesKeepTheirOrderTypesAndOddLengths() {
        var stream = PropertyStream(.zeros(16))
        stream.set(5, [1, 2, 3], type: 65)
        stream.set(2, .le32(9), type: 3)
        stream.set(9, [1], type: nil)
        stream.set(5, [4])
        let again = PropertyStream(stream.bytes())
        XCTAssertEqual(again.items.map(\.key), [5, 2])
        XCTAssertEqual(again.items.map(\.type), [65, 3])
        XCTAssertEqual(again[5]?.array, [4])
        XCTAssertEqual(again[2]?.u32(0), 9)
        XCTAssertNil(again[9])
    }

    func testDates() {
        for date in [moment(2, 8), moment(31, 23, 59, month: 12), WallTime(year: 1984, month: 1, day: 2), WallTime(year: 2149, month: 12, day: 31)] {
            XCTAssertEqual(MPPDate.read(Bytes(MPPDate.bytes(date))), date)
        }
        XCTAssertEqual(MPPDate.bytes(nil), [255, 255, 255, 255])
        XCTAssertNil(MPPDate.read(Bytes([255, 255, 255, 255])))
        // Before and after what the file can hold.
        XCTAssertEqual(MPPDate.bytes(WallTime(year: 1970, month: 1, day: 1)), [255, 255, 255, 255])
        XCTAssertEqual(MPPDate.bytes(WallTime(year: 2200, month: 1, day: 1)), [255, 255, 255, 255])
    }

    func testNotes() {
        XCTAssertEqual(RichText.plain(Bytes(RichText.bytes("One {two} \\ three\nJalapeño – 日本 😀"))), "One {two} \\ three\nJalapeño – 日本 😀")
        let rtf = #"{\rtf1\ansi\ansicpg1252{\fonttbl{\f0 Arial;}}{\*\generator Riched20;}\pard\b Caf\'e9\b0\par second\u8211?line\par}"#
        XCTAssertEqual(RichText.plain(Bytes(Array(rtf.utf8))).trimmingCharacters(in: .whitespacesAndNewlines), "Café\nsecond–line")
    }

    // MARK: A whole plan

    private func fullPlan() -> Project {
        var project = Project(name: "Everything", startDate: moment(2, 8))
        project.title = "Everything"
        project.currencySymbol = "kr "
        project.criticalSlackLimit = 2
        project.statusDate = moment(9, 17)
        var night = ProjectCalendar(uid: 5, name: "Nights", week: [.monday: DaySchedule([WorkInterval(22, 0, 24, 0)]), .tuesday: DaySchedule([WorkInterval(0, 0, 3, 0), WorkInterval(4, 0, 8, 0)])])
        let day = moment(1, 0, month: 4).dayIndex
        night.exceptions = [
            .holiday("Closed", on: moment(6, 0, month: 4)), CalendarException(name: "", firstDay: day, lastDay: day + 3, schedule: DaySchedule([WorkInterval(9, 0, 11, 0)])),
            CalendarException(name: "Weekly", firstDay: day, lastDay: day + 70, recurrence: .weekly(every: 2, days: [.monday, .friday])),
            CalendarException(name: "Monthly", firstDay: day, lastDay: day + 300, recurrence: .monthlyByPosition(every: 3, position: 4, item: .friday)),
            CalendarException(name: "On the 5th", firstDay: day, lastDay: day + 300, recurrence: .monthlyOnDay(every: 2, day: 5)),
            CalendarException(name: "Yearly", firstDay: day, lastDay: day + 2000, recurrence: .yearlyOnDay(month: 12, day: 25)),
            CalendarException(name: "Spring", firstDay: day, lastDay: day + 2000, recurrence: .yearlyByPosition(month: 5, position: 0, item: .monday)),
        ]
        night.workWeeks = [WorkWeek(name: "Short week", firstDay: day + 7, lastDay: day + 13, days: [.monday: .standard, .friday: .nonWorking])]
        project.calendars.append(night)
        project.calendars.append(ProjectCalendar(uid: 8, name: "Sam", baseCalendarUID: 5, week: [.wednesday: DaySchedule([WorkInterval(6, 0, 10, 30)])]))

        var sam = Resource(uid: 1, name: "Sam"), glue = Resource(uid: 2, name: "Glue", type: .material), hire = Resource(uid: 4, name: "Hire", type: .cost)
        sam.calendarUID = 8
        sam.initials = "S"
        sam.group = "Night shift"
        sam.email = "sam@example.com"
        sam.maxUnits = 1.5
        sam.notes = "On call"
        sam.accrual = .start
        sam.rates = [RateEntry(table: 0, to: moment(1, 0, month: 6), standardRate: 50, overtimeRate: 75, costPerUse: 5),
                     RateEntry(table: 0, from: moment(1, 0, month: 6), standardRate: 60, overtimeRate: 90, costPerUse: 5), RateEntry(table: 1, standardRate: 20)]
        sam.availability = [AvailabilityPeriod(from: nil, to: moment(31, 23, 59, month: 5), units: 1.5), AvailabilityPeriod(from: moment(1, 0, month: 6), to: nil, units: 0.5)]
        glue.materialLabel = "tubes"
        glue.standardRate = 3.25
        hire.accrual = .end
        project.resources = [sam, glue, hire]

        func task(_ uid: Int, _ name: String, _ days: Double, level: Int = 1, after: [Dependency] = []) -> PlanTask {
            var task = PlanTask(uid: uid, name: name, outlineLevel: level, duration: .days(days, sizes: project.unitSizes), start: project.startDate)
            task.predecessors = after
            return task
        }
        var design = task(10, "Design & “build” – 設計", 5, level: 2), check = task(3, "Check", 2, level: 2, after: [Dependency(predecessorUID: 10, type: .startToStart, lag: PlanDuration(minutes: 480))])
        var manual = task(4, "By hand", 3), inactive = task(5, "Left out", 1), done = task(6, "Finished", 1)
        design.priority = 700
        design.constraint = Constraint(.startNoEarlierThan, date: moment(3, 8))
        design.deadline = moment(20, 17)
        design.notes = "First line\nSecond line"
        design.fixedCost = 120.5
        design.calendarUID = 5
        design.ignoresResourceCalendars = true
        design.baselines = [0: Baseline(start: moment(2, 8), finish: moment(6, 17), duration: PlanDuration(minutes: 2400), work: 2400, cost: 2000), 3: Baseline(start: moment(3, 8), finish: moment(4, 17))]
        check.type = .fixedWork
        check.isMilestone = true
        manual.isManual = true
        manual.manualStart = moment(16, 9, 30)
        manual.manualFinish = moment(18, 12)
        manual.predecessors = [Dependency(predecessorUID: 3, type: .finishToFinish, lag: PlanDuration(minutes: 1440, unit: .days, isElapsed: true))]
        inactive.isActive = false
        done.percentComplete = 100
        done.actualStart = moment(2, 22)
        done.actualFinish = moment(3, 7)
        project.tasks = [task(1, "Phase", 1), design, check, manual, inactive, done, task(7, "Handover", 0, after: [Dependency(predecessorUID: 6)])]
        project.assignments = [Assignment(uid: 1, taskUID: 10, resourceUID: 1, units: 0.5, work: 1200), Assignment(uid: 2, taskUID: 10, resourceUID: 2, units: 4, work: 0),
                               Assignment(uid: 3, taskUID: 3, resourceUID: 4, units: 1, work: 0), Assignment(uid: 9, taskUID: 6, resourceUID: 1, units: 1, work: 480)]
        project.assignments[2].costAmount = 350
        project.reschedule()
        return project
    }

    func testAPlanWithEverythingComesBack() throws {
        let before = fullPlan()
        var details = MPPDetails()
        details.customProperties = [:]
        let result = try RoundTripTests.roundTrip(before, details: details), after = result.project
        XCTAssertEqual(result.warnings.map(\.message), [])
        XCTAssertEqual(after.title, before.title)
        XCTAssertEqual(after.currencySymbol, "kr ")
        XCTAssertEqual(after.criticalSlackLimit, 2)
        XCTAssertEqual(after.statusDate, before.statusDate)
        XCTAssertEqual(after.startDate, before.startDate)
        XCTAssertEqual(after.tasks.map(\.uid), before.tasks.map(\.uid))
        for (one, two) in zip(before.tasks, after.tasks) {
            XCTAssertEqual(one.name, two.name)
            XCTAssertEqual(one.outlineLevel, two.outlineLevel, one.name)
            XCTAssertEqual(one.duration, two.duration, one.name)
            XCTAssertEqual([one.start, one.finish, one.earlyStart, one.lateFinish], [two.start, two.finish, two.earlyStart, two.lateFinish], one.name)
            XCTAssertEqual([one.totalSlack, one.freeSlack], [two.totalSlack, two.freeSlack], one.name)
            XCTAssertEqual(one.isCritical, two.isCritical, one.name)
            XCTAssertEqual(one.type, two.type, one.name)
            XCTAssertEqual(one.predecessors, two.predecessors, one.name)
            XCTAssertEqual(one.constraint, two.constraint, one.name)
            XCTAssertEqual([one.deadline, one.actualStart, one.actualFinish], [two.deadline, two.actualStart, two.actualFinish], one.name)
            XCTAssertEqual([one.manualStart, one.manualFinish], [two.manualStart, two.manualFinish], one.name)
            XCTAssertEqual([one.isManual, one.isActive, one.isMilestone, one.ignoresResourceCalendars, one.isEffortDriven],
                           [two.isManual, two.isActive, two.isMilestone, two.ignoresResourceCalendars, two.isEffortDriven], one.name)
            XCTAssertEqual([one.priority, one.percentComplete, one.calendarUID], [two.priority, two.percentComplete, two.calendarUID], one.name)
            XCTAssertEqual(one.notes, two.notes)
            XCTAssertEqual([one.fixedCost, one.cost, one.actualCost], [two.fixedCost, two.cost, two.actualCost], one.name)
            XCTAssertEqual(one.baselines.mapValues { [$0.start, $0.finish] }, two.baselines.mapValues { [$0.start, $0.finish] }, one.name)
        }
        for (one, two) in zip(before.resources, after.resources) {
            XCTAssertEqual([one.name, one.initials, one.group, one.email, one.notes, one.materialLabel], [two.name, two.initials, two.group, two.email, two.notes, two.materialLabel])
            XCTAssertEqual(one.type, two.type)
            XCTAssertEqual(one.maxUnits, two.maxUnits, one.name)
            XCTAssertEqual(one.accrual, two.accrual, one.name)
            XCTAssertEqual(one.availability, two.availability, one.name)
            XCTAssertEqual(one.cost, two.cost, accuracy: 0.005, one.name)
            if one.type == .work { XCTAssertEqual(one.rates.map { [$0.standardRate, $0.overtimeRate, $0.costPerUse] }, two.rates.map { [$0.standardRate, $0.overtimeRate, $0.costPerUse] }) }
        }
        XCTAssertEqual(after.resources[0].calendarUID, 8)
        let nights = try XCTUnwrap(after.calendar(uid: 5)), own = try XCTUnwrap(after.calendar(uid: 8)), old = try XCTUnwrap(before.calendar(uid: 5))
        XCTAssertEqual(nights.name, "Nights")
        XCTAssertEqual(nights.exceptions, old.exceptions)
        XCTAssertEqual(nights.workWeeks, old.workWeeks)
        for day in Weekday.allCases { XCTAssertEqual(nights.week[day] ?? .nonWorking, old.week[day] ?? .nonWorking, day.name) }
        XCTAssertEqual(own.baseCalendarUID, 5)
        XCTAssertEqual(own.week, before.calendar(uid: 8)?.week)
        for (one, two) in zip(before.assignments, after.assignments) {
            XCTAssertEqual([one.uid, one.taskUID, one.resourceUID, one.work], [two.uid, two.taskUID, two.resourceUID, two.work])
            XCTAssertEqual([one.units, one.cost, one.costAmount], [two.units, two.cost, two.costAmount], "\(one.uid)")
            XCTAssertEqual([one.start, one.finish], [two.start, two.finish], "\(one.uid)")
        }
        // Rescheduling what was read changes nothing.
        var again = after
        again.reschedule()
        XCTAssertEqual(again.tasks.map(\.start), before.tasks.map(\.start))
        XCTAssertEqual(again.tasks.map(\.finish), before.tasks.map(\.finish))
    }

    /// Project shows a resource's cost as the file has it until it next works the plan out.
    func testAResourceHasTheCostOfItsAssignments() throws {
        let project = fullPlan(), rows = try MPPFile(Array(MPPWriter.data(project, template: RoundTripTests.blank))).resources.rows
        XCTAssertEqual(project.resources.map { $0.cost > 0 }, [true, true, true])
        for resource in project.resources {
            let row = try XCTUnwrap(rows.first { $0.int(ResourceField.uid) == resource.uid }), spent = resource.uid == 1 ? project.assignments[3].actualCost : 0
            XCTAssertEqual(row.double(ResourceField.cost) ?? 0, resource.cost * 100, accuracy: 0.5, resource.name)
            XCTAssertEqual(row.double(ResourceField.actualCost) ?? 0, spent * 100, accuracy: 0.5, resource.name)
            XCTAssertEqual(row.double(ResourceField.remainingCost) ?? 0, (resource.cost - spent) * 100, accuracy: 0.5, resource.name)
        }
        XCTAssertGreaterThan(project.assignments[3].actualCost, 0)
    }

    /// What Project shows from a resource's row without working it out again when it opens a file (docs/MPP.md, 4).
    func testAResourceSaysWhatProjectShowsOfIt() throws {
        var project = fullPlan()
        project.resources[0].standardRateFormat = 4
        project.resources[0].rates.removeAll { $0.table == 0 }
        project.resources[0].passThrough.set("OvertimeRateFormat", "5", in: .resource)
        var pat = Resource(uid: 6, name: "Pat")
        pat.rates = [RateEntry(table: 0, to: moment(1, 0, month: 6), standardRate: 50), RateEntry(table: 0, from: moment(1, 0, month: 6), to: WallTime(year: 2200, month: 1, day: 1), standardRate: 60),
                     RateEntry(table: 0, from: WallTime(year: 2200, month: 1, day: 1), standardRate: 70)]
        project.resources.append(pat)
        // Sam has more to do than there is time for, though the plan hasn't been worked out since.
        project.assignments[0].units = 2
        for index in project.resources.indices { project.resources[index].peakUnits = 0; project.resources[index].isOverallocated = false }
        let data = try MPPWriter.data(project, template: RoundTripTests.blank), rows = try MadeUpFile.rows(data, .resources)
        XCTAssertEqual(rows[1]?.double(ResourceField.peakUnits), 20_000)
        XCTAssertEqual([1, 2, 4, 6].map { rows[$0]?.flag(ResourceField.isOverallocated) }, [true, false, false, false])
        // Material and money have no peak in the file, whatever Project says it is.
        XCTAssertEqual([2, 4, 6].map { rows[$0]?.double(ResourceField.peakUnits) }, [0, 0, 0])
        XCTAssertEqual([1, 2, 4, 6].map { rows[$0]?.flag(ResourceField.hasNotes) }, [true, false, false, false])
        XCTAssertEqual([rows[1]?.u16(ResourceField.standardRateFormat), rows[1]?.u16(ResourceField.overtimeRateFormat), rows[2]?.u16(ResourceField.standardRateFormat)], [4, 5, 8])
        XCTAssertEqual(rows[6]?.double(ResourceField.standardRate), 60, "the rate that applies now")
        let after = try MPPReader.read(data).project
        XCTAssertEqual(after.resources.map(\.standardRateFormat), [4, 8, 2, 2])
        XCTAssertEqual(after.resources[0].rateEntries(table: 0).map(\.overtimeRateFormat), [5])
    }

    func testRowsSayTheyHaveNotes() throws {
        var project = fullPlan()
        XCTAssertEqual(try [0, 10, 3].map { try rows(project)[$0]?.flag(TaskField.hasNotes) }, [false, true, false])
        // The document's comments are the project's own notes.
        project.passThrough.set("Comments", "For the spring", in: .project)
        let row = try MadeUpFile.rows(MPPWriter.data(project, template: RoundTripTests.blank), .tasks)[0]
        XCTAssertEqual(row?.flag(TaskField.hasNotes), true)
        XCTAssertEqual(row?.own[TaskField.notes].map { RichText.plain($0) }, "For the spring")
    }

    /// The file has them in the order they were made, the Resource Sheet by their ID numbers.
    func testResourcesComeByTheirIDs() throws {
        var file = try MadeUpFile(fullPlan())
        for (uid, id) in [(1, 3), (4, 1)] { try file.setValue(.resources, uid, ResourceField.id, .le32(id)) }
        XCTAssertEqual(try MPPReader.read(file.data).project.resources.map(\.uid), [4, 2, 1])
    }

    /// As in Project's own G-001 to G-004: the row has the subtasks' span, and the dates given beside it.
    func testAManualSummaryIsHeldWhereItsSubtasksAre() throws {
        var project = Project(name: "Stage", startDate: moment(2, 8))
        var stage = PlanTask(uid: 1, name: "Stage")
        stage.isManual = true
        stage.manualStart = moment(2, 8)
        stage.manualFinish = moment(13, 17)
        project.tasks = [stage, PlanTask(uid: 2, name: "Draft", outlineLevel: 2, duration: PlanDuration(minutes: 960))]
        project.reschedule()
        let bytes = try MPPWriter.data(project, template: RoundTripTests.blank)
        let rows = try MPPFile(Array(bytes)).tasks.rows
        let row = try XCTUnwrap(rows.first { $0.int(TaskField.uid) == 1 })
        XCTAssertEqual(row.date(TaskField.finish), moment(3, 17))
        XCTAssertEqual(row.date(TaskField.manualFinish), moment(13, 17))
        XCTAssertEqual(row.int(TaskField.duration), 2 * 4800)
        XCTAssertEqual(row.int(TaskField.manualDuration), 10 * 4800)
        let after = try MPPReader.read(bytes).project.tasks[0]
        XCTAssertEqual(after.finish, moment(13, 17))
        XCTAssertEqual(after.duration.minutes, 960)
    }

    /// A plan levelled from its finish has negative delays, in Project XML as well.
    func testKeepsTheDelaysOfAPlanLevelledFromItsFinish() throws {
        var project = Project(name: "Levelled", startDate: moment(2, 8))
        project.scheduleFromStart = false
        project.finishDate = moment(27, 17)
        project.resources = [Resource(uid: 1, name: "Ann")]
        for uid in 1...2 {
            var task = PlanTask(uid: uid, name: "Task \(uid)", duration: PlanDuration(minutes: 960))
            task.constraint = Constraint(.asLateAsPossible)
            project.tasks.append(task)
            project.assignments.append(Assignment(uid: uid, taskUID: uid, resourceUID: 1, units: 1, work: 960))
        }
        project.reschedule()
        project.levelResources()
        XCTAssertEqual(project.tasks.map(\.levelingDelay.minutes).sorted(), [-2 * 1440, 0])
        for var after in [try RoundTripTests.roundTrip(project).project, try MSPDIReader.read(MSPDIWriter.data(project)).project] {
            XCTAssertEqual(after.tasks.map(\.levelingDelay.minutes), project.tasks.map(\.levelingDelay.minutes))
            after.reschedule()
            XCTAssertEqual(after.tasks.map(\.start), project.tasks.map(\.start))
        }
        // Clearing levelling in Project leaves the delays of tasks that don't say they were levelled (docs/CONFORMANCE.md, 3.28).
        let written = try rows(project)
        for task in project.tasks { XCTAssertEqual(written[task.uid]?.flag(TaskField.isLeveled), task.levelingDelay.minutes < 0) }
        // What the moved task would have without levelling is its finish here (docs/MPP.md, 4.3).
        let moved = try XCTUnwrap(project.tasks.first { $0.levelingDelay.minutes < 0 })
        XCTAssertEqual(written[moved.uid]?.date(387), moment(27, 17))
        // The plan's own row is as late as possible as well.
        XCTAssertEqual(written[0]?.int(TaskField.constraintType), ConstraintKind.asLateAsPossible.rawValue)
        project.scheduleFromStart = true
        XCTAssertEqual(try rows(project)[0]?.int(TaskField.constraintType), ConstraintKind.asSoonAsPossible.rawValue)
    }

    /// New rows say they were made when the file was saved, and so does a baseline that doesn't say when it was set.
    func testWhenAFileWasSaved() throws {
        var project = Project(name: "Saved", startDate: moment(2, 8))
        project.tasks = [PlanTask(uid: 1, name: "Task 1", duration: PlanDuration(minutes: 480))]
        project.reschedule()
        for number in [0, 3] { project.setBaseline(number) }
        var details = MPPDetails()
        details.baselineDates[3] = moment(4, 10)
        let file = try MPPReader.read(MPPWriter.data(project, details: details, template: RoundTripTests.blank, savedAt: moment(5, 9).utcDate))
        XCTAssertEqual(file.project.passThrough.value("LastSaved"), "2026-03-05T09:00:00")
        XCTAssertEqual(file.project.tasks[0].passThrough.value("CreateDate"), "2026-03-05T09:00:00")
        XCTAssertEqual(file.details.baselineDates, [0: moment(5, 9), 3: moment(4, 10)])
    }

    /// A task that isn't active counts in the plan's own % complete no more than in Project (BL-02 there: 35%, not 29%).
    func testInactiveTasksDontCountInThePlansPercentage() throws {
        var project = levelled(percent: 50).before
        XCTAssertEqual(try rows(project)[0]?.int(TaskField.percentComplete), 36)  // 4 of 11 days
        project.tasks[1].isActive = false
        XCTAssertEqual(try rows(project)[0]?.int(TaskField.percentComplete), 50)
        XCTAssertTrue(String(decoding: MSPDIWriter.data(project), as: UTF8.self).contains("<PercentComplete>50</PercentComplete>"))
    }

    /// Task 1 is 8 days from Monday the 2nd, and Task 2 takes the same person for 3 days from the 10th.
    private func levelled(percent: Int = 0, stop: (WallTime, WallTime)? = nil, isManual: Bool = false, splitsTasks: Bool = true) -> (before: Project, after: Project) {
        var project = Project(name: "Levelled", startDate: moment(2, 8))
        project.resources = [Resource(uid: 1, name: "Pat")]
        for (uid, days, priority) in [(1, 8, 400), (2, 3, 800)] {
            var task = PlanTask(uid: uid, name: "Task \(uid)", duration: PlanDuration(minutes: days * 480))
            task.priority = priority
            if uid == 2 { task.constraint = Constraint(.startNoEarlierThan, date: moment(10, 8)) }
            project.tasks.append(task)
            project.assignments.append(Assignment(uid: uid, taskUID: uid, resourceUID: 1, units: 1, work: days * 480))
        }
        project.reschedule()
        if isManual { project.setManual(1, true) }
        if percent > 0 { project.setPercentComplete(1, percent) }
        if let stop { project.splitTask(1, from: stop.0, to: stop.1) }
        let before = project
        project.levelResources(LevelingOptions(splitsTasks: splitsTasks))
        return (before, project)
    }

    /// Which stops levelling made, and how much of one that was there already, so that clearing it still
    /// works in a file that was closed (docs/CONFORMANCE.md, 3.28).
    func testKeepsWhichStopsLevellingMade() throws {
        let plans = [levelled(), levelled(stop: (moment(3, 8), moment(4, 8))), levelled(stop: (moment(10, 8), moment(11, 8))),
                     levelled(percent: 25, stop: (moment(5, 8), moment(6, 8)), splitsTasks: false), levelled(percent: 25), levelled(isManual: true)]
        let days = [[3], [0, 3], [2], [7, 0], [3], [3]]
        for (index, (before, after)) in plans.enumerated() {
            var read = try RoundTripTests.roundTrip(after).project
            func stops(_ project: Project) -> [TaskSplit] { project.tasks[0].splits.sorted { $0.offset < $1.offset } }
            XCTAssertEqual(stops(read), stops(after), "plan \(index)")
            XCTAssertEqual(stops(read).map(\.levelingLength), days[index].map { $0 * 480 }, "plan \(index)")
            XCTAssertEqual(read.tasks.map(\.finish), after.tasks.map(\.finish), "plan \(index)")
            read.clearLeveling()
            XCTAssertEqual(stops(read), stops(before), "plan \(index)")
            XCTAssertEqual(read.tasks.map(\.finish), before.tasks.map(\.finish), "plan \(index)")
        }
    }

    /// The rows of the tasks in the file written for a plan, by UID.
    private func rows(_ project: Project) throws -> [Int: RecordTable.Row] {
        let file = try MPPFile(Array(MPPWriter.data(project, template: RoundTripTests.blank)))
        return Dictionary(file.tasks.rows.compactMap { row in row.int(TaskField.uid).map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
    }

    /// What is left of a task under way goes on as soon as it can, unless its row says it has a date of its own: when
    /// Project opens the file it works the wait out again (docs/MPP.md, 4.3).
    func testSaysWhatGoesOnAtADateOfItsOwn() throws {
        func hasDate(_ project: Project) throws -> Bool? { try rows(project)[1]?.flag(TaskField.resumesByDate) }
        XCTAssertEqual(try hasDate(levelled(percent: 25).before), false)
        XCTAssertEqual(try hasDate(levelled(percent: 25, splitsTasks: false).after), true)
        XCTAssertEqual(try hasDate(levelled(percent: 25, stop: (moment(4, 8), moment(6, 8))).before), true)
        // A stop further on is not a wait, and a link says by itself that what is left waits.
        XCTAssertEqual(try hasDate(levelled(percent: 25, stop: (moment(5, 8), moment(6, 8))).before), false)
        var linked = levelled(percent: 25).before
        linked.tasks[0].predecessors = [Dependency(predecessorUID: 2)]
        linked.reschedule()
        XCTAssertEqual(try rows(linked)[1]?.date(TaskField.resume), moment(13, 8))
        XCTAssertEqual(try hasDate(linked), false)
        // As late as possible is no date either: it changes with the tasks around it (twice H-556 Task 29). In a plan
        // scheduled from its finish that is every task, and there the wait stays (twice H-542 Task 14).
        var late = levelled(percent: 25, stop: (moment(4, 8), moment(6, 8))).before
        late.tasks[0].constraint = Constraint(.asLateAsPossible)
        XCTAssertEqual(try hasDate(late), false)
        late.scheduleFromStart = false
        late.finishDate = moment(27, 17)
        XCTAssertEqual(try hasDate(late), true)
    }

    /// A task has got as far as the one on it who has done least, and a summary as far as the subtask furthest behind.
    func testHowFarTasksAndSummariesHaveGot() throws {
        var project = Project(name: "Under way", startDate: moment(2, 8))
        for (uid, level, days, after) in [(1, 1, 0, 0), (2, 2, 4, 0), (3, 2, 2, 0), (4, 1, 0, 0), (5, 2, 2, 0), (6, 2, 1, 5), (7, 1, 0, 0), (8, 2, 1, 6)] {
            var task = PlanTask(uid: uid, name: "Task \(uid)", outlineLevel: level, duration: PlanDuration(minutes: days * 480))
            if after > 0 { task.predecessors = [Dependency(predecessorUID: after)] }
            project.tasks.append(task)
        }
        project.reschedule()
        for (uid, percent) in [(2, 50), (3, 25), (5, 100)] { project.setPercentComplete(uid, percent) }
        let rows = try rows(project)
        func reached(_ uid: Int) -> [WallTime?] { [rows[uid]?.date(TaskField.stop), rows[uid]?.date(TaskField.resume)] }
        XCTAssertEqual(reached(2), [moment(3, 17), moment(4, 8)])
        XCTAssertEqual(reached(3), [moment(2, 12), moment(2, 13)])
        XCTAssertEqual(reached(1), reached(3))
        // Task 5 is finished, and Task 6 has not begun.
        XCTAssertEqual(reached(5), [moment(3, 17), moment(3, 17)])
        XCTAssertEqual(reached(6), [nil, nil])
        XCTAssertEqual(reached(4), reached(5))
        XCTAssertEqual(reached(7), [nil, nil])
    }

    /// Project takes a lag for 0 unless the row says it has one (docs/MPP.md, 4.1).
    func testLinksSayTheyHaveALag() throws {
        let file = try MPPFile(Array(MPPWriter.data(fullPlan(), template: RoundTripTests.blank)))
        let links = file.links.rows.filter { $0.int(LinkField.to) ?? 0 > 0 }
        XCTAssertEqual(links.map { $0.int(LinkField.lag) }, [4800, 14_400, 0])
        for link in links {
            for field in [LinkField.lag, LinkField.lagUnits] {
                let place = try XCTUnwrap(file.links.map[field])
                XCTAssertEqual(link.flags.0.bit(64 + place.bit), true, "field \(field)")
            }
        }
    }

    /// Project takes any value for missing unless the row says it is there, in either block (docs/MPP.md, 3).
    func testRowsSayExactlyWhichValuesTheyHave() throws {
        var project = fullPlan()
        let baseline = Baseline(start: moment(2, 8), finish: moment(4, 17), duration: PlanDuration(minutes: 1440), work: 1440, cost: 720)
        for number in 0...10 {
            project.tasks[1].baselines[number] = baseline
            project.assignments[0].baselines[number] = baseline
        }
        project.tasks[1].physicalPercentComplete = 40
        project.tasks[1].earnedValueMethod = .physicalPercentComplete
        let file = try MPPFile(Array(MPPWriter.data(project, template: RoundTripTests.blank)))
        var values = [0, 0]
        for (name, table, uid) in [("task", file.tasks, TaskField.uid), ("resource", file.resources, ResourceField.uid), ("assignment", file.assignments, AssignmentField.uid),
                                   ("calendar", file.calendars, CalendarField.uid), ("link", file.links, LinkField.uid)] {
            // The places at the front are 16 bytes long.
            for row in table.rows where row.fixed.0.count != 16 {
                let uid = try XCTUnwrap(row.int(uid)), own = table.values(of: uid)
                for (field, place) in table.map.places.enumerated() {
                    guard let place, !place.isFlag else { continue }
                    let isThere = place.offset != nil || own[field] != nil
                    XCTAssertEqual((place.block == 0 ? row.flags.0 : row.flags.1).bit(64 + place.bit), isThere, "\(name) \(uid), field \(field)")
                    if own[field] != nil { values[place.block] += 1 }
                }
                XCTAssertTrue(own.keys.allSatisfy(table.row(row, uid: uid).has), "\(name) \(uid)")
            }
        }
        // Baselines 1 to 10 are among those of the second block.
        XCTAssertGreaterThan(values[0], 50)
        XCTAssertGreaterThan(values[1], 100)
    }

    /// A field's bit counts from the start of its block, which begins where the offsets do, or at the flags right before that.
    func testAMapSaysWhichBlockAFieldIsIn() {
        let flag = FieldMap.flag, own = 65535
        let entries = [(5, flag, own), (1, 3, 0), (2, 8, own), (3, 2, 4), (6, flag, own), (4, 101, 6), (7, 8, own),
                       (8, flag, own), (9, FieldMap.wideFlag, own), (10, 72, 0), (11, 8, own), (12, 3, 16), (13, flag, own)]
        let map = FieldMap(Bytes(entries.flatMap { field, kind, offset in
            [UInt8].joined(.zeros(4), .le16(offset), .zeros(6), .le32(0x0B40_0000 + field), .zeros(4), .le16(kind), .zeros(6))
        }))
        for (index, (field, kind, offset)) in entries.enumerated() {
            XCTAssertEqual(map[field]?.block, index < 7 ? 0 : 1, "field \(field)")
            XCTAssertEqual(map[field]?.bit, index < 7 ? index : index - 7, "field \(field)")
            XCTAssertEqual(map[field]?.offset, offset == own ? nil : offset, "field \(field)")
            XCTAssertEqual(map[field]?.isFlag, [flag, FieldMap.wideFlag].contains(kind), "field \(field)")
        }
        XCTAssertNil(map[14])
        XCTAssertEqual([map.flagLengths.0, map.flagLengths.1], [9, 9])
        // With eight fields the flags have a byte more, though none needs it.
        XCTAssertEqual([FieldMap(Bytes(.zeros(8 * 28))).flagLengths.0, FieldMap(Bytes(.zeros(7 * 28))).flagLengths.0], [10, 9])
    }

    /// Older versions of Project have fewer fields, and those of links and calendars in another order.
    func testReadsRowsWhereTheirMapSays() throws {
        let blank = MadeUpBlank.data(isOlder: true), file = try MPPFile(Array(blank))
        XCTAssertThrowsError(try MPPWriter.data(fullPlan(), template: blank)) { XCTAssertEqual($0 as? MPPError, .unusableTemplate) }
        XCTAssertEqual([file.links.map[LinkField.lag]?.offset, file.links.map[LinkField.lagUnits]?.offset, file.calendars.map[CalendarField.uid]?.offset], [16, 14, 0])
        var container = file.container
        func write(_ name: String, _ fieldClass: Int, _ table: RecordTable, _ rows: [(uid: Int, fill: (inout RowBuilder) -> Void)]) throws {
            var out = TableBuilder(fieldClass: fieldClass)
            for (uid, fill) in rows {
                var row = try RowBuilder(XCTUnwrap(table.rows.last))
                fill(&row)
                out.add(row, uid: uid)
            }
            _ = out.write(MPPFile.project, table: name, into: &container)
        }
        try write("TBkndCal", 0x0D40, file.calendars, [(3, { row in
            row.set(CalendarField.uid, 3)
            row.set(CalendarField.base, -1)
            row.set(CalendarField.name, "Days")
        }), (4, { row in
            row.set(CalendarField.uid, 4)
            row.set(CalendarField.base, 3)
            row.set(CalendarField.resource, 1)
        })])
        try write("TBkndTask", 0x0B40, file.tasks, (1...4).map { uid in (uid, { row in
            row.set(TaskField.uid, uid)
            row.set(TaskField.id, uid)
            row.set(TaskField.name, "Task \(uid)")
            row.set(TaskField.outlineLevel, 1)
            row.set(TaskField.active, uid != 2)
            row.set(TaskField.manual, uid == 3)
        }) })
        try write("TBkndRsc", 0x0C40, file.resources, (1...3).map { uid in (uid, { row in
            row.set(ResourceField.uid, uid)
            row.set(ResourceField.id, uid)
            row.set(ResourceField.name, ["Sam", "Glue", "Hire"][uid - 1])
            row.set(ResourceField.isWork, uid == 1)
            row.set(ResourceField.isCost, uid == 3)
        }) })
        try write("TBkndCons", 0x0E40, file.links, [(1, { row in
            row.set(LinkField.uid, 1)
            row.set(LinkField.from, 1)
            row.set(LinkField.to, 4)
            row.set(LinkField.type, LinkType.startToStart.rawValue)
            row.set(LinkField.lag, -4800)
            row.set(LinkField.lagUnits, 7)
        })])
        let project = try MPPReader.read(Data(container.bytes())).project
        XCTAssertEqual(project.tasks.map(\.name), ["Task 1", "Task 2", "Task 3", "Task 4"])
        XCTAssertEqual(project.tasks.map(\.isActive), [true, false, true, true])
        XCTAssertEqual(project.tasks.map(\.isManual), [false, false, true, false])
        XCTAssertEqual(project.tasks[3].predecessors, [Dependency(predecessorUID: 1, type: .startToStart, lag: PlanDuration(minutes: -480))])
        XCTAssertEqual(project.resources.map(\.type), [.work, .material, .cost])
        XCTAssertEqual(project.resources.map(\.calendarUID), [4, nil, nil])
        XCTAssertEqual(project.calendars.map(\.name), ["Days", "Sam"])
        XCTAssertEqual(project.calendar(uid: 4)?.baseCalendarUID, 3)
    }

    /// A value says how many steps it has; what comes after them was left there by an earlier save (docs/MPP.md, 4.3).
    func testStepsThatAreNotCountedMeanNothing() {
        let steps = [WorkSpread.Step(minutes: 480, work: 480), .init(minutes: 960, work: 0, isLeveling: true), .init(minutes: 480, work: 480)]
        var bytes = WorkSpreadBytes.left(WorkSpread(left: steps + [.init(minutes: 60, work: 60)]), units: 1)
        bytes.put(.le16(steps.count), at: 0)
        let none = (Bytes([]), Bytes([]))
        let row = RecordTable.Row(map: FieldMap(nil), flags: none, fixed: none, own: [AssignmentField.remainingSpread: Bytes(bytes)])
        XCTAssertEqual(WorkSpreadBytes.read(row)?.left, steps)
    }

    /// Only 16 bits say where a value's steps start; the ones after them can be anything (docs/MPP.md, 4.3).
    func testWhatFollowsTheStartOfTheStepsMeansNothing() {
        let steps = [WorkSpread.Step(minutes: 480, work: 360), .init(minutes: 480, work: 600)]
        var bytes = WorkSpreadBytes.done(steps)
        bytes.put([0x5C, 0x01], at: 6)
        let none = (Bytes([]), Bytes([]))
        let row = RecordTable.Row(map: FieldMap(nil), flags: none, fixed: none, own: [AssignmentField.actualSpread: Bytes(bytes)])
        XCTAssertEqual(WorkSpreadBytes.read(row)?.done, steps)
    }

    func testAnEmptyPlan() throws {
        let after = try RoundTripTests.roundTrip(Project(name: "Empty", startDate: moment(2, 8))).project
        XCTAssertTrue(after.tasks.isEmpty && after.resources.isEmpty && after.assignments.isEmpty)
        XCTAssertEqual(after.startDate, moment(2, 8))
        XCTAssertEqual(after.calendars.map(\.name), ["Standard"])
    }

    // MARK: Files that aren't good ones

    private func failure(_ bytes: [UInt8]) -> MPPError? {
        do { _ = try MPPReader.read(Data(bytes)) } catch { return error as? MPPError }
        return nil
    }

    func testFilesThatCannotBeRead() {
        XCTAssertEqual(failure([]), .notAProjectFile)
        XCTAssertEqual(failure(Array("<Project/>".utf8)), .notAProjectFile)
        XCTAssertEqual(failure(CompoundFile.empty.bytes()), .notAProjectFile)
        var old = CompoundFile.empty
        old.root.children = [CompoundFile.Node(name: "   112", isStorage: true, classID: .zeros(16), state: 0, times: .zeros(16), data: [], children: [])]
        XCTAssertEqual(failure(old.bytes()), .olderVersion)
        var sealed = CompoundFile.empty
        sealed.set(["EncryptedPackage"], [1])
        XCTAssertEqual(failure(sealed.bytes()), .passwordProtected)
        XCTAssertThrowsError(try MPPWriter.data(Project(name: "A", startDate: moment(2, 8)), template: Data(old.bytes()))) { XCTAssertEqual($0 as? MPPError, .unusableTemplate) }
    }

    /// Damaged files are refused, or read as far as they go; none may stop the app. What is
    /// read must also survive being scheduled and written.
    func testDamagedFilesNeverTrap() throws {
        let good = [UInt8](try MPPWriter.data(fullPlan(), template: RoundTripTests.blank))
        var state: UInt64 = 1
        func random(_ below: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(below))
        }
        var read = 0
        for round in 0..<400 {
            var bytes = good
            if round % 10 == 0 { bytes.removeLast(random(bytes.count)) }
            for _ in 0..<[1, 5, 40, 200][round % 4] where bytes.count > 1000 {
                let at = (random(12) == 0 ? 0 : 512) + random(bytes.count - 600)
                switch random(4) {
                case 0: bytes[at] = UInt8(random(256))
                case 1: bytes.put([255, 255, 255, 255], at: at & ~3)
                case 2: bytes.put([255, 255, 255, 127], at: at & ~3)
                default: bytes.put(.zeros(4), at: at & ~3)
                }
            }
            guard var result = try? MPPReader.read(Data(bytes)) else { continue }
            read += 1
            result.project.reschedule()
            _ = try? MPPWriter.data(result.project, details: result.details, template: RoundTripTests.blank)
        }
        XCTAssertGreaterThan(read, 100)
    }
}
