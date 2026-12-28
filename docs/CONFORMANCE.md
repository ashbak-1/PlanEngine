# Conformance: proving PlanEngine calculates as Microsoft Project does

PlanEngine is ready to ship in Plan View (the App Store app) only when every
calculation it makes has been checked against Microsoft Project, across
combinations of the inputs that affect it, and every remaining difference is
explained and accepted. This document is the plan for that, and the rules.

## 1. The answer key

1. **Microsoft Project is the answer key.** Each test plan is opened in Project,
   calculated, and saved as Project XML. The values Project saves (dates, slack,
   work, cost, earned value, and so on) are the expected results. PlanEngine reads
   the same input plan, calculates, and must match.
2. **MPPKit is a second opinion, never the answer key.** MPPKit's README reports
   that its scheduler matches Project's dates on every task in 38 of 47 real
   plans, and every date, late dates included, in 20. Where PlanEngine and Project
   disagree, MPPKit's result helps show which rule is involved. Where MPPKit and
   Project disagree, Project wins. Rules for using MPPKit are in section 6.

## 2. How a check runs

```
Tools/conformance/generate.py      writes the test plans and manifest.csv
        │                          (Conformance/inputs/, committed)
        ▼
Microsoft Project + the macro      opens each plan, applies the case's edits
Tools/conformance/                 (progress, a new duration, a new resource,
PlanEngineConformance.bas             levelling), calculates, saves .xml and .mpp
        │                          (Conformance/project/, committed as Conformance/archives/:
        │                          synthetic data only)
        ▼
ConformanceTests (CI, on a Mac)    PlanEngine reads the same input, applies the same
                                   edits, calculates, and compares every field
                                   below with Project's saved values
        │
        ▼
Conformance/REPORT.md              every difference, by case, task and field
Conformance/known-differences.txt  differences explained and accepted, one per line
```

The same input file goes to both engines, so neither one's output is fed to the
other. Edits are applied by each engine itself, so the rules Project follows
when something changes (task types, effort-driven, % complete) are tested too.

Project's results are some 190 MB of XML that compress to under 3 MB, so Git holds
them as archives, one for each folder and case family (`Conformance/archives/`). The
folders they unpack to are ignored by Git: `Conformance/project/`,
`Conformance/opened/` (3.18) and `Conformance/probes/project/`. The tests unpack what
changed by themselves, which needs Python 3; `Tools/conformance/results.py unpack` does it
by hand. After adding or changing results, run `Tools/conformance/results.py pack` and
commit the archives. The same results always give the same archive, and neither command
overwrites results that are not packed yet.

## 3. What "every combination" means

Every combination of every input is unbounded, so coverage is defined, measured
and reported per area:

- **Each value**: every value of every factor appears in at least one case.
- **Each pair**: within an area, every pair of values of any two factors
  appears together in at least one case (pairwise coverage). Most calculation
  faults come from one factor or the interaction of two.
- **Full combinations** for the groups where three-way interactions are known
  to matter (marked "full" below): every combination of those factors.
- **Random plans**: larger plans (20 to 60 tasks) built from a fixed random
  seed, mixing every feature, to catch what the designed cases miss.
- **Real plans**: 5 to 10 of your own plans, compared on your machine only and
  never committed (company data).

The generator prints the number of cases and the pair coverage of each area,
and refuses to finish if any pair is uncovered.

### 3.1 Phase 0 factors (calculations PlanEngine has today)

**S: scheduling.** One linked pair (A → B) inside a small plan with a parallel
path and a finish milestone.

| Factor | Values |
|---|---|
| Link type | FS, SS, FF, SF |
| Lag | 0, +2d, −1d (lead), +3ed (elapsed), +4h |
| Predecessor duration | 0d (milestone), 1d, 2.5d, 2w, 3ed (elapsed) |
| Successor constraint | ASAP, ALAP, SNET, SNLT, FNET, FNLT, MSO, MFO |
| Constraint date | before the date the link gives, after it |
| Successor calendar | none, 24 Hours, Four-day week |
| Project calendar | Standard, Standard with a holiday in the way |
| Honour constraint dates | on, off |
| Schedule from | start date, finish date |
| Deadline on the successor | none, before its finish, after it |
| Predecessor progress (edit) | 0%, 50%, 100% |
| Successor in a summary linked as a whole | no, yes |

**R: resources and costs.** One task with its assignments, and a parallel task
sharing the first person.

| Factor | Values |
|---|---|
| Duration | 1d, 3d, 2w |
| Task type | fixed units, fixed duration, fixed work |
| Effort driven | off, on |
| Resources | one person, two people, material, cost resource |
| Units | 50%, 100%, 200% (material: 10, 40, 120) |
| Person's calendar | base, leave during the task, part-time week |
| Standard rate | 0, 85 per hour, 600 per day |
| Cost per use | 0, 50 |
| Fixed cost | 0, 1,234.56 |
| Fixed cost accrual | start, prorated, end |
| Progress (edit) | 0%, 40%, 100% |
| Ignore resource calendars | off, on |
| Edit after opening | none, new duration, add a second person at 100% |

**L: levelling.** Two to four tasks competing for one or two people.

| Factor | Values |
|---|---|
| Competing tasks | 2, 3, 4 |
| Priorities | all 500, one higher, one 1000 (do not level) |
| Units | all 100%, one at 50% |
| Links between competitors | none, one FS link |
| Slack | equal, one task has slack |
| People | one shared person, two with one shared |

Levelling options in phase 0: priority-then-standard order, may delay the
project, no splitting, whole project. Phase 3 adds the rest.

**M: manually scheduled tasks** (kept separate because where Project expects
the `Manual` element is still unconfirmed, VERIFICATION item 7).

| Factor | Values |
|---|---|
| Manual task position | first, middle of a chain, last |
| Its start versus the link | earlier, later |
| Successor | auto, none |

**X: random plans.** 30 plans of 20 to 60 tasks, seeds 1 to 30.

### 3.2 Factors added by later phases

| Phase | Area | Factors added (each with every value, and pairwise with phase 0) |
|---|---|---|
| 1 | Earned value and actuals | status date (before, during, after the work); earned value method (% complete, physical % complete); baseline (none, 0, another number as the earned value baseline); actual cost entered or calculated; actual work entered; progress spread to the status date or not; summaries rolled up |
| 2 | Scheduling extras | percentage lags (all four link types); inactive tasks; multiple critical paths; critical slack limit; slack of tasks in progress and finished; constraints on summaries |
| 3 | Levelling options | order (ID, standard, priority); level within slack; date range; splitting; level individual assignments; proposed bookings; assignment delay |
| 4 | Overtime and rates | overtime work; overtime rate; cost rate tables A to E; rates that change on a date; per-use cost by table; material rates by date |
| 5 | Load, splits and contours | daily and weekly work per resource; over-allocated periods; split tasks; the eight work contours; availability changing by date |
| 6 | Recurring tasks | daily, weekly, monthly, yearly; by count or end date; holidays in the way |
| 7 | Custom field formulas | every operator and documented function; summary roll-ups; graphical indicators |
| 8 | Subprojects and pools | inserted subprojects; cross-project links; shared pools and precedence; load across sharers |

Each phase follows the same order: SPEC section first, then engine, unit tests,
generated cases, a Project run, comparison, fixes.

### 3.4 Files Project wrote

`Conformance/project-files/` keeps XML files saved by Microsoft Project
itself, with personal properties removed. `testRecalculatesFilesProjectWrote`
opens each with PlanEngine, recalculates it and compares every value with what
Project saved in the same file. It reports only; it shows how PlanEngine handles
real Project output (reader warnings, money in cents, Project's own data) while
the answer key is built. `run1/` holds the 114 files from the first Project run
(see 3.5); their timephased data is kept.

### 3.5 Project run 1 (2026-12-19) and the import repair

The macro ran all 114 cases without a failure (Project 16.0, build
16.0.20527.20112), but the results are **not a valid answer key**: Project's XML
import opened every task that has no work to drive it (no assignment, or only a
cost resource) at 0 days, 651 leaf tasks in all. Tasks with work assignments
kept their durations. From run 2 the macro puts back the duration of every leaf
task that opened at 0 but has one in the input, before the case's edits, and
logs how many it put back (`durations put back after import: n`).

Run 1 also settled:

- Money is held in cents (`Cost`, `FixedCost`, `CostPerUse` and the rest);
  rates are per hour in currency units. PlanEngine had money in currency units.
- A work resource's per-use cost is multiplied by its units; a material
  resource's is charged once.
- Project writes a cost resource as `Type` 0 with `IsCostResource` 1 (run 2e
  probe, 3.13; run 1 had read `Type` 1 from damaged files).
- Project writes `Manual` after `Active`, and `SaveVersion` 14.
- The macro's `FileOpenEx` and `LevelingOptions` arguments work as written.
- Project 16 writes `LevelingDelay` in tenths of a minute whatever its format
  (3 elapsed days is `43200`); Microsoft's element page shows the format's unit.

### 3.6 Cases for phases 1 to 8 (run 2)

Run 2 carries every phase's factors at once, so one Project run answers them
all while the engine work goes on phase by phase:

| Family | Phase | Cases | How the feature reaches Project |
|---|---|---|---|
| E | 1 Earned value | 22 (all 225 pairs) | `baseline`, `percent`, `duration`, `statusdate` actions; `BaselineForEarnedValue`, `EarnedValueMethod`, `PhysicalPercentComplete` in the XML |
| K | 2 Scheduling extras | 21 (all 184 allowed pairs) | `lag` action for percentage lags; `Active`, `MultipleCriticalPaths`, `CriticalSlackLimit`, summary constraints in the XML. K-005, K-011 and K-013 ask for progress on an inactive task, which Project refuses (3.7): their `percent` action says `reject`, and K-020 and K-021 cover the pairs that left out |
| V | 3 Levelling options | 11 (all 141 pairs) | `level <order> <withinSlack> <canSplit><individual>` |
| O | 4 Overtime and rates | 15 (all 171 pairs) | `Rates` tables A to E with a mid-task change, `OvertimeRate`, `CostRateTable` in the XML; `overtime` action |
| C | 5 Load, splits, contours | 24 (all 153 pairs) | `WorkContour` and `AvailabilityPeriods` in the XML; `split` action |
| Y | 6 Recurring tasks | 6 | interactive: the macro shows the pattern and opens Project's dialog |
| F | 7 Formulas | 12 | one formula each in `ExtendedAttributes` |
| P | 8 Inserted projects | 3 | `consolidate` action (copies, not linked) and a cross-plan `link`; shared resource pools follow in run 3 |

PlanEngine runs the same actions; until a phase's engine work lands, its actions
are no-ops in PlanEngine and its differences are reported, not failed
(`Conformance.pendingFamilies`).

### 3.7 Project run 2 (2026-12-20) and what it changed

Run 2 used Project 16.0 build 16.0.20625.20254 (run 1 was 16.0.20527.20112).
220 cases ran: 217 saved and 3 failed; the 6 interactive Y cases were not run.

**The 3 failures are a Project rule, not a fault.** K-005, K-011 and K-013 are
the only cases that set % complete on an *inactive* task, and Project refused
each with "The argument value is not valid"; K-018, which sets progress on an
active task beside an inactive one, saved. PlanEngine now refuses the same edit
(SPEC 6.12). The generator keeps those cases, marks their `percent` action
`reject` (the macro then expects the refusal and logs it), and adds K-020 and
K-021 to cover the value pairs the refused edits left out (`k_allowed`,
`REPAIRS` in `generate.py`).

**Project's import changed 53 of the other results** (`check_results.py`), on
top of the durations the run-1 repair already put back:

| What Project did on opening | Cases |
|---|---|
| A task whose only resource is a material opened at 1 hour (work ÷ quantity) | E-001, R-007, R-017, and tasks in X |
| A task whose only resource is a cost resource opened at 0 days, and the cost amount at $0 | R-001, R-005, R-012, R-015, R-019 |
| A fixed-duration task with people opened at 1 day, their units raised to keep the work | R-004, R-006, R-013 |
| A constraint on a summary task was dropped | 13 K cases |
| Constraints on linked tasks were rewritten, mostly as Finish No Earlier Than | 29 of the 30 X cases |

None of these is a calculation: each changes the plan before Project calculates
it, so those 53 results are not answers. The macro's repair now puts back every
value the input sets (assignment units and cost amounts, then durations, then
constraints) and logs what it put back or could not. `check_results.py` checks
each result against its input and CI runs it on `Conformance/project`, so a
damaged result cannot become an answer.

Changes that are Project's own rules, which PlanEngine must match rather than
repair: a fixed-work task is always effort-driven; splitting an assignment
makes its contour *contoured* (8); a contour stretches the duration to fit the
work (C-003: 10 days became 20); a material resource's rate format is 8;
`StandardRate` is the rate in force on the current date (O-008: 80 became 130
after the March change); summaries in a plan scheduled from its finish are As
Late As Possible; Project writes formulas with field IDs (`[Duration]` becomes
`[MSPJ188744967]`) and keeps the custom field IDs PlanEngine wrote.

Project replaces the plan's `CurrentDate` with the day it ran, and earned value
without a status date is measured at that date, so the comparison gives PlanEngine
the `CurrentDate` from Project's result before the case's edits. That is an
input to the calculation, not an answer.

**The answer key now holds 161 results** (`Conformance/project`). Still to run
in Project: the 53 damaged cases, K-005, K-011, K-013, K-020, K-021, the 3 P
cases (their inserted plans went through the old repair only) and the 6 Y
cases.

### 3.8 Project run 2b (2026-12-20) and the answer key at 217

Run 2b re-ran every case except Y with the new import repair: 222 saved, none
failed. K-005, K-011 and K-013 logged "refused, as expected". `check_results.py`
found 4 results still changed by the import, down from 53; a tightened check
(below) found a fifth.

**Cost-only tasks need their cost assignment added again.** A task whose only
resource is a cost resource keeps 0 days after the duration is put back (R-001,
R-012, R-015) and even after the case sets one (R-005: 3 days set, 0 saved). On
a fixed-duration task the import turns the cost assignment into a work
assignment (R-019: 96 hours of work, and Project refused the $400). The macro
now removes each cost assignment, puts back the durations and adds the cost
assignment again with its amount, as a person would. Those 5 cases are run 2c.

**The repair no longer re-types a duration Project works out.** On a
fixed-units or fixed-work task with people, Project sets the duration from the
work, units and each person's calendar; that is the calculation under test.
Run 2b's repair put the file's duration back on R-014 (a person on leave), and
the case's later edit then gave the other person 48 hours instead of 40. The
answer key keeps run 2's R-014, which Project calculated from the file
unprompted, and the macro now puts durations back only on tasks nobody works
on and on fixed-duration tasks, the only places the import changed one.

**Three answers from run 2 were wrong and are replaced.** E-011, E-017 and
E-020 save a baseline and then change task A's duration. Project's import had
made A, whose only resource is a material, 1 hour long, the baseline recorded
that, and the edit hid it from the checker. `check_results.py` now also
checks:

- a baseline saved before any other edit holds the input's durations;
- a duration the case sets stays on a task nobody works on;
- a cost resource's assignment has no work.

With those checks run 2's results show 56 damaged, run 2b's 5, and the answer
key none.

**Project rules seen in run 2b**, which PlanEngine must match (SPEC 6.13):

- A fixed-duration task's work is units × each person's working time within
  the task: R-004's 2 weeks at 50% gave 24 hours for a person who works 3 days
  a week and 40 for one who works 5.
- *Scheduling ignores resource calendars* has no effect on a task without its
  own calendar: R-004 sets it and Project still used the part-time calendar.

**The answer key now holds 217 results:** run 2's 161 (with E-011, E-017 and
E-020 replaced) and 56 from run 2b (E-001, 18 K, R-004, R-006, R-007, R-013,
R-017, 29 X, and P-001 to P-003). Still to run in Project: R-001, R-005,
R-012, R-015 and R-019 (run 2c), and the 6 Y cases.

### 3.9 Phase 2 against the answer key (December 2026)

Phase 2 (SPEC 5.3a, 5.4, 6.7, 6.8, 6.12) was built from run 2's K results and
the patterns across all 217 answers. Each rule cites the cases it came from.

| | Before | After |
|---|---|---|
| Unexplained differences, generated cases | 5,423 | 3,650 |
| Family K (percentage lag, inactive tasks, critical paths, summary constraints) | 454 | 0 |
| Family S (scheduling) | 504 | 241 |
| Family X (random plans) | 3,378 | 2,380 |
| Run-1 files that recalculate exactly | 32 of 114 | 42 of 114 |

Rules found in the answer key rather than in one family: a late finish at the
start of working time is the end of the previous working time; a started
task's late start is its actual start and its slack is at its finish (all 112
started tasks); a summary's slack is on its own dates and it is critical by its
own slack (all 203 summaries); FF and SF links into a summary become FS (all
29); a material resource's peak is 1 (all 45).

CI now publishes every difference to `differences/pr-<number>.tsv` on the
`ci-reports` branch, so each round can be analysed in full.

Also built: with *honor constraints* off, a task with a Must Start On or Must
Finish On constraint has late dates equal to its early dates and its deadline
is ignored (S-002, S-010, S-018, S-021, S-041). Seen but not yet built: a plan
scheduled from its finish ignores a deadline on a Finish No Earlier Than task
(S-003).

### 3.10 Project run 2c (2026-12-20): cost resources

The 5 cases whose task has only a cost resource (R-001, R-005, R-012, R-015,
R-019) were run again with the macro that removes each cost assignment, puts
the duration back and adds the assignment again. The durations went back, but
every re-added assignment was given work (8 to 96 hours) and Project refused
the amount ("Application-defined or object-defined error").

A real cost resource never carries work, so Project had opened *Travel* as a
work resource marked as cost. The inputs said `Type` 2. Microsoft's general
Type element page lists 2 for cost, but the Resources schema allows only 0 and
1 and marks a cost resource with `IsCostResource`; Project itself saves one as
`Type` 1 with `IsCostResource` 1 (but see 3.12: that was read from these
damaged files, not from a cost resource Project made). That also explains run 2b: the imported
assignment had units 0 on what Project treated as work, so the task's duration
became 0.

Changed: the generator and PlanEngine's writer now write a cost resource as
`Type` 1 with `IsCostResource` 1 (SPEC 4.7; PlanEngine has written `Type` 2 since
v1.1, so a Plan View file with a cost resource would have opened wrong in
Project). PlanEngine still reads `Type` 2 as cost. Only the 5 R inputs changed.
The macro also makes each cost resource a cost resource after removing its
assignments, in case Project still opens it as work, and logs the resource
type if an amount is refused. None of the 5 results went into the answer key;
they are run again in run 2e (3.12).

### 3.11 Earned value against the E results (December 2026)

Fixed costs: the 21 E results only fit if Project's `FixedCostAccrual` codes are
1 start, 2 end, 3 prorated (its `PjAccrueAt` values). Microsoft's element page
gives 2 prorated, 3 end, and PlanEngine followed it. With the page's order, a
prorated task 30% done would have $0 actual cost and an end-accrued one 30%
(E-002, E-007, E-019); with Project's order every result agrees. Every
resource Project saved has `AccrueAt` 3, its default of prorated, which fits
too. PlanEngine now reads and writes 1 start, 2 end, 3 prorated (SPEC 4.4). The
generated files are unchanged; the manifest's descriptions now say what each
file's code means.

BCWP: Project earns the baseline the way it was planned to accrue, and only
for progress made by the status date (SPEC 5.9). That explains E-002, E-005,
E-009, E-011 and E-017.

Physical % complete: Project saved BCWP 0 for every task measured by physical
% complete, even at 60% (E-004, E-014), though the field kept 60. That may be
the value not reaching Project's calculation when it comes from a file, so the
macro now types each physical % complete again after the case's edits, and
run 2e runs the E family again (run 2d did not: 3.12).

### 3.12 Project run 2d (2026-12-20): an older macro

The 5 R cases were run again, but the log has the run 2c macro's wording: the
refused amount without "(resource type N)" and no "cost resource types". The
run 2d macro was not the one that ran (most likely the old module was still in
Project). The results match run 2c apart from GUIDs and save times, so none
went into the answer key. Whether the corrected inputs were used can't be told
from the results: Project saved *Travel* as `Type` 1 with `IsCostResource` 1
and no resource work either way.

So two things are still open. Project's own way of saving a cost resource has
not been seen; 3.10 read it from these damaged files. And Project may have
opened *Travel* as a cost resource all along, with the trouble in the
assignment the macro adds again rather than in the resource.

Run 2e settles both. The macro prints its version in the log and on its first
box. Before the cases it makes a one-task plan with a $500 cost resource
assignment, saves `_probe-cost.xml`, opens that again, sets $600 and saves
`_probe-cost-reopened.xml`: what Project writes for a real cost resource, and
whether it opens its own file right. Step 1b logs the type each cost resource
opened as and, when it opened as cost, sets it to work and back.

### 3.13 Run 2e: how Project saves a cost resource

Run 2e ran macro 2e (its log says `Macro version 2e`). The probe settled the
encoding:

- Project saves its own cost resource as **`Type` 0 with `IsCostResource` 1**,
  with no `MaxUnits`, rates or work, and opens that file again as a cost
  resource (VBA type 2).
- The assignment has no `Units`; `Cost` holds the amount (50000 for $500) and
  `Work` an internal value (`PT0H3M0S` for $500, `PT0H3M36S` for $600) that is
  not work.
- Opened again, the assignment's amount read as 0 until the macro set it: the
  import does not keep it, so the macro's step 4 is still needed.

Given `Type` 1 with `IsCostResource` 1 (the run 2c to 2e inputs), Project opened
*Travel* as a **work** resource (VBA type 0). Setting it to cost raised no error
but did not take, so the added assignment got work and its amount was refused.
None of the 5 R results went into the answer key.

PlanEngine and the generator now write a cost resource the way Project does
(`Type` 0, `IsCostResource` 1, no units, rates or work; no `Units` or `Work` on
its assignments), and the reader ignores a cost assignment's `Work`. Run 2f runs
the 5 R cases with those inputs; macro 2f leaves a resource that opened as cost
alone and logs when a type change does not take.

### 3.14 Run 2f: cost resources settled, physical % complete, recurring tasks

Run 2f ran macro 2f (`Conformance/project/run-log-2f.txt`): R 5 saved, E 22
saved, Y 2 saved and 4 failed.

- **R:** *Travel* opened as a cost resource (VBA type 2) in all 5, and every
  amount was put back. The 5 results are in the answer key. Two findings:
  - The internal `Work` of a cost assignment is 0.6 minutes per $100 of the
    amount first entered (R-001 $100: `PT0H0M36S`), and it stays at that value
    after the amount changes.
  - R-005 went from $1,200 at 1 day to $400 at 3 days, and R-019 from $400 at 10
    days to $333.33 at 12 days. This was read as a rule (a duration edit scales
    the amount) and PlanEngine did the same until 24 December 2026: it was wrong,
    see 3.17.
  - A cost resource peaks at 1.00 (like a material resource), and its actual
    cost is not in ACWP (SPEC 5.7, 5.9). The internal `Work` is not compared:
    `known-differences.txt` lists it for approval.
- **E:** macro 2f entered physical % complete again after the import. E-004,
  E-009, E-014 and E-017 changed (their earlier results had BCWP 0 because the
  import dropped the value) and replace the old files; the other 18 match the
  earlier results exactly. They show BCWP with physical % complete is that
  share of BAC, flat, even before the start or on a task not started (SPEC 5.9).
- **Y:** none went into the answer key. Y-001 and Y-002 made one 8-hour
  occurrence with other names ("PlanEngineTaskTest"), not 5 and 6 one-hour
  occurrences; Y-003 to Y-006 stopped with "An unexpected error occurred with the
  method", which is what Project raises when the dialog, or its question about
  occurrences on nonworking time, is cancelled. Macro 2g lists every dialog field,
  says to press **Yes** when Project offers to move occurrences off nonworking
  time, and refuses to save a result whose name, duration or number of
  occurrences differs from the case.
- **P (inserted projects), from run 1's results:** Project saved 0h as the
  `Work` of every resource Insert Project brought in (P-001 Pat; P-002 Pat A and
  Pat B) while their cost and peak units were right; P-003, which had an edit
  after the insert, saved Pat's 40h. PlanEngine gives the real total, and the
  three values are listed in `known-differences.txt` for approval.

### 3.15 No unexplained difference left (23 December 2026)

The rules in SPEC 5.7, 6.3 to 6.11, 6.14 to 6.16 and 7.1 were read off the answer key and
the scheduler rewritten to them. Of the 222 cases with a result, 216 match in every compared
value; the 24 values that differ in the other cases are listed with their reasons in
`known-differences.txt` (S-038, X-005 Task 22, the inserted projects' resource work and the
cost resources' internal work). At the start of that work 2,855 values differed.

Two more checks, on files Project wrote rather than on the generated inputs:

- **The answer key reopened.** PlanEngine opens each of the 222 files Project saved,
  splits, contours and levelling delays included, recalculates it and must arrive at the same
  values, known differences apart. This is a test (`testRecalculatesFilesProjectWrote`; since 3.22 with a list of what is open).
- **Run 1, not used to make the rules until the end.** Its files had wrong units, so most of
  their tasks have no duration. 95 of 114 match in every value. The rest are chains of
  zero-length tasks with several constraints at once, and the cost resources of 3.10; they are
  reported, not tested.

Rules fitted to an answer key can fit it too well. The **hold-out batch** (family H,
`docs/PROJECT-BATCH.md`) is the check on that: plans made only to test the finished engine.

### 3.16 Real plans (23 December 2026)

PlanEngine was compared with 25 plans people had saved with Project between 2016 and 2026
(14,637 tasks, the largest plan 2,506), on the owner's own computer. The plans are private: none of
them, nor any name or value from them, is in this repository. Each was opened from its `.mpp`,
scheduled again, and set beside the dates Project had saved.

| Saved by Project | Tasks that differ |
|---|---|
| Start and finish | 2, by no working time (17:00 against 08:00 the next day) |
| Late finish | 43 |
| Critical | 10, none in the 7 largest plans |
| Total slack | 51, of which 13 in the 7 largest plans |

Not counted: 8 files Project had not scheduled itself (written by other programs), and for late
dates and slack the 7 plans saved before December 2016, when Project changed how a manually
scheduled summary limits its subtasks (SPEC 6.7).

What is left has three causes: minutes, where Project works from an actual duration and
PlanEngine from a whole % complete; two plans whose saved late dates don't follow from their
links at all (saved without a recalculation, as far as can be told); and a day here and
there in plans with manual summaries.

This comparison found the rules marked *real plans* in SPEC 6.3 to 6.9. Family **G** (10
small made-up plans) asks Project the same questions in run 3.

One of them holds only for some versions of Project: that a manually scheduled summary's own
finish limits its subtasks' late dates. The seven real plans that show it were all saved between
December 2016 and July 2017. The five with manual summaries saved in October and November 2016 and
the one saved in April 2026 match exactly without it. G-001 to G-004 show no limit, and neither do
12 small probes (Project 16.0.20625, 24 December 2026) whose stage was manual in the file, switched
to manual, switched back and forth, given a longer duration, overrun by a subtask, typed in from
nothing, or saved as `.mpp` and opened again. PlanEngine calculates as Project does now, so the late
dates saved in a 2017 plan can change when it is recalculated, as they do in Project today.

### 3.17 A cost resource's amount does not follow the duration (24 December 2026)

Run 2f's R-005 and R-019 are the only results in which Project changed a cost
resource's amount after a duration edit (3.14). `run_project.ps1` makes the same
two plans in the same order and both keep their amount, so 13 plans asked Project
directly. All 13 kept the amount: $1,200 on a fixed-units task, $400 on a
fixed-duration one.

| Plans | What was done before the duration edit |
|---|---|
| PC-01, PC-02, PC-08 | nothing; one edit, or two in a row |
| PC-03, PC-04, PC-06, PC-07 | the amount typed again, with and without calculating |
| PC-05, PC-11 | the plan saved as `.mpp` and opened again |
| PC-09, PC-10, PC-12, PC-13 | the assignment added and its amount typed, with and without calculating |

Microsoft says the same of work: "The currency value of cost resources doesn't
depend on the amount of work done on the task that they are assigned to"
([Enter costs for resources](https://support.microsoft.com/en-us/office/enter-costs-for-resources-b4ced847-2655-4fa4-a621-3fc26fc81c88)).
Why the macro's two results differ is not known. The new results replace them in
the answer key; nothing but the amounts and the totals that include them changed.
`setDuration` leaves the amount alone (SPEC 5.6).

### 3.18 Run 3: 100 random plans and 134 small questions (24 December 2026)

`Tools/conformance/run_project.ps1` ran every case in Project 16.0.20625, stopping and restarting it
when a plan hung. H-012 is the only one that did, twice, at levelling: it has no result.

Project's import changes some plans before anything is calculated (it moves manual tasks with people
on them, and resets units and fixed durations). The script puts back what it can and saves the plan
as it stood before the edits. `Conformance/opened/` holds those plans, without their timephased data,
and a case with one starts from it, so that both programs calculate the same plan.

`Conformance/probes/` holds the small plans: PS late dates and slack, PP progress, PM manual
summaries and plans scheduled from their finish, PL levelling, PZ levelling by priority, PC cost resources. Each asks one
question whose possible answers were written down before Project gave its own. PM-09 is left out: it
is typed in from nothing, which the comparison can't repeat.

The rules found from H-001 to H-022 and the probes were scored on H-023 to H-100 before anyone
working on them had seen those results:

| 78 unseen plans | Before | After |
|---|---|---|
| Tasks with the right start and finish | 85.1% | 87.6% |
| Tasks with the right dates and slack | 68.0% | 77.2% |
| The 58 without levelling: dates | 90.3% | 92.9% |
| The 58 without levelling: dates and slack | 74.4% | 83.6% |
| Values that differ | 4,083 | 2,983 |

These plans are now known, so the next such measurement needs new ones.

### 3.19 Run 3, second round: 100 more unseen plans (24 December 2026)

H-101 to H-200 come from the same generator (seeds 101 to 200) and were made, and run in Project,
while the second round of rules was being found. Nobody working on the rules saw them. H-193 hung
at levelling. All three engines start from the plans Project really opened.

| 99 unseen plans, 3,070 tasks | Before run 3 | First round | Second round |
|---|---|---|---|
| Right start and finish | 78.3% | 82.0% | 86.4% |
| Right dates and slack | 58.5% | 69.1% | 75.9% |
| The 66 without levelling: dates | 84.6% | 88.7% | 91.1% |
| The 66 without levelling: dates and slack | 66.1% | 78.0% | 84.2% |
| The 33 levelled: dates | 66.1% | 69.3% | 77.4% |
| The 33 levelled: dates and slack | 43.8% | 52.0% | 59.8% |
| Plan's finish right | 69 | 76 | 79 |
| Plans without any difference | 9 | 17 | 23 |
| Values that differ | 7,074 | 5,448 | 4,215 |

Per plan, 59 came closer in the second round and 10 went further, most of all H-152 (94 to 162) and
H-146 (11 to 64), both levelled by ID.

The second round also asked Project 78 more small questions: PL-31 to PL-68 (levelling) and DF-01 to
DF-40 (dates, slack and plans scheduled from their finish).

Open: a plan scheduled from its finish, which tasks go early; levelling, where a task lands beside one
ranked below it, and calendars with days of different lengths; one real plan in which a milestone with a
Finish No Earlier Than date has slack that 73 answers say its start link should take.

### 3.20 Run 3, third round: levelling and plans from their finish (24 December 2026)

H-201 to H-300 (seeds 201 to 300) were run in Project while the third round of rules was being found.
Nobody working on the rules saw them, and they were scored once, after the rules were merged. H-283 and
H-293 hung at levelling. All engines start from the plans Project really opened. In ten of the plans the
macro could not settle the duration of one fixed-duration task; they are scored like the others.

| 98 unseen plans, 3,021 tasks | Before run 3 | Second round | Third round |
|---|---|---|---|
| Right start and finish | 77.3% | 87.2% | 89.0% |
| Right dates and slack | 62.6% | 80.0% | 82.4% |
| The 60 without levelling: dates | 90.8% | 96.8% | 97.9% |
| The 60 without levelling: dates and slack | 75.9% | 91.3% | 93.5% |
| The 38 levelled: dates | 54.6% | 71.1% | 74.0% |
| The 38 levelled: dates and slack | 40.2% | 61.0% | 63.7% |
| Plan's finish right | 70 | 81 | 85 |
| Plans without any difference | 2 | 21 | 21 |
| Values that differ | 6,986 | 3,721 | 3,247 |

These plans suit the engine better than H-101 to H-200 did (the same second-round engine: 80.0% here,
75.9% there), so compare columns, not sections.

| Values that differ | Plans | Second round | Third round |
|---|---|---|---|
| From the start | 49 | 413 | 413 |
| From the start, levelled | 33 | 2,298 | 2,181 |
| From the finish | 11 | 435 | 210 |
| From the finish, levelled | 5 | 575 | 443 |

The rules for plans from their finish hold on plans nobody had seen: half of the differences went. The
levelling rules help less there (5% fewer) than in the cases they were found in (15% fewer). Three
unseen plans went further, by 20 values in all: H-300, H-244 and H-237.

In the 650 older cases 7,948 differences became 5,681. The round asked Project 82 more small questions, of
which 69 are cases now: PL-69 to PL-110 (levelling; PL-96 hangs Project) and FN-01 to FN-40 (from the finish;
FN-16 to FN-27 are left out, their outlines have faults). 312 differences are open in six of them. Eleven
older cases rose, by 122 values in all: H-004 and the probes made from it (PL-28, PL-33 to PL-36, PL-38), H-046,
H-104, H-134 and H-195.

The real plans of 3.16 come out exactly as before, but none of them is scheduled from its finish or was
levelled by Project, so they say nothing about this round's rules.

DF-41, left over from the second round, came back too, and shows what frees the milestone of the one real
plan that 73 answers contradicted. The order of the rows makes no difference (24 orders, all limited). With each
task in its own phase, a milestone held past its Finish No Earlier Than date is **not** limited by its SS
follower, and neither is what comes before it. PlanEngine still limits it (54 differences). One plan can't say
what about the phases does it, so there is no rule yet; this is the first thing to ask Project next (3.21).

Open: H-146 and H-152 (levelled by ID); three tasks that meet when one has a short day (PL-98 to PL-100);
what is left of a started task late in a plan from its finish (H-195, H-112).

### 3.21 A Finish No Earlier Than task inside a summary (24 December 2026)

Fourteen more small questions, DF-42 to DF-55, settle what 3.20 left open. It isn't about milestones, nor about being in
different phases: directly inside an **automatic** summary, an SS or SF follower never limits a task with a Finish No Earlier
Than date, even when both share the summary. At the top level, or inside a manual summary, it limits one that has a link
of its own, on its date as well as past it (6.7). An older test expected a linked task on its date to be free; Project
says otherwise (DF-50, DF-51, H-036 Task 7), so the test was corrected.

The answers also gave the rules for leads (DF-48, DF-49) and for early and late deadlines with several critical paths (DF-52,
DF-53). For plans from their finish they showed that a phase can have slack, though never free slack (DF-54, DF-55; 6.11).

| Values that differ | Before | After |
|---|---|---|
| The 720 older cases | 6,047 | 5,957 |
| The 14 new ones | 842 in the first six | 0 |
| H-201 to H-300 (now a regression check, no longer unseen) | 3,247 | 3,231 |
| Real plans of 3.16 (28 files; five that came with MPPKit are left out, see CLEANROOM.md) | 1,170 | 1,101 |

DF-41 to DF-55 have no difference left, and no older case got worse.

### 3.22 Splits for people with other hours (24 December 2026)

The two tests on files Project wrote had failed since the random plans joined the answer key: the plans hold what the
first 222 files didn't, levelled and split tasks whose people work different hours. Both pointed at one fault. PlanEngine
counted a split on the task's calendar when it read a file, but in each person's own hours, from their own start, when it
used it: H-009's second person on Task 13 was given 13 h 28 min on a day Project gives 3 h. A split now stops everyone at the
same time (SPEC 6.15), when read, calculated and written, as XML and as `.mpp`.

| | Before | After |
|---|---|---|
| Values lost writing the answer key as `.mpp` and reading it back | 75 | 0 |
| Values that differ when PlanEngine opens and recalculates files Project saved | 3,534 | 2,844 |
| Values that differ, all cases from their inputs | 5,957 | 5,958 |

Fourteen of the reopened files came closer (H-143 from 126 values to 5, H-194 from 76 to none); H-082 rose from 7 to 8. From their
inputs, H-009 rose by two and H-104 by one, all peak units on days where levelling already puts a task in another place.
The round trip compares when daily work starts and how much it is; it no longer asks whether a stretch ends in the evening or
the next morning.

The recalculation test asked for no difference at all, which the random plans don't allow yet. It now has the same rule as the main
comparison: `open-recalculations.txt` holds what each file still differs in, and none may get worse. An empty list
stays part of the release gate (section 5).

### 3.23 Run 4: levelling, day by day (24 December 2026)

This round was only about levelled plans. H-201 to H-300 joined the answer key first. They were unseen in 3.20 and are now a regression
check like the others.

Project can level up to a date. `run_project.ps1` now takes one after the flags of a `level` action (`00 2026-04-15`), so a plan
can be levelled again and again, each time a day further. The first day on which PlanEngine differs then shows the one
decision that went wrong, instead of everything that follows from it. Project did this for 30 cases on 633 days. Those results are not
in the repository; the cases they come from are. Three small questions became cases (PL-111 to PL-113).

The rules found are in SPEC 6.10 (what a levelling delay counts from) and 7.1 (written anew in 3.27; the numbers here are those of then):

- **Who stays on a full day,** and that each of the others has its turn before one moves again (points 2 and 13).
- **As Late As Possible tasks never move** (5). Before, they were moved last.
- **What a move may take along,** and that it must change the person's own work (4).
- **Of two tasks that have both moved,** the one that starts first goes on (10 and 12).
- **A shorter day:** where a task goes beside one whose calendar has fewer hours than the person's, and which of the two goes first (13).
- **Within slack,** a task goes up to its late dates (9). What is left of a task under way moves whatever its date (6).

| Values that differ, 835 cases | Before | After |
|---|---|---|
| Levelled, from the start | 6,074 | 4,654 |
| Levelled, from the finish | 794 | 769 |
| Not levelled | 2,320 | 2,320 |
| All | 9,188 | 7,743 |

Day by day, 2,781 task dates were wrong over the 633 days, and 1,973 are now; 192 days are exact instead of 150.

**On plans nobody had seen.** Another 83 random plans, H-301 to H-352 and 31 levelled ones up to H-460, were run in Project at the start of
the round and scored once, after the last change to the engine. H-361, H-376 and H-418 hung at levelling.

| 80 unseen plans, 2,301 tasks | Before | After |
|---|---|---|
| Right start and finish | 84.0% | 85.3% |
| Right dates and slack | 77.5% | 78.9% |
| The 50 levelled: dates | 78.9% | 80.9% |
| The 50 levelled: dates and slack | 70.2% | 72.5% |
| The 50 levelled: plans with every date right | 15 | 21 |
| Values that differ | 3,226 | 3,002 |

Thirteen plans came closer and four went further, by five values in all. The gain is much smaller than in the cases the rules were
found in (8% fewer differences in levelled plans, against 21%), so what is left is mostly rules not found yet. Half of it is in
six plans of the 50.

**Nine older cases rose,** by 144 values. H-192 is most of that (110 to 187): on the 34 days Project was asked about, PlanEngine has as many task
dates wrong as before (153, was 154) and one more day exact, but it parts from Project in another place, and more follows from that. The others are
H-119 (167 to 182; its days went from 94 wrong dates to 43), PL-33 (106 to 122), H-151 (53 to 65), H-165 (20 to 25), H-168 (29 to 32), PL-34, PL-98
and PL-37 (one or two each).

**Files.** Two of the new cases didn't survive being written as `.mpp` and read back. A split read from daily work was counted from
where the first person begins, not from the task's start, so it came out too early where everyone on the task starts later (H-256 Task 11).
Opening Project's own XML had the same fault. A stop in an `.mpp` file also began the evening before the one in the XML (H-239). Files Project wrote,
opened and recalculated: 4,208 values differed, now 3,352, and none of the 651 files got worse.

**Speed.** Levelling 5,000 tasks takes 45 ms (42 before the round), rescheduling them 10 ms as before. The real plans of 3.16 come out as before.

**Open,** for the next round:

- **Three or more tasks passing one another** where some have a shorter day (H-004, PL-28, PL-33 to PL-38: 882 values). PlanEngine
  moves one task up to 66 times and ends months later than Project, which settles after a few moves. In Project a task that has moved
  holds its place against newcomers with more people. This needs small questions with three tasks.
- **With splitting on,** where a stop ends beside others whose load changes during the day (PL-98 to PL-100, H-143, H-151). Ending each step where
  the load changes brings H-143 from 120 to 49 and H-151 to 16, but breaks PL-111 and PL-113.
- **Plans from their finish:** H-231, H-237, H-034 and H-190 differ before they are levelled, where links win and work is under way. That is a
  question of scheduling, not levelling.
- **The plans scored here** can join the answer key. H-315, H-313, H-399, H-359, H-425 and H-431 hold half of what differs in the levelled ones.

### 3.24 Run 5: dates before levelling (25 December 2026)

The dates of plans that are not levelled came first this time. More plans need them right than are ever levelled, and a wrong date before
levelling also spoils what levelling does with it. The 80 plans scored in 3.23 and three that hang at levelling joined the answer key first.

**A new permanent check.** `Conformance/opened/` holds every plan as Project had it right after opening, before any edit or levelling. The
tests now recalculate those too (`testRecalculatesPlansAsProjectOpenedThem`), and `open-as-opened.txt` holds what may still differ. It shows a
wrong rule for dates by itself, where the other two lists mix it with progress, edits and levelling.

The rules found are in SPEC 6.3 to 6.7, 6.11, 6.13 and 7:

- **Late dates and slack:** what a chain ends with where only SS and SF links follow, or a summary's successors, a deadline or a date that
  dates win over (6.7).
- **Pinned tasks:** which late dates count after the first round, for tasks held to a date, already late or under way (6.4).
- **Tasks under way:** how long a stop lasts, what a wait does to a fixed duration or a milestone, and that all of the wait counts at once when
  a task gets under way (6.5).
- **From the finish:** which tasks have room to go to their early dates, and what comes before them (6.11).
- **People without work** on a task others work on don't decide when it starts or ends (6.13).

| Values that differ | Before | After |
|---|---|---|
| The 835 older cases, not levelled | 2,320 | 1,140 |
| The 835 older cases, levelled from the start | 4,654 | 4,209 |
| The 835 older cases, levelled from the finish | 769 | 507 |
| **The 835 older cases, all** | **7,743** | **5,856** |
| All 1,113 cases, with the plans added in this round | 16,634 | 13,212 |
| 879 plans as Project opened them | 3,735 | 1,550 |
| 929 files Project wrote, recalculated | 7,164 | 4,919 |

Of the plans as opened, 633 match in every value (554 before), and of the files recalculated 598 (511).

**On plans nobody had seen.** Another 200 random plans, H-461 to H-660, were run in Project; H-544 and H-568 hung. Each group was scored once,
before any rule was drawn from it, and only then used to find more rules. The last group is the fairest measure of the round:

| Right start and finish | Plans | Before | After |
|---|---|---|---|
| H-461 to H-510 | 50 | 88.0% | 88.9% |
| H-511 to H-560 | 49 | 93.0% | 93.2% |
| **H-561 to H-660** | **99** | **89.8%** | **91.5%** |

| H-561 to H-660, 3,091 tasks | Before | After |
|---|---|---|
| Right dates and slack | 82.6% | 86.4% |
| Plans with every date right | 57 | 68 |
| Plans with every value right | 22 | 34 |
| The 59 not levelled: dates | 96.5% | 98.1% |
| The 59 not levelled: dates and slack | 92.8% | 96.3% |
| The 59 not levelled: plans with every date right | 43 | 51 |
| The 40 levelled: dates | 80.1% | 81.8% |
| The 40 levelled: dates and slack | 67.9% | 72.1% |
| Values that differ | 3,225 | 2,661 |

All 200 then joined the answer key.

**Real plans.** 28 private plans (14,904 tasks) were compared as in 3.16, on their starts and finishes: 58 tasks differ, 99.6% are right. The
58 are in three files that look as if another program calculated them, with dates that don't follow from their own links and constraints. The
other 25 match on every start and finish. Over all fields, 1,101 values differed before and 1,084 do now; none got worse.

**What rose.** Of the older cases, H-034 (125 to 130) and H-104 (29 to 34); 119 others came closer. In H-104 one early start was wrong
before and is right now, and levelling, which goes by it, now picks another task. Of the plans added in this round, seven differ more than with the
engine before it, by 82 values in all: H-571 and H-419 most (27 and 25), both levelled. None of the older plans differs more as opened.

**Files.** A stop in a task's daily work was read as ending before the days off of the only person at work then (H-405).

**Speed.** In the same session, rescheduling 5,000 tasks went from 10.0 to 8.8 ms on average and levelling them from 46.7 to 45.1 ms. The engine
no longer copies whole tasks while it schedules, and no longer searches all calendars for each person. The second matters in plans where people
have calendars of their own: 5,000 tasks for 500 people went from 35 to 18 ms, and 483 of the random plans in one (15,154 tasks) from 740 to 111 ms.

**Open,** for a next round:

- **Three or more tasks passing one another** while levelling, and stops beside others whose load changes, as in 3.23. The answers of
  Project to small questions about them are collected, and no rule is drawn from them yet.
- **Plans from their finish:** what is left are single tasks with a cause of their own (H-329, H-361, H-431, H-496, H-542).
- **Negative slack of manual tasks under way** (H-220 Task 7: -84 hours). PlanEngine gives 0.
- **The duration of some manual tasks:** in 98 of them as opened, Project's Duration is not what its own Actual Duration and Remaining Duration
  add up to (1,097 hours against 24 in one). It comes from its import of XML; their dates are right. PlanEngine gives the sum.
  This is about 128 of the 1,550 values.
- **Scheduling again after an edit.** No plan changes when it is scheduled a second time, but after one edit (a percentage or a longer duration
  on every seventh task, 6,114 edits) 46 change once more at the next calculation; 42 did before. Not asked of Project yet.
- **No result:** H-361, H-376, H-418, H-544 and H-568 hang Project. They count only as opened.

### 3.25 Run 6: Plan View against the same plans (25 December 2026)

This round looked at what an app loses between Project's file and the engine. Plan View keeps plans in a form of its own, so all 879 plans as
Project opened them (24,799 tasks) and the 28 private ones (14,904) were scheduled in Plan View and in PlanEngine by itself:

| Right start and finish | PlanEngine | Plan View before | Plan View after |
|---|---|---|---|
| 879 plans as Project opened them | 99.53% | 98.85% | 99.53% |
| 28 real plans | 99.61% | 99.30% | 99.61% |

After the round the two give the same dates for every task. Three things were missing, and any app that keeps its own copy of a plan has to
pass them on:

- **Manually scheduled summaries:** `isManual` and both given dates, and their own dates afterwards, not those of their subtasks (SPEC 6.9).
- **An assignment's start and finish,** where its work alone doesn't say when it is on (SPEC 5.5).
- **The task that has just got under way:** `Scheduler.schedule(_:justStarted:)` (SPEC 6.5).

**Changes in the engine.** The totals of the three lists stay the same with them:

- **Shared fixed work** lost length when a day off was put inside it: five days for two people came back as four. The dates its assignments had from
  before the edit counted as how far the work was spread. They no longer do where all have one calendar and nobody fills the duration. For people on
  different calendars the old dates still count, because the results can't tell the two cases apart (H-160 Task 32); **[open]**.
- **Indenting under a manual task** keeps the dates it was given, and outdenting again its length. Project was asked nine small questions about
  it (SPEC 6.9).

**Known differences.** The duration of 98 manually scheduled tasks as opened, and of 100 in the results, is not the sum of Project's own Actual and
Remaining Duration (3.24). They are listed in `known-differences.txt`, by task. In eight more results PlanEngine doesn't give that sum either; they stay
open. This alone lowers the open values from 13,212 to 13,112 for the results and from 1,550 to 1,452 for the plans as opened, where 652 plans now match in
every value (633).

**Open,** besides 3.24: the ordinary dates that are still wrong. Of the 117 tasks in the plans as opened, 99 are among the 3,916 in plans scheduled from their
finish (35 plans), and 18 among the 20,883 in the others (13 plans).

### 3.26 Run 7: plans scheduled from their finish (25 December 2026)

After run 5 the wrong ordinary dates were nearly all in plans scheduled from their finish. This run is about those, and about dates after an edit.

**What Project was asked.** 250 new random plans (family H): seeds 661 to 810 as they come, and 100 between 812 and 1390 that are all scheduled from their finish,
without a levelling step. Project's answers to two of them, 770 and 1332, are of no use: after a longer duration one task had no work or length left, and its
assignment was dated months before the plan. They are left out everywhere, which leaves 248. To see which edit moves what, 53 plans with edits were also saved after each edit but the last
(192 files, which stay out of the repository).

**Unseen plans.** 98 of the 248 were compared only once the rules were final. Tasks whose start and finish are both right, before this run and after it:

| | Plans | Tasks | Before | After |
|---|---|---|---|---|
| As Project opened them, from the start | 38 | 1,251 | 99.76% | 99.76% |
| As Project opened them, from the finish | 60 | 1,765 | 93.71% | 99.09% |
| After edits, from the start | 27 | 895 | 96.87% | 99.66% |
| After edits, from the finish | 56 | 1,672 | 85.83% | 89.59% |

**All plans.** The same count over everything in the answer key, except that "after edits" leaves out plans with a levelling step and the small questions:

| | Plans | Tasks | Before | After |
|---|---|---|---|---|
| As Project opened them, from the start | 817 | 24,813 | 99.92% | 99.94% |
| As Project opened them, from the finish | 310 | 7,721 | 95.82% | 99.68% |
| After edits, from the start | 379 | 11,788 | 99.57% | 99.90% |
| After edits, from the finish | 180 | 5,366 | 89.32% | 94.76% |

The 28 real plans (3.16), none of them scheduled from its finish, give the same dates as before.

**What changed.** SPEC 6.11 is rewritten. The main points:

- One rule replaces five about late subtasks and dated tasks: what matters is whether a task *leads to* one that stays at its early dates, through any
  tasks and summaries (point 7).
- What is left of a started task: where it goes for what follows it, for a deadline and after another edit (point 5).
- What a started task holds, and what goes on from there (point 6).
- Finished summaries, SS links to a started task, leads on finish links, and people without work (points 1 and 2).
- In plans from their start: which started tasks a Finish No Later Than date doesn't hold, and a Must Finish On date outside working time (SPEC 6.5).
- Another duration gives no work to someone who has none on the task (SPEC 6.13).

**Counts.** The comparison now calculates once more after the last edit, as the run does. For the plans that were there before, unexplained values went from 13,112 to
12,208 in the results, from 4,828 to 4,062 in files recalculated, and from 1,452 to 871 in plans as opened. The new plans add 4,741, 2,756 and 829.
Eight older plans are further off than before in the results: H-022, H-123, H-240, H-308, H-362, H-431, H-463 and H-611, and FN-40 by one value. In the recalculated files H-112 is (23 values,
now 67): all of it follows from one task that is half an hour off.

**Afterwards.** Files of plans levelled from their finish lost their delays when they were opened, because only positive ones were read. With the
negative ones read (and written), the files recalculated go from 6,823 to 6,456 values; 19 plans are closer and none is further off.

**Open.**

- Edits in plans from their finish. The errors are uneven: in the 56 unseen plans 174 tasks are wrong, 114 of them in six plans, where one wrong task
  moves everything linked to it.
- A partly done task with a person and a material (SPEC 6.11), and one with a fixed duration opened again, when the file doesn't say where it went on (H-986 Task 3).
- In plans as opened: H-008 Task 29, H-085 Task 28, H-129 Task 9, H-205 Task 3, H-216 Task 2, H-244 Task 28 and H-492 Task 2, among others.

### 3.27 Run 8: levelling, step by step (26 December 2026)

The dates before levelling are nearly all right since 3.26. In levelled plans about one task in seven still had a wrong start or finish.

**What Project was asked.** Project can level a stretch of time only. With a stretch that grows moment by moment, it shows the steps it takes on
a day one after the other, person by person. 83 random plans were recorded this way. 84 small plans with several questions each (families TG, TS and TR) were made to settle what the
recordings left open. The recordings, the small plans and the random plans from H-1391 on are not in the repository yet.

**What was wrong.** PlanEngine moved one task at a time past another and then looked at the day again. Project works out a person's day as a whole:
it takes everything off a moment that has to leave it, gives each of those a new place on the day, and goes on from there, before it looks at any other day.
SPEC 7.1 is written anew. The main points:

- **When there is too much to do** at a moment, and who leaves it: at first the worst of all, later only those that come after the last new place, and those that
  have had to leave before (10 and 11).
- **Who goes first** depends on what has been moved already, and a task's own predecessor goes before it (12 to 15).
- **Where it goes:** the next moment another's work ends that day; the finish of another task on a later day; what is left of the day; or the next day (16 to 18).
- **What a move may take along,** and that the day goes back to the moment when a move is refused (4).
- **Stops of several people** and fixed durations that grew are kept while a plan is levelled (6.15 and 6.13).

**On plans nobody had seen.** Tasks whose start and finish are both right. H-1391 to H-1681 were looked at while the rules were being found.
H-1683 to H-1999 were compared once the rules were final:

| Levelled plans | Plans | Tasks | Before | After |
|---|---|---|---|---|
| L, V and PL | 133 | 3,806 | 96.5% | 98.3% |
| H-001 to H-810, from the start | 222 | 7,078 | 85.4% | 91.3% |
| H-001 to H-810, from the finish | 41 | 1,117 | 83.2% | 83.2% |
| H-1391 to H-1681, from the start | 78 | 2,498 | 90.5% | 94.0% |
| H-1391 to H-1681, from the finish | 20 | 627 | 83.3% | 83.3% |
| Unseen: H-1683 to H-1999, from the start | 79 | 2,543 | 81.8% | 87.0% |
| Unseen: H-1683 to H-1999, from the finish | 15 | 421 | 67.2% | 67.2% |
| Unseen, all | 94 | 2,964 | 79.7% | 84.2% |

Among the unseen plans from their start, 46 have every date right (38 before), 134 fewer tasks are wrong, and four plans are further off, by 17 tasks. Half of
what is wrong is in seven of the 79. Looking at the worst of them afterwards gave one more rule: a task that had to leave the day too, or is under way, stops
another's move only as that one's own follower (4). With it the same 94 plans are at 85.0%, those from their start at 87.9%, and nothing else changes.

**Counts.** Unexplained values in the results: 16,949 before, 13,253 now. 82 cases are closer and 17 further off, by 338 values together. Most of
that is H-208 (37 to 165), H-015 (106 to 142), H-607 (9 to 40) and H-239 (111 to 141); then H-113, H-528, H-399, H-026, H-104, PL-34, H-641 and H-540, and
five cases by one value each.

**Files.** The files Project wrote, recalculated, go from 6,456 to 6,196 values: ten are closer, because people with different hours now keep their own stops, and none is further off.
Plans as Project opened them stay as they were.

**Scheduled again.** Of the 12,001 tasks in the levelled plans, 24 get another date when the levelled plan is scheduled once more, in nine plans (4 before); after saving and opening it is 35 (43 before). It
starts with a task whose people work different hours and which was stopped (SPEC 6.15).

**Speed.** In the same session, levelling 5,000 chained tasks takes 54 ms (46 before), and 20,000 take 271 ms (246). Where many tasks want the same person at
once it is faster than before: 300 tasks without links for one person take 0.2 s (1.3), and 5,000 for 20 people 2.9 s (15.8). Rescheduling, reading and writing are as
before. Levelling 3,442 plans with all 48 combinations of options (165,000 runs) never crashes, and none takes over 0.1 s.

**Open,** for a next round:

- **Plans from their finish** are still levelled by the simpler rules of 3.20. The rules found here, the other way round, are the obvious next step.
- **The plans with most wrong dates:** H-604, H-220, H-313, H-474, H-399, H-244, H-556 and H-469, and of the unseen ones H-1837, H-1830, H-1905, H-1949, H-1989 and H-1899. In
  H-1899 a Must Finish On task stays though links win, as in H-208 (Task 1), H-474 (Task 25), H-631 (Task 13) and H-1724 (Task 11); others move.
- **The recorded plans** and the small questions can join the answer key.

### 3.28 Run 9: levelled twice, and PlanEngine's files opened in Project (26 December 2026)

Clearing levelling took the delays away but left the stops levelling had made in tasks under way, and levelling a plan again began with those. And until now nobody
had opened an `.mpp` file PlanEngine wrote in Project and compared its dates.

**What Project was asked.** 16 small plans (U-01 to U-16) and 57 of the random ones were levelled, levelled again, cleared, and levelled on without clearing first, in one session and
again after opening the saved `.mpp` and the saved XML. Then Project did the same with `.mpp` files PlanEngine wrote of 70 of those plans, and opened and saved 1,119 more: the plans of
the answer key as Project had opened them. 452 files Project had saved itself were opened and saved in the same way, to know what it changes by doing so. None of these plans and files is in
the repository.

**What Project does.** Levelling again gives the same plan as the first time (64 of 72 plans). Clearing takes away exactly what levelling did: the stops it made and what it added to
someone's own. A stop that work has got past stays, and so does what is left of a task under way once levelling has gone on from it. Only an `.mpp` file says which stops are levelling's. After opening
XML they all count as someone's own, and stay. The rules are in SPEC 7.1, what a stop keeps in 6.15, and how a file says it in MPP.md 4.3.

| Where Project had levelled | Plans | Tasks with both dates right |
|---|---|---|
| Opened from its `.mpp` | 73 of 73 | 1,732 of 1,732 |
| Cleared | 62 of 72 | 1,669 of 1,710 |
| Levelled again | 37 of 72 | 1,377 of 1,710 |
| Levelled on | 50 of 71 | 1,524 of 1,670 |
| Levelled on, then cleared | 60 of 71 | 1,629 of 1,670 |
| Opened from XML, then cleared | 57 of 70 | 1,572 of 1,634 |

Where PlanEngine had levelled a plan as Project does, clearing is right too (34 of 34 plans). Half of what is wrong after clearing is in two plans: H-220, and H-431, which is wrong before levelling already.
Levelled again is as far off as the first time (3.27).

**What was wrong in the files.** PlanEngine reads its own files back without a fault, so no earlier check showed any of this:

- **Every link lag was lost.** Project read them all as 0. The maps of links and calendars had each other's numbers, and values in the second part of a row had no bit that says they
  are there (MPP.md 3).
- **What was left of a task under way** went on as soon as its links let it. A file has to say that it goes on at a date of its own (task 382).
- **A task with material or money** finished later when its people had time off in it, because their time was counted without that.
- **Resources had no cost,** and levelling's delays stayed when Project cleared them.
- **A plan scheduled from its finish lost levelling's delays.** Its own row in the file has to say as late as possible (MPP.md 3).

| PlanEngine's files opened in Project | First | Now |
|---|---|---|
| 70 levelled plans: tasks with both dates as here | 742 of 1,634 | 1,596 of 1,634 |
| … then cleared in Project | | 1,605 of 1,634 |
| The same plans as Project saved them, written by PlanEngine | 743 of 1,634 | 1,618 of 1,634 |
| 1,119 plans of the answer key | | 33,339 of 33,361 |

Of the 22 tasks missing in the last row 19 have a person and a material. In 14 of those a link puts the finish outside working time, and Project moves such a task in its own file too when it opens it (H-604
Task 27). The other five are in plans scheduled from their finish. Calculating once more changed no date in any of the 1,119. In three plans made for
this, baselines 0 to 10 of tasks, physical % complete, the earned value method and an inactive task came through as they were.

**Where a plan from its finish starts.** Project moves the plan's start with a task that levelling, or what follows it, puts before it, and its As Soon As Possible
tasks go there too (SPEC 6.11). PlanEngine kept the start from before that in 14 of 330 such plans.

**A plan that moved each time.** H-031 finished later whenever it was scheduled again. A task as late as possible now leaves time for what is under way behind it (SPEC 6.7). H-809 does
the same in Project, so it stays.

**Fixed durations.** The files also showed how three kinds of fixed-duration task go on when what they wait for moves. What is left of the people's work waits inside the longer duration (SPEC 6.5). A task
whose finish a link asks for starts early enough for its people to be done by then (6.13); until now its duration could grow each time the plan was scheduled. And a milestone under way keeps
its wait (6.5).

**Counts.** Unexplained values in the results: 13,253 before, 12,956 now, with 20 cases closer. Files Project wrote, recalculated: 6,196 before, 5,733 now, with 22 closer. Plans as Project opened them
stay at 1,700. A few are further off. In H-240 (6 to 9 values), H-431 (189 to 190), H-502 (14 to 24), H-682 (126 to 129) and H-584 (12 to 22 recalculated), all scheduled from their finish, a task that was wrong
already now takes the plan's start along. H-604, one of the worst levelled ones, went from 308 to 310.

**Speed.** As before: with 5,000 chained tasks, reading takes 66 ms, rescheduling 9, writing 39 and levelling 54. Levelling 3,442 plans with all 48 combinations of options never crashes, and none takes over 0.1 s.

**Open:**

- On a manually scheduled task under way Project gives what is done to one person after the other; PlanEngine spreads it evenly (100 people in 48 plans, 320 of the 383 rows in MPP.md 4.3 that
  don't match). Project accepts that, and the dates are the same.
- What a plan doesn't show any more: how far each person had got before a stop that is gone (H-463 Task 24, H-1500 Task 17, H-783 Task 13, H-314 Task 12, H-349 Task 13, H-396 Task 23).
- When someone's own stop is longer than the task's, clearing doesn't know which part of it was levelling's (H-258 Task 18).
- H-220, H-399 and H-604 stay the plans furthest off once levelled.

### 3.29 Run 10: levelling some dates only (27 December 2026)

Levelling could only be for the whole plan. Project's dialog also takes a first and a last day.

**What Project was asked.** 20 plans, four of them scheduled from their finish, were levelled for 16 ranges each: 13 from the plan as it was before levelling, and, once the whole plan was
levelled, two more with clearing first and one without. The recordings of 3.27 say what it does up to one moment after the other, in 108 plans. And the dates typed into the dialog showed which times it gives them. None of these plans is in the repository.

**What Project does** is in SPEC 7.1, *Levelling some dates only*: whole days, and clearing only for the tasks that start in the range.

| | Ranges with every date right | Tasks with both dates right |
|---|---|---|
| Opened, before any levelling | 20 of 20 | 829 of 829 |
| A range, from the start | 200 of 208 | |
| A range, from the finish | 21 of 52 | |
| A range, all | 221 of 260 | 10,392 of 10,777 |
| The whole plan, then a range with clearing first | 37 of 40 | |
| The whole plan, then a range without clearing | 17 of 20 | 814 of 829 |

The last two rows go on from what Project had made of the whole plan where PlanEngine's own result for that was another (TR-113 and the four from their finish). Wherever the dates are right, all 14,658 levelling delays are the
same too. Of the eight ranges from the start that aren't right, five are of TR-113, which is also wrong when levelled whole, and three end at midnight.

| Up to one moment after the other | Moments with every date right | Tasks with both dates right |
|---|---|---|
| Ends of days, small plans (TG, TS) | 298 of 298 | 14,900 of 14,900 |
| Ends of days, TR | 314 of 547 | 20,502 of 21,197 |
| Ends of days, random plans (H, PL) | 701 of 1,946 | 56,699 of 65,644 |
| Moments within a day, small plans | 2,241 of 2,259 | 112,818 of 112,950 |
| Moments within a day, TR | 6,317 of 10,393 | 390,678 of 402,743 |
| Moments within a day, random plans | 581 of 1,640 | 49,915 of 58,393 |

One wrong date stays wrong in every later moment of a recording, so the last column says more.

**Checks without Project.** In 1,084 plans of the answer key, in all three orders, without and with splitting and for single assignments, a range that takes in the whole plan gives what levelling without a range gives. After 19,512
random ranges, nothing that was over before the range had moved, except what follows something in the range through its links.

**Counts.** The unexplained values stay as they were: 12,956 in the results, 5,733 in the files Project wrote, recalculated, and 1,700 in plans as Project opened them.

**Speed.** As before: levelling 5,000 chained tasks takes 52 ms. No range in the random ones took over 0.1 s.

**Open:**

- **From the finish** the simpler rules of 3.20 are right for fewer ranges, as they are for whole plans.
- **Levelling on without clearing, with splitting on** (TR-111, TR-113, TR-117): Project stops some tasks once more than PlanEngine does.
- A range that ends at midnight (8 of 26 moments right) or within a break. The dialog gives neither in a plan with ordinary hours.
- Whether a stop that begins at the very end of the range goes when levelling is cleared for it, and what happens to tasks under way and to manually scheduled ones that start in it.

### 3.30 Recurring tasks made in Project's dialog (26 December 2026)

The Y cases (3.14) never gave a result. This time 19 series were made in Project's Recurring Task Information dialog, driven through its accessibility interface, and saved both as `.mpp` and as XML: every so many days, working
days, weeks and months, by a day of the month and by a weekday, every year by a date and by a weekday, ending after some occurrences or on a date, on weekends, with a calendar of their own, with another duration and with a later
first day. None of these plans is in the repository.

- All 108 dates are the ones `RecurringPattern.days` gives (`testRecurrenceDatesAreAsInProject` has the rules).
- **A day off:** Project doesn't ask, and doesn't change the date of the occurrence's constraint. Meetings for Saturday 9 and Sunday 10 January are not to start before those days and both start on Monday 11 January.
- Project marks the occurrences as recurring too, not only the row above them.
- The pattern of every series is read from the `.mpp` file, and written with the same values (MPP.md 4.10). In 33 other plans it says when the series was first planned, though the plan was moved since.

Five more series on 27 December:

- **Day 31, or 30, of every month** is the last day of a shorter one: Sunday 31 January, Sunday 28 February, 31 March and 30 April. The dialog refuses 29 February as the day of every year.
- **Every working day, with a calendar of the series' own** that works all week: Friday 8 to Monday 11 January, the weekend included.
- Files PlanEngine wrote show their patterns in the dialog as they were meant.

### 3.31 Formulas and roll-ups (27 December 2026)

The F cases (3.7) had one formula each. This time Project was given 1,246 formulas and 41 roll-ups, in 1,287 custom fields of tasks and resources, worked them out in three small plans and saved the values as XML: every operator, every function on
Microsoft's page but `CDec` (which Project refuses) and others of Visual Basic's, named formats, every kind of field as the result, all eight roll-ups, and the value of nearly every field that a task, a resource and the plan have. The plans have summary tasks, a milestone, progress, a
baseline, an inactive task, a manually scheduled one with its dates typed as texts, a deadline, overtime, a material, a cost resource, a calendar of a task's own and days off. `Conformance/formulas` has the plans, and `values.tsv` every value.

`FormulaValuesTests` schedules each plan in PlanEngine, works the fields out and compares every row: 1,200 fields and 12,916 values.

| | Values |
|---|---|
| The same as in Project | 12,563 |
| No value in Project because of a number with a point, or too large for 32 bits, in the formula of a text or date field (SPEC 5.12) | 148 |
| Dates and a duration typed as texts, which PlanEngine doesn't have | 117 |
| Durations and dates past Project's limits, which it gets wrong | 59 |
| Whole numbers of more than 15 digits, and the year 100, joined to a text | 20 |
| `CCur(1)`, which Project shows as money | 8 |
| The last digit of a sum: -960.000000000001 | 1 |

The other 87 fields ask for the clock or the file's name, use a field or a function PlanEngine doesn't have (SPEC 5.12), are too long for the table, or give a text of two lines, which XML changes.

**Other plans.** 7 of the 28 private plans (3.24) have formulas, 56 in all: every one of their 102,872 values is as Project saved it, with the day the plan was last saved as the current date. So are the 260 values in 5 plans that Microsoft Press published for its books.

**Both ways.** PlanEngine wrote 13 formulas and 7 roll-ups into a new file, over another one and as XML. Project had them all, and worked out the values again as it opened the files. In a field whose formula isn't for summary tasks it left theirs alone.

**Rules this round changed**

- An inactive task's free slack is counted like any other's: 25.5 days where nothing follows it (it was 0 here; SPEC 6.8).
- While nothing is performed, a task's and a resource's estimate at completion is what they cost now, and only an assignment's is its budget (SPEC 5.9).
- A task with progress on the way to the midnight before the status date is on schedule (`[Status]` 1).
- Resources' formulas had been worked out on tasks.
- An assignment of a cost resource has a BCWS, BCWP and ACWP of 0, and so has the resource, although its task counts them. 12 of them in a plan with a baseline show it, at 0, 50 and 100 % (SPEC 5.9).

**What a field can hold** (SPEC 5.12): Project was given ever longer texts, formulas and numbers, and ever later dates. A text field has room for 255 characters and a formula for 4,094.

**Open:** outline codes in formulas; numbers between 10^35, which a number field holds, and 3.4 × 10^38, which it doesn't; and `And`, `Or` and `Imp` with nothing on one side, which follow Microsoft's description of Visual Basic.

### 3.32 What follows inactive tasks and phases (27 December 2026)

SPEC 6.12 came from the K cases (3.9), where one inactive task at a time stands between active ones. What a lag other than a percentage does beside one, and an inactive phase, was assumed. Eight more plans were made in Project:

- Two with 30 and 47 tasks: lags of every kind onto and out of inactive tasks, two of them in a row, links onto and out of inactive phases and their subtasks, a phase in a phase, and an active phase with an inactive subtask that something follows.
- Three pairs with 45, 65 and 47 tasks, one of each from the start and one from the finish: inactive phases inside active ones, active phases with nothing active in them, with links, constraints and deadlines, and inactive tasks with each kind of constraint, with deadlines, longer than the plan, and in inactive phases.

| | Tasks with the same early and late dates and slack |
|---|---|
| The first two, before | 39 of 77 |
| The first two, after | 77 of 77 |
| The other six, before | 130 of 314 |
| The other six, after | 313 of 314 |

**Rules this round changed** (SPEC 6.12)

- Out of an inactive task no lag counts. A number of days had counted.
- An inactive phase is a zero-length task to what follows it, like any other inactive one. What followed one had waited for its subtasks.
- The links of the phases above an inactive task are not its own.
- An inactive task after another inactive one goes by that one's own dates.
- Backwards, what follows the subtasks of an inactive phase doesn't hold what comes before the phase.
- An active phase with nothing active in it is a zero-length task of its own. It had gone by its inactive subtasks.
- The plan's finish doesn't hold inactive tasks, and in a plan scheduled from its finish they are placed as late as others, also before the plan's start.
- In a plan scheduled from its finish, a phase that only an inactive task follows stays before that finish. When its subtasks were as late as possible it had moved a hundred years on.

**Counts.** No plan of the answer key and none of the 28 private ones (3.24) has such links, so every number stays as it was: 12,956 unexplained values in the results, 5,733 in the files Project wrote, recalculated, and 1,700 in plans as Project opened them.

**Open:** one free slack. An As Soon As Possible inactive task with an active follower, in a plan scheduled from its finish, has all of its total slack free in Project (20 days in the one such task); PlanEngine says none.

### 3.33 Progress in Project XML (27 December 2026)

PlanEngine's XML of a plan under way lost much of its progress when Project opened it. Ten made-up plans with 123 tasks under way showed it: 71 of these went back to 0 %, and 37 kept their % complete. In seven rounds Project then opened plans written in different ways, with its own XML of the same plans beside them, and saved them again. In the last round it opened all 1,063 results of this repository, as Project had written them and as PlanEngine writes them.

| | Plans | Tasks | As they were, from Project's own XML | From PlanEngine's |
|---|---|---|---|---|
| Something has begun | 828 | 23,178 | 22,840 | 22,676 |
| Nothing has | 235 | 4,120 | 4,062 | 4,060 |

A task is as it was when its start, finish, duration, % complete, stop, resume, actual start and finish, work, cost, actual cost and fixed cost are. Project works a plan out again when it opens one, so its own files don't all come back the same either.

**Rules this round changed** (SPEC 4.7)

- Project takes what assignments have done only if `ProjectExternallyEdited` is 0. Without that it also adds overtime on top of the work, drops levelling delays, and can count a task's cost as a fixed cost once more, in plans in which nothing has begun too.
- Each assignment has its own progress, and materials have theirs by the day.
- A task nobody is on needs a row for nobody. Without one a short task that hasn't begun became a day long.
- The work of the days has to add up exactly, or a finished task ends at 99 %.
- A rest that goes on at a later date than its links ask for needs `ResumeValid`.
- In a plan scheduled from its finish, links don't say when the rest of an elapsed task goes on. Two tasks had been given a wait that they don't have.

**Money.** An amount takes a form of its own (SPEC 4.7), found by trying more than forty. PlanEngine had written no work for it, and Project made 80,000 out of 500. Now all 68 amounts on tasks under way come back right, and what is spent of 44 of them. The other 24 are alone on tasks whose first day is done, and all of them counts as spent: no form kept the amount, what is spent and the task's % complete together. Two forms, with a `Stop` and `Resume` of the money's own, made Project crash. Project's own XML keeps less: the amounts on tasks that haven't begun are lost there too, and of 500 spread over five days it keeps the first day's 100.

**Counts.** Files Project wrote, recalculated: 5,733 before, 5,732 now. The wait in which the rest of a task stands begins right after what is done, over days off of the people on it too (H-082 Task 13). The others stay at 12,956 unexplained values in the results and 1,700 in plans as Project opened them.

**Open**

- PlanEngine holds one progress for a task. Where someone's own differs from it (99 of 12,069 people's assignments, 23 of 1,250 materials), they get the task's.
- A task can have taken the wait of its rest into its duration, and not into the work of its row (31 tasks nobody is on). The plan doesn't say how long that wait is, so all of the duration is written as work, and Project adds the wait to some of them once more.

### 3.34 Levelling and the lowest priorities (28 December 2026)

No case had a task of priority below 100, so nothing showed whether Project treats priority 0 in a way of its own, as it does 1000. 42 small plans (PZ-01 to PZ-42, Project 16.0.20625) ask that: priorities 0, 1, 500 and 1000 beside one another, in the three orders, with and without splitting and individual assignments, within slack only, in phases that have priority 0 themselves, with links and dates, and in plans scheduled from their finish.

It doesn't: priority 0 is levelled like any other, and is only the lowest. PlanEngine had every compared value of the 42 right before it was asked, so no rule changed. The other counts stay as they were in 3.33.

## 4. Fields compared and tolerances

| Item | Fields | Tolerance |
|---|---|---|
| Project | start, finish, cost | exact minute; 0.01 |
| Task | start, finish, duration, early and late start and finish, total and free slack, critical, % complete, actual start and finish, work, cost, actual cost, remaining cost | dates and slack to the minute; work to the minute; money to 0.01 |
| Resource | work, cost, peak units, over-allocated | minute; 0.01; 0.001 |
| Assignment | start, finish, units, work, cost, actual cost | minute; 0.001; 0.01 |
| Phase 1 | BCWS, BCWP, ACWP, SV, CV, CPI, SPI, EAC, VAC, TCPI, BAC on tasks, summaries, assignments, resources and the plan | 0.01; indices 0.0001 |

Tasks and resources are matched by name (the generator makes every name
unique), assignments by task and resource name.

## 5. When PlanEngine is ready for Plan View

All of these, for every phase in scope:

1. Every case in every area has a Project result committed.
2. Pair coverage is 100% in every area.
3. Every difference is either fixed or listed in `known-differences.txt` with
   its reason, and you have accepted each listed one.
4. The 12 items in VERIFICATION.md are closed.
5. Your real plans match on every task's start, finish, work and cost.
6. The engine tests and the conformance comparison pass in CI on the release commit.

## 6. MPPKit as a second opinion (clean room)

MPPKit is AGPL-3.0. PlanEngine is MIT. To keep it that way:

- MPPKit runs only in a separate private repository (`PlanEngine-oracle`) that
  carries the AGPL. It is never a dependency of PlanEngine or Plan View, never
  copied into either, and never shipped.
- The oracle reads the `.mpp` files Project saved in `Conformance/project/`,
  lets MPPKit calculate them, and writes the results as plain values. Only those
  values cross into PlanEngine's repository, as `Conformance/mppkit/`.
- Code in the oracle uses MPPKit's public interface as documented in its README.
  Nobody working on PlanEngine reads MPPKit's implementation, and a difference is
  never fixed by looking at how MPPKit does it: fixes come from Microsoft's
  documentation, Project's results and this specification. Every look at an
  MPPKit file is recorded in CLEANROOM.md.
- Licence questions are for a lawyer; this setup follows the common reading that
  running AGPL software privately and comparing its output does not bring the
  AGPL into separate software.

## 7. Data and cost

- Only generated plans are committed. They contain no real names or data.
- Real plans stay on your machine.
- Comparisons run on macOS runners. They ran on Linux until 25 December 2026, which was cheaper while the
  repository was private. It is public (from 2026-12-20), so standard GitHub-hosted runners are free.
