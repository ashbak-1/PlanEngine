# Running the conformance cases in Microsoft Project

This runs every generated test plan through Microsoft Project in one go, so
PlanEngine can be compared with Project (CONFORMANCE.md). It takes about 30
minutes the first time, then a few minutes per run.

## What you need

- Microsoft Project desktop on Windows (Standard or Professional 2016 or later,
  or the Microsoft 365 desktop app). Project for the web can't run macros.
- Permission to run macros in Project. If your organisation blocks macros,
  stop at step 3 and say so; there is a manual fallback.
- The conformance pack: `PlanEngine-conformance.zip` (the `inputs` folder and the
  macro). The plans in it are made up and hold no real data.

## Set up once

1. **Unzip** the pack to `C:\PlanEngine\Conformance\`, so the plans are in
   `C:\PlanEngine\Conformance\inputs\` and `manifest.csv` is in that folder.
2. **Let Project open XML files.** File > Options > Trust Center > Trust Center
   Settings > Legacy Formats: choose **Allow loading files with legacy or
   non-default file formats**. OK.
3. **Macros.** In the same Trust Center, Macro Settings: **Disable all macros
   with notification** is fine (you'll be asked to enable them). If every
   option is greyed out, macros are blocked by policy: stop here.
4. **Show the Developer tab.** File > Options > Customize Ribbon: tick
   **Developer** on the right. OK.
5. **Import the macro.** Developer > Visual Basic. In the editor: File > Import
   File…, pick `PlanEngineConformance.bas` from the pack. It appears under
   *ProjectGlobal > Modules* as **PlanEngineConformance**. Close the editor.
6. **Leave Project's options at their defaults** (File > Options > Schedule and
   Advanced). The comparison assumes Project's defaults, for example
   calculation on, "Split in-progress tasks" on, and "Actual costs are always
   calculated by Project" on. If you have changed any, write down which.

## Run 2 and later: what changed

- **Re-import the macro** (step 5 above): in the Visual Basic editor, right-click
  *PlanEngineConformance* > Remove (don't export), then File > Import File… again.
  The new macro puts back task durations that Project's XML import loses, and
  knows the new actions.
- **Delete the old `project` folder** before running, so no run 1 file is left.
- There are now 226 cases: S, R, L, M and X as before, plus E (earned value),
  K (scheduling extras), V (levelling options), O (overtime and rate tables),
  C (contours, splits, availability), F (custom field formulas) and P
  (inserted projects).
- **Y cases are interactive** (recurring tasks, 6 cases, about 5 minutes).
  Project's macros can't create a recurring task without its dialog, so the
  blank "run everything" leaves them out. Afterwards run the macro again and
  type `Y*` in the second box: for each case it shows what to enter, then opens
  the Recurring Task Information dialog. Enter exactly what it showed and OK.

## Run it without anybody at the keyboard (from run 3's second half)

`Tools/conformance/run_project.ps1` does what the macro does from outside Project, on a
Windows PC with Project installed. Nothing has to be imported and no Project setting changed:

    powershell -NoProfile -ExecutionPolicy Bypass -File run_project.ps1 `
        -Inputs C:\PlanEngine\Conformance\inputs -Results C:\PlanEngine\Conformance\project

- **Close Project first.** The script won't touch an instance it did not start.
- **A plan Project hangs on is left out.** In run 3 `LevelNow` never came back on H-012 and
  Project had to be killed. The script stops Project after 120 seconds without progress
  (`-Stall`), logs the plan as STALLED and goes on in a fresh Project. It also starts afresh after
  any failure, because the three plans after that hang were saved with no work on their tasks.
- **Running it again** picks up what has no result yet; `-Again` runs everything, and
  `-Cases "H-0*,G-001"` some of it.
- **It keeps two more copies of each plan:** `opened\` as Project really had it before the case's
  edits, which shows what the import still changed, and `before\` as it was just before levelling.
- **It repairs more of what the import changes** than macro 2g: the start of a manually scheduled
  task with people on it, and fixed-duration tasks only once everything that moves them is back.
- **It can level up to a date.** Write it after the flags of a `level` action (`00 2026-04-15`). Copies of
  a case with a later date each show how Project got where it did (CONFORMANCE 3.23).
- The six recurring cases (Y) need Project's dialog, so they still need the macro and a person.

## Run 3: the hold-out plans and the recurring tasks

Run 3 is an unseen test. Family **H** is 100 random plans that PlanEngine's
rules were never tuned on: 12 to 50 tasks each, with every constraint type,
several links on one task, plans scheduled from their finish or starting in the
middle of a day, manual tasks, deadlines, baselines, progress, duration edits
and levelling. Family **T** is 9 small plans for rules Project hasn't confirmed yet
(SPEC 6.5), and family **G** is 10 more for rules seen in real plans (CONFORMANCE 3.16).
The first comparison is reported as it comes out, before any
rule is changed, because after that the plans are no longer unseen.

It takes about 15 minutes, 5 of them at the keyboard. The macro is still **2g**,
so if that version is imported there is nothing to import again.

1. Unzip the pack to `C:\PlanEngine\Conformance\`, replacing the `inputs` folder,
   and delete the old `project` folder.
2. Run **RunPlanEngineCases**. The first box's title must say "macro 2g".
   Second box: type `H-001`. Check that the log says it was saved.
3. Run it again. Second box: type `H*`. Leave Project alone until it finishes.
4. Run it again. Second box: type `T*` (9 plans, under a minute): tasks under way whose
   predecessor then moves. Then once more with `G*` (10 plans).
5. Run it again. Second box: type `Y*`, and follow "Run 2g" below (6 cases).
6. Zip the `project` folder and send it. A case the log says failed is fine:
   send the log and the other cases.

## Run 2g: the 6 recurring-task cases (December 2026)

Run 2f's R and E results are in the answer key; its Y results are not
(CONFORMANCE 3.14). Run 2g runs only the 6 Y cases, with macro **2g**. The
input files are unchanged.

1. Delete the `Y-*.xml` and `Y-*.mpp` files from the `project` folder (run 2f's
   Y-001 and Y-002 are there). **Remove every old copy of the macro** and import
   the new `PlanEngineConformance.bas`, as in run 2e's step 2 below.
2. Run **RunPlanEngineCases**. The first box's title must say "macro 2g".
   Second box: type `Y*`.
3. For each case the macro shows the dialog's fields one by one: Task Name,
   Duration, Recurrence pattern, Range of recurrence, Calendar. Press OK; Project
   opens the Recurring Task Information dialog. Enter **exactly** what the box
   showed (the name, the duration in hours, the pattern, the start and the end)
   and press OK.
4. If Project says some occurrences fall on nonworking time, press **Yes** (move
   them). No leaves them out, and Cancel stops the case.
5. The macro checks the task Project made. If the name, duration or number of
   occurrences differs, the log says `the dialog was filled in differently` and
   nothing is saved for that case: run the macro again and type just that case
   (for example `Y-004`).
6. When the log shows 6 saved, zip the `project` folder and send it.

## Run 2f: the 5 cost-resource cases again, E and Y (December 2026)

Run 2e showed Project opens *Travel* as a work resource when the input says
`Type` 1 (CONFORMANCE 3.13). Run 2f's inputs use Project's own encoding. The
steps are those of run 2e below, with the 5 new R files and macro **2f**: the
first box's title must say "macro 2f" and the log `Macro version 2f`. The
macro suggests `C:\PlanEngine\Conformance\inputs`. On the R cases the log should now say *Travel*
opened as resource type 2 and have no `not put back` line for its cost.

## Run 2e: the 5 cost-resource cases, E and Y (December 2026)

Run 2d ran the previous copy of the macro (its log has the old wording), so
its results were set aside (CONFORMANCE.md, 3.12). From run 2e the macro shows
its version on its first box and in `run-log.txt`.

1. Replace the 5 files `R-001.xml`, `R-005.xml`, `R-012.xml`, `R-015.xml` and
   `R-019.xml` in `C:\PlanEngine\Conformance\inputs` with the ones in the pack.
2. **Remove every old copy of the macro.** Developer > Visual Basic. In the
   Project pane on the left, open every project listed (*ProjectGlobal* and any
   open plan) and its *Modules* folder. Right-click each module whose name
   starts with *PlanEngineConformance* (including numbered copies) >
   Remove > No (don't export). Then click *ProjectGlobal*, File > Import
   File…, and pick the new `PlanEngineConformance.bas`. There should now be one
   *PlanEngineConformance* under *ProjectGlobal > Modules*. Close the editor.
3. Run the macro. **The first box's title must say "macro 2e"**; if it doesn't,
   cancel and repeat step 2. Second box:
   `R-001,R-005,R-012,R-015,R-019`
4. Run it again and type `E*` (22 earned value cases, about 2 minutes).
5. Run it again and type `Y*` for the 6 interactive recurring-task cases
   (about 5 minutes; see "Run 2 and later" above).
6. Zip the `project` folder and upload it.

Each run starts with a `probe` line in the log and saves `_probe-cost.xml` and
`_probe-cost-reopened.xml`: a cost resource Project made itself, saved and
opened again. They're not cases; send them with the rest. On the 5 R cases
the log also says which type *Travel* opened as. A line with `not put back`,
`not added` or `not removed` means Project would not take a value; send the
log as usual.

## Run

1. Close any open plans.
2. Developer > Macros, choose **RunPlanEngineCases**, Run.
3. Enter the inputs folder (`C:\PlanEngine\Conformance\inputs`) and OK.
4. Leave the second box blank to run every case except Y, or type case names
   separated by commas (`S-001` or `K-005,K-011`), or a group such as `E*`.
   **Do one case first**, then all, then `Y*`.
5. If Project asks how to open an XML file, choose **As a new project**.
6. When it finishes, a message gives the number of cases saved and failed.

The results are in `C:\PlanEngine\Conformance\project\`: for each case an `.xml`
and an `.mpp` file, plus `run-log.txt`. The inputs are never changed. The log
says, for each case, what the macro put back after import; that is expected.
Each run adds to `run-log.txt`, so one log covers every run.

## Send the results back

Zip the `project` folder and upload it in the Copilot chat. It is checked into
the repository (with your name removed from the XML files' properties, then packed
with `Tools/conformance/results.py pack`), the comparison runs in CI, and you get a report of every difference by case, task
and field.

The `.mpp` files are only for the MPPKit second opinion (CONFORMANCE.md,
section 6). Project stores the author's name in them; if you'd rather not
share that, delete the `.mpp` files before zipping.

## If something goes wrong

- **A case fails**: `run-log.txt` names the case and the step. Send the log;
  the other cases still ran.
- **"Compile error" when the macro starts**: send a photo of the highlighted
  line.
- **Project asks a question on every file**: note the question; the macro may
  need one more option set.
