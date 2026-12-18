# Checking PlanKit against Microsoft Project

The specification marks a few rules **[verify]**: they follow the published
schema or standard practice, but nobody has yet confirmed them against plans
that Microsoft Project saved. Check each one with Project (File > Save As >
XML Format), then record the result here.

How to check: build the plan in Project, save it as XML, open it in Plans, and
compare dates and values. Then save it from Plans and open that file in Project.

| # | Rule (SPEC section) | How to check | Result |
|---|---|---|---|
| 1 | Namespace `http://schemas.microsoft.com/project` is accepted (4.1) | Open a file saved by Plans in Project | Not yet checked |
| 2 | `SaveVersion` 14 is accepted (4.2) | Same file | Not yet checked |
| 3 | A one-off holiday written as exception type 1, period 1 (4.3) | Add a holiday in Plans, open in Project, look at Change Working Time | Not yet checked |
| 4 | Order of base-calendar holidays and a resource's own work week (3.3) | Resource calendar with its own Saturday, base calendar with a Saturday holiday | Not yet checked |
| 5 | Elapsed month is 30 days (2.2) | Task of `1emo` in Project, compare its finish | Not yet checked |
| 6 | `TotalSlack` and `FreeSlack` are in tenths of a minute (4.4) | Save a plan with slack from Project, read the XML | Not yet checked |
| 7 | Cost resource written as `Type` 1 plus `IsCostResource` (4.7) | Add a cost resource in Plans, open in Project | Not yet checked |
| 8 | Percentage lag encoding in `LinkLag` (5.4) | Link with `FS+50%` in Project, read the XML | Not yet checked |
| 9 | ALAP tasks: dates and critical flag (6.4) | ALAP task with slack, compare with Project | Not yet checked |
| 10 | Dates match Project on real plans (6) | Open 5 to 10 real plans saved as XML, compare start and finish of every task | Not yet checked |

Known differences, by design in v1 (SPEC 1 and 6.6): resource calendars do
not move tasks, manual tasks are scheduled automatically, costs are not
recalculated, and plans scheduled from their finish date open read-only.
