# Running the conformance cases in Microsoft Project

This runs every generated test plan through Microsoft Project in one go, so
PlanKit can be compared with Project (CONFORMANCE.md). It takes about 30
minutes the first time, then a few minutes per run.

## What you need

- Microsoft Project desktop on Windows (Standard or Professional 2016 or later,
  or the Microsoft 365 desktop app). Project for the web can't run macros.
- Permission to run macros in Project. If your organisation blocks macros,
  stop at step 3 and say so; there is a manual fallback.
- The conformance pack: `PlanKit-conformance.zip` (the `inputs` folder and the
  macro). The plans in it are made up and hold no real data.

## Set up once

1. **Unzip** the pack to `C:\PlanKit\Conformance\`, so the plans are in
   `C:\PlanKit\Conformance\inputs\` and `manifest.csv` is in that folder.
2. **Let Project open XML files.** File > Options > Trust Center > Trust Center
   Settings > Legacy Formats: choose **Allow loading files with legacy or
   non-default file formats**. OK.
3. **Macros.** In the same Trust Center, Macro Settings: **Disable all macros
   with notification** is fine (you'll be asked to enable them). If every
   option is greyed out, macros are blocked by policy: stop here.
4. **Show the Developer tab.** File > Options > Customize Ribbon: tick
   **Developer** on the right. OK.
5. **Import the macro.** Developer > Visual Basic. In the editor: File > Import
   File…, pick `PlanKitConformance.bas` from the pack. It appears under
   *ProjectGlobal > Modules* as **PlanKitConformance**. Close the editor.
6. **Leave Project's options at their defaults** (File > Options > Schedule and
   Advanced). The comparison assumes Project's defaults, for example
   calculation on, "Split in-progress tasks" on, and "Actual costs are always
   calculated by Project" on. If you have changed any, write down which.

## Run

1. Close any open plans.
2. Developer > Macros, choose **RunPlanKitCases**, Run.
3. Enter the inputs folder (`C:\PlanKit\Conformance\inputs`) and OK.
4. Leave the second box blank to run every case, or type one case name, such
   as `S-001`, to try a single one first. **Do one case first**, then all.
5. If Project asks how to open an XML file, choose **As a new project**.
6. When it finishes, a message gives the number of cases saved and failed.

The results are in `C:\PlanKit\Conformance\project\`: for each case an `.xml`
and an `.mpp` file, plus `run-log.txt`. The inputs are never changed.

## Send the results back

Zip the `project` folder and upload it in the Copilot chat. It is checked into
the repository (with your name removed from the XML files' properties), the
comparison runs in CI, and you get a report of every difference by case, task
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
