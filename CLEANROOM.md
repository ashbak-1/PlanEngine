# Clean-room record

PlanEngine is written from scratch, apart from work under the MIT licence that
[NOTICE.md](NOTICE.md) credits. So far that is what a new `.mpp` file needs before
Project opens it, learnt from pymppwriter, and the order of the elements in Project
XML, taken from Microsoft's schema. Otherwise it is not derived from, and contains no
code, tests, sample files or documentation from, any other project-file library. This
file records how it was made, so the record can be reviewed.

## Process

1. The specification ([docs/SPEC.md](docs/SPEC.md)) was written first and
   committed before any code.
2. The code was written from the specification and the public sources below.
3. Tests use XML fixtures written by hand from Microsoft's published schema,
   plans Microsoft Project saved for this project, and an `.mpp` container made
   up in code. No test file or sample plan comes from another project.
4. Microsoft Project was studied only from outside: Microsoft's documentation, the
   results Project calculates, and the files it saves. Its program files were never
   disassembled, decompiled or debugged.

## Work under the MIT licence

From 2026-12-26, by the owner's decision, work under the MIT licence may be used
here: read, learnt from, copied or translated. Each time:

1. **Check that the licence covers it.** Read first where the project says its code
   and findings come from. An MIT licence can't cover what was translated from MPXJ
   (LGPL), MPPKit (AGPL) or other work with a stricter licence, so that stays off
   limits. If the project doesn't say, ask the owner before opening its code.
2. **Take it from its author,** never from a copy inside MPPKit or another project.
3. **Credit it in the same change:** its copyright line in NOTICE.md, and a row in the
   table below with the commit and what it was used for. Plan View shows the same
   credit in the app, its Help and its website.
4. **Check it against Project,** like every other rule here. The licence says that it
   may be used, not that it is right.

Work under any other licence needs the owner's word first.

## Sources used

| Source | Used for | Licence / status |
|---|---|---|
| Microsoft, *Project XML Data Interchange Schema* (`mspdi_pj12.xsd`) as published on Microsoft Learn and in the `MicrosoftDocs/office-developer-msproject-xml-docs` repository: the Project, Calendars, Tasks, Resources and Assignments element pages | Element names, their order, value meanings (enumerations), units | MIT for the schema, CC BY 4.0 for the text; see NOTICE.md |
| Microsoft Learn element pages in the same repository (SaveVersion, TotalSlack, FreeSlack, LinkLag, LevelingDelay, LevelingDelayFormat, Type, IsCostResource, StandardRate, StandardRateFormat, CostPerUse, Cost, IgnoreResourceCalendar, Exception, ScheduleFromStart) | Units, value meanings and examples added in v1.1 | CC BY 4.0; see NOTICE.md |
| Microsoft Support field reference (for example *Standard Rate (resource field)*) | How Project's rates and costs are meant to work | Public documentation |
| Critical path method (forward and backward pass, total and free float), as taught in standard project-scheduling texts | Scheduling rules | General knowledge, not owned by anyone |
| Serial resource levelling (place tasks in priority order, delay each until its resources fit), as taught in standard project-scheduling texts | Levelling (SPEC 7.1) | General knowledge |
| Howard Hinnant, *chrono-Compatible Low-Level Date Algorithms* ("days from civil", "civil from days") | Converting day numbers to and from calendar dates | Public domain |
| RFC 4180 | CSV quoting | Public standard |
| Microsoft, *[MS-CFB] Compound File Binary File Format*, *[MS-OLEPS] Object Linking and Embedding Property Set Data Structures*, *[MS-OSHARED] Office Common Data Types and Objects Structures* (2.3.7.8), *[MS-OFFCRYPTO] Office Document Cryptography Structure* (2.3.4.10 to 2.3.4.13 and 3.11) and the *Rich Text Format Specification* | The container, document properties, paths, passwords and notes of `.mpp` files | Public documentation |
| Microsoft Learn, *PjField enumeration* | The numbers of most fields in `.mpp` files | CC BY 4.0; see NOTICE.md |
| Files saved by Microsoft Project, compared byte by byte: the same plan before and after one change, and the same plan as `.mpp` and as XML | How `.mpp` files are laid out (docs/MPP.md) | Observation of a program's output. The files are not in this repository |
| The practice plans of Microsoft Press's *Microsoft Project 2010*, *2013* and *2016 Step by Step* (80 `.mpp` files), a free download from microsoftpressstore.com | How versions since 2010 lay out their files | Files saved by Microsoft Project, read only as such. Neither they nor any value from one is in this repository |
| pymppwriter by Kevin McAleer, commit `f1580e98` | Which counters, rows and view state Project checks when it opens a file | MIT; see NOTICE.md |

Where no public source settles a detail (for example the XML element Project
uses for a manually scheduled task), the specification says so and marks the
rule **[verify]**, rather than taking it from another tool.

## Sources deliberately not used

- **MPPKit** (Molch ApS / Henrik Petersen, AGPL-3.0) and **MPXJ** (LGPL): no
  code, tests, fixtures or sample files were used, copied, translated or
  consulted while writing PlanEngine's code, apart from what *Later looks at MPPKit*
  lists below. Neither is a dependency.
- MPXJ's descriptions of the `.mpp` format, which are its source code. What
  pymppwriter learnt from MPXJ about the layout was not relied on: every place and
  meaning in docs/MPP.md was checked against files saved by Project.
- **Projects under the MIT licence that get their reading of `.mpp` files from MPXJ.**
  Two were found on 2026-12-26: mppgo, whose NOTICE says that parts are translated from
  MPXJ, and MPP Viewer for Mac, which reads files with MPXJ itself. Only their readme,
  licence, notice and list of file names were read.

## Disclosure

The specification and code were drafted with an AI assistant (Microsoft
Copilot). Before this project started, in the same conversation, that
assistant read MPPKit's public `README.md`, `Package.swift` and one source
file (`Sources/MPPGantt/GanttLayout.swift`) while answering a question about
refactoring MPPKit. To keep a clear separation:

- No MPPKit code was copied, translated or paraphrased into PlanEngine.
- The one file read, `GanttLayout.swift`, is about chart geometry. PlanEngine's own
  chart geometry was removed on 2026-12-23, so nothing here covers that ground.
- PlanEngine's design choices differ where MPPKit's were seen. For example,
  PlanEngine stores times as whole minutes on a wall clock instead of `Date`,
  its chart axis is in days rather than minutes, hit testing is by row
  arithmetic rather than a spatial index, and the engine is a single module.
- Behaviour that both libraries share (for example, that Project XML dates
  have no time zone, or that critical-path slack is measured in working time)
  comes from the public schema and from standard scheduling practice, and is
  cited to those sources in the specification.

Since 2026-12-23 most of the code has been written by a second AI assistant, Claude
Code: about two thirds of the source, including all of the `.mpp` module. Until
2026-12-19, other Claude Code sessions had read parts of MPPKit's source, including its
scheduler and its file readers and writers, while working on Plan View, which used
MPPKit then. None of those sessions wrote any of PlanEngine. The sessions that did
opened none of MPPKit's source files except `Package.swift`. To replace MPPKit in Plan
View, they read Plan View's own code that called it, and listed the names, types and
default values that code used. On 2026-12-27 a script compared PlanEngine 0.13.0 with
every version of MPPKit that Plan View had held: of 11,585 lines of 30 characters or
more, 65 were the same, never four in a row.

If a stricter separation is required, the specification can be handed to a
developer who has never seen MPPKit, and the code rewritten from it.

### Later looks at MPPKit

| Date | What was read | Why | Effect on PlanEngine |
|---|---|---|---|
| 2026-12-19 | MPPKit's public `README.md` again | To list the calculations MPPKit offers, so the owner could decide which PlanEngine must also provide and verify (docs/CONFORMANCE.md) | Feature scope only. No code, tests or fixtures. Rules still come from Microsoft's documentation and Project's own results. |
| 2026-12-23 | MPPKit's public `README.md`, `Package.swift`, `THIRD_PARTY_NOTICES.md`, `CONTRIBUTING.md` and its list of file names and sizes, by a second AI assistant (Claude Code) | To assess replacing MPPKit in Plan View | None on the rules. The README describes in prose how MPPKit treats progress, float and constraints; no rule is taken from it, and each rule added since cites the Microsoft Project result it comes from. |
| 2026-12-23 | The dates MPPKit calculated for the plans in `Conformance/project`, run privately through Plan View | To compare both engines' accuracy and speed | None. Output values only, not committed here. |
| 2026-12-23 | The 88 `.mpp` plans in MPPKit's test folder, which its author saved with Microsoft Project | As evidence of how Project itself lays files out, next to plans of the owner's own | They are examples of Project's output, read only as such. None is in this repository, nor any value from one. No test, script or note next to them was read. |
| 2026-12-23 | What MPPKit's reader makes of those files, of damaged copies of them, and of files PlanEngine wrote, run privately | A second opinion on which value a changed byte is, and on whether PlanEngine's files can be read | Used to find where to look. Each finding was then checked against files saved by Project. |
| 2026-12-23 | One file written by MPPKit twice, with a task's *Scheduling ignores resource calendars* off and on | No plan at hand had it on | It showed the flag that changes; Microsoft's PjField list gives that field's number (399) that name. To be checked with a file saved by Project. |
| 2026-12-23 and 2026-12-24 | The dates saved in five `.mpp` files that came with MPPKit (three samples, two of them in two versions), which were in the folder of plans compared in CONFORMANCE 3.16 | By mistake: that folder was meant to hold the owner's plans only | None known. None is in this repository, nor any value from one. The changes of 24 December come from plans put to Project (CONFORMANCE 3.21 and 3.22), and the other plans improve by the same amount without these five. They are left out from now on. |
| 2026-12-25 | The dates MPPKit calculated for plans that Project had also calculated, run privately through the last Plan View version that used it | To tell the owner how the two engines compare | None. Output values only, not in this repository. |
| 2026-12-26 | MPPKit's public `README.md` and release notes (0.14.7), by the second AI assistant (Claude Code) | To tell the owner which features MPPKit has that PlanEngine lacks | Feature scope only. The owner chose the features to add. A new session that hasn't read either was given the list, without anything the README says about the file format. |

From 2026-12-19, MPPKit may also be **run** as a second opinion in the separate
private `PlanEngine-oracle` repository, under the rules in CONFORMANCE.md section
6: only its output values cross into this repository, and no difference is
fixed by reading how MPPKit works.

## Third-party code

The engine depends only on the Swift standard library and Foundation. No third-party
source file is in this repository. `MPPWriter.swift` follows findings of pymppwriter, and
`MSPDISchema.swift` the order of Microsoft's schema; both are under the MIT licence and
credited in NOTICE.md.
