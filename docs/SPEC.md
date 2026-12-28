# PlanEngine specification (v1.1)

This document is written before any code and is the only design input for the
code. Every rule below comes from one of the sources listed in
[CLEANROOM.md](../CLEANROOM.md): Microsoft's published Project XML schema, or
standard critical-path-method (CPM) scheduling. Where a rule is an assumption
that still has to be checked against Microsoft Project, it is marked
**[verify]**.

## 1. Scope

PlanEngine opens, edits, schedules and saves project plans in **Microsoft Project
XML** (also called MSPDI), the published interchange format that Microsoft
Project reads and writes through *File > Save As > XML Format*. The second
module, `PlanEngineMPP`, reads and writes Project's own `.mpp` files (Project
2010 and later); they are described in [MPP.md](MPP.md), and their values mean
what the same values mean here.

| Supported | Not supported |
|---|---|
| Tasks, outline (summaries), milestones, manual (6.9), inactive (6.12) and recurring tasks (7.6) | Levelling individual assignments in a plan scheduled from its finish (7.1) |
| FS, SS, FF, SF links with working, elapsed or percentage lag (5.4) | Entered actual work and cost per assignment |
| All eight constraint types, with or without honouring dates (6.4); deadlines | Outline codes and custom field editing (kept on save) |
| Project, task and resource calendars: work week, exceptions (single and recurring), alternate work weeks (6.6) | Links to other projects (kept on save) |
| Microsoft Project files, 2010 and later, with a password to open them or without (MPP.md) | What is in a resource pool's own file: only which pool a plan uses is read and written (MPP.md 4.11) |
| Critical path, multiple critical paths, total and free slack (6.7, 6.8) | |
| % complete, actual start and finish; baselines 0 to 10; earned value (5.9) | |
| Work, material and cost resources, rates by table and date, overtime, availability (5.6, 5.10, 5.11) | |
| Work contours, work shaped by hand and split tasks (6.14, 6.15) | |
| Scheduling from the start date or from the finish date (6.1, 6.11) | |
| Resource levelling (7.1), peak units and over-allocation (5.7) | |
| Custom field formulas (5.12); CSV export of the task list (8) | |

Platforms: macOS 14 and iPadOS 17 or later (`Package.swift` says iOS, the name Swift packages have for
iPadOS). The engine (`PlanEngine` Swift package) is plain Swift plus Foundation. Its tests run on a Mac.

## 2. Time

### 2.1 Wall-clock date-times

Project XML dates such as `2026-03-02T08:00:00` carry **no time zone**: 08:00
means 08:00 wherever the plan is opened. PlanEngine stores every date-time as
`WallTime`: a whole number of **minutes since 1970-01-01 00:00 wall clock**.
No `TimeZone`, `Calendar` or `Date` is involved in any engine arithmetic.

- Day number = `floor(minutes / 1440)`; minute of day = the remainder.
- Day 0 (1970-01-01) is a Thursday, so weekday = `(day + 4) mod 7` with
  0 = Sunday.
- Converting a day number to and from year/month/day uses the public-domain
  civil-calendar algorithms ("days from civil" / "civil from days") published
  by Howard Hinnant.
- Seconds in an input are dropped. Input with a time-zone suffix (`Z`,
  `+10:00`) or fractional seconds is accepted and the suffix ignored.
- Output format: `yyyy-MM-ddTHH:mm:ss`, seconds always `00`.

The app converts `WallTime` to `Date` only at the UI edge, always through UTC,
so the date shown is the date stored.

### 2.2 Durations

A duration is a number of minutes plus how it is displayed:

| Field | Meaning |
|---|---|
| `minutes` | Working minutes, or elapsed (24-hour clock) minutes when `isElapsed` |
| `unit` | Display unit: minutes, hours, days, weeks, months |
| `isElapsed` | Counted on the 24 × 7 clock instead of the calendar |
| `isEstimated` | Shown with a trailing `?` |

Unit sizes come from the project settings: an hour is 60 minutes, a day is
`MinutesPerDay` (default 480), a week `MinutesPerWeek` (default 2400), a month
`DaysPerMonth` (default 20) days. For elapsed units a day is 1440, a week
10080 and a month 30 × 1440 minutes **[verify month]**.

Project XML encodes the unit in `DurationFormat` / `LagFormat` (schema
values): 3 = m, 4 = em, 5 = h, 6 = eh, 7 = d, 8 = ed, 9 = w, 10 = ew,
11 = mo, 12 = emo, 19 = %, 20 = e%, 21 = null. Adding 32 (35 to 52) marks the
value as estimated; 53 = estimated null.

Task `Duration` and assignment `Work` are XML `xsd:duration` values such as
`PT40H0M0S`. Reader: accepts `P[nD]T[nH][nM][nS]`, with days as 24 hours.
Writer: always `PT{h}H{m}M0S`.

Link lag (`LinkLag`) is an integer in **tenths of a minute**.

Text entry in the app accepts a number followed by a unit: `m`, `h`, `d`,
`w`, `mo` (also `min`, `hr`, `hrs`, `day`, `days`, `wk`, `wks`, `mon`,
`month`, `months`), an optional `e` prefix for elapsed and an optional
trailing `?`. A bare number is days.

## 3. Calendars

### 3.1 Model

A calendar has a UID, a name, an optional base calendar, and:

- **Work week**: for each weekday, either not set (inherit), non-working, or a
  list of working intervals (minutes from midnight, `end` may be 1440).
- **Exceptions**: a name, a first and last day, a recurrence (see 3.2), and the
  schedule on matching days (non-working, or working intervals).
- **Alternate work weeks**: a name, a first and last day, and a partial work
  week that applies within those days.

A base calendar with a weekday not set treats it as non-working. The default
calendar ("Standard") is Monday to Friday, 08:00 to 12:00 and 13:00 to 17:00.

### 3.2 Exception recurrence (from the schema's `Exception/Type`)

| Type | Meaning | Fields used |
|---|---|---|
| 1 | Daily | `Period` (every n days) |
| 2 | Yearly on a day | `Month` (0 = January), `MonthDay` |
| 3 | Yearly by position | `Month`, `MonthPosition`, `MonthItem` |
| 4 | Monthly on a day | `Period` (every n months), `MonthDay` |
| 5 | Monthly by position | `Period`, `MonthPosition`, `MonthItem` |
| 6 | Weekly | `Period` (every n weeks), `DaysOfWeek` bit mask |
| 7, 8, 9, missing | Every day in the range | none |

`DaysOfWeek` bits: 1 = Sunday, 2 = Monday, 4 = Tuesday, 8 = Wednesday,
16 = Thursday, 32 = Friday, 64 = Saturday. `MonthPosition`: 0 to 3 = first
to fourth, 4 = last. `MonthItem`: 0 = day, 1 = weekday, 2 = weekend day,
3 to 9 = Sunday to Saturday.

Recurrence counting starts on the exception's first day: "every n days/weeks/
months" counts from there. Only days inside `TimePeriod` match.

### 3.3 Which schedule applies on a day

For a calendar C on day D, the first of these that applies wins:

1. C's own exceptions (the last one listed that matches D).
2. C's base calendar's exceptions, recursively up the base chain.
3. C's own alternate work week covering D, if it sets that weekday.
4. C's own work week, if it sets that weekday.
5. The same steps 3 and 4 on the base calendar, recursively.
6. Non-working.

A base-calendar chain longer than 16 or containing a loop stops there.
**[verify the order of 2 and 3 against Project]**

### 3.4 Working-time arithmetic

All scheduling arithmetic goes through four operations on one calendar:

- `nextWorkingStart(t)`: t if t is inside a working interval and not at its
  end, otherwise the start of the next working interval.
- `previousWorkingEnd(t)`: t if t is inside a working interval and not at its
  start, otherwise the end of the previous working interval.
- `addWorking(t, n)`: the time at which n working minutes after t have been
  used. Stops **at the end** of an interval when the count runs out there
  (a 1-day task starting Monday 08:00 finishes Monday 17:00, not Tuesday
  08:00). Negative n goes backwards and stops **at the start** of an interval.
- `workingMinutes(a, b)`: working minutes between a and b, negative when
  b < a.

If no working time is found within 10 years of t, the calendar is treated as
24 × 7 for that calculation and a warning is recorded. Calendars are looked up
from 1900 to 2299, more than the 1984 to 2149 Project allows; outside those years
time runs 24 × 7. An absurd duration in a damaged file so can't take the memory of
millions of years of days.

## 4. Project XML mapping

### 4.1 General

- Root element `Project`, namespace written as
  `http://schemas.microsoft.com/project`, as in Microsoft's own example on the
  SaveVersion element page. The reader ignores namespaces and matches local
  names.
- Booleans: read `1`/`true` as true, written as `1`/`0`.
- The writer emits each element's children in the schema's sequence order
  (taken from the published xsd), because the schema is a strict
  `xsd:sequence`.
- **Pass-through**: every child element the model does not own is kept as
  raw XML on its owner (project, calendar, task, resource, assignment) and
  written back in its schema position. This keeps outline codes, WBS codes,
  links to other projects and so on through a round trip.
- **Dropped on save**: values Project calculates and that would be stale after
  an edit (listed in 4.7). Project recalculates them when it opens the file.

### 4.2 Project

| XML | Model |
|---|---|
| `Name`, `Title` | `name`, `title` |
| `ScheduleFromStart` | `scheduleFromStart` (6.1) |
| `StartDate`, `FinishDate` | `startDate` and `finishDate`: the start is entered and the finish calculated, or the other way round for a plan scheduled from its finish |
| `StatusDate` | `statusDate` |
| `CalendarUID` | `calendarUID` |
| `DefaultStartTime`, `DefaultFinishTime` | `defaultStartTime`, `defaultFinishTime` (minutes from midnight) |
| `MinutesPerDay`, `MinutesPerWeek`, `DaysPerMonth` | same names |
| `SplitsInProgressTasks` | `splitsInProgressTasks` (6.5); missing is true |
| `HonorConstraints` | the opposite of `honorConstraints`: 1 is false (6.4); missing is true |
| `CriticalSlackLimit` | `criticalSlackLimit` in days (default 0) |
| `CurrencySymbol` | `currencySymbol`, spaces and all (`kr ` is not `kr`); empty when missing |
| `ProjectExternallyEdited` | not read. Written as 0 (4.7) |
| `SaveVersion` | written as 14. Microsoft documents 12 for Project 2007 and says later versions add values **[verify 14]** |

### 4.3 Calendars

`Calendar`: `UID`, `Name`, `IsBaseCalendar`, `BaseCalendarUID`, then
`WeekDays/WeekDay` (`DayType` 1 to 7 = Sunday to Saturday, `DayWorking`,
`WorkingTimes/WorkingTime/FromTime,ToTime`), `Exceptions/Exception` and
`WorkWeeks/WorkWeek`.

- Reader: a `WeekDay` with `DayType` 0 is an exception covering its
  `TimePeriod`; it is used only when the calendar has no `Exceptions` element
  (older files carry both forms).
- A `ToTime` of `00:00:00` means midnight at the end of the day (1440).
- Writer: base calendars get all seven weekdays; derived calendars only the
  weekdays they set. Exceptions are written only as `Exceptions/Exception`
  (`EnteredByOccurrences` 0, `TimePeriod`, `Occurrences` = matching days,
  `Name`, `Type`, `Period`, `DaysOfWeek`, `MonthItem`, `MonthPosition`,
  `Month`, `MonthDay`, `DayWorking`, `WorkingTimes`). A plain date range is
  written as type 1, period 1 **[verify]**.

### 4.4 Tasks

The task with `UID` 0 (outline level 0) is the project summary: the reader
skips it and the writer generates it. Tasks with `IsNull` = 1 (blank rows) are
dropped.

| XML | Model |
|---|---|
| `UID` | `uid` |
| `ID` | written as the row number |
| `Name` | `name` |
| `Type` | 0 fixed units, 1 fixed duration, 2 fixed work |
| `OutlineLevel` | `outlineLevel` (1 = top) |
| `OutlineNumber` | written, calculated from the outline |
| `Priority` | `priority` (0 to 1000, default 500) |
| `Start`, `Finish` | scheduled dates (read as the initial dates, recalculated) |
| `Duration`, `DurationFormat` | `duration` |
| `EffortDriven` | `isEffortDriven` |
| `Estimated` | part of `duration` |
| `Milestone` | `isMilestone` |
| `Summary` | written, calculated |
| `Critical` | read as the initial value; written, calculated |
| `EarlyStart`, `EarlyFinish`, `LateStart`, `LateFinish` | written, calculated |
| `FreeSlack`, `TotalSlack` | read as the initial values; written, calculated, in tenths of a minute (Microsoft's TotalSlack page: 9600 = 2 days of 8 hours) |
| `PercentComplete` | `percentComplete` |
| `ActualStart`, `ActualFinish` | `actualStart`, `actualFinish` |
| `ActualDuration`, `RemainingDuration` | written, calculated |
| `Stop`, `Resume` | written for a task that has begun: how far it has got, and where the rest goes on. Not read |
| `ResumeValid` | written as 1 where the rest goes on later than anything in the plan asks for (4.7). Not read |
| `ConstraintType`, `ConstraintDate` | `constraint` (see 6.4) |
| `CalendarUID` | `calendarUID` (−1 or missing = none) |
| `Deadline` | `deadline` |
| `Notes` | `notes` (plain text) |
| `Hyperlink`, `HyperlinkAddress`, `HyperlinkSubAddress` | `hyperlink`: its text, the address and the place in it. A link without a text is written with its address as the text, without `https://`, as Project does |
| `Work` | written as the sum of the assignments' work |
| `Active` | `isActive` (missing = active). Not on Microsoft's published schema pages; Project 16 writes `Name`, `Active`, `Manual` in that order (runs 1 and 2). PlanEngine writes `Active` only for an inactive task, as `0` |
| `Manual` | `isManual`; for a manual task the reader keeps `ManualStart`, `ManualFinish` and `ManualDuration`, or `Start` and `Finish` without them, as what was entered. Written right after `Active`'s place, and only for manual tasks |
| `IgnoreResourceCalendar` | `ignoresResourceCalendars` (6.6) |
| `LevelingDelay`, `LevelingDelayFormat` | `levelingDelay`. In tenths of a minute whatever the format, as Project 16 writes it (Project run 1: 3 elapsed days is `43200` with format 8), not in the format's unit as Microsoft's example page shows. Negative in a plan levelled from its finish (7.1) |
| `FixedCost`, `FixedCostAccrual` | `fixedCost`, `fixedCostAccrual` (1 start, 2 end, 3 prorated: Project 16's `PjAccrueAt` values, not the order on Microsoft's element page; Project run 2, family E) |
| `Cost`, `ActualCost`, `RemainingCost` | written, calculated (5.6) |
| `PredecessorLink` | `predecessors` (see 4.5) |
| `Baseline` | `baselines` (see 4.6) |

`ConstraintType`: 0 ASAP, 1 ALAP, 2 MSO, 3 MFO, 4 SNET, 5 SNLT, 6 FNET,
7 FNLT.

### 4.5 Links

`PredecessorLink` is a child of the successor: `PredecessorUID`, `Type`
(0 FF, 1 FS, 2 SF, 3 SS), `CrossProject` (cross-project links are kept as
pass-through and not scheduled), `LinkLag` (tenths of a minute), `LagFormat`.
A link to a UID that is not in the plan, or to the task itself, is dropped
with a warning.

### 4.6 Baselines

Task `Baseline`: `Number` (0 to 10), `Start`, `Finish`, `Duration`,
`DurationFormat`, `Work`, `Cost`. Assignment and resource baselines are kept
as pass-through. *Set baseline n* copies each task's current start, finish,
duration and work into baseline n, replacing what was there.

### 4.7 Resources and assignments

Resource: `UID`, `ID`, `Name`, `Type` (0 material, 1 work), `IsCostResource`,
`Initials`, `Group`,
`EmailAddress`, `MaterialLabel`, `MaxUnits` (1.0 = 100%), `CalendarUID`,
`Notes`, `StandardRate`, `StandardRateFormat`, `OvertimeRate`, `CostPerUse`,
and a link as a task has it (4.4).
A cost resource is written as `Type` 0 with `IsCostResource` 1 and no
`MaxUnits`, rates or work, the way Project writes one (CONFORMANCE 3.13); its
assignments have no `Units`, and a `Work` that says how much money it is (below). `IsCostResource` 1 or `Type` 2 is read as
a cost resource, and a cost assignment's `Work` (an internal value in Project's
files) is ignored. Rates are read
and written per hour for work resources (the format element only says how
Project shows the rate) and per unit for material resources (confirmed by
Project run 1: a $600/day rate is held as 75 with format 3). Every other money
element (`Cost`, `FixedCost`, `CostPerUse`, `ActualCost`, `RemainingCost`,
baseline `Cost`, the earned value amounts) is held in **cents**: Project run 1
saved 16 hours at $85/h as `136000`. PlanEngine divides by 100 on read and
multiplies by 100 on write. Microsoft's general Type element page lists 2 for
cost, but the Resources schema allows only 0 and 1, and Project 16 opens a
`Type` 2 resource as a work resource marked as cost (run 2c, R-001, R-005,
R-012, R-015, R-019: its tasks lost their duration, and a cost assignment added
in Project was given work and refused an amount). PlanEngine wrote `Type` 2 from
v1.1 until run 2c. `Cost` and `Work` are
written, calculated. UID 0 (Project's unassigned placeholder) is skipped on
read.

Assignment: `UID`, `TaskUID`, `ResourceUID`, `Units` (1.0 = 100%), `Work`,
`Start`, `Finish`, `ActualStart`, `ActualFinish`, `PercentWorkComplete`,
`ActualWork`, `RemainingWork`, `Cost`, `ActualCost`, `RemainingCost`. For a
cost resource, `Cost` is the amount entered on the assignment. It can have a link, too (4.4). Assignments whose task or resource is missing
are dropped with a warning; assignments to resource UID −65535 (Project's
"unassigned") are skipped.

**What is done.** Opening XML, Project works out how far a task is from its
assignments, and it takes them as they are only if `ProjectExternallyEdited` is
0 ("Specifies whether the project XML data was externally edited"). Without the
element, or with 1, it sets most tasks that have begun back to 0 %, adds
overtime on top of the work and can count a task's cost twice (CONFORMANCE
3.33). So the writer sets it to 0 in every plan, and writes, as Project does:

- each assignment's own `PercentWorkComplete`, `ActualWork` and
  `RemainingWork`; once it has begun, its `ActualStart`, and `Stop` and `Resume`
  unless it is money; and its `ActualFinish` when it is done.
- an assignment to resource −65535 for every task that isn't a summary and has
  no assignment, milestones and inactive tasks too. Its work is the task's
  duration. Without it Project makes a short task that hasn't begun a day long.
- work by the day (`TimephasedData`) where the amounts don't say everything: with
  a contour, a stop or a wait, for a material that has begun, and for a task
  nobody is on that is partly done. Type 2 is what is done, overtime included, 3
  the overtime in that, and 1 what is left, without its overtime. The days add up
  to the amounts exactly, or Project ends at 99 %.
- `ResumeValid` 1 on a task whose rest goes on later than its links ask for.
  Without it Project lets the rest go on at once.

**Money in XML.** Opening XML, Project works an amount out from its work by the
day (CONFORMANCE 3.33):

- The amount is the work of its first 24 hours, an hour for every 10,000. What is
  spent is all the work that is done, and never more than the amount.
- It begins with the first piece of work and ends with the last. Next to nothing
  is enough for that, nothing is not.
- What is left before a piece that is done is lost.
- An amount of which nothing is spent is dropped, from Project's own files too.
- Where money is all a task has, the time of what is done says how far the task is.

So the writer puts all of it into the first day, what is spent in front, and a
cent into each of the other days, to a ten-thousandth of a second. On a task that
has begun a cent counts as spent where nothing is. An amount on a task that hasn't
begun gets no days: Project drops it all the same. Money by itself is spent up to
where the task has got to. Once the first day is done, Project therefore takes all
of it as spent: that, or a task that isn't as far as it is. An `.mpp` file has
none of these limits (docs/MPP.md 4.3).

Dropped on save (calculated by Project, stale after an edit; `Stop`, `Resume`,
`ResumeValid` and `TimephasedData` are written anew where a plan needs them):

- Task: `WBS` when it is the outline number, `WBSLevel`, `Stop`, `Resume`, `ResumeValid`, `OverAllocated`,
  `StartVariance`, `FinishVariance`, `WorkVariance`, `OvertimeCost`,
  `ActualOvertimeCost`, `RemainingOvertimeCost`, `ActualWork`,
  `RemainingWork`, `RegularWork`, `PercentWorkComplete`, `ACWP`, `BCWS`,
  `BCWP`, `CV`, `TimephasedData`, `PreLeveledStart`, `PreLeveledFinish`.
- Resource: `RegularWork`, `ActualWork`, `RemainingWork`, `ActualCost`,
  `RemainingCost`, `PeakUnits`, `OverAllocated`, `Start`, `Finish`,
  `PercentWorkComplete`, `WorkVariance`, `CostVariance`, `SV`, `CV`, `ACWP`,
  `BCWS`, `BCWP`, `TimephasedData`.
- Assignment: `CostVariance`, `WorkVariance`, `StartVariance`,
  `FinishVariance`, `RegularWork`, `PeakUnits`, `Overallocated`, `SV`, `CV`,
  `VAC`, `ACWP`, `BCWS`, `BCWP`, `Stop`, `Resume`, `TimephasedData`.

Numbers no plan can hold (over a million million, or a `MinutesPerDay` over 1440,
`MinutesPerWeek` over 10080 or `DaysPerMonth` over 31) are read as missing.

### 4.8 Import warnings

Reading never fails on a field it does not understand. It fails only on XML
that is not well formed or has no `Project` root. Everything it had to drop or
approximate is returned as a list of warnings the app shows once on open.

## 5. Model rules

### 5.1 Outline

Tasks are kept in outline order. A task's parent is the nearest earlier task
with a lower outline level. A task with at least one child is a summary. The
first task is level 1; a task's level is at most its predecessor row's level
plus one (the reader clamps and warns).

### 5.2 Summary values

- Start = earliest child start; finish = latest child finish.
- Duration = working minutes from start to finish on the project calendar.
- % complete = Σ(child duration × child %) / Σ(child duration), over leaf
  tasks.
- Summaries have no assignments of their own in v1 (kept as pass-through if a
  file has them).

### 5.3 Milestones

A task with zero duration is a milestone. A task flagged `Milestone` with a
duration is drawn as a milestone at its finish and scheduled with its
duration.

### 5.3a Links into summary tasks

A summary task can't be the successor of a finish-to-finish or start-to-finish
link. Project makes such a link finish-to-start and keeps its lag (all 29 in
the answer key, e.g. S-004's SF+2d into a summary saved as FS+2d); PlanEngine does
the same when it schedules, so the plan is saved that way too.

### 5.4 Lags

Lag is counted on the **successor's** calendar (its task calendar, else the
project calendar), or on the 24 × 7 clock for elapsed formats. Negative lag
(lead) goes backwards. A percentage lag (formats 19, 20, 51, 52) is that
share of the **predecessor's** duration, counted like any other lag (phase 2,
Project run 2: K-004 SS+25% after a 3-day task is 6 hours, K-015 FS+50% is 12
hours, K-003 FS−25% is a 6-hour lead, K-014 FF+100% is 3 days). After an
inactive predecessor no lag counts (6.12).

Encoding, from Project run 2: `LinkLag` holds the **percentage itself**, not
tenths of a minute: FS+50% is `LinkLag` 50 with `LagFormat` 19, FS−25% is −25,
FF+100% is 100 (K-001, K-003, K-004, K-009, K-016). Project schedules the lag
as that share of the predecessor's duration: in K-001 an FF+100% link from a
3-day task put the successor's finish 3 working days after the predecessor's.

### 5.5 Resources and assignments (work)

- Units: 1.0 = 100%. Work is in minutes.
- When a task's duration changes, each assignment's work becomes
  units × duration (fixed units and fixed duration tasks). When people's calendars
  differ, the duration is time in which any of them is at work, and each one's work is
  units × the time they have in it (H-007 Task 1: 23 hours, 23 hours of one person and 7 of
  one at 50% who is away after two days).
- A longer duration gives more work only to those still at work when the task finishes, from there on. Someone
  who was done before, with working time left in the task, keeps their work and dates (PP-19, PP-20, H-070
  Task 7: 20 hours stay, the other person's 20 become 32; a fixed-duration one, H-020 Task 45). A shorter
  one cuts each person's work to the time they have left in it (PP-19, H-007 Task 1, H-062 Task 24).
- What is done of a started task stays done when its duration is set: its % complete becomes the share of the new
  length (PP-20: 28 hours, 39% of 72; PP-21).
- For fixed work tasks, a new duration spreads the same work over it: units stay as they were, and the resource
  is loaded less than its units (H-015 Task 1, H-016 Task 6: 24 hours over 40 at 100%, a load of 60%) or more
  (PP-18: 16 hours in 8, a load of 200%; H-045 Task 24). Someone who is done before the new finish anyway keeps
  their dates (H-032 Task 17). How far such work is spread is known only from the assignment's start and finish, so they
  count when the plan is scheduled again. Where all have one calendar and nobody is on the task for its whole duration
  any more, the dates are from before an edit (a day off put inside the task) and don't count: the duration stays.
- An assignment's start and finish also count as input where its work alone doesn't say when it is on: work on a task
  of fixed duration, and somebody without work whose start is their finish (6.13). An app that keeps plans in a
  form of its own must keep them, or its dates can move when it opens a plan again.
- A **manually scheduled** task's duration is working time on its own calendar, whoever works on it.
  Changing it sets the finish, and each one's work becomes units × the time they have in between
  (H-019 Task 20, PM-26, PP-21). They are on it from its start to its finish as given, working time or not
  (58 of 60 assignments in the results; H-008 Task 12 starts on a Saturday); only a delay of their own changes that. Opened without a finish of its own, it lasts until
  its people have done their work (H-002 Task 9, H-006 Task 10, H-020 Task 36: 40 hours of work, 69 of duration).
- **Effort-driven tasks** (marked effort-driven, or fixed work, which Project
  always treats as effort-driven: run 2 turned every fixed-work task's
  `EffortDriven` to 1). Adding or removing a work resource keeps the task's
  total work. The work is shared among the work assignments in proportion to
  their units. A fixed-units or fixed-work task keeps the units and its
  duration becomes total work ÷ total units; a fixed-duration task keeps its
  duration and each assignment's units become its work ÷ duration. Confirmed
  by run 2: R-008 (fixed units, Pat 200% with 160 h, add Extra at 100%: Pat
  106 h 40, Extra 53 h 20, duration 53 h 20), R-009 (fixed work, two people
  with 8 h each, add a third: 5 h 20 each, duration 5 h 20). The first
  resource on a task, material and cost resources, elapsed durations and
  tasks that are not effort-driven: work = units × duration, duration unchanged.
- PlanEngine gives every assignment the task's dates. Project schedules each
  assignment on its resource's calendar, so with a part-time or on-leave
  person the task can run longer than total work ÷ total units (R-002, R-018);
  that is phase 5 work (assignment dates and timephased work).
- A task's work = Σ assignment work. Assignment start and finish = the task's.
- A material or cost runs from the first person's start to the last one's finish (H-005 Task 24,
  H-007 Task 41, H-009 Task 35, H-017 Task 12, H-020 Task 22); on a task without people, for the
  task's own working time (H-015 Task 41, H-017 Task 7).
- Assignment % work complete = the task's % complete.

### 5.6 Costs

- Work resource assignment: work in hours × standard rate + cost per use ×
  units (a person at 150% is charged 1.5 per-use costs; Project run 1, R-013
  and R-018).
- Material resource assignment: units × standard rate (per unit) + cost per use,
  charged once. Files hold its quantity as work, an hour for each unit (all 2,851 of Project's);
  scheduling fills it in where a plan has none, and `setUnits` keeps it in step.
- Cost resource assignment: the amount entered on the assignment. A duration
  edit does not change it, whatever the task type (CONFORMANCE 3.17).
- Task cost = its assignments' costs + its fixed cost. A summary adds its
  subtasks' costs to its own fixed cost. The project's cost is the sum of the
  top-level tasks.
- Actual cost: a per-use cost is charged in full once the task starts; the
  rest of an assignment's cost accrues in proportion to % complete (Project
  run 1, R-006: 40% of 4,760 plus 3.00 per-use is 1,907.00). Fixed cost
  accrues by `fixedCostAccrual`: all of it once the task starts (start), all
  of it once it finishes (end), or in proportion to % complete (prorated).
  Remaining cost = cost − actual cost.
- A resource's `AccrueAt` says when its assignments' cost becomes actual cost, by the
  same values as a fixed cost's: all of it once the task starts, all of it once it
  finishes, or as above (prorated, Project's default). Microsoft's *Accrue At* field
  page. **[verify]** (T-009)
- A resource assigned to a summary works for as long as the summary lasts; its work and
  cost are added to the subtasks', and so are its BCWS and BCWP
  (PP-11), but not its ACWP, which only it and the resource have (T-009: Manager's $360 is in Stage's
  actual cost of $2,800, not in its ACWP of $2,440).
- `Project.recalculateCosts()` does all of this from the dates a plan already has.
- A resource's cost and work are the sums over its assignments.
- Overtime and cost rate tables: 5.10.
- Setting a baseline copies each task's cost too, and each assignment's dates,
  work and cost (assignment `Baseline` elements).
- A task's work is the work of its work-resource assignments; a material
  resource's quantity is not work (Project run 1, R-003).

### 5.7 Peak units and over-allocation

- **Peak units** are the most units at work at one moment while a task that is still
  to finish is at work. Assignments that only share a day do not add up (X-016,
  X-019 Ann), nor do two whose calendars never work at the same time (X-023 Ann), nor
  a finished task on its own (R-002, R-004, R-016: 0).
- A resource is **over-allocated** when its work on one day, with an unfinished task
  among it, is more than its calendar and the units available that day hold (X-009,
  X-021, X-028: 1.5 units for half a day, 8 hours in all, is not).
- A contoured assignment counts its units times the contour's share at that moment, and
  nothing while its task is split (C-002 peaks at 1.15, C-009 at 1.2).
- An assignment that ignores its resource's calendar still loads the resource (R-004).
- A material resource's peak is always 1 (all 45 in the answer key), and so is a cost
  resource's (run 2f: all 5; one with no assignment **[verify]**).
- Every reschedule works both out again. `Project.calculateResourceLoads()` does only that,
  for a plan whose dates stay as a file has them.

### 5.8 (reserved)

### 5.9 Earned value (v1.2, phase 1)

Sources: Microsoft's field pages for BCWS, BCWP, ACWP, SV, CV, EAC, VAC, CPI,
SPI, TCPI, Physical % Complete, Earned Value Method and Status Date, and the
Project XML elements `BaselineForEarnedValue`, `DefaultTaskEVMethod`,
`EarnedValueMethod`, `PhysicalPercentComplete`, `BCWS`, `BCWP`, `ACWP`, `SV`,
`CV`, `VAC` (money in cents, 4.7). **[verify]** against the E cases.

- The measuring date is the status date, or Project's current date when there
  is none. The baseline is `earnedValueBaseline` (0 to 10, default 0).
- BAC = the baseline's cost.
- BCWS (planned value) = the baseline cost that had accrued by the measuring
  date: per-use costs and start-accrued fixed cost at the baseline start; the
  rest spread evenly over the baseline's working time on the task calendar;
  end-accrued fixed cost at the baseline finish.
- BCWP (earned value) with % complete = the baseline cost accrued at the
  earned share of the way through the baseline: per-use costs and
  start-accrued fixed cost once anything is earned (E-002: all of a
  start-accrued fixed cost at 30%), the spread part in proportion, end-accrued
  fixed cost at 100%. The earned share counts only progress made by the
  measuring date: nothing before the actual start (E-005); then the working
  time done by then over the task's span, up to its % complete (E-011: 100% of
  a 7-day task measured after 3 days earns 3/7).
- BCWP with physical % complete = physical % complete × BAC, flat: whatever
  the measuring date, whether or not the task has started, and with no
  per-use cost up front (Project run 2f: E-004 and E-014 during the task, E-009
  measured before its start with a per-use cost, 60% × $4,020 = $2,412; E-017
  not started). Run 2's results had BCWP 0 because Project's import dropped
  the value; macro 2f types it again.
- ACWP = the actual cost that had accrued by the measuring date, spread the
  same way from the actual start to where progress has reached (the actual
  finish, or the actual start plus % complete of the task's working span). A
  cost resource's actual cost is not in it: Project saved ACWP 0 for the
  assignment, and only the fixed cost in the task's, in run 2f's R-001, R-012
  and R-015. Its BCWS and BCWP count for the task like any other assignment's,
  but the assignment and the resource themselves show 0 (CONFORMANCE.md 3.31).
- SV = BCWP − BCWS; CV = BCWP − ACWP; SPI = BCWP ÷ BCWS; CPI = BCWP ÷ ACWP
  (0 when the divisor is 0); SV% and CV% likewise; EAC = ACWP + (BAC − BCWP)
  ÷ CPI; VAC = BAC − EAC; TCPI = (BAC − BCWP) ÷ (BAC − ACWP). While CPI is 0, an
  assignment's EAC is its BAC (its VAC in Project's XML is 0), and a task's or a
  resource's is what it costs now, as Project's formulas show it (`eac(costing:)`:
  $6,610 for a task budgeted at $6,600).
- Assignments use their own baselines the same way (per-use cost at the
  start); a resource adds up its assignments; a summary adds up its subtasks
  (its BAC is its own baseline cost); the plan adds up its top-level tasks.
- Entered actual cost and actual work are not modelled yet (phase 1b).

## 6. Scheduling (critical path method)

### 6.1 Direction

From the project start date (forward), or, when `scheduleFromStart` is false,
from the project finish date (6.11).

### 6.2 Graph

Each leaf task is one node. Each summary task is two nodes: a **gate** (what
its own links and constraints impose on its children) and a **roll-up** (its
children's earliest start and latest finish). Edges:

- parent gate → child (leaf node, or the child summary's gate)
- child (leaf node, or child summary's roll-up) → parent roll-up
- link P → S: from P's leaf node or roll-up, to S's leaf node or gate

Nodes are ordered topologically. If links form a cycle, the links inside the
cycle are ignored for scheduling and a warning names them; they stay in the
plan.

### 6.3 Forward pass (early dates)

For a leaf task with duration d on its calendar:

1. Each predecessor link with lag L gives a floor: FS: start ≥ pred.finish + L; SS:
   start ≥ pred.start + L; FF: finish ≥ pred.finish + L; SF: finish ≥ pred.start + L.
   The lag is counted on the successor's calendar, or the project's when the successor's
   duration is elapsed (X-017 Task 15). The limit of an FF link with a lead is the end
   of the previous working time (S-001).
2. The parent's gate passes its floors down.
3. The project start holds only a task without links, its own or its summaries', and one
   an FF link would start before it. From the start such a link then counts for nothing: a task with no other link is
   like one without any (H-093 Task 4, H-103 Task 7, H-284 Task 20). Other links may start a task before the project
   does (X-010 Task 19 and S-021 Task C against X-012 Task 17), and so may its own SNET or
   FNET date when it has no links (real plans; G-005), or its MFO date (H-243 Task 3).
4. Constraint (6.4).
5. ES = the later of the start floor, moved to working time, and the latest start that
   reaches the finish floor. When the finish floor decides, EF is exactly that floor,
   working time or not (S-026); otherwise EF = `addWorking(ES, d)`; for d = 0, EF = ES.
   From the start, a task with a person and a material on it, finished by an FF or SF link outside working time,
   shows the end of its last working time as its Finish; EF keeps the link's (DF-05: By link, Material first, Link later;
   H-008 Task 29, H-084 Task 6, H-085 Task 28, X-005 Task 22). With only one of the two on it, or finished by its own
   date (DF-05, H-063 Task 6), Finish = EF.
6. Progress (6.5) overrides the result.

A summary gate takes the same link rules and SNET, MSO, FNET and MFO dates, applied as
floors that pass down to every child. A roll-up's dates are its children's earliest ES
and latest EF; a manually scheduled summary among them counts with its own dates as well
(real plans; G-004).

### 6.4 Constraints

`honorConstraints` is Project's *Tasks will always honor their constraint dates*. The
file says the opposite: `HonorConstraints` 1 means links win over dates, 0 that dates win
(S-008, S-014, X-002 Task 30).

SNET and FNET are floors either way. **Dates win** (on, the default):

| Constraint | Forward pass | Backward pass |
|---|---|---|
| MSO, MFO | on the date as typed, links ignored | late dates are its own (S-002, S-010, S-018) |
| SNLT, FNLT | no later than the date as typed, also outside working time (all 11 SNLT tasks held by a date on a day off, such as H-007 Task 15, H-032 Tasks 31 and 40 and H-098 Task 27), links ignored beyond it; a SNLT task's finish links never place it: with nothing else it starts with the plan (PP-14, H-015 Task 11, H-017 Task 23) | LS or LF ≤ date |

An SNLT task does not wait for a finish its FF or SF links ask for: it starts where its other
links let it, or with the plan (H-017 Task 23, H-015 Tasks 11 and 13). Its slack counts from the
finish they ask for (H-015 Task 11: −122 hours; PS-06 and PS-07, with one critical path or
several).

A task its date holds before the start its links ask for has no more slack than that time, a
negative one (X-002 Task 30: −33 hours), on the task's own calendar (X-023 Task 23). It is late
for its successors as well when its late dates are before its own: the total slack is then the
lower of the two, not their sum (H-004 Tasks 11, 23 and 33, H-007 Tasks 5, 13, 17 and 20, H-014
Task 15, H-018 Task 7, H-020 Task 26).

**Links win** (off):

| Constraint | Forward pass | Backward pass |
|---|---|---|
| MSO | with a start floor (FS or SS link, or no links): that floor, or the date if later, kept as typed (X-010 Task 35); placed only by FF or SF links it ignores the date (S-040, X-005 Task 5) | LS = date whatever its successors need (X-003 Task 13, X-024 Task 2) |
| MFO | a finish floor, unless an FS or SS link, its own or on a summary above, places it, even to finish before the date (S-014 Task B, H-005 Task 5; with FF or SF links as well H-008 Tasks 11 and 38; run 3 probe PS-08: FF or SF alone leave it on its date. The date only says when the task starts, counted back from it; the task finishes when its work does, which is earlier when the date falls at a weekend (H-002 Task 2, H-028 Task 1, H-045 Task 47, H-074 Task 1) or on days off of the people on it (H-064 Task 10, H-081 Task 9). A milestone stays on the date (H-051 Task 26); so do FNET, and MFO with dates winning) | LF = date likewise |
| SNLT, FNLT | none | LS or LF ≤ date |

ALAP: after the first forward and backward pass, each ALAP leaf task is pinned at its
late start and both passes run again, so its successors follow it. It goes on showing the
early dates of the first round (X-012 Task 35) and gives way to its successors where they
are scheduled, never to slack they have already lost (X-007 Task 2, X-010 Task 5).
A summary that has started holds it by its late start all the same, also when that is
before the summary's start (SS: H-019 Task 2, H-032 Tasks 2 and 9; FS: H-094 Task 2, H-046 Task 13).
A started task holds it to where that did start, over an FS or SS link (H-117 Task 2, H-262 Task 6), or to its late start
when it is manual (H-091, H-551 Task 3). After a lead it may go up to its follower's own late finish, however late that already
is (H-314 Task 5, H-359 Task 6).

In that second round:

- Pinned tasks keep their late dates, also when one follows another that now ends later (H-262 Task 6, H-283 Task 14).
- One that can start no later but finish later counts with that later finish (H-548 Task 26).
- One that was already late stays where it is, but what follows a pinned task, however far down, goes by its *late* dates
  (H-163 Task 7, H-275 Task 23, H-332 Task 19, H-359 Tasks 11 and 12, H-419 Task 34, H-467 Task 11). The slack of a task held
  to its date still counts from where the links had it in the first round (H-419 Tasks 36, 39 and 44).
- With several critical paths, a chain ends late where it ended in the first round (H-262 Tasks 9 and 33).
- One under way whose duration is elapsed lasts until its late finish, what is done staying done (H-236 Task 16, H-274 Task 29).
  So does one of fixed duration when it gets under way, keeping its percentage (H-536 Task 23), and what is left of any other goes
  to its late finish then, with a stop before it (H-318 Task 9).

The plan's finish stays the one of the first round, also when a follower now ends later
(DF-15 End, −7 hours of slack; H-043 Task 21, −9 hours).

A deadline limits the late finish: LF ≤ deadline. It never moves the task.

An MFO task under a summary with an earliest date gives way to that date where links win (H-515 Task 2).

### 6.5 Progress

- Actual finish set (or 100%): ES = actual start (or ES as calculated),
  EF = actual finish (or ES + d). Links and constraints do not move it.
- Actual start set and less than 100%: ES = actual start, EF = ES + d.
- **How much is done** is a time, the actual duration. % complete is a whole number, so once a task's
  duration has changed (a fixed-duration task that waited, a file Project wrote) the time is kept
  beside it: 16 of 56 hours are done, not 29% of 56 (G-007 Permit's late dates, PP-01).
- Where several people work on a task at different times (6.16), what is done is counted in time in which
  any of them works, and each has done what they had time for until then: 25% of 56 hours, with Ann on
  leave, is 14 hours for Ben and none for Ann (PP-09). What is left of everyone's work waits as one and
  goes on from one date; the duration is then what is done and the time anyone works after that
  (PP-10: 54 hours, 26%, since Ann is back by then; PP-22; H-013 Task 6).
- **Split in-progress tasks** (`splitsInProgressTasks`, on by default): once some of a started
  task is done (more than 0%), what is left of it waits for its finish-to-start and
  start-to-start links, those of the summaries above it too (T-008). When they let it go on later than its progress has reached, the task gets
  a split there, as long as the wait; the split follows the predecessor when that moves again, and
  goes when nothing is left to wait for (T-002: the predecessor longer, then shorter). A stop at that
  point which is not the wait the links asked for by the predecessors' dates before the edit is
  someone's own: it stays, and only grows. A plan that comes without those dates can't tell the two
  apart, so its stop stays once the links ask for none.
  What is left also waits until the task finishes no earlier than its own FF and SF links and its
  FNET date ask (real plans; G-006, G-008). When no working time lies between its finish and that
  time, it finishes at exactly that time (from the plan's finish it doesn't, 6.11). Where dates win, a task that would wait past
  its Finish No Later Than or Must Finish On date does not wait at all (PP-07, X-023 Task 13, H-006
  Task 37); its late dates then count what the link asked (H-139 Task 16, H-182 Task 5, H-252 Task 9, H-284 Task 13). Finish No Later
  Than doesn't hold one with a fixed or an elapsed duration, though (H-122 Task 13, H-697 Task 23), nor one that only SF links ask to finish later
  (H-687 Task 40). A started Must Finish On task whose date is outside working time finishes at that time, unless its links ask for later (H-744 Task 5;
  not H-182 Task 5, H-586 Task 12). A start date it has already met neither holds it nor limits its late dates (PP-07, H-013 Task 6). An actual
  start with 0% done doesn't split it.
- A stop is as long as it takes to reach the finish asked for, also over days off of someone on the task (H-553 Task 20).
- When a task **gets under way**, all of the wait its links ask for counts at once, not only what a later move adds
  (H-108 Task 17, H-176 Task 2). An app that sets a percentage itself says so with `Scheduler.schedule(_:justStarted:)`.
- A **fixed-duration** task under way is not split, nor one of any type with an elapsed duration (H-176 Task 2, H-269 Task 6, H-278
  Task 12): its duration takes in the wait, and its % complete
  falls to the share that is done of the longer duration (G-009: 40 hours, 40% became 48, 33%; G-007:
  32 hours, 50% became 56, 29%; H-015 Task 24, an elapsed one). Its people have as much work as before (6.13). What is left of
  that waits too, until the task's FS and SS links let it go on (G-009, H-108 Task 17, H-244 Task 40), also in a plan scheduled
  from its finish (H-112 Task 22, H-791 Task 5, H-1093 Task 39). When only its finish has to wait, for an FF or SF link, they go
  straight on (G-007, H-214 Task 4, H-015 Task 24), and so do those on a Finish No Later Than task (H-697 Task 23, H-761 Task 32).
  Only what a predecessor's move adds counts: in a plan opened as Project saved it the duration has it already
  (real plans). When the predecessor then gets shorter, the duration stays (PP-01).
- A **milestone** under way whose FS or SS predecessor moves on gets the move as its duration, all of it still to do at 0%, after a stop
  as long (H-509 Task 6). Levelling doesn't do this. From then on it is a task that has begun, done nothing and waits at its start. The
  wait follows its links both ways (H-264 Task 6). Files say it with a Stop at the start and a later Resume, and have no work before that.
- A predecessor's late finish is then where what is left starts. Microsoft
  describes the option as rescheduling "remaining duration and work when a task slips, or when
  it reports progress ahead of schedule"; the T cases ask Project for the details [verify].
- Setting % complete above 0 in the app sets actual start to the current
  start; setting 100% also sets actual finish to the current finish;
  setting 0% clears both.
- A percentage that takes a fixed-duration task past the last of its people's work makes it 100%, finished
  at its finish (DF-16: people done after 9 of 16 hours, 60% and 75%, not 50%; H-095 Task 14). A material's
  quantity doesn't count, and a task without people keeps the percentage (DF-16 Tiles 75, Nobody 75). One that ends before the
  first of its people starts, or on a task whose people have no time for it, stays 0% (H-196 Task 15, H-216 Task 4; H-059 Task 19,
  H-294 Task 11).

### 6.6 Calendars used

- A task without work-resource assignments is scheduled on its task calendar
  if it has one, otherwise the project calendar. So is a task with
  `ignoresResourceCalendars` set, but only when it has a task calendar: without
  one the setting does nothing, as in Project (run 2b, R-004 set it on a task
  without a calendar and Project still used a part-time person's calendar).
- Otherwise each work assignment with units above 0 is scheduled on its
  resource's calendar (the project calendar if the resource has none),
  intersected with the task calendar when the task has one. The task starts
  when its first assignment starts and finishes when its last assignment
  finishes; every assignment runs for the task's duration on its own calendar.
  So a resource on leave pushes the task's finish out.
- Assignments whose work would take other lengths (6.16) still all run for the task's
  duration when each was saved at work for all of it: the duration was set by hand and the
  work spread over it (real plans).
- For a finish limit (FF, SF links, FNET, MFO, the backward pass) the latest
  start that lets every assignment finish by the limit is used.
- Elapsed durations ignore all calendars.
- Slack is measured on the task calendar, else the project calendar.

### 6.7 Backward pass (late dates)

Project finish = the latest EF of all active tasks. Each node starts with
LF = project finish. In reverse topological order:

- Each successor link with lag L lowers the predecessor's late dates:
  FS: LF ≤ succ.LS − L; SS: LS ≤ succ.LS − L;
  FF: LF ≤ succ.LF − L; SF: LS ≤ succ.LF − L. Taking a lead off counts
  forwards and the limit is the next working start (S-011).
- An SS or SF link with a lead limits the late start only when that limit is no later than the
  task's own start (PS-10: exactly on it, slack 0), so that the link holds the task (H-002 Task 19, H-006 Task 3, H-009
  Task 1, H-016 Task 6, H-019 Task 2, H-020 Task 1). The limit is then the next working start
  for SS (H-002, H-009, PS-09: 13:00) and the time itself for SF (H-006, PS-09: 12:00). Otherwise the link
  limits only the late finish, to the successor's (X-009 Task 5, S-021 Task A, H-018 Task 26,
  X-012 Task 24, X-007 Task 18) or the task's own early finish if that is later (H-041 Task 2, H-078 Task 13, H-037 Task 27,
  H-123 Task 17, H-170 Task 6, H-209 Task 8, H-543 Task 17). A started task is not limited by SS
  or SF links, nor is a manual one (H-120, H-196, H-227, H-262) but for a lead into a summary (H-117 Task 27, H-265 Task 7).
  A summary does not pass such a limit to its subtasks (X-021 Task 4, X-026 Task 7), only the late finish after a lead
  (H-037 Tasks 27, 28 and 30).
- From the start, SS and SF successors limit a Finish No Earlier Than task only when it has a link of its own (FS, FF or SS,
  with or without a lag) and isn't directly inside an automatic summary. Its date doesn't matter, nor do links or dates winning:
  - Without a link of its own they ask nothing (real plans; G-010; DF-30 to DF-32, DF-50 to DF-53 no link), nor with only its summary's
    link (DF-35 and DF-36, both phases; H-041 Task 12), nor inside an automatic summary, with the successor in the same one, in another
    or in none (DF-41 to DF-51: every task in a phase). Inside a manual summary it is limited as outside one (DF-50, DF-51).
    A task without a date or with a Start No Earlier Than one is limited everywhere (DF-44, DF-47).
  - It goes by its FS and FF successors alone when it, or a summary above it, has any, in whatever order the links
    are (DF-35 and DF-36, four tasks each; H-033 Task 17, H-063 Task 13).
  - Otherwise it has the earliest limit of its SS and SF successors as its late start, whatever its deadline, and also
    after the plan's finish (DF-30 to DF-32 all, DF-35 and DF-36 Own deadline, Milestone follows; H-031 Task 34, H-084 Task 24),
    also when that is exactly its early start, with or without a duration, and whichever FS and SS links hold it (DF-38 to
    DF-40: 73 tasks).
  - They never make it late: a limit before its early start counts for nothing (H-018 Task 15, H-037 Task 30,
    H-039 Task 17, H-098 Task 17), unless no working time lies between: that counts as on it (H-043 Task 13).
  - A lead whose limit is after its early start limits its late finish as above, wherever the task is (DF-48, DF-49; H-044 Task 26).
  With several critical paths, one that nothing limits then finishes late when it finishes early, as the last task of
  a chain does (H-040 Tasks 11 and 14, H-041 Tasks 12 and 22), whatever a later deadline. A deadline before its early start is
  its late start, also where a successor would limit it (DF-52, DF-53).
- A finished successor limits nothing (X-005 Task 9, X-021 Task 17). A started one limits an
  FS link by the point its progress has reached (X-006 Task 3, X-028 Task 17), a started
  milestone by its late finish (run 1: X-002, X-014), and an SS link in the same way (H-127 Task 6, H-129 Task 14, H-252 Task 8;
  milestones H-184 Task 16, H-187 Task 14), but for a manual task or an FNET one that such links ask nothing of (above; H-031
  Task 34, with progress given to Task 35: without that limit a task before it that is as late as possible moves on each time the
  plan is scheduled). One of fixed duration, which was not
  split, never makes its predecessor late (real plans; G-009). A summary whose subtasks are all finished limits nothing either
  (H-171 Task 5).
- A successor's levelling delay comes off its late start, and off its late finish where the link
  sets that (L-002, V-010; PL-109 and PL-110 for all four types), also over a
  start-to-start link (PL-14, PL-15, PL-19 Dee).
- A parent roll-up passes its late ceilings down to every child. A summary's
  Finish No Later Than or Must Finish On date *replaces* the project finish for
  its subtasks where links win, even when it is later (K-012, K-014: a subtask without
  successors finishes late on the summary's date, after the plan's finish).
- A manually scheduled summary limits none of its subtasks: their late dates come from their
  own links and the plan's finish, even when they run past the dates it was given (G-001 to
  G-004; 12 probes, PM-01 to PM-12, with the summary made manual in every way there is).
- **Multiple critical paths** (`MultipleCriticalPaths` 1): a task that ends a
  chain (no successors, nor any on a summary above it) has LF = its EF (K-004,
  K-020), so every chain's last task is critical. One with a limit of its own answers to that
  instead: a Start or Finish No Later Than date, earlier or later than its own dates (PS-04, PS-05,
  PS-07), and an As Late As Possible one goes to the finish of the summary directly above it (H-028 Task 15,
  H-040 Task 31, H-041 Task 17, H-046 Task 31, H-070 Task 30), or without one to the project finish, or to its deadline (PS-03, H-007
  Task 33, H-015 Task 29). With a deadline LF is the later of EF and the deadline (PS-02), and LS no
  later than the deadline itself, 17:00 included (PS-01: before the task −8 hours of slack, inside
  it 0; H-015 Tasks 34 and 36, H-004 Task 36). A task with successors of its own answers to
  them alone, not to what follows the summaries above it (H-017 Tasks 10 and 11, H-004 Tasks 13,
  14 and 17, H-007 Tasks 5 to 7 and 13, H-015 Tasks 16 and 17); one without does answer to that
  (H-007 Tasks 10, 14, 27 and 28, H-004 Task 32, H-015 Task 19). Plans scheduled from their finish ignore the setting.
  - What answers for a task without successors is the innermost summary above it that has any (H-033 Tasks 18 and 19, H-109 Task 13,
    H-139 Task 22, H-263 Task 29). When only SS and SF links follow that summary, its subtasks have until its early finish (H-033
    Task 26, H-047 Task 17, H-107 Task 19, H-268 Task 18). Successors that are finished don't count (H-109 Task 24, H-201).
  - A task that only SS and SF links follow ends its chain as well, whatever follows its summaries (H-070 Tasks 16 and 18, H-139
    Task 24, H-277 Task 38, H-288 Task 9): its deadline or else its early finish is its late finish (H-041 Task 23, H-050 Task 15,
    H-293 Task 17), or for an SNLT task the limit of its late start (H-015 Task 9, H-071 Task 24, H-105 Task 18, H-270 Task 9). A lead
    that limits its finish takes that away (H-130 Task 14, H-212 Task 24, H-263 Task 15, H-295 Task 16).
  - A deadline before the start of the last FNET task of a chain doesn't hold it (H-150 and H-295 Task 37). An FNLT date is the late
    finish whatever the deadline (H-040 Task 33).
- An SNLT date is the late start of a last task only at the top level (PS-12 to PS-15), not under a summary (H-062 Task 19, H-075 Task
  16, H-187 Task 26, H-268 Tasks 30 and 34). With one critical path a top-level task that only SS and SF links follow has it too, or
  what they ask if that is earlier (PS-26, H-119 Task 23).
- A summary gate's late dates are its children's earliest LS and latest LF,
  used for links into the summary. A started child counts with the late finish it is
  shown with, no earlier than its actual start plus its duration (H-011 Task 10, H-014 Task 6,
  H-004 Task 30: slack 0 above a subtask 1,176 hours late). A manual subtask counts by its own dates (real plans; G-004), and a
  manual summary by the dates it was given as well as its late ones (G-004 Programme).
- Constraints and deadlines (6.4).
- LS = the earlier of (LF − d) and the start ceiling, with
  LF recomputed as LS + d.
- A fixed-duration task also starts early enough for every person on it to have, on their own
  calendar, the working time before LF that they have in the task now (H-002 Task 20, H-005 Tasks 3
  and 24, H-007 Tasks 7 and 27; the earlier of the two in all 16 such tasks). Someone whose own work ends
  before the task needs only the time for that (H-020 Task 45, H-050, H-098).
  Where a limit gives its late *start*, its late finish leaves them that time as well (H-109 Task 27, H-241 Task 33).
- Where people with their own calendars or lengths work on a task (6.16) and it has a material too, the material is
  there from the first person's start to the last one's finish (6.13), and the task must also start that long before
  LF, in time in which any of them works (H-047 Task 1, H-056 Tasks 5 and 8, H-094 Task 35: 7 or 8 days instead
  of the longest person's 5). Without a material, only the people count (H-014 Task 3, H-019 Task 12). Nor does it count for an
  ALAP task (H-399 Task 25).
- A late finish at the start of working time is the end of the previous
  working time on any of the task's calendars (K-006: 4 March 17:00, not 5 March
  08:00; R-004). Milestones and elapsed tasks keep the time itself (X-014, S-011), as do a
  manually scheduled task (M-001) and one whose finish a link or date decided and that can
  still start when it does (X-004 Task 20, X-022 Task 2, X-023 Task 18). One that would have
  to start earlier does not (X-005 Task 15, H-002 Task 3, H-003 Task 25, H-005 Task 3, H-008
  Task 5, H-018 Task 7).
  An elapsed task isn't late by a night or a weekend (H-135 Task 16).
- Finished tasks (actual finish set) have LS = ES and LF = EF.
- Started tasks: LS = the actual start, but for a manual one, whose late start is its late finish less its
  length, no earlier than its own start (all 12 in the results, e.g. PP-08, H-046 Task 26). A manual one that isn't to start later
  finishes late when it was put (H-392 Task 8, H-552 Task 9, H-575 Task 6, H-596 Task 5, H-603 Task 39). [open] Project shows some of
  these with negative slack (H-220 Task 7: −84 hours). Their LF is shown no earlier than
  LS + d (K-010), and that shown finish is what an FF or SF link passes back to the tasks before them, also when
  they are late themselves (FF: H-029 Task 20, H-053 Task 1, H-061 Task 1, H-065 Task 3, H-074 Task 3, H-095 Task 6;
  SF: H-029 Task 12). Their total slack is the finish slack alone (K-019, and
  all 112 started tasks in the answer key have LS = actual start). For a task with a date, from the start, it counts to:
  - MFO: its date (H-117 Task 23, H-197 Task 7, H-250 Task 17), with several critical paths its early finish if that is sooner
    (H-201 Task 7). What comes before it has until then too (H-276 Task 1).
  - FNET: no earlier than its date (H-051 Task 5, H-061 Task 10, H-183 Task 14, H-184 Task 3).
  - ALAP: 0, unless a deadline is before its finish (H-129 Task 25, H-154 Task 10, H-188 Task 9; H-051 Task 16).

### 6.8 Slack and the critical path (both directions)

- Total slack = the smaller of `workingMinutes(ES, LS)` and
  `workingMinutes(EF, LF)` on the task's calendar, or in elapsed time for an elapsed
  duration (X-001 Task 19). It can be negative. A task late by no working time is not
  late: its late dates are shown as its dates, slack 0 (S-011 Task A, X-004).
- Free slack = the smallest, over the task's successor links, of how far the
  task can move before the link pushes the successor, never more than total slack. The
  lag comes off the successor's date (elapsed time for an elapsed successor: X-019 Task
  23) and the room is counted on the task's own calendar; a successor's levelling delay is
  not the link's (L-007). Finished successors do not count. With no successors it is the
  total slack.
- A leaf task is critical when total slack ≤ `criticalSlackLimit` days
  (K-003: 10 hours of slack with a 2-day limit is critical).
- A summary's slack is measured the same way on its own rolled-up dates (at the finish
  alone once a subtask has started, X-005 Task 8), its free slack from its own links, and
  it is critical by its own slack unless complete (K-014: 16 hours, not its critical
  subtask's 0).
- Finished and inactive tasks are never critical. An inactive task's free slack is
  counted like any other's (K-008: none before its successor; `Conformance/formulas`
  plan 2, Dropped: with nothing after it, its total slack).
- A summary's % complete is its leaf tasks' at every level, weighted by duration (X-016
  Task 6), and no more than 99% until all of them are finished (run 1: X-026 Task 15).

### 6.9 Manually scheduled tasks

In a plan scheduled from its start, a manual task is never late: its late dates are no
earlier than its own (real plans), and its slack is the slack at its finish, since its start
need not be in working time.

A manually scheduled **summary** shows the dates it was given as its start, finish and early
dates, and the length of its subtasks' span as its duration (G-001 to G-004). Project XML has
those dates in `Start`, `Finish`, `EarlyStart` and `EarlyFinish`; `ManualDuration` is the working
time between them. An `.mpp` file has the subtasks' span as start and finish instead, with the
given dates as the early and manual ones (Project's own G-001 to G-004). Its late start is no
earlier than the start it was given, its late finish no earlier than the finish it was given,
and its slack is counted from those given dates. It is never critical when its subtasks go
beyond them (real plans; G-001 to G-004).
It stays there whatever its own links ask, and so do its subtasks: they start no earlier than the
start it was given, and don't wait for what it follows (PM-41, PM-42). What follows it follows the
dates it was given, also when its subtasks run beyond them (PM-30, PM-41); its predecessors' late
dates come from its subtasks' (PM-42). A summary switched to manual keeps the dates it has (PM-04,
PM-06), and a duration set on it moves the finish it was given (PM-02, PM-05, PM-10 to PM-12).
Project itself shows the time between the dates it was given as its duration; only its files and *Scheduled Duration* have the subtasks'.

A manual task with dates that gets its first subtask stays manual and keeps them; when the subtask moves out again it still has them and
the length between them. One with only a name becomes automatic and goes by its subtasks from then on (nine questions put to
Project 16.0.20625 on 25 December 2026). PlanEngine gives every manual task dates when it schedules, so an app that lets a task have
none makes that switch itself.

A manual task keeps the start it was given (`manualStart`) whatever its links
and constraints say; its finish is the one it was given with it (`manualFinish`), or that start plus its duration on its calendars (6.6)
when it was given none or its duration has been edited since. The day it starts on counts as a working day even when
it is a day off, with the hours of its calendar's next working day (DF-08: 44 hours from Friday 6 March 08:00 on a Monday to
Thursday calendar end on Monday 16 March 12:30, 4 hours the same Friday; H-019 Task 20, and all 12 such tasks as
Project saved them, H-008 Task 12 to H-094 Task 23). [open] Project then shows a longer duration for some of them
(DF-08: 51 hours for 44; H-041 Task 1: 87 for 80), not for others (H-032 Task 5, H-063 Task 32). Where its people's work decides
its finish, as when it was given none, that day counts for them in the same way, and in the duration it then gets (H-667 Task 10
and H-1500 Task 16, once levelling is cleared). It counts in what is done and in the task's stops too (H-143 Task 33, H-762 Task 15). Its successors are scheduled from it as usual, and its late
dates and slack are otherwise calculated as for any task.
Actual dates override as in 6.5. A task switched to manual keeps its current
start; switched back to automatic it is scheduled normally again.

### 6.10 Levelling delay

A task's `levelingDelay` is added to its early start before it is placed: on
the 24 × 7 clock for an elapsed delay, otherwise on the task's calendar. Early Start and
Early Finish go on showing the start without it (L-001).

What the delay counts from is where the task starts by what sets its *start*: its links to it, a No
Earlier Than date or its own Finish No Earlier Than date (H-192 Tasks 31 and 41, H-224 Task 29, H-238 Task 6).
A finish that its links ask for doesn't move that point. It only holds the task where the delay
would have it finish too early: it then goes where they ask, and Early Start shows its delay before
that, working time or not (H-163 Task 22, PL-33 Task 21, PL-109). A Must Start On date that links win
over counts in the same way (H-248 Task 9, H-269 Task 3), and a Must Finish On date only while the delay is shorter
than the wait for it (H-119 Task 22). A task of fixed duration counts from when the first of its people is at work,
though it starts by its own calendar (H-015 Task 23, H-134 Task 18, H-136 Task 15, H-177 Task 25).

An assignment's own delays (`Delay`, and `LevelingDelay` from levelling individual
assignments) are working minutes after the task's start on the assignment's calendar
(V-002: 4 days).

### 6.11 Scheduling from the finish date

1. The backward pass runs first with the project finish fixed at `finishDate`, giving
   every task its late dates. Tasks held by a date that wins stay on it and their
   predecessors move earlier (S-030). An FS, FF or SF successor takes the place of the plan's finish as the
   limit, also when it is later (FN-07); the last task of a chain has until its deadline, also after the plan's finish
   (FN-35, FN-36). A Must Start On or Must Finish On task that nothing follows stays on its date after the plan's finish
   (FN-07 Far), but its deadline does move it where links win (H-542 Task 20, H-920 Task 11). A finished task and a summary whose
   subtasks are all finished hold nothing before them (H-632 Task 8, H-1077 Task 3).
   A Must Start On date on a day off is kept as typed (FN-12, FN-13), as is an SNET one that holds its task where dates win (H-164
   Task 3, H-329 Task 5, H-573 Task 4, H-632 Task 28, H-660 Task 22); where links win and the task goes earlier, its early
   start is the next working time. The limit of an SS link with a lag moves to the next working time of the calendar the lag is
   counted on, that of one without a lag stays (FN-10, H-024 Task 11, H-158 Tasks 2 and 5, H-126 Task 9, H-157 Task 25, H-231 Task 7).
   An SS link to a task under way gives until what is left of that one starts (H-049 Task 5, H-589 Task 8).
   The late start is the task's own duration before its late finish, whatever its people work of it (H-158 Task 7,
   H-021, H-052, H-145, H-178). A task with a deadline asks for the working time its late finish ends, however late in idle time that
   finish is shown (H-322 Task 9, H-492 Task 17). A fixed-duration one with somebody without work on it has the very time asked as its late
   finish, working time or not (H-155 Task 18, H-222 Task 2, H-941 Task 2).
2. The project start is the earliest late start, a Must Start On date as typed (H-362, H-584 Task 5). Where dates win, an FNET task
   that hasn't started doesn't set it (H-155 Task 2, H-189 Task 3). When levelling, or where what follows them is scheduled, puts tasks
   before that, the plan starts with them (H-407 Task 19, H-542 Task 2, H-1068 Task 1, H-1367 Task 1, H-327 Task 1), though never with an
   FNET one (H-1382 Task 2, H-854 Task 3). The forward pass runs from it, and
   nothing starts before it, linked or not (S-020, S-022 Task B), but an FNET task without links, which its date alone places (H-203
   Task 11, H-492 Task 20). It gives the early dates that are shown.
   - A task put earlier than its early start by no working time shows that start as its early one (FN-28 Task 3, H-138).
   - An FF or SF link **with a lead** asks a task that can start by its late start only to start with its predecessor, not to finish by a
     time; a started predecessor's asks for both (H-010 Task 15).
   - A fixed-duration task that moves lasts at its early dates until its people have done the work they had (6.13). It only lasts longer when that
     is where it is put; and when its finish is what is asked for, it starts early enough instead (H-034 Task 22, H-099 Task 20, H-308
     Task 17).
3. An ASAP task is scheduled at its early dates, or its late ones if they are earlier; any
   other task, dated or ALAP, at its late start (S-006, S-007, S-012, S-013, S-034), as late
   as its successors allow *where they are scheduled* (S-016 Task B, S-020, S-035). It finishes when its work does from there, also where its
   late start is its early one (H-099 Task 5, H-141 Task 11).
   Where the people on a task put late have different calendars or work, each works up to the task's finish: whoever needs less
   time starts later, and the task finishes at its late finish (H-021 Tasks 7, 26 and 27, H-010 Task 25, H-190 Task 3, PM-32), or at its FNLT
   date when a later deadline is what is shown (H-162 Task 8), or when what follows a Must task needs it before its date (H-431 Task 17).
   A task with a person **and** a material that is put on a day before its person starts shows the day they do as its start; its early or
   late start keeps the time (H-022 Task 11, H-324 Task 18, H-470 Task 12).
4. FNLT and MFO decide where a task goes, not its shown late finish (S-020, S-035); where
   dates win, an FNET date raises its late finish over an earlier deadline (S-003 Task B), and an SS or SF successor that would
   finish the task before that date doesn't move it: only its slack counts what was asked (DF-54 SS late). An SNLT date is what its
   predecessors go by, not its deadline: a later deadline is only the late finish shown (FN-11, H-034, H-100 Task 36, H-115). That
   goes for a last SNLT task under a summary too.
   An SNLT task never waits for a finish its FF or SF links ask for (S-038 Task B, H-034 Task 11, H-100 Task 34, H-145 Task 28,
   H-147 Task 16, H-164 Task 12, H-178 Task 8), unless its start links make it late as well: then it does for a task that can't move
   earlier (H-1068 Task 11).
5. **Started tasks.**
   - A started task's late dates are its own (S-020, S-028 Task A); an ASAP one with a deadline shows that, or what its successors allow if
     that is later, as its late finish (H-843 Task 19, H-948 Task 11). Its early finish is no earlier than its links
     ask, though it finishes when its duration says, so its slack is negative (all 8: H-022 Task 19, H-024 Task 8, H-034
     Tasks 22 and 37, H-069 Task 19, H-096 Task 3, H-100 Task 17, DF-26 Begun). Where its own FF and SF links ask for more than its work
     gives, they alone decide that (H-938 Task 12). A Must Finish On one isn't shown past its date. It doesn't finish on a day off because a link
     asks for one (H-545 Task 8), unless it must finish on a date (H-477 Task 9).
   - What is left of a started task that is not ASAP goes as late as its successors' late dates allow (its own, those of its
     summaries, or its FNLT date; the plan's finish alone doesn't count), with a stop before it. An ASAP successor counts at the later of its early
     and late dates (H-308 Task 3, H-496 Task 4). Where links win, a Must Finish On date doesn't limit it when something follows (H-589 Task 10,
     H-1068 Task 26). Its predecessors have until it goes on, and its successors wait for its new finish (FN-32, FN-33, FN-34, FN-39, FN-40,
     H-010 Task 2, H-138 Task 21). The stop is placed anew each time the plan is calculated. It counts
     as duration where the duration is fixed or elapsed (FN-40: 3 days became 8, 3 elapsed days 12). How several people with
     different calendars share what is left is not explained (FN-40 Two people) **[verify]**.
   - With a **deadline** before the finish its successors allow, what is left of any started task starts at the deadline, with a stop up to it (H-164 Task 20,
     H-189 Task 9, H-256 Task 11, H-837 Tasks 20 and 31, H-1093 Task 39).
6. **Held tasks.** Where links win, a task whose own link from a started task doesn't allow its late dates, counted from that early
   finish, goes to its early dates whatever its constraint, and so does what follows it for the same reason (DF-09,
   DF-10, DF-17, DF-18, DF-24, DF-26: 32 tasks; H-024, H-034, H-100). Dates that win never do that (DF-11, DF-12).
   - An ASAP task after one that was itself put early for this is held whatever the link asks (H-126 Task 22, H-496 Task 29), and so is an SNLT one
     that would be on its date, after any task that can't move (H-158 Tasks 9 and 31), but not over an SF link or a summary's FF one, nor
     with several critical paths (H-077, H-256).
   - A started ASAP task holds no ASAP task after it when an FS link asks it to start after its own finish, from a task that was put before
     its early dates (H-096 Task 4, H-251 Task 9), unless that one must start or finish on a date (DF-26). Nor does a started task whose rest
     was put later (point 5).
   - An SNET, FNET, Must Start On or Must Finish On task that is needed **before its date** then goes where that link lets it, not back to its
     date (H-024 Tasks 16 and 24, H-034 Task 44, H-096 Task 10, H-010, H-126, H-496 Tasks 5 and 6; not H-251 Task 15, needed after it), and it
     stays there when it then has until later (H-496 Task 5).
   - A summary's link holds a task only when such a task sets where the summary itself starts, over a link of the summary's own (H-096 Tasks 13, 14 and
     18, H-325 Tasks 3 and 9; not DF-09 Inside, H-024 Tasks 43 and 44, H-126 Task 8). It never holds an FNLT one (H-308 Task 9, H-977 Task 43), and
     its FF link no Must Finish On one (H-178 Task 42).
   - The people and materials of a late task put at its early dates stay at its late ones (H-024 Tasks 15, 33
     and 45, H-034 Task 29, PM-24 Tied).
7. **What leads to a task that stays early.** A task *stays early* when it hasn't started and is ASAP and not late, by its start or its finish; when it is
   started, ASAP and not late; when its deadline keeps it at its early dates (below); or when it has a date and a started task holds it to its early dates
   (H-158 Task 31, H-619 Task 4, H-1043 Task 13). A task *leads to* one when one of its successors, or of those of a summary above it, stays early
   or leads to one, however many tasks and summaries of whatever kind lie between (H-024, H-034, H-096, H-158, H-204, H-237 Task 17). Then:
   - **A summary** counts its late ASAP subtasks by their early dates when it, or anything in it, leads to one, and started ones shown to finish later by that finish
     (FN-01 to FN-04, FN-15, FN-28, FN-29, DF-27, DF-28, DF-33, DF-34, PM-36; H-021 Tasks 26 and 27, H-124 Task 23, H-126 Task 3, H-155
     Task 38, H-157 Task 25, H-162 Task 19, H-178 Task 29, H-977 Task 16, H-1068 Task 9). The subtasks themselves stay at their late dates.
   - **Where links win,** a task with a date (MSO, MFO, SNET, FNET) that hasn't started goes to where its successors' late dates
     need it, also when an ASAP one was itself put at its early dates (DF-22 Visit 1, DF-25 Visits 1 to 7, 12 and 13). When it leads to one that stays
     early, its ASAP successors, and those of its summaries, ask for their *early* dates, so it mostly stays on its date (DF-13, DF-22 Visits 2, 5, 6 and 8,
     DF-25 Visits 8 to 11, DF-09, DF-17 and DF-24 Begun; H-010 Task 10, H-021 Task 1, H-092). An SS or SF link to a Must Start On or SNLT task that hasn't started
     moves a Must Finish On one no more than that, though its slack counts it (H-022 Task 6, H-162 Task 1, H-468 Task 7, H-544 Task 3; not an SNET one,
     FN-07, FN-10).
   - **Where dates win,** an SNET task whose successors need its *finish* earlier (FS, FF) stays on its date, and its total slack is
     what they ask less what it has (DF-14, DF-23: nine tasks). One whose *start* they limit (SS, SF) does move before its date (FN-06,
     H-069 Task 3, H-079 Tasks 15, 20 and 23, H-164 Tasks 3 and 14, H-155 Tasks 7 and 9). ASAP successors ask for their early dates there too when it leads to
     one that stays early, though the slack still counts what they need (DF-14, DF-23, DF-33; not H-145 Task 10).
   - **Kept for a deadline:** a late ASAP, ALAP (H-261 Task 11, H-350 Task 32), SNET or FNET task with a deadline and a link of its own that nothing follows
     stays at its early dates, whether links or dates win (PM-21 to PM-24, PM-39, PM-40, DF-01 to DF-04, DF-13, DF-14, DF-22, DF-23, DF-25
     Last 13: 20 tasks; FN-35 to FN-38: 44 tasks, whatever the deadline). A link that allows its late dates doesn't do it (H-256 Task
     28), nor when those end before the deadline, at a weekend say (H-155 Task 12, H-308 Task 18, H-431 Task 22, H-463 Tasks 10 and 17,
     H-492 Task 17; not elapsed ones, H-115 Task 29), nor an FNET date after the deadline (H-1077 Task 23). With a successor, or with only its summary's
     link or an SS link from a summary, it goes to its late ones (DF-01 Date, DF-13 Followed, H-021 Task 2, H-096 Task 4, H-100 Task 13, H-052 Task
     28). An ASAP one's summary and what either follows, the subtasks of a summary before it too (H-311 Task 18), go by its late dates; an SNET one's summary
     by its early ones (FN-37, FN-38).
   - An SNLT or FNLT date never holds a task's early dates, also where dates win: they are where its
     links allow, its followers go by them, and the task itself goes to its late dates for the date (DF-23 Limited 7, H-069
     Tasks 17 and 38, H-079 Tasks 14 and 28).
8. A summary spans its subtasks where they are put, whether or not they follow anything (PM-22,
   PM-24, PM-31 to PM-35), except those it counts early (point 7). Its late dates are its own dates, and its total slack is how
   much earlier than its early dates it was put, at its start or its finish, whichever is more;
   0 when it wasn't (H-021 Tasks 8, 13 and 20, H-022 Tasks 4, 8 and 16: up to 382 hours late). One put later than its early dates
   has slack (DF-54 and DF-55, H-068, H-079, H-155, H-178), but 0 with several critical paths (H-164 Tasks 18 and 19). Its free slack is always 0.
9. Slack counts from the early dates (S-006 Task B); free slack is no more than the room to the task's own late finish
   (S-013 Task B) or to its late start (FN-11, H-010, H-079, H-162, H-178, H-190).
10. **Several critical paths.** The last ASAP task of a chain shows its early dates as its late ones, or its deadline as its late
   finish when that is later (FN-08, FN-09, FN-38). Before that every task has the late dates the plan's finish gives it, and
   those are what its summaries and predecessors go by. An ALAP, SNET, SNLT or FNLT task without links starts its own chain: its early
   start is its late start, and nothing in a summary starts before the earliest late start in it (FN-08, FN-38 Late one, H-052, H-077,
   H-147, H-159, H-164), also with an FF or SF link alone (H-164, H-499, H-534, H-660 Task 35). A held task with a date (point 6) counts its other links too
   when it is moved (H-251 Task 15), and an FNET one is held only where the link sets its early dates (H-1074 Task 30; not H-760 Task 11).

**[open]** A task with a person and a material that is partly done (H-112 Task 25, H-145 Task 24, H-718 Task 5, H-932 Task 12, H-989 Task 13, H-1015 Task 13, H-1093
Task 27): Project finishes it a little later than either's work ends, by a time the results don't explain. In a plan where links win, that moves everything
linked to it.

### 6.12 Inactive tasks (phase 2)

An inactive task (`Active` 0) stays in the plan. Microsoft Project 16 refuses
to record progress on it: setting % complete fails with "The argument value is
not valid" (run 2, K-005, K-011, K-013). `setPercentComplete` returns false and
changes nothing for an inactive task, as it does for a summary.

Scheduling, from run 2's K results and eight plans made in Project on 27 December 2026
(CONFORMANCE.md 3.32):

- The inactive task gets its own dates as usual: from its links, with their
  lags, and its summary's constraints. After another inactive task those are that
  one's own dates.
- Its successors see it as a **zero-length task placed by its links alone**
  (not by a summary's constraint): K-016 Done is at 12:00, where FS+50% puts
  it, not at 13:00; K-001 Done follows an FF+100% link to 9 March; K-010 Done
  is at 4 March 10:00 although the summary starts no earlier than 5 March.
- **A lag out of it is none**, of whatever kind (K-005 for a percentage), also between
  two inactive tasks. A lag onto it counts for what follows it (K-016).
- **An inactive summary task is such a zero-length task too**, placed by its own links
  alone: what follows it starts where its predecessors end, whatever its subtasks'
  dates. Without a link it is at the plan's start.
- The links on the summaries above a task, active or not, are not its own: what
  follows an inactive subtask doesn't wait for what its summary follows.
- Backwards, its own late dates come from its successors as usual, lags
  included (K-002, K-005, K-013). Its predecessors see it as zero-length, as late
  as its successors allow, with no lag onto it (K-016: A's late finish is B's;
  K-010: −6 hours of slack); the lag from it onto an active one counts. What follows
  the subtasks of an inactive summary doesn't hold what comes before that summary.
- Summaries and the plan's finish leave it out (K-012, K-016), an inactive summary
  inside an active one too. An inactive summary goes by all of its subtasks.
- **An active summary with only inactive subtasks is a zero-length task.** It stands at
  the very time its own links, of any kind, and dates ask for (17:00 after a
  predecessor, not 08:00 the next day), or at the plan's start without any. From the
  start a No Later Than date is such a date too. From the finish it stands where what
  follows it is scheduled. It is as late as its successors allow, and it counts in the
  summary around it.
- The plan's finish doesn't hold inactive tasks. From the start, one that nothing
  follows has until the latest of that finish, its own early finish and the finish of
  the inactive summaries it is in; from the finish until the plan's finish or its own later
  deadline.
- In a plan scheduled from its finish they are placed like others: As Late As Possible
  at their late dates, As Soon As Possible at their early ones unless the late ones are
  earlier. One whose late dates are before the plan's start starts then, with no slack,
  unless it follows an active task.
- It is never critical; its total slack is often negative (K-002: −2 days), and
  then its free slack is 0.
- Its work and cost are left out of the active summaries above it, of its
  resources' totals and of the project's. It keeps them itself, and an inactive
  summary adds up its own subtasks' (two plans made for this, one of them scheduled
  from its finish: every total the same).

### 5.10 Cost rate tables, dated rates and overtime (phase 4)

A work or material resource has five cost rate tables, A to E (Project XML
`Rates`, `RateTable` 0 to 4), each a list of rates with the dates they apply
from (`RatesFrom`, `RatesTo`; Project writes 1984-01-01 and 2049-12-31 23:59
for open ends). An assignment is charged at its `CostRateTable`; a plan without
the table falls back to A, and table A with one rate is the resource's own
`StandardRate`, `OvertimeRate` and `CostPerUse`.

Overtime work (`OvertimeWork`) is part of the assignment's work, done outside
the calendar: a task that is not fixed-duration lasts as long as its longest
assignment's regular work takes (work − overtime) / units (O-002: 40 hours with
4 of overtime took 36).

Cost: regular and overtime work are spread over the assignment's working time
alike (6.14), and each dated rate is charged on the share of the work inside its
dates: regular hours at its standard rate, overtime hours at its overtime rate,
a material quantity at its standard rate. The per-use cost is the one in force at
the assignment's start (times units for a work resource). Actual cost is the
per-use cost once started plus the share of the work done by the % complete
point. O-002 (table E: $120/$190 until Wednesday 08:00, then $170/$240; $25 per
use): $6,216.11, actual $2,676.11 at 50%. With one rate, a flat contour and no
split this is the rate times the work, and the % complete share of it (5.6).

### 5.11 Availability (phase 5)

`AvailabilityPeriods` give a resource's units by date (`AvailableFrom`,
`AvailableTo`, `AvailableUnits`). They do not move work: in the C family Project
scheduled work on a day with none available. They decide over-allocation (5.7).

### 5.12 Custom fields and formulas (phase 7)

Custom field definitions (`ExtendedAttributes` under the project) have a name
(`Alias`), a `Formula`, and for summary rows a roll-up or the formula
(`CalculationType` 1 or 2, `RollupType`). When one of these changes, the rest of
the definition stays as it was in the file; a new field gets a definition of its
own. The values of tasks and resources (`ExtendedAttribute`: `FieldID`, `Value`,
`DurationFormat`) are read and written by field number.

At the end of every reschedule the fields with a formula or a roll-up are worked
out again, each after the ones it uses (`Project.calculateCustomFields()`).
`Project.customFieldResults()` gives the results without putting them into the plan. The rules
below are what Project did with the 1,200 fields in `Conformance/formulas` (CONFORMANCE
3.31).

**Rows**

- A formula is worked out for every resource and for every task that isn't a
  summary task, also for inactive and manually scheduled ones. Summary tasks have
  it only with `CalculationType` 2. Otherwise they keep the value they have.
- A roll-up gives a summary task one value for the active tasks under it: the
  largest or the smallest (of flags: any or all), the sum, the average of those
  that aren't summary tasks, the average of the first level, or how many there
  are: all of them, the first level, or those that aren't summary tasks. A missing
  number counts as 0, and a missing date doesn't count.
- Where a formula has no value, such as 1/0 (Project shows #ERROR), a formula that
  uses its field has none either, also inside `IIf`, `IsNumeric` or `Format`. A flag
  is No to it instead.

**Fields**

- `[Name]` is a field's name in Project, or one given to a custom field, in
  capitals or not. Saved it is `[MSPJ` and a number: Microsoft's PjField number
  plus 188743680 for a task's fields, 205520896 for a resource's, and 37748736 for
  the plan's own, such as Minutes Per Day (29) or Status Date (69). Start, Finish,
  Duration and the baselines' have two numbers; Project saves the higher one.
- Work, durations and slack are in minutes, and money in units of currency.
- A date field without a date is NA, which is later than every date and counts as
  4294967295.
- A cost resource has no work, units, rates or base calendar, and a material no
  units, base calendar or overtime rate: these are empty texts, with which nothing
  can be calculated.
- `[Current Date]`, `Now()` and `Date()` are the plan's `CurrentDate`, which the app
  sets, or without one its status date or start. The clock is never asked, so a
  plan gives the same wherever it is calculated. Project's current date is the day at
  the default start time. For `Now()` to have the time as well, `customFieldResults`
  takes it apart from that.

**Expressions** are Visual Basic's: numbers, "texts", #dates#, fields, brackets,
functions and operators.

- From the closest binding on: a minus sign, `^`, `*` and `/`, `\`, `Mod`, `+` and
  `-`, `&`, the comparisons, `Not`, `And`, `Or`, `Xor`, `Eqv`, `Imp`. Equal ones go
  from left to right, `^` too: `-2^2` is 4 and `2^3^2` is 64.
- `,` stands between arguments, or `;` where a comma is the decimal separator.
- True, Yes and On are -1; False, No and Off are 0. Comparisons and logical
  operators give -1 or 0: `1 And 2` is -1. Flags and functions such as `IsDate` give
  yes or no, which is -1 or 0 to calculate with and `True` or `False` after `&`.
- A condition is met by every number that isn't 0 once it is a whole one (0.4
  isn't), and by every text but a number that is 0: "No" meets it.
- `+` joins two texts and adds everything else. A text that isn't a number has no
  value there. One that is can have the currency's symbol, stand between brackets for
  less than nothing (`"(5)"` is -5) or be written as `&HFF` or `&O17`; `"50%"` is none.
- With a text on one side, a comparison is one of texts, by the codes of their
  letters. If the other side is a number written in the formula, it has no value:
  `[Text1]=5`.
- `\` and `Mod` make whole numbers of both sides first, and a half goes to the even
  one.
- A date is a number of days since 30 December 1899. A date and a number give a
  date, two dates a number of days, and anything with NA a number.
- `IIf` works out only the side it takes; `And` and `Or` stop at a side that decides.
  `Switch` and `Choose` work out everything they are given.
- When they have nothing to choose they give nothing, Visual Basic's Null, which
  `IsNull` finds. What is calculated with it, or compared, is nothing as well, except
  where the other side of `And`, `Or` or `Imp` decides; `&` takes it for an empty text;
  it meets no condition; and no field holds it.

**Functions.** All that
[Microsoft lists](https://support.microsoft.com/en-us/project/project-functions-for-custom-fields-in-project-desktop)
for custom fields, except `CDec`, which Project refuses, and `Rnd`, whose numbers are
others with each calculation; and `Date`, `Time`, `Timer`, `IsEmpty`, `IsError`,
`MonthName`, `WeekdayName`, `Replace`, `Round`, `FormatNumber`, `FormatCurrency`,
`FormatPercent`, `FormatDateTime`, `InStrRev`, `StrReverse` and `Partition`, which
Project takes too. It also takes `TypeName` and `VarType`, which tell kinds of number
apart that are all one here. The constants on Microsoft's page (`pjDays`,
`pjDate_mm_dd_yy`) stand for their numbers.

- `ProjDateAdd`, `ProjDateSub` and `ProjDateDiff` count working time in the calendar
  they name, a base calendar or a resource's own by the resource's name. Without
  one it is the task's own calendar or else the project's, and for a resource its
  base calendar, without its days off.
- A length of time is a number of minutes or a text such as "2d".
- Weeks begin on Sunday, and the first is the one with 1 January, unless arguments
  say otherwise. `WeekdayName(1)` is the first day of the week in the region.
- `DateAdd` makes a whole number of its number, without rounding up, and so does
  `Choose`: `Choose(5/2,…)` is the second. Months keep the day or take their last one.
- A year of two digits is one from 1950 to 2049.
- Project's calendar has the days from 1984 to 2149. `ProjDateValue` has no value for
  another, and to `ProjDateConv` it is NA.
- Texts are searched without regard to capitals, by `Replace` too, unless the last
  argument of `InStr`, `InStrRev`, `StrComp` or `Replace` is 0.
- A function given what it can't use has no value: `Sqr(-1)`, `CDate("abc")`.

**Regions.** `Project.region` says how texts show and read dates and numbers: `&`
writes a date as the region's short date and long time. It isn't saved in the plan;
the app sets it, and otherwise the day comes first. Dates between two # don't go by
it. In `CustomField.formula` they have the month first, as in an `.mpp` file, whatever
the region. `Formula.withNames(_:region:)` and `withNumbers(_:of:aliases:region:)` show
them and read them as a region writes dates. Project's XML has them as the computer
that saved it writes dates, without saying which way that is, so
`MSPDIReader.read(_:region:)` is told; PlanEngine writes them there as `#2027-05-01#`,
which Project reads right. In other dates written in digits it takes the month to come
first, also in its own files: 1 May from a computer that writes the day first comes back
as 5 January.

**Results** are made to fit the field:

| Field | What it has of the formula's value |
|---|---|
| Text | Up to 255 characters, and none for a longer text; a number with at most two decimals, a date as Project shows dates (Mon 4/01/27), Yes or No |
| Number, Cost | A number, also from a text; a date's number of days; -1 for yes; none from 10^38 on |
| Duration | Whole minutes, also from a text such as "2d"; none for a date and for more than 214,748,364 minutes |
| Flag | Yes for a number that isn't 0 and for the text "Yes" |
| Date, Start, Finish | A date from 1984 to 2149, also from a text, which without a time begins at the default start time, or ends at the default finish time in a Finish field; none for a number |

A text is a number here only as digits with the region's separators, and in a cost field with the
currency's symbol as well.

They are saved the way Project saves them: numbers without trailing zeros (330, 2.5),
costs in cents, flags as 1, durations as XML durations with format 21, less than nothing
as `PT-1H-30M0S`, dates with their seconds. A zero, empty or false value is left out.

**What isn't calculated.** A formula that can't be read, that depends on itself, or that
uses a field PlanEngine has no value for, leaves its field's values as they were and gives
a warning. Those fields are, of tasks: Marked, Objects, Linked Fields, Overallocated, Peak,
Placeholder, Warning, Ignore Warnings, GUID, Preleveled Start and Finish, Subproject Read
Only, outline codes, budgets, deliverables, what is about one assignment (such as
Assignment Units, Work Contour and Cost Rate Table) and what belongs to Project Server. Of
resources they are the same, as far as resources have them, and also WBS, Cost Center, User
Logon Account and Default Assignment Owner. A formula can have 32,000 characters, and a text
it makes 100,000. Project keeps formulas of up to 4,094 characters (`Formula.longestInProject`), with
the names of fields and also with their numbers, and drops a longer one without a word.

**Other than Project, on purpose**

- A number written with a point (`1.5*2`), or too large for a whole number of 32 bits,
  gives a text or date field no value in Project, though a number field and `CDbl(1.5)*2`
  have one. Here it has. `CCur(1)` in a text field is 1, not $0.01.
- A whole number of more than 15 digits shows them all in Project when `&` joins it to a
  text. Here it has an exponent, like other large numbers.
- Where Project counts past its limits it gives a wrong value: 50,000 days after January
  2027 is a day in 2039, and a duration of 214,748,365 minutes is less than nothing. Here
  the date is right and the duration has no value.
- Project has no value for a sum of more than about 100 parts, and refuses 15 `IIf` in one
  another.
- A start, finish or duration that is typed as a text in a manually scheduled task
  ("soon") is the date or duration the task has.
- `[Author]`, `[Company]`, `[Subject]` and the other document properties are the ones the
  plan has. Project looks in a place that files made now leave empty.

### 6.13 Fixed-duration work on people's calendars (phase 5)

Run 2b, R-004: a fixed-duration task of 2 weeks with two people at 50% saved
24 hours for the person who works Monday to Wednesday and 40 for the one who
works every weekday. Project keeps the duration and units and gives each
assignment units × that person's working time within the task, finishing on
their last working day (11 March for the part-time person). The file said 40
hours each; Project's figure wins. PlanEngine does the same: a fixed-duration
task's dates are on its own calendar; each assignment it schedules on a
resource calendar starts at that resource's first working time in them, ends at
its last, and has units × its working time in them as work (flat assignments
without overtime). R-011: 3 days at 200% with a day of leave is 32 hours.

That work is worked out when the duration, the units or the people change. After that it stays: when the
task moves, each person starts at their first working time in it and is done when their own work is, which
may be before the task (H-009 Task 30 Eve, H-017 Task 12 Eve), and the task's duration grows when someone
needs longer than it lasts (H-009 Task 30: 20 hours became 33 over Ann's leave; H-017 Task 6: 40 to 129;
H-021 Task 11: 16 to 32; H-001 Task 12: 64 to 70). A duration that grew stays grown (H-006 Task 31, H-009
Task 35, H-017 Task 12), also one that did at a step of levelling, wherever the task goes after that. All 79 assignments with work on fixed-duration tasks in the H and R results start and end
this way.

Where an FF or SF link asks for its finish, the task starts early enough for everyone to have done their work by then, and lasts that
much longer: H-264 Task 10, 3 hours long and asked to finish at 07:00, starts at 14:00 the day before, when its person still has 3 hours
of that day, and takes 17 (also H-264 Task 2, H-119 Task 38 and H-611 Task 23; not a task as late as possible, H-086 Task 19). Recalculating it
changes nothing more. In a plan scheduled from its finish only the start moves (6.11).

Someone the task left nothing to do (no work, though at more than 0%) stays without work when the task moves, and is
shown at the task's start, or at its finish in a plan scheduled from its finish (all 16 assignments, on 14 tasks, from
H-001 Task 44 to H-099 Task 20). The task then starts when its links and constraints say, also at 17:00 or on a day
off, because that person is there: H-056 Task 34, H-062 Task 21 and H-093 Task 21 (the three asked to start outside
working time). Its materials still follow the people who have work (H-093 Task 21). A new duration gives them no work either
(H-299 Task 10, H-628 Task 31, H-1049 Task 17), unless they were away for all of the old one (DF-19: with 4 days instead of 2, Ann, back for the last 2, has
16 hours). New units or work is shared out again as before.
On a task of another type the same goes for someone whose work was set to none while others have some: the task starts
when its links say, and the others' calendars and work alone decide how long it takes (a real plan: from Thursday 17:00,
with the only one at work back on Monday).
A file that gives no work and no dates for a person says nothing about it: the work is worked out (DF-16).

### 6.14 Work contours (phase 5)

An assignment's `WorkContour` shapes its work over its time in ten equal parts,
as shares of its units. Project 16's shares (run 2, the C family's timephased
work):

| Contour | Shares by tenth (%) | Average |
|---|---|---|
| 0 Flat | 100 throughout | 100 |
| 1 Back loaded | 10 15 25 50 50 75 75 100 100 100 | 60 |
| 2 Front loaded | 100 100 100 75 75 50 50 25 15 10 | 60 |
| 3 Double peak | 25 50 100 50 25 25 50 100 50 25 | 50 |
| 4 Early peak | 25 50 100 100 75 50 50 25 15 10 | 50 |
| 5 Late peak | 10 15 25 50 50 75 100 100 50 25 | 50 |
| 6 Bell | 10 20 40 80 100 100 80 40 20 10 | 50 |
| 7 Turtle | 25 50 75 100 100 100 100 75 50 25 | 70 |

The peak is the assignment's units, so the assignment takes work / (units ×
average) and a task that is not fixed-duration lasts as long as its longest
assignment: Project recalculated every C case on opening (C-003: 80 hours early
peak at 100%, 10 days became 20). 8 (contoured by hand) has its shape in the
assignment's timephased data: remaining work (`Type` 1) and actual work (2, less the
overtime in 3; O-005), read as steps of working time each with its share of the units.
It is written back day by day the same way.

### 6.16 Assignments of different lengths

When a task's work assignments would not all last as long as it (their work ÷ units ÷
contour average differ) or work on different calendars, each lasts its own length from
the task's start, and the task's duration is the working time during which any of them is
at work (R-002: 56 hours for two people of 40 hours, one away for two days; R-014: 96;
R-018: 29 hours 20).

### 6.15 Splits (phase 5)

A split stops a task's work for a while: Project's Split Task from `from` to `to`
(the macro's `split` action). PlanEngine keeps it as working minutes of work
done before the stop and the stop's length, so it moves with the task. Both count in the time the task
is placed in: of the people on it, together, or of its own calendar when it has nobody, is manual or has a fixed
duration; in elapsed time for an elapsed one. The stop itself is at one time for everyone, whatever hours each works and
whenever they start (H-009 Tasks 13 and 16, H-015 Task 4, H-086 Task 14). From then on each of them keeps their stops in their own
working time: when the task moves, or is stopped again, they stop after as much of their own work and for as long as before (H-009, H-523 Task 7).
[open] A plan keeps only the task's stops, and each person's are worked out from those when it is scheduled again, which can move the end of such a
task once more (nine tasks in the 361 levelled plans). The task
keeps its duration; its finish (and each assignment's) moves by the stop
(C-001: 5 days split for 2 finished on the 10th, not the 6th). Work and cost
are spread over the working time outside the stop. Project's files
have no element for a split. It is read from the timephased data as the working time in
which every assignment that spans it does nothing (all 16 split plans in the answer key), until the work goes on:
over days off of the only person at work then as well (H-405 Task 6). The one that what is left of a task waits in begins right after what is done,
over days off too (H-082 Task 13). It is written the same way; a task nobody is on has it on the assignment without a resource
(`ResourceUID` −65535) that Project keeps for such tasks.

A stop also keeps how much of it levelling made, which is the last of it (`levelingLength`), so that clearing levelling can take just
that away (7.1). An `.mpp` file says so for every stop (MPP.md 4.3); Project XML doesn't, so there every stop is someone's own, in
Project as well.

Someone may stop for longer than the task does, because others have work in part of that time. When levelling made the task's stop, all
of theirs goes with it (H-359 Task 5).

## 7. Editing operations

All edits go through the engine and are followed by a full reschedule:
add task (after a row, at that row's level), delete task (with its subtree,
its links and its assignments), rename, indent, outdent, set duration, set
milestone, set constraint, set deadline, set % complete, set actual start and
finish, add and remove links, set task calendar, add, rename and remove
resources, assign and unassign with units, set baseline n, clear baseline n,
edit project settings, edit calendars (work week, exceptions).

A shorter duration on a fixed-duration task ends it when its people, each until they are done, have worked for that long: time in
which only someone who is done already could work doesn't count (H-160, H-481, H-550 Task 20).

A link is refused between a task and itself, between a summary and one of its
own subtasks, when it is already there, or when it would be circular: when the
predecessor's dates already depend on the successor's. A task's dates drive
its link successors and, by roll-up, its summaries; a summary reached through
a link drives its subtasks, but one reached only by roll-up does not drive its
other subtasks (Project links Build to Test under one summary in P-002).

New UIDs are one more than the largest in use. A new task gets the default
duration of 1 day (estimated), no links, and As Soon As Possible, or As Late
As Possible in a plan scheduled from its finish date.

Splitting a task adds a stop to it, and joining it up takes them all away. An app can give several tasks other stops at once
(`setSplits`), and take levelling out of some tasks only (`clearLeveling(of:)`, 7.1). Both can leave the reschedule to the app, for when
it has more to change first.

Further edits in v1.1: switch a task between manual and automatic scheduling
and set a manual start, ignore resource calendars, set fixed cost and its
accrual, set a resource's rates, cost per use and days off (exceptions on the
resource's own calendar, derived from the project calendar), set a cost
resource assignment's amount, switch between scheduling from the start and
from the finish.

### 7.1 Levelling resources

Levelling delays tasks so that no work resource has more work on a day than its calendar
and units hold (5.7). It is an explicit command, not part of every reschedule. The rules are
those that give Project's results in the L, V and PL families and the random plans (H).

**Going through the plan**

1. Clear levelling, the delays and the stops it made (see below), and reschedule. "Before levelling" below means these dates. Both can
   also stay (`clearsDelays`): a task that moves then gets its new delay on top. Levelling some dates only has rules of its own for this (see the end).
2. Go through the plan day by day, and on each day through the people in the order of the resource sheet. Where someone's work that
   day is more than the day holds, their whole day is worked out at once: who has to leave each moment, and where each of those goes on
   (10 to 20). Then go on from the first day anything moved from. A day on which the same work is left as before stays as it was worked out.
3. A person's only task on a day stays, however much it asks for, also once the others have left, unless the day is a day off
   (H-026 Task 30, H-091 Task 14). A day no move can fix is reported.
4. A task does not move when that would take along a task of that day that goes before it, so that the other starts no sooner than the
   task now does, or has left the day and is at work where the task lands (PL-14, PL-15, PL-19 Dee, H-026 Task 35, H-174 Tasks 20 and 32,
   H-235, H-300). The same holds for a follower of its own that also had to leave a moment that day (H-519), not for one further down the
   chain (H-1793 Task 2). What is left of a follower of its own that is under way and goes before it may not be taken along at all; further
   down the chain it may (H-1905 Task 2). One of priority 1000 on the same day counts too (H-192 Tasks 2 and 7); on another day it is taken along (PL-94).
   Nor does a task move when that leaves the person's own work on it as it was (H-003 Task 27). The day then goes back to the
   moment the task had to leave, and the next worst leaves instead (PL-44 Dee, H-009, PL-68), or the clash stays. A task that could not
   move is tried once more after others have.

Levelling can be for some people only (`people`). Then only the days of those are looked at and only their tasks are
cleared; a task that moves takes everyone on it along. Project has the same three choices (one resource, clearing first, manually scheduled
tasks). It has been asked about clearing first (below), not yet about the other two **[verify]**. A person whose *Can Level* is off is left out in the same way, and
a task whose *Leveling Can Split* is off is delayed whole with splitting on too, as Microsoft describes these fields; both are read from the
file's `CanLevel` and `LevelingCanSplit` **[verify]**.

**What can move**

5. Not finished, elapsed or priority 1000 tasks, nor Must Start On and Must Finish On where
   dates win. Where links win those two move like any other (PL-27). With splitting on, Must
   Start On can still be stopped after it has begun where dates win; Must Finish On cannot (PL-45).
   An As Late As Possible task is never moved or stopped (PL-62, H-208, H-235, H-278).
6. Of a task under way only what is left moves: it stops where its progress has got to and
   goes on later (PL-24), with a Must Start On date too (H-214 Task 3).
7. Manually scheduled tasks move too (PL-17 Ann and Cai, PL-19 Ann); their own start changes,
   and clearing puts it back. They can be told to stay (`movesManualTasks`); the others then go round them. One that starts on a day off of its people goes to their
   next working day even with nothing to give way to (H-002 Task 9, H-009 Task 11), and there does all its
   work, what it did on the day off too (PL-91 to PL-93).
8. Where dates win, a delay takes a task no further than its latest date. For Start No Later
   Than a first step past the date is not taken at all (PL-11, PL-22 Cai and Dee); after a
   step that was, the delay goes on growing by each day it clashes on while the start stays
   on the date (PL-22 Eve, H-015 Task 9). Finish No Later Than stops at the latest start its
   date allows (PL-11 and PL-23 Ben).
9. With *Level only within available slack* a task goes no further than its late start and late finish from before
   levelling, the start in its people's working time (H-059, H-186 Task 26, H-238, H-257), though
   the clash stays (PL-46 Dee); one with no slack left does not move, a stop longer than what is left of it is refused, and a task
   under way does not move at all (PL-46 Ann, H-036 Task 12). Moves already made stay (H-059,
   H-091 Task 9).

**When there is too much to do**

10. There is too much to do at a moment when more units are at work than the person has and just before it there were not, when the day's
    work is more than the day holds, and when the work from that moment on is more than what is left of the day. The work of
    tasks that have left their place and have no other yet counts in the day's.
11. At the first such moment of a day the worst of all tasks at work from then on leaves, then the next worst, until there is no longer
    too much to do. With splitting on, the next worst go on leaving while there is more to do in the rest of the day than there is time.
    Once one has gone on later that day, only two kinds of task leave a moment after that: those that begin no earlier than it did, and
    those that had to leave one before. Of these the ones worst by 13's first three points leave first (in any order but ID), and with
    splitting off the ones that have not had to leave yet before those that have. One that has just gone on at the moment itself stays
    there; where another had to leave for it, one from before gives way in its place. When none of those that went on are left on the day,
    all of this starts anew.
    A task does not leave a moment only because of tasks that cannot move and wait for it there.

**Who goes first**, the first difference deciding:

12. A task's own predecessor goes before it, unless the task is under way.
13. *Standard*: more
    people, whatever their units (L-003, L-005, L-008, V-003, PL-16; units: L-002, L-010);
    manually scheduled (PL-18); under way (PL-08, PL-18; PL-90 with splitting on).
    Then, with splitting off, where neither is under way: one that has not been moved goes before one that has if it starts earlier, and of two
    that have both been moved the one that starts first now goes on, whatever follows them (H-026, H-134, H-300).
    Then, where *nothing follows either task*, one that has not
    been moved goes before one that has (PL-59, PL-67, PL-74 to PL-77); of two that have, the one
    that starts first now, then the one that started first before levelling (PL-78). One successor on either of the two is enough for
    the rule that follows (PL-79).
    Then the one that would have less slack left after going behind the other: its slack before levelling, less how far its finish has gone since, less
    the working time from its start now to the other's finish now (138 of the 139 pairs of PL-31 to PL-39, PL-47 to PL-52
    and PL-64, where neither has moved yet; PL-73, PL-79 to PL-81 and PL-83 for tasks that have). With splitting on its start is not
    before the day itself. That wait is measured in the time of the task waited for, which matters where the two are on calendars of
    different day lengths (all 84 pairs of PL-51, PL-63, PL-95 and PL-97).
    Alike, the earlier start now; the earlier start before levelling (L-002, L-007, V-010, PL-02
    Dee, PL-80 Ida); higher priority; the earlier late start; the higher row. A deadline and a
    constraint count only through the slack they leave (PL-02, PL-20, PL-21, PL-31). Leaving a day off (7) is not being moved.
14. *Priority, standard*: priority first (PL-19), then the same (PL-31, PL-32, PL-64, PL-65).
    Priority 0 is only the lowest: it moves like any other (PZ-01 to PZ-42).
    A constraint does not go first by itself: No Earlier Than and No Later Than tasks lose
    where they have more slack left (PL-31, PL-32).
15. *ID only*, splitting off: the two rules for tasks that have been moved, as in 13. Then a task under way since an earlier day, once its
    progress has got past that day (PL-17 Ben, Dee and Eve, PL-88; on the day it has got to it gives way: PL-89), but not against one that has not
    been moved and begins that day. Then one with a latest date (Start or Finish No Later Than, Must Start or Finish
    On) (PL-01), but not against one that has been moved and starts earlier; of two such, one that must start or finish on its date before a
    Finish No Later Than. Then the higher row (V-011).
    With splitting on: one with a latest date, but not against one of lower priority whose part at work began earlier; of two that have both
    been moved, neither under way, the one whose part at work began first, unless its priority is lower (H-224 Tasks 20 and 29); the higher row.

Going first is no order: three tasks can beat one another in turn. The one that leaves is then found by going through them by ID and
keeping the loser.

**Where it goes**

16. Those that have to leave a moment get their new places in turn, the best first by 13's first three points and then the one with less slack
    left; where nothing follows either, the one that starts first.
17. Each goes on at the next moment that day at which another's work ends, if there is room: if the work from there on fits the rest of
    the day, or the day's work as a whole fits the day. With splitting off, those that would give way to it there don't count. Without room it is the next such moment.
    - Work ends where a task finishes, where it stops, and where a part of its own day ends when its calendar gives it a *shorter day* than the
      person's (PL-111 to PL-113, H-119).
    - What is done of a task under way gives such a moment only once its rest has gone on later. A finished task gives none (H-007 Task 37), but
      its work is in the way like any other (PL-106 and PL-107).
    - In a break of a task with a shorter day, in which the person could work, another goes on whatever else there is to do
      (PL-98 to PL-100, H-810). A break before the place a task has got that day is none (PL-44).
    - With splitting off, one that was at work before goes on at the very moment it has to leave only when from there on only tasks that can't move are
      at work, one of them begins there, and the day's work then fits; otherwise after it (H-425).
    - For what is left of a task under way, As Late As Possible tasks that begin after it don't count.
    - With splitting on, room is when there isn't too much to do there (10). It doesn't go on at that very moment, and where it was before that day only
      when there are not too many units at work there, tasks with a shorter day left out, or when the day's work fits.
18. One that finds no place that day
    - goes to the next day when the next moment another's work ends falls past its own day;
    - otherwise to the finish on a later day of one of the others that have work on this day that can move, the first beside
      which its work fits that day, tasks with a shorter day left out (all 390 clashes of PL-48 to PL-50, PL-59 and PL-65 to PL-83);
    - otherwise it fills the day: it starts so late that it does just what the others leave room for (PL-16 Eve, H-006 Task 10,
      H-027 Task 24, H-163 Task 17), but not back where it was;
    - otherwise to the next day.

    With splitting on, a day filled by work that cannot move sends it to the next day at once. What is left of a task under way doesn't wait for
    tasks that go behind it, nor, in ID order on the day its progress has got to, for any that isn't under way (PL-17, PL-89). Where the
    others leave no room and a task with a shorter day goes on past the day, only tasks that can't move and what is left of others under way are waited for.
    The room is what is left after the last of the others ends, and from the moment the task had to leave. With splitting off, a task that was at work before that moment starts before
    it instead, counted from its first work that day, when there is no room from the moment on, or when what is left of another that was at work that day has to
    leave as well.
19. Whom else it meets on a later day, better or worse, is looked at when that day comes, by the starts of then.
20. With *Leveling can create splits*, a task that has work before the clash stops there and
    goes on at its new place (PL-12 Ann and Ben, H-009 Task 13, H-046 Task 16), also what is left of a
    task under way and a manually scheduled one (PL-25). It also stops for what is done of a task that
    ranks worse, which stays where it is (PL-88, H-151 Task 8). One that clashes at its start is delayed
    whole (PL-12 Cai, H-046 Task 32), and so is one that a stop does not help, as its links have it finish on a date
    (H-224 Task 29). A task of fixed duration is never split: it goes past the
    other's finish (H-057 Task 19, probably H-046 Task 27). One that has to leave the very moment where it had just gone on keeps a piece of work there:
    as much as the others leave time for until it goes on again.

Not settled **[verify]**: half of the dates still wrong in the plans these rules come from are in 19 of 263 plans (CONFORMANCE 3.27). Where the cause is known, it is
a Must Finish On task that stays though links win (H-1899 Task 5), or a day looked at again after one of its moves was refused (H-528, H-607).

A task's delay is stored in elapsed days from its start before levelling.

**Individual assignments.** With *Leveling can adjust individual assignments* a task is
considered once everything it follows is placed, one assignment at a time: a task already
under way through another assignment first (V-002, V-004, V-009), then the earlier start, less
slack, higher priority, the higher row; one that no longer fits goes to the day after the last
day it clashes. An assignment's delay is stored in working time. Splitting is not combined with it.

**From the finish.** In a plan scheduled from its finish tasks move earlier (PL-40, PL-41, PL-53 to
PL-58, H-092), by a negative delay counted from the finish before levelling. The plan is gone
through from its last day back, by the same rules the other way round: the task stays that would
have less slack left after going before the other, which is the smaller sum of total slack and the
working time from its start and from its finish to the plan's finish (43 pairs of PL-53 to PL-58).
Alike, the higher priority or the higher row moves. A task that has moved is compared again where it is now, with the
slack it had before levelling, so the further it goes, the more it gives way (PL-40 and PL-41 Eve). As Soon As Possible tasks and
those under way stay, a No Earlier Than date is kept, and nothing is split (PL-57, PL-58); Must Start On and Must Finish On
tasks do move (H-157 Tasks 4, 38 and 40). What cannot move is in the way of the others, however it ranks (H-157). Individual assignments are not levelled in such a plan.

A moved task's late start is where it now starts; its late finish stays, and it has no free slack. Its own early dates
stay too, but what follows it waits for them plus the delay (PL-40, PL-41, PL-53 to PL-58: all 0 differences). When it
now starts before the plan did, the plan starts with it, and so do its As Soon As Possible tasks (6.11; H-407, H-542).

**Clearing levelling, and levelling again.** 73 plans were levelled, levelled again, cleared, and levelled further without clearing, in the
same session and after opening the file again (CONFORMANCE 3.28). Clearing sets every delay back to 0 and takes away what levelling
stopped:

- A stop someone made stays. One that levelling made longer gets its own length back (U-08), and one made by hand after levelling
  stays as well (U-10).
- A stop that work has got past happened, so it stays (U-12, U-13). One right where progress has got to goes (U-04, U-11).
- A manually scheduled task's own start goes back by its delay. Its finish is worked out from there (6.9; H-165 Task 8), also when it loses
  a stop (U-09, U-16).
- A fixed duration under way isn't stopped: what is left of its people's work waits inside a longer duration, as in 6.5, and the
  duration and the lower percentage stay (H-229 Task 42). [open] Project does put the people's work back where it was; here
  it stays where levelling put it. A manually scheduled one keeps its stop for good (H-143 Task 33, H-762 Task 15). An app that wants to take these back can have
  such a task stopped like any other (`stopsFixedDurations`).
- Levelling on without clearing first (`clearsDelays` off) makes what is left of a task under way stay where it is by then, also when
  levelling is cleared later (U-04, U-13, H-082 Task 13, H-306 Task 9, H-405 Task 8). Stops further on in a task still go.
- Clearing for some people does all this to their tasks only.

Levelling again clears first, so it gives the same plan as the first time, in Project (64 of 72 plans) and here (3.28).

**Levelling some dates only.** `from` and `to` are the dates of *Level From* and *To* in Project's Resource Leveling dialog. Microsoft's pages say what they are for: a
"range within which overallocated resources are leveled", used where `LevelEntireProject` is off
([`LevelingOptions`](https://learn.microsoft.com/office/vba/api/project.application.levelingoptions)); the example of
[`LevelingOptionsEx`](https://learn.microsoft.com/office/vba/api/project.application.levelingoptionsex) levels August 2012 from 1 to 31 August. The rest is what
Project did when it levelled 20 plans for 16 ranges each and 108 plans up to one moment after the other (CONFORMANCE 3.29):

- **Whole days.** The dialog takes two days and gives the first the plan's default start time and the last its default finish time. An app that asks for days should do the same. The
  dialog shows no times, but a macro can give them, and an `.mpp` file keeps them (MPP.md 2).
- **What is looked at.** Only the days from the first to the last are gone through, for clashes on those days. Whatever is worse there moves, also where it began before the range, and it may
  land after the range, where nothing makes room for it. What follows it goes along, wherever that is.
- **Going first.** What began before the first day counts as beginning with that day where 15 compares whose part at work began first (H-146).
- **From a moment within a day** the whole day is gone through from its beginning, as long as there is too much to do at some moment from then on. Otherwise the day stays as it is (TR-017
  Task 37).
- **Up to a moment within a day** the day is gone through once, up to that moment: at each moment at which there is too much to do only the worst one leaves. It goes on at a later moment before the end of
  the range at which another's work ends or pauses, if there is room (17), or else with the next working day. Filling the day and waiting for a later finish (18) belong to the end of a
  day, so they need a range that goes on after it; and a finish on a later day is waited for only where it lies within the range.
- **Clearing first** is for the tasks that start in the range, wherever they started before levelling. All others keep their delays and stops, also a stop that begins in the range (TR-111
  Task 23, TR-117 Task 35). Of the tasks that start in it, each stop that begins in the range goes, one after the other, as it comes once the ones before it are gone; later ones stay. The task then goes
  back to where it was before levelling, but not to before the range: to its first working moment from there on, and it keeps the delay that takes it there (TG-004 Tasks 16 and 19).
- **From the finish** it is all the other way round: the days are gone through from the last to the first, what finds no place on the first of them finishes with the working day before,
  and clearing is for the tasks that finish in the range, which finish no later than its last working moment (F-TG-004). The simpler rules of such plans (above) are right for fewer ranges.
- **Single assignments** are levelled for a range by the same days. Those that are left alone keep their waits **[verify]**.

With a range that ends at midnight, or within a break, Project does something else on the last day in some plans [open]. The dialog gives neither in a plan with ordinary hours.

### 7.6 Recurring tasks (phase 6)

`insertRecurringTask` adds, at the end of the plan, a summary row with one
subtask per occurrence named "Name 1", "Name 2" and so on, all marked
`Recurring`, each Start No Earlier Than its date at the default start time, with
the given duration. Rules, as in Project's dialog: every n days, or working days
of the project calendar, the first of which is the first on or after the first
day; every n weeks on chosen days; day d of every n months; the first to fourth
or last weekday of every n months; a date, or such a weekday of a month, every
year; ending after n occurrences or on a date. A month without day d has it on
its last day. Working days are those of the series' own calendar, if it has one.
An occurrence on a non-working day keeps its date in the constraint and is
scheduled on the next working day (CONFORMANCE.md 3.30).

The summary row's `recurrence` has the rule, the duration, the first day and the
end. Nothing is calculated from it again: changing it, or moving the plan, leaves
the occurrences as they are. Project XML has no place for it, so only `.mpp` files
keep it (MPP.md 4.10).

### 7.7 Inserted projects (phase 8)

`insertProject` adds another plan as a summary row named after it, at the end of
the plan or under a given summary: its tasks (new UIDs, links kept between
them), assignments, resources and calendars. A resource or calendar whose name is
already in the plan is the same one, so a person in both plans is booked by both
(P-001: one Pat, peak 2.0, over-allocated); others are added. Links across the
plans are added afterwards (P-002), also when one plan sits under the other's
summary: a link is refused as circular only when the predecessor's dates depend
on the successor's through links, a summary's links to its subtasks, or roll-up
to a summary; roll-up does not reach a summary's other subtasks (7). The
result is one plan, as Project saves a consolidated plan to XML (the P family's
results hold no subproject links).

Project saves 0h as the work of a resource Insert Project brought in until a
later edit recalculates it (P-001, P-002; P-003 had an edit and saved 40h).
PlanEngine always gives the real total; the difference is listed in
`known-differences.txt` (CONFORMANCE 3.14).

## 8. CSV export

UTF-8 with a byte-order mark (so Excel picks the encoding), comma separated,
RFC 4180 quoting, CRLF line ends. Columns:

`ID, Outline, Name, Duration, Start, Finish, % Complete, Predecessors,
Resources, Cost, Baseline Start, Baseline Finish, Total Slack (days), Critical`

- Dates as `yyyy-MM-dd HH:mm`.
- Names indented with two spaces per outline level below 1.
- Predecessors as Project writes them: row ID, type unless FS, lag with sign
  and unit (`3`, `4SS`, `5FS+2d`, `6FF-1d`), separated by `;`.
- Resources as `Name` or `Name[50%]` when units are not 100%, separated
  by `;`.
- Cost as a plain number with two decimals and no currency symbol.

## 9. Speed

Plan View recalculates on every edit, so a full reschedule has to feel
immediate. Release build, a plan of chained tasks with an assignment each:
5,000 tasks within 12 ms and 20,000 within 50 ms on an M-series Mac
(`Tools/bench`; 8.5 and 36 ms on 25 December 2026), levelling 5,000 within 50 ms (43), and
reading and writing 5,000 tasks as XML within 100 and 60 ms (62 and 38). Time must grow in proportion to the plan: `ScaleTests` fails
if a plan four times the size takes much more than four times as long, or if people without work on a task slow it down.

- Working minutes between two dates come from a running total per calendar, not
  from walking the days between them.
- A plan can have a calendar for each of its people. They are looked up in one index, made once for each calculation: 5,000 tasks
  for 500 people with calendars take 18 ms (35 before).
- The tasks are not copied while they are scheduled.

## 10. (Removed)

PlanEngine is an engine only. Its first months included a small SwiftUI app and
chart geometry; they were removed in December 2026 (tag `plans-app-archive`).
Plan View is the app.

## 11. Testing

- Unit tests for date arithmetic, duration parsing and formatting, calendar
  resolution, working-time arithmetic, each link type with positive and
  negative lag, each constraint, progress, summaries, slack and the critical
  path, cycles, baselines, assignments, CSV export.
- Round trip: write → read gives the same model, and pass-through elements
  survive unchanged.
- Hand-written XML fixtures only, written from the schema. No test file is
  taken from another project.
- Items marked **[verify]** are checked by saving plans from Microsoft Project
  as XML, opening them in PlanEngine and comparing dates; differences are
  recorded in `docs/VERIFICATION.md`.
- Conformance (`docs/CONFORMANCE.md`): generated plans covering every pair of
  input values in each area are calculated by Microsoft Project and by
  PlanEngine, and every saved value is compared. PlanEngine ships in Plan View only
  when the release gate in that document passes.
