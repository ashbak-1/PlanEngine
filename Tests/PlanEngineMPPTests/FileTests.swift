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

    /// A blank plan's own file name and place on a disk don't go into the files made from it.
    func testStateOfASheetLosesThePath() {
        var state = PropertyStream(.zeros(16))
        let path = "C:\\Users\\Someone\\Plans\\Blank.mpp"
        state.set(0x2640_0031, .text(path + "!Gantt Chart"), type: 1)
        state.set(1, [9], type: 1)
        let clean = PropertyStream(ViewStorage.withoutPath(state.bytes()))
        let text = clean[0x2640_0031]?.text() ?? ""
        XCTAssertFalse(text.contains("Someone") || text.contains("Blank"))
        XCTAssertTrue(text.hasSuffix(".mpp!Gantt Chart"))
        XCTAssertEqual(text.count, (path + "!Gantt Chart").count)
        XCTAssertEqual(clean[1]?.array, [9])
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
