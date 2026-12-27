// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 A. Baksa. MIT licence; see LICENSE.

import XCTest
@testable import PlanEngine

/// The language of custom fields' formulas (SPEC 5.12). What Microsoft Project itself gives for more than a thousand formulas is compared in
/// FormulaValuesTests; here is what those can't tell: other regions, mistakes, limits, and how the fields of a plan are worked out together.
final class FormulaTests: XCTestCase {
    /// Monday 4 January 2027 at 8:00.
    private let start = WallTime(year: 2027, month: 1, day: 4, hour: 8)

    /// What a field of a kind has of a formula, or nil where Project shows #ERROR.
    private func value(_ formula: String, _ fields: [String: Formula.Value] = [:], in kind: CustomFieldKind = .text, region: Region = .dayFirst) throws -> Formula.Value? {
        let own = Dictionary(uniqueKeysWithValues: fields.map { (FieldNames.number($0.key, of: .task) ?? 0, $0.value) })
        let standard = WorkingTime(calendar: .standard(uid: 1))
        let at = Formula.Surroundings(field: { own[$0] }, calendar: { $0 == nil || $0 == "Standard" ? standard : nil }, now: Formula.days(to: start), region: region)
        return at.converting(try Formula(formula, of: .task).value(in: at), to: kind)
    }

    /// Compares what a text field shows.
    private func check(_ cases: KeyValuePairs<String, String?>, _ fields: [String: Formula.Value] = [:], region: Region = .dayFirst, line: UInt = #line) {
        for (formula, want) in cases { XCTAssertEqual(try value(formula, fields, region: region), want.map { .text($0) }, formula, line: line) }
    }

    /// Why a formula can't be calculated at all.
    private func problem(_ formula: String, line: UInt = #line) -> String {
        do {
            _ = try Formula(formula, of: .task)
            XCTFail("\(formula) was read", line: line)
            return ""
        } catch { return "\(error)" }
    }

    // MARK: Reading a formula

    func testCalculatesWithFields() {
        let fields: [String: Formula.Value] = [
            "Duration": .number(1440), "Cost": .number(300), "% Complete": .number(0), "Total Slack": .number(0), "Name": .text("Alpha"), "Priority": .number(800),
            "Start": .at(start), "Finish": .at(start.adding(minutes: 2 * 1440 + 9 * 60)),
        ]
        check([
            "[Duration]/480": "3",
            "[Cost]*1.1": "330",
            #"IIf([% Complete]=100,"Done",IIf([% Complete]>0,"Started","Not started"))"#: "Not started",
            "[Total Slack]<=0": "-1",
            "ProjDateAdd([Start],2400)": "Fri 8/01/27",
            "ProjDateDiff([Start],[Finish])/480": "3",
            #"[Name] & " (" & Format([Duration]/480,"0.0") & "d)""#: "Alpha (3.0d)",
            #"DateDiff("d",[Start],[Finish])"#: "2",
            "Switch([Priority]>=700,3,[Priority]>=500,2,True,1)": "3",
            "UCase(Left([Name],3))": "ALP",
            // Saved formulas name fields by number.
            "[MSPJ188744967]/480": "3",
            // Names, words and functions are read whatever their capitals, and spaces and new lines don't matter.
            "iif( [duration] > 0 AND nOt false ,\n\t\"yes\" , \"no\" )": "yes",
            // Where a comma is the decimal separator, a semicolon stands between arguments.
            "IIf([Duration]>0;[Cost]/([Duration]/480);0)": "100",
            "Round(1,25*[Cost];1)": "375",
        ], fields)
    }

    /// Choose and Switch give nothing when nothing is chosen. It goes on through a calculation, unless the other side of And or Or decides by itself, and no
    /// field holds it.
    func testNothingChosenIsNothing() throws {
        check([
            "Choose(3,1,2)": nil,
            "Switch(1=2,1)": nil,
            #"IsNull(1-Choose(3,1)) & """#: "True",
            #"IsNull(-Choose(3,1)) & """#: "True",
            #"IsNull(Left(Choose(3,1),1)) & """#: "True",
            #"IsNull(Choose(1,1)) & """#: "False",
            #"Choose(3,1) & Choose(3,1)"#: nil,
            #"IsNull(Choose(3,1) And True) & """#: "True",
            #"(Choose(3,1) And False) & """#: "0",
            #"(True And Choose(3,1)) & "|""#: "|",
            #"(Choose(3,1) Or True) & """#: "-1",
            #"IsNull(False Or Choose(3,1)) & """#: "True",
            #"(Choose(3,1) Imp True) & (False Imp Choose(3,1))"#: "-1-1",
            #"IsNull(Choose(3,1) Imp False) & """#: "True",
            #"IIf(Choose(3,True),"met","not met")"#: "not met",
            // These need something.
            "CDbl(Choose(3,1))": nil,
            #"IIf(IsNull(Sqr(Choose(3,1))),"nothing","something")"#: nil,
        ])
        for kind in [CustomFieldKind.number, .cost, .duration, .flag, .date, .start, .finish] { XCTAssertNil(try value("Choose(3,1)", in: kind), "\(kind)") }
    }

    /// A text is read more freely where a formula calculates with it than where a field takes it.
    func testReadsNumbersInTexts() throws {
        check([
            #""$5"+1"#: "6",
            #""(5)"+0"#: "-5",
            #""($1,234.5)"+0"#: "-1234.5",
            #""&HFF"+0"#: "255",
            #""&o17"+0"#: "15",
            #""(-5)"+0"#: nil,
            #""()"+0"#: nil,
            #""&HFG"+0"#: nil,
            #""&H"+0"#: nil,
            #""&H-1"+0"#: nil,
            #""50%"+0"#: nil,
            #"IIf("$0","met","not met")"#: "not met",
        ])
        XCTAssertNil(try value(#""(5)""#, in: .number))
        XCTAssertNil(try value(#""&HFF""#, in: .number))
    }

    func testSaysWhyAFormulaCantBeRead() {
        XCTAssertEqual(problem(""), "it is empty")
        XCTAssertEqual(problem("[Nothing Like That]+1"), "there is no field [Nothing Like That]")
        XCTAssertEqual(problem("Rnd()"), "PlanEngine has no function Rnd")
        XCTAssertEqual(problem("CDec(1)"), "PlanEngine has no function CDec")
        XCTAssertEqual(problem("Later"), "Later means nothing")
        XCTAssertEqual(problem("Abs"), "Abs needs brackets")
        XCTAssertEqual(problem("Abs(1,2)"), "Abs can't have 2 arguments")
        XCTAssertEqual(problem("Switch(True,1,False)"), "Switch can't have 3 arguments")
        XCTAssertEqual(problem("(1+2"), "a bracket isn't closed")
        XCTAssertEqual(problem("Abs(1"), "the bracket after Abs isn't closed")
        XCTAssertEqual(problem("1+"), "something is missing at its end")
        XCTAssertEqual(problem("1 2"), "2 can't stand where it does")
        XCTAssertEqual(problem("1 + * 2"), "* can't stand where it does")
        XCTAssertEqual(problem("\"open"), "a text isn't closed")
        XCTAssertEqual(problem("[Name"), "a field's name isn't closed")
        XCTAssertEqual(problem("#13/13/2027#"), "#13/13/2027# isn't a date")
        XCTAssertEqual(problem("1 ? 2"), "? means nothing here")
        XCTAssertEqual(problem("1e999"), "1e999 isn't a number")
    }

    /// A formula made to do harm neither uses up the stack nor the memory.
    func testLimitsWhatAFormulaCanAskFor() throws {
        XCTAssertEqual(problem(String(repeating: "(", count: 100_000) + "1" + String(repeating: ")", count: 100_000)), "it is longer than 32,000 characters")
        XCTAssertEqual(problem(String(repeating: "(", count: 10_000) + "1"), "too much of it stands inside brackets")
        XCTAssertEqual(problem(String(repeating: "-", count: 10_000) + "1"), "too much of it stands inside brackets")
        XCTAssertEqual(problem(String(repeating: "Not ", count: 5_000) + "1"), "too much of it stands inside brackets")
        XCTAssertEqual(try value(String(repeating: "(", count: 90) + "1" + String(repeating: ")", count: 90)), .text("1"))
        XCTAssertEqual(try value("1" + String(repeating: "+1", count: 9_999)), .text("10000"))
        check([
            "Space(1000000000)": nil,
            #"String(1000000000,"x")"#: nil,
            #"Replace(String(90000,"x"),"x","xxxxxxxxxx")"#: nil,
            #"Len(String(90000,"x") & String(90000,"x"))"#: nil,
            "10^400": nil,
            "ProjDateAdd(#1/4/2027#,2000000000)": nil,
            #"ProjDateAdd(#1/4/2027#,"999999999999999999999d")"#: nil,
            #"DateAdd("d",1000000000000,#1/4/2027#)"#: nil,
            #"DateAdd("yyyy",9000,#1/4/2027#)"#: nil,
            "DateSerial(1000000000,1,1)": nil,
            "TimeSerial(1000000000,1,1)": nil,
            "CDate(1000000000)": nil,
            "Chr(256)": nil,
            #"Mid("abc",0)"#: nil,
        ])
    }

    // MARK: Regions

    func testReadsAndWritesDatesByRegion() {
        let fields: [String: Formula.Value] = ["Start": .at(start)]
        check([
            #"CDate("4/1/2027")"#: "Mon 4/01/27",
            #"[Start] & """#: "4/01/2027 8:00:00 AM",
            // A saved date has its month first wherever it is read.
            "#1/4/2027# & \"\"": "4/01/2027",
            // The day can't be the month.
            #"CDate("1/13/2027")"#: "Wed 13/01/27",
            #"CDate("2027-01-13")"#: "Wed 13/01/27",
            "ProjDateConv([Start],5)": "4 Jan '27",
        ], fields)
        check([
            #"CDate("1/4/2027")"#: "Mon 1/4/27",
            #"[Start] & """#: "1/4/2027 8:00:00 AM",
            "#1/4/2027# & \"\"": "1/4/2027",
            #"CDate("13/1/2027")"#: "Wed 1/13/27",
            #"CDate("2027-01-13")"#: "Wed 1/13/27",
            "ProjDateConv([Start],0)": "1/4/27 8:00 AM",
            "ProjDateConv([Start],2)": "January 4, 2027 8:00 AM",
            "ProjDateConv([Start],3)": "January 4, 2027",
            "ProjDateConv([Start],5)": "Jan 4, '27",
            "ProjDateConv([Start],10)": "Mon Jan 4, '27",
            "ProjDateConv([Start],12)": "1/4",
            "ProjDateConv([Start],18)": "W01/1",
            "ProjDateConv([Start],20)": "1/4/2027",
            // Sunday begins the week.
            "WeekdayName(1)": "Sunday",
        ], fields, region: .monthFirst)
    }

    func testReadsARegionFromALocale() {
        let german = Region(Locale(identifier: "de_DE"))
        XCTAssertEqual(german.order, [.day, .month, .year])
        XCTAssertEqual(german.dateSeparator, ".")
        check([
            #"CDbl("1.234,5")*2"#: "2469",
            "1/8": "0,13",
            #"(1/8) & """#: "0,125",
            ##"Format(1234.5,"#,##0.00")"##: "1.234,50",
            #"Str(1/8)"#: " .125",
            #"Val("1.5")"#: "1,5",
            #"CDate("13.1.2027")"#: "Mi 13.01.27",
            "MonthName(3)": "März",
            // The symbol stands after the amount.
            #"Format(1234.5,"Currency")"#: "1.234,50 €",
            "FormatCurrency(-1234.5;1)": "-1.234,5 €",
            "FormatCurrency(-1234.5;1;-1;-1)": "(1.234,5 €)",
            "FormatPercent(1/3)": "33,33%",
        ], region: german)
        XCTAssertEqual([german, Region(Locale(identifier: "en_AU")), Region(Locale(identifier: "de_CH"))].map(\.currencySymbolPosition), [3, 0, 2])
        XCTAssertEqual(Region(Locale(identifier: "en_US")).order, [.month, .day, .year])
        XCTAssertEqual(Region(Locale(identifier: "en_AU")).order, [.day, .month, .year])
        XCTAssertEqual(Region(Locale(identifier: "sv_SE")).order, [.year, .month, .day])
        XCTAssertEqual(Region(Locale(identifier: "ja_JP")).order, [.year, .month, .day])
        // The day after 1 February, in every one of them.
        for identifier in ["en_US", "en_AU", "en_GB", "de_DE", "fr_FR", "sv_SE", "ja_JP", "nl_NL", "pl_PL", "ar_EG", "th_TH", "fa_IR"] {
            let region = Region(Locale(identifier: identifier)), date = Formula.days(to: WallTime(year: 2027, month: 2, day: 1))
            XCTAssertEqual(region.date(in: region.text(ofDate: date), today: nil)?.days, date, "\(identifier): \(region.text(ofDate: date))")
            XCTAssertEqual(region.date(in: region.text(ofDate: date + 0.5625), today: nil)?.days, date + 0.5625, "\(identifier): \(region.text(ofDate: date + 0.5625))")
        }
    }

    /// Project's dialog shows names and dates as the region writes them; an .mpp file has numbers and the month first.
    func testShowsAFormulaAsTyped() {
        let saved = #"IIf([MSPJ188744965]>#5/1/2027#,"[Start] #1/2/2027#",[MSPJ188743731])"#
        let australian = #"IIf([Start]>#1/05/2027#,"[Start] #1/2/2027#",[Text1])"#
        XCTAssertEqual(Formula.withNames(saved, region: .dayFirst), australian)
        XCTAssertEqual(Formula.withNumbers(australian, of: .task, region: .dayFirst), saved)
        XCTAssertEqual(Formula.withNames(saved), #"IIf([Start]>#5/1/2027#,"[Start] #1/2/2027#",[Text1])"#)
        XCTAssertEqual(Formula.withNumbers("[Site]>#1 May 2027 5:30 PM#", of: .task, aliases: [188_743_731: "Site"], region: .dayFirst), "[MSPJ188743731]>#5/1/2027 5:30:00 PM#")
        // What isn't a field or a date stays, and so does a date without a year.
        XCTAssertEqual(Formula.withNumbers("[Nothing] & #soon# & #1/5#", of: .task, region: .dayFirst), "[Nothing] & #soon# & #1/5#")
    }

    // MARK: What a field takes

    func testConvertsAResultToTheFieldsKind() throws {
        func number(_ formula: String, _ kind: CustomFieldKind) throws -> Double? { if case .number(let number)? = try value(formula, in: kind) { number } else { nil } }
        XCTAssertEqual(try number("1/3", .number), 1.0 / 3)
        XCTAssertEqual(try number(#""1,234.5""#, .number), 1234.5)
        XCTAssertNil(try number(#""$5.50""#, .number))
        XCTAssertEqual(try number(#""$5.50""#, .cost), 5.5)
        XCTAssertEqual(try number(#""3 hrs""#, .duration), 180)
        XCTAssertEqual(try number(#""2""#, .duration), 960)
        XCTAssertEqual(try number("1.5", .duration), 2)
        XCTAssertNil(try number("#1/4/2027#", .duration))
        XCTAssertEqual(try value("0.4", in: .flag), .yes(true))
        XCTAssertEqual(try value(#""yes""#, in: .flag), .yes(true))
        XCTAssertEqual(try value(#""True""#, in: .flag), .yes(false))
        XCTAssertEqual(try value("5", in: .date), nil)
        // A date typed without a time begins or ends with the day.
        XCTAssertEqual(try value(#""4/1/2027""#, in: .start)?.time, start)
        XCTAssertEqual(try value(#""4/1/2027""#, in: .finish)?.time, WallTime(year: 2027, month: 1, day: 4, hour: 17))
        XCTAssertEqual(try value(#""4/1/2027 9:15""#, in: .finish)?.time, WallTime(year: 2027, month: 1, day: 4, hour: 9, minute: 15))
        XCTAssertEqual(try value(#"CDate("4/1/2027")"#, in: .finish)?.time, WallTime(year: 2027, month: 1, day: 4))
        XCTAssertEqual(try value(#""NA""#, in: .date), .noDate)
        // The calendar has the days from 1984 to 2149.
        XCTAssertNil(try value("DateSerial(1983,12,31)", in: .date))
        XCTAssertEqual(try value("DateSerial(1984,1,1)", in: .date)?.time, WallTime(year: 1984, month: 1, day: 1))
        XCTAssertEqual(try value("DateSerial(2149,12,31)", in: .finish)?.time, WallTime(year: 2149, month: 12, day: 31))
        XCTAssertNil(try value(#""1/1/2150""#, in: .start))
        // What a field has no room for.
        XCTAssertEqual(try value(#"String(255,"x")"#), .text(String(repeating: "x", count: 255)))
        XCTAssertNil(try value(#"String(256,"x")"#))
        XCTAssertEqual(try number("10^35", .number), 1e35)
        XCTAssertNil(try number("10^38", .number))
        XCTAssertNil(try number("-10^38", .cost))
        XCTAssertEqual(try number("214748364", .duration), 214_748_364)
        XCTAssertNil(try number("214748365", .duration))
        XCTAssertNil(try value("1", in: .outlineCode))
    }

    // MARK: The fields of a plan

    private let text1 = CustomFieldID.tasks(.text)[0], text2 = CustomFieldID.tasks(.text)[1], number1 = CustomFieldID.tasks(.number)[0], number2 = CustomFieldID.tasks(.number)[1]
    private let flag1 = CustomFieldID.tasks(.flag)[0], duration1 = CustomFieldID.tasks(.duration)[0], date1 = CustomFieldID.tasks(.date)[0]

    /// Phase holds Alpha and Beta; Gamma stands alone.
    private func phases() -> Project {
        plan { p in
            p.add("Phase", 1)
            p.add("Alpha", 3, level: 2)
            p.add("Beta", 2, level: 2)
            p.add("Gamma", 1)
        }
    }

    private func values(_ project: Project, _ field: Int) -> [String?] { project.tasks.map { $0.customValues[field]?.value } }

    func testWorksOutFieldsThatUseOneAnother() {
        var p = phases()
        // In no order that would do.
        p.customFields = [
            CustomField(fieldID: text1, name: "Text1", formula: #"[Days] & " days, " & [Text2]"#, summaries: .formula),
            CustomField(fieldID: text2, name: "Text2", formula: #"IIf([Number1]>2,"long","short")"#),
            CustomField(fieldID: number1, name: "Number1", alias: "Days", formula: "[Duration]/480", summaries: .rollUp(.maximum)),
        ]
        p.edit(1) { $0.customValues[text2] = CustomValue("typed") }
        p.reschedule()
        XCTAssertEqual(values(p, number1), ["3", "3", "2", "1"])
        // On a summary task Text2 is typed, because its formula isn't for those.
        XCTAssertEqual(values(p, text1), ["3 days, typed", "3 days, long", "2 days, short", "1 days, short"])
        XCTAssertEqual(values(p, text2), ["typed", "long", "short", "short"])
        XCTAssertTrue(p.scheduleWarnings.isEmpty)
    }

    func testLeavesTheValuesOfAFormulaItCantCalculate() {
        var p = phases()
        p.customFields = [
            CustomField(fieldID: number1, name: "Number1", alias: "Luck", formula: "Rnd()"),
            CustomField(fieldID: number2, name: "Number2", formula: "[Number1]*2"),
            CustomField(fieldID: text1, name: "Text1", formula: "[Text2]"),
            CustomField(fieldID: text2, name: "Text2", formula: #"[Text1] & "x""#),
            CustomField(fieldID: flag1, name: "Flag1", formula: "[Marked]"),
        ]
        for uid in 1...4 { p.edit(uid) { $0.customValues = [number1: CustomValue("7"), text1: CustomValue("kept"), flag1: CustomValue("1")] } }
        p.reschedule()
        XCTAssertEqual(values(p, number1), ["7", "7", "7", "7"])
        // What uses such a field goes by the value it kept.
        XCTAssertEqual(values(p, number2), [nil, "14", "14", "14"])
        XCTAssertEqual(values(p, text1), ["kept", "kept", "kept", "kept"])
        XCTAssertEqual(values(p, flag1), ["1", "1", "1", "1"])
        XCTAssertEqual(p.scheduleWarnings.map(\.message), [
            "The formula in Luck can't be calculated: PlanEngine has no function Rnd. Its values were left as they were.",
            "The formula in Text1 can't be calculated: it depends on itself. Its values were left as they were.",
            "The formula in Text2 can't be calculated: it depends on itself. Its values were left as they were.",
            "The formula in Flag1 can't be calculated: PlanEngine doesn't know the value of [Marked]. Its values were left as they were.",
        ])
    }

    /// A row in which a formula has no value: the field is empty there, and so are those that use it. A flag is no instead.
    func testPassesOnThatThereIsNoValue() {
        var p = phases()
        p.customFields = [
            CustomField(fieldID: number1, name: "Number1", formula: #"1/IIf([Name]="Beta",0,1)"#),
            CustomField(fieldID: number2, name: "Number2", formula: "[Number1]+1"),
            CustomField(fieldID: flag1, name: "Flag1", formula: #"IIf([Name]="Beta",1/0,True)"#),
            CustomField(fieldID: text1, name: "Text1", formula: #"IIf([Flag1],"set","not set")"#),
        ]
        for uid in 1...4 { p.edit(uid) { $0.customValues[number2] = CustomValue("99") } }
        p.reschedule()
        XCTAssertEqual(values(p, number1), [nil, "1", nil, "1"])
        XCTAssertEqual(values(p, number2), ["99", "2", nil, "2"])
        XCTAssertEqual(values(p, text1), [nil, "set", "not set", "set"])
    }

    func testAddsUpTypedValuesOnSummaryTasks() {
        func summary(_ rollUp: RollUp, _ field: Int, _ values: [Int: String], inactive: Int? = nil) -> String? {
            var p = phases()
            p.customFields = [CustomField(fieldID: field, name: "", summaries: .rollUp(rollUp))]
            for (uid, value) in values { p.edit(uid) { $0.customValues[field] = CustomValue(value) } }
            if let inactive { p.edit(inactive) { $0.isActive = false } }
            p.reschedule()
            // Those that were typed stay.
            for (uid, value) in values where uid > 1 { XCTAssertEqual(p.t(uid).customValues[field]?.value, value) }
            return p.t(1).customValues[field]?.value
        }
        XCTAssertEqual(summary(.sum, number1, [1: "50", 2: "4.5", 3: "2"]), "6.5")
        XCTAssertEqual(summary(.average, number1, [2: "4.5"]), "2.25")
        // A missing number is 0, but a missing date is none.
        XCTAssertEqual(summary(.minimum, number1, [2: "4.5"]), nil)
        XCTAssertEqual(summary(.minimum, date1, [2: "2026-03-04T08:00:00"]), "2026-03-04T08:00:00")
        XCTAssertEqual(summary(.maximum, duration1, [2: "PT8H0M0S", 3: "PT4H0M0S"]), "PT8H0M0S")
        XCTAssertEqual(summary(.countOfTasks, number1, [:]), "2")
        XCTAssertEqual(summary(.countOfTasks, number1, [:], inactive: 3), "1")
        XCTAssertEqual(summary(.sum, number1, [2: "4", 3: "2"], inactive: 3), "4")
        // Any of them for the maximum of flags, all of them for the minimum.
        XCTAssertEqual(summary(.maximum, flag1, [2: "1"]), "1")
        XCTAssertEqual(summary(.minimum, flag1, [2: "1"]), nil)
        XCTAssertEqual(summary(.minimum, flag1, [2: "1", 3: "1"]), "1")
    }

    func testWorksOutResourcesFields() {
        let number1 = CustomFieldID.resources(.number)[0], text1 = CustomFieldID.resources(.text)[0]
        var p = phases()
        p.resources = [Resource(uid: 1, name: "Ann"), Resource(uid: 2, name: "Bob")]
        p.resources[0].customValues[number1] = CustomValue("2")
        p.customFields = [
            CustomField(fieldID: number1, name: "Number1", alias: "Level"),
            CustomField(fieldID: text1, name: "Text1", formula: #"[Name] & " " & [Level]+1"#),
        ]
        p.reschedule()
        XCTAssertEqual(p.resources.map { $0.customValues[text1]?.value }, ["Ann 3", "Bob 1"])
        // A resource's formula can't use a task's field.
        p.customFields[1].formula = "[% Complete]"
        p.reschedule()
        XCTAssertEqual(p.resources.map { $0.customValues[text1]?.value }, ["Ann 3", "Bob 1"])
        XCTAssertEqual(p.scheduleWarnings.map(\.message), ["The formula in the resource field Text1 can't be calculated: there is no field [% Complete]. Its values were left as they were."])
    }

    /// The fields can be worked out without scheduling, and the plan then stays as it is.
    func testWorksOutThePlanAsItStands() {
        var p = phases()
        p.edit(4) { $0.duration = .days(9) }
        p.customFields = [
            CustomField(fieldID: number1, name: "Number1", formula: "[Duration]/480"),
            CustomField(fieldID: number2, name: "Number2", formula: "Rnd()"),
        ]
        let before = p
        XCTAssertEqual(p.calculateCustomFields().map(\.message), ["The formula in Number2 can't be calculated: PlanEngine has no function Rnd. Its values were left as they were."])
        XCTAssertEqual(values(p, number1), [nil, "3", "2", "9"])
        XCTAssertEqual(p.tasks.map(\.finish), before.tasks.map(\.finish))
        XCTAssertEqual(p.scheduleWarnings, before.scheduleWarnings)
    }

    /// The results alone tell a 0 from no value, and say which formulas can't be calculated.
    func testGivesResultsAndLeavesThePlanAlone() {
        let resourceText = CustomFieldID.resources(.text)[0]
        var p = phases()
        p.resources = [Resource(uid: 1, name: "Ann")]
        p.edit(4) { $0.customValues[number2] = CustomValue("7") }
        p.edit(3) { $0.customValues[number2] = CustomValue("5") }
        p.customFields = [
            CustomField(fieldID: number1, name: "Number1", formula: "1/([Duration]/480-3)", summaries: .rollUp(.countOfTasks)),
            CustomField(fieldID: number2, name: "Number2", summaries: .rollUp(.sum)),
            CustomField(fieldID: flag1, name: "Flag1", formula: "[Duration]=0"),
            CustomField(fieldID: text1, name: "Text1", formula: "Rnd()", summaries: .rollUp(.maximum)),
            CustomField(fieldID: resourceText, name: "Text1", formula: "UCase([Name])"),
        ]
        let before = p, results = p.customFieldResults()
        XCTAssertEqual(p, before)
        XCTAssertEqual(results.tasks[number1]?.prefix(3), [.number(2), nil, .number(-1)])
        XCTAssertEqual(results.tasks[number2]?.first, .number(5))
        XCTAssertEqual(results.tasks[flag1], [nil, .yes(false), .yes(false), .yes(false)])
        XCTAssertEqual(results.resources, [resourceText: [.text("ANN")]])
        XCTAssertEqual(results.problems, [text1: "PlanEngine has no function Rnd"])
        XCTAssertNil(results.tasks[text1])
        // A text can't be added up.
        XCTAssertEqual(p.customFields.map { $0.isCalculated(onSummary: true) }, [true, true, false, false, false])
        XCTAssertEqual(p.customFields.map { $0.isCalculated(onSummary: false) }, [true, false, true, true, true])
        p.customFields = []
        XCTAssertEqual(p.customFieldResults(), CustomFieldResults())
    }

    /// The current date is the plan's own, or else the status date, and never the computer's.
    func testTakesTheCurrentDateFromThePlan() {
        var p = phases()
        p.customFields = [CustomField(fieldID: text1, name: "Text1", formula: #"Now() & " " & [Current Date]"#)]
        p.reschedule()
        XCTAssertEqual(p.t(4).customValues[text1]?.value, "2/03/2026 8:00:00 AM 2/03/2026 8:00:00 AM")
        p.statusDate = at(5, 17)
        p.region = .monthFirst
        p.reschedule()
        XCTAssertEqual(p.t(4).customValues[text1]?.value, "3/5/2026 5:00:00 PM 3/5/2026 5:00:00 PM")
        p.currentDate = at(6, 9)
        p.reschedule()
        XCTAssertEqual(p.t(4).customValues[text1]?.value, "3/6/2026 9:00:00 AM 3/6/2026 9:00:00 AM")
        // An app can say what time it is, apart from the day the plan is looked at.
        XCTAssertEqual(p.customFieldResults(now: at(6, 14, 30)).tasks[text1]?.last, .text("3/6/2026 2:30:00 PM 3/6/2026 9:00:00 AM"))
    }

    // MARK: Files

    /// Project writes a date in a formula as its computer shows dates, and doesn't say how.
    func testReadsDatesInXMLByTheRegionItWasSavedIn() throws {
        var p = phases()
        p.customFields = [CustomField(fieldID: number1, name: "Number1", formula: "IIf([MSPJ188744965]<#4/3/2026#,1,2)")]
        p.reschedule()
        XCTAssertEqual(values(p, number1), [nil, "1", "1", "1"])
        // Written with the year first, which every region reads alike.
        let xml = MSPDIWriter.data(p), text = String(decoding: xml, as: UTF8.self)
        XCTAssertTrue(text.contains("<Formula>IIf([MSPJ188744965]&lt;#2026-04-03#,1,2)</Formula>"))
        for region in [Region.dayFirst, .monthFirst] {
            XCTAssertEqual(try MSPDIReader.read(xml, region: region).project.customFields.map(\.formula), ["IIf([MSPJ188744965]<#4/3/2026#,1,2)"])
        }
        let own = Data(text.replacingOccurrences(of: "#2026-04-03#", with: "#3/04/2026#").utf8)
        XCTAssertEqual(try MSPDIReader.read(own).project.customFields.map(\.formula), ["IIf([MSPJ188744965]<#4/3/2026#,1,2)"])
        XCTAssertEqual(try MSPDIReader.read(own, region: .monthFirst).project.customFields.map(\.formula), ["IIf([MSPJ188744965]<#3/4/2026#,1,2)"])
    }

    /// Less than nothing, with the seconds that a date from a formula can have.
    func testKeepsNegativeDurationsAndSecondsInXML() throws {
        var p = phases()
        p.customFields = [
            CustomField(fieldID: duration1, name: "Duration1", formula: "-90"),
            CustomField(fieldID: date1, name: "Date1", formula: "CDate([Start])+TimeSerial(0,0,30)"),
        ]
        p.reschedule()
        XCTAssertEqual(p.t(4).customValues, [duration1: CustomValue("PT-1H-30M0S", durationFormat: 21), date1: CustomValue("2026-03-02T08:00:30")])
        let back = try MSPDIReader.read(MSPDIWriter.data(p)).project
        XCTAssertEqual(back.t(4).customValues, p.t(4).customValues)
        XCTAssertEqual(XSDDuration.minutes("PT-1H-30M0S"), -90)
        XCTAssertEqual(XSDDuration.minutes("PT-8H0M0S"), -480)
        XCTAssertNil(XSDDuration.minutes("PT--8H0M0S"))
        XCTAssertNil(XSDDuration.minutes("PT8-H"))
    }
}
