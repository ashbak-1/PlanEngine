# Conformance: proving PlanKit calculates as Microsoft Project does

PlanKit is ready to ship in Plan View (the App Store app) only when every
calculation it makes has been checked against Microsoft Project, across
combinations of the inputs that affect it, and every remaining difference is
explained and accepted. This document is the plan for that, and the rules.

## 1. The answer key

1. **Microsoft Project is the answer key.** Each test plan is opened in Project,
   calculated, and saved as Project XML. The values Project saves (dates, slack,
   work, cost, earned value, and so on) are the expected results. PlanKit reads
   the same input plan, calculates, and must match.
2. **MPPKit is a second opinion, never the answer key.** MPPKit's README reports
   that its scheduler matches Project's dates on every task in 38 of 47 real
   plans, and every date, late dates included, in 20. Where PlanKit and Project
   disagree, MPPKit's result helps show which rule is involved. Where MPPKit and
   Project disagree, Project wins. Rules for using MPPKit are in section 6.

## 2. How a check runs

```
Tools/conformance/generate.py      writes the test plans and manifest.csv
        │                          (Conformance/inputs/, committed)
        ▼
Microsoft Project + the macro      opens each plan, applies the case's edits
Tools/conformance/                 (progress, a new duration, a new resource,
PlanKitConformance.bas             levelling), calculates, saves .xml and .mpp
        │                          (Conformance/project/, committed: synthetic data only)
        ▼
ConformanceTests (CI, Linux)       PlanKit reads the same input, applies the same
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

### 3.1 Phase 0 factors (calculations PlanKit has today)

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
opens each with PlanKit, recalculates it and compares every value with what
Project saved in the same file. It reports only; it shows how PlanKit handles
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
  rates are per hour in currency units. PlanKit had money in currency units.
- A work resource's per-use cost is multiplied by its units; a material
  resource's is charged once.
- Project writes a cost resource as `Type` 1 with `IsCostResource` 1.
- Project writes `Manual` after `Active`, and `SaveVersion` 14.
- The macro's `FileOpenEx` and `LevelingOptions` arguments work as written.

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

## 5. When PlanKit is ready for Plan View

All of these, for every phase in scope:

1. Every case in every area has a Project result committed.
2. Pair coverage is 100% in every area.
3. Every difference is either fixed or listed in `known-differences.txt` with
   its reason, and you have accepted each listed one.
4. The 12 items in VERIFICATION.md are closed.
5. Your real plans match on every task's start, finish, work and cost.
6. The engine tests and the conformance comparison pass in CI on the release commit.

## 6. MPPKit as a second opinion (clean room)

MPPKit is AGPL-3.0. PlanKit is MIT. To keep it that way:

- MPPKit runs only in a separate private repository (`PlanKit-oracle`) that
  carries the AGPL. It is never a dependency of PlanKit or Plan View, never
  copied into either, and never shipped.
- The oracle reads the `.mpp` files Project saved in `Conformance/project/`,
  lets MPPKit calculate them, and writes the results as plain values. Only those
  values cross into PlanKit's repository, as `Conformance/mppkit/`.
- Code in the oracle uses MPPKit's public interface as documented in its README.
  Nobody working on PlanKit reads MPPKit's implementation, and a difference is
  never fixed by looking at how MPPKit does it: fixes come from Microsoft's
  documentation, Project's results and this specification. Every look at an
  MPPKit file is recorded in CLEANROOM.md.
- Licence questions are for a lawyer; this setup follows the common reading that
  running AGPL software privately and comparing its output does not bring the
  AGPL into separate software.

## 7. Data and cost

- Only generated plans are committed. They contain no real names or data.
- Real plans stay on your machine.
- Comparisons run on Linux runners; only the app builds and screenshots use
  macOS minutes.
