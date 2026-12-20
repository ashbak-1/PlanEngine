# Checking PlanEngine against Microsoft Project

The specification marks some rules **[verify]**: they follow the published
schema or standard practice, but nobody has yet confirmed them against plans
that Microsoft Project saved. Some were settled from Microsoft's own
documentation; the rest need Project itself.

How to check the open ones: build the plan in Project, save it as XML
(File > Save As > XML Format), open it in Plans, and compare dates and values.
Then save it from Plans and open that file in Project. The step-by-step script,
check by check, is [PROJECT-CHECKS.md](PROJECT-CHECKS.md). The full
comparison with Project, over generated combinations of inputs, is
[CONFORMANCE.md](CONFORMANCE.md).

## Settled from Microsoft's documentation

| Rule (SPEC section) | Source | Outcome |
|---|---|---|
| Namespace `http://schemas.microsoft.com/project` (4.1) | Microsoft Learn, SaveVersion element page, example | Confirmed |
| `TotalSlack` and `FreeSlack` in tenths of a minute (4.4) | Microsoft Learn, TotalSlack and FreeSlack element pages (9600 = 2 days of 8 hours) | Confirmed |
| Resource `Type` values (4.7) | Microsoft Learn, Type element (multiple parents): 0 material, 1 work, 2 cost; the Resources schema (mspdi_pj12.xsd): 0 and 1 only, cost resources marked by `IsCostResource` | Confirmed by Project run 2e's probe (CONFORMANCE 3.13): Project saves a cost resource as `Type` 0 with `IsCostResource` 1 and opens it as cost; given `Type` 1 or 2 it opens a work resource. PlanEngine writes `Type` 0 since run 2f. |
| `LevelingDelay` value is in the unit of `LevelingDelayFormat` (4.4) | Microsoft Learn, LevelingDelay element page: 3 days written as `3` with format 7 | Followed, still worth checking in Project |

## Still to check in Microsoft Project

| # | Rule (SPEC section) | How to check | Result |
|---|---|---|---|
| 1 | `SaveVersion` 14 is accepted (4.2) | Open a file saved by Plans in Project | Confirmed by Project run 1: 114 generated files opened; Project 16 writes 14 itself |
| 2 | A one-off holiday written as exception type 1, period 1 (4.3) | Add a holiday in Plans, open in Project, look at Change Working Time | Not yet checked |
| 3 | Order of base-calendar holidays and a resource's own work week (3.3) | Resource calendar with its own Saturday, base calendar with a Saturday holiday | Not yet checked |
| 4 | Elapsed month is 30 days (2.2) | Task of `1emo` in Project, compare its finish | Not yet checked |
| 5 | Percentage lag encoding in `LinkLag` (5.4) | Link with `FS+50%` in Project, read the XML | Confirmed by Project run 2: `LinkLag` is the percentage itself (50 for 50%), `LagFormat` 19; PlanEngine's earlier guess of tenths was wrong and is fixed |
| 6 | ALAP tasks: dates and critical flag (6.4) | ALAP task with slack, compare with Project | Not yet checked |
| 7 | `Manual` element name and position (4.4) | Make a task manual in Project, save as XML, read the XML | Confirmed by Project run 1: Project writes `Name`, `Active`, `Manual` in that order and reads `Manual` after `Name` |
| 8 | Rates stored per hour, money in currency units, not cents (4.7) | Resource at $400/day, task with $1,234.56 fixed cost, read the XML | Run 1: rates per hour confirmed; money is in **cents**, not currency units. Fixed in PlanEngine 1.2 |
| 9 | Resource calendars: a task with two people finishes when the later one does (6.6) | Two resources, one with a day off, compare finish dates | Confirmed by Project run 2: R-014 (one person on leave) finished with the later person, and *Scheduling ignores resource calendars* counts only on a task with its own calendar (run 2b, R-004) |
| 10 | Levelling result on a simple over-allocation (7.1) | One person on two parallel tasks, Level Resources in both, compare | Not yet checked |
| 11 | Scheduling from the finish date (6.11) | Plan with a fixed finish, compare start and task dates | Not yet checked |
| 12 | Dates match Project on real plans (6) | Open 5 to 10 real plans saved as XML, compare start and finish of every task | Not yet checked |

## Known differences, by design

Overtime, variable rates and cost rate tables B to E are not calculated;
levelling never splits a task; recurring tasks are not created. Percentage
lags, inactive tasks and multiple critical paths are calculated since phase 2
(SPEC 5.4, 6.7, 6.12).
