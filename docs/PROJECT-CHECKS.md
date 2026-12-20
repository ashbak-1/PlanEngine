# Microsoft Project checks: step by step

These steps close the open items in [VERIFICATION.md](VERIFICATION.md). Each
check is a tiny plan built in Microsoft Project and saved as XML. PlanEngine then
opens each file and must produce the same dates and values Project saved; each
file becomes a regression test.

## What you need

- Microsoft Project desktop on Windows (Project Professional or Standard 2016 or
  later, or the Project Online desktop client). Project for the web cannot save
  XML, and there is no Mac version.
- About an hour.
- If you use a work copy of Project, check that using it for a personal
  project is allowed.

## Set up once

In a new blank project, before each check:

1. **File > Options > Schedule**
   - New tasks created: **Auto Scheduled** (Project's default is Manually
     Scheduled; every check except C07 needs Auto).
   - Default start time 8:00 AM, default end time 5:00 PM, hours per day 8,
     hours per week 40, days per month 20 (these are the defaults).
2. **Project > Project Information**: Start date **Mon 2 Mar 2026**, Schedule
   from **Project Start Date**, Calendar **Standard**.
3. To save: **File > Save As**, choose **XML Format (\*.xml)**, and use the file
   name given in the check.
4. If Project will not open or save XML, look at **File > Options > Trust Center
   > Trust Center Settings > Legacy Formats** and allow non-default file formats.

For each check, also note what Project shows in the "Record" line. A phone photo
of the screen is fine.

## The checks

### C01: open a file saved by Plans (items 1, 2 and 8)

The file is `office-fit-out.xml`, the sample plan as Plans saves it.

1. **File > Open**, pick XML Format, open `office-fit-out.xml`. If Project asks
   how to open it, choose **as a new project**.
2. Record any message Project shows while opening, word for word.
3. Compare the Gantt Chart with this table, which is what Plans shows:

   | Task | Start | Finish |
   |---|---|---|
   | Site survey | Mon 2 Mar | Tue 3 Mar |
   | Design sign-off | Wed 4 Mar | Fri 6 Mar |
   | Permits approved (milestone) | Fri 6 Mar | Fri 6 Mar |
   | Strip out | Mon 9 Mar | Thu 12 Mar |
   | Electrical rough-in (Ben is on leave 23 to 25 Mar) | Fri 13 Mar | Thu 26 Mar |
   | Partitions | Tue 17 Mar | Tue 24 Mar |
   | Carpet | Wed 25 Mar | Fri 27 Mar |
   | Furniture delivery (manually scheduled) | Thu 26 Mar | Fri 27 Mar |
   | Handover (milestone) | Fri 27 Mar | Fri 27 Mar |

4. **Project > Change Working Time** on Standard: Good Friday (3 Apr 2026) and
   Easter Monday (6 Apr 2026) should be listed as exceptions.
5. **Resource Sheet**: Priya Shah's Std. Rate should be **$95.00/hr**, Carpet
   tiles **$45.00** per m², Council fees a **Cost** resource.
6. **Project > Project Information > Statistics**: record the total Cost (Plans
   shows $25,780.00).
7. Save as **C01-roundtrip.xml**.

### C03: resource work week against a base-calendar holiday (item 3)

1. **Change Working Time**, Standard calendar, Exceptions tab: add "Base
   holiday" on **Sat 7 Mar 2026**, nonworking.
2. **Resource Sheet**: add a work resource **Sam**. Double-click Sam > Change
   Working Time > Work Weeks > Details: make **Saturday** working, 8:00 AM to
   12:00 PM and 1:00 PM to 5:00 PM.
3. Add task **Weekend test**, 3 days. Set its start to **Thu 5 Mar 2026** (this
   adds a Start No Earlier Than constraint, which is fine). Assign Sam.
4. Record: the task's finish date.
5. Save as **C03-resource-week.xml**.

### C04: elapsed month (item 4)

1. Add task **Elapsed month**, duration typed as **1emo**.
2. Record: its finish date and time.
3. Save as **C04-elapsed-month.xml**.

### C05: percentage lag (item 5)

1. Add task **A** (5 days) and task **B** (3 days).
2. Double-click B > Predecessors: predecessor A, type Finish-to-Start, Lag
   **50%**.
3. Record: B's start.
4. Save as **C05-percent-lag.xml**.

### C06: As Late As Possible (item 6)

1. Add **Long** (10 days), **Short** (2 days) and **End** (1 day).
2. Link Long to End, and Short to End (both Finish-to-Start).
3. Double-click Short > Advanced: Constraint type **As Late As Possible**.
4. Add the **Total Slack** and **Critical** columns.
5. Record: Short's start, finish, total slack and Critical value.
6. Save as **C06-alap.xml**.

### C07: manually scheduled task (item 7)

1. Add **Manual task**, then set it to **Manually Schedule** (Task tab).
2. Type Start **Mon 9 Mar 2026** and Duration **3 days**.
3. Save as **C07-manual.xml**.

### C08: rates and money (item 8)

1. **Resource Sheet**: add a work resource **Contractor**, Std. Rate typed as
   **400/d**, Cost/Use **50**.
2. Add task **Install** (2 days), assign Contractor.
3. Add task **Equipment** (1 day), and in the Gantt sheet add the **Fixed
   Cost** column and enter **1234.56**.
4. Record: the Cost of Install and of Equipment.
5. Save as **C08-money.xml**.

### C09: two people, one with a day off (item 9)

1. **Resource Sheet**: add **Alex** and **Bea**. Bea > Change Working Time >
   Exceptions: "Day off" on **Wed 4 Mar 2026**, nonworking.
2. Add task **Pair work**, 3 days.
3. **Resource > Assign Resources**: select Alex and Bea together and click
   Assign once (so both are added at the same time).
4. Switch to **Task Usage** and record: the task's start and finish, and the
   finish of each of the two assignments.
5. Save as **C09-two-people.xml**.

### C10: levelling (item 10)

1. **Resource Sheet**: add **Mia** (Max units 100%).
2. Add **Carpet** (3 days) and **Furniture** (2 days), no links. Assign Mia to
   both. Both start Mon 2 Mar and Mia is over-allocated.
3. **Resource > Leveling Options**: Leveling order **Standard**; untick **Level
   only within available slack**; untick **Leveling can create splits in
   remaining work**. OK.
4. **Resource > Level All**.
5. Add the **Leveling Delay** column. Record: which task moved, its new start,
   and its Leveling Delay.
6. Save as **C10-levelling.xml**.

### C11: scheduling from the finish date (item 11)

1. **Project Information**: Schedule from **Project Finish Date**, Finish date
   **Fri 27 Mar 2026**.
2. Add **Design** (5 days) and **Build** (3 days), link Design to Build.
3. Record: the project start date, and the start and finish of both tasks.
4. Save as **C11-from-finish.xml**.

### C12: real plans (item 12)

Open 5 to 10 real plans in both Project and Plans and compare the start and
finish of every task. Work plans hold company information: do not commit them to
this repository. Compare them on your own machine, or share only plans you are
allowed to share.

## Sending the results

Upload the `C01` to `C11` XML files in the Copilot chat, with what you recorded
for each check. They are turned into tests under `Tests/PlanEngineTests/Project/`,
any differences are fixed in the engine, and VERIFICATION.md is updated with
the outcome.
