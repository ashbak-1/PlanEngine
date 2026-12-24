# Microsoft Project files (`.mpp`)

Microsoft doesn't publish how `.mpp` files are laid out. This is what is known of
those saved by Project 2010 and later, from comparing files Project saved: the same
plan before and after one change, and the same plan as `.mpp` and as XML. It is the
design input for `PlanEngineMPP`. Sources are listed in
[CLEANROOM.md](../CLEANROOM.md). Whole numbers are little-endian; offsets are in
bytes, from 0.

The reader turns a file into the elements Project's own XML has and reads those, so a
value means the same whichever way a plan was saved. What XML has no place for
(tables, the Timeline, the user's document properties) is in `MPPDetails`.

The writer needs a **blank plan** saved by a current version of Project, with a summary
task and two tasks under it, the second linked to the first. It replaces every row and
setting and keeps the blank plan's views, tables and styles.

## 1. The container

An `.mpp` file is an OLE compound file ([MS-CFB]). The root's class is
`74B78F3A-C8C8-11D1-BE11-00C04FB6FAF1`. In it:

| Name | What it holds |
|---|---|
| `   114` (three spaces) | The plan. Project 2007 and earlier use other numbers (`   112`, `    19`); they are refused |
| `   214` | The views, tables, filters and their state |
| `\x05SummaryInformation`, `\x05DocumentSummaryInformation` | Document properties ([MS-OLEPS]); the user's own are in the second one's second section |
| `Props14` | The file's own name (`0x35400008`) and window positions |

A plan with a password has its streams enciphered (or an `EncryptedPackage`); it is refused.

## 2. `Props`: numbered values

`   114/Props`, `   214/Props`, and a `Props` in some tables. A header of 16 bytes
(length less 4 twice, a u32, the count as u16 at 12), then for each value: size,
number and type as u32, the bytes, and one byte of padding when the size is odd. Text
settings (type 0) end with two NUL characters.

The plan's settings are `0x24xxxxx`; those PlanEngine uses are named in `ProjectKey`.
Others that matter:

| Number | What it is |
|---|---|
| 131092 to 131096 | The field maps of tasks, resources, links, assignments and calendars |
| `0x1000000 + n` | Rows in table n, those Project keeps at the front included |
| `0x10000 + n` | Length of the table's `Var2Data` |
| `0x800000 + n`, `0x2000000 + n` | Deleted rows, and unused bytes in `Var2Data` |
| `0x240138C` | The shape of each lookup list's codes: a count; per list its GUID and number of levels, then (3, `.`, 0) as u32 per level and 6 bytes `04 01 00 00 00 00`. The first entry is the top of all lists, with no levels |
| `0x24013C5` | The custom fields with a lookup list, and the field each keeps its choice in |
| `0x24000AE` | Counters of Project 2010. With them later versions number the tasks again; the writer removes it |

n is 1 for tasks, 2 resources, 3 calendars, 4 assignments, 5 links, 8 outline codes.
Project reads only as many rows as these say.

## 3. Tables

`TBkndTask`, `TBkndRsc`, `TBkndAssn`, `TBkndCons` (links), `TBkndCal` and
`TBkndOutlCode` each hold:

| Stream | What it holds |
|---|---|
| `FixedMeta`, `Fixed2Meta` | 16 bytes: `0xFADFADBA`, 4, the number of rows, the length of the data. Then an entry per row |
| `FixedData`, `Fixed2Data` | The rows' values of fixed length, in two blocks |
| `VarMeta` | 24 bytes with the count at 8 and the data's length at 20. Then per value: the row's unique number, where it is in `Var2Data`, the field (u16) and the kind of row (u16) |
| `Var2Data` | Values of any length, each after its length |

An entry of `FixedMeta` has flags (bit 1: deleted), the number of the row's values of any
length in byte 2, where the row is in the data (u32 at 4), and from byte 8 a bit for each
field of the map. The file doesn't say how long entries are: tasks 47 and 92 to 96,
resources 37 and 50 or 51, assignments 34 and 53, the others 10 and 9 or 10. The length
that gives every row a place of its own is the right one.

The first rows can be 16 bytes long, `n | 0xFFFF0000`. They aren't tasks; they are kept.

**Field maps** have 28 bytes per field: the offset (u16 at 4), the field's number (u32 at
12) and its kind (u16 at 20). Offset 65535 is a value of any length. When the offset is
lower than the one before, the second block starts. Kinds `0x0B` and `0x64` are yes or
no, held as the bit with the field's place in the map: first those of `FixedMeta`, then
those of `Fixed2Meta`. A field of the other kinds has a bit there too, in the first block:
whether there is a value. Kind 2 is a u16. Nothing may be assumed about where a field is:
every version moves them.

**Field numbers** are Project's own (`PjField`), less 188743680 for tasks and 205520896
for resources. Those Microsoft doesn't publish are in `Fields.swift`. Two mislead: whether a
task is active is 1332 and whether it is manual 1408, not the numbers with those names.
A manually scheduled summary task has its subtasks' span as start, finish and duration; the
dates it was given, which Project shows and writes to XML, are its early and manual ones.

**Kinds of row** in `VarMeta`: tasks `0x0B40`, resources `0x0C40`, calendars `0x0D40`,
links `0x0E40`, assignments `0x0F40`, outline codes `0x1640`.

## 4. Values

| Value | How it is held |
|---|---|
| Date | Tenths of a minute into the day (u16), then days since 31 December 1983 (u16). All ones is none |
| Date in rates and availability | Tenths of a minute since then (u32). 873100791 (rates) and 873115199 (availability) are "from then on" |
| Duration | Tenths of a minute (u32), with its unit in another field, numbered as in XML |
| Work | Thousandths of a minute (double) |
| Money | Cents (double); rates in currency units per hour |
| Units | Hundredths of a per cent (double) |
| Text | UTF-16 with a closing NUL |
| Notes | Rich text, in single-byte characters |
| GUID | 16 bytes, the first three parts little-endian |

### 4.1 Links

20 bytes: number, from, to (u32), type (u16), lag in tenths of a minute or whole per cent
(u32), the lag's unit (u16). Project 2010 has the last two the other way round. The second
block has three GUIDs: the link's own and those of its tasks.

### 4.2 Calendars

12 bytes: the calendar it is based on (0 or −1 for a base calendar), whose it is (−1 for
nobody) and its number. Project 2010 has the number first. The second block has the GUIDs
of the calendar, of the resource, and of the base. Value 1 is the name and value 8 the
hours, missing when every day is Project's usual one:

- Seven days from Sunday, 60 bytes each: whether the day is as in the base (u16, 1 is
  yes), the number of periods (u16), their starts in tenths of a minute (u16 at 8) and
  lengths (u32 at 20), up to five.
- The number of exceptions (u32), then each: first and last day (u16), how often (u16), a
  number (u16 at 6), whether it was entered by how often (u32 at 8), a day's hours at 12,
  the kind of recurrence (u32 at 72, as `Exception/Type`), what it needs (4 bytes at 76),
  the name's length at 88 and the name, padded to 4.
- The number of work weeks, then each: seven days, first and last day (u16 at 420), a
  number, the name's length at 432 and the name.

A resource and its calendar have the same GUID. Every resource has a calendar of its
own, and so does the one that stands for nobody (0). Project finds calendars by name.

### 4.3 How work is spread

Assignment values 49 (what is left) and 50 (what is done). A header (the number of steps
as u16, where the steps start as u32 at 4, the first step's rate, all the work, all the
time in eightieths of a minute at 24), then a step for each change of pace: the work and
time added up so far, and its rate. A step with no rate is a stop, so these are where
splits and contours are. With no steps, the work goes at one pace; what comes after the
header then means nothing.

Value 87 has the hours worked on the first day with progress: the count (u16), twice the
count, 16, 8 bytes of nothing and the times. Without it Project doesn't take the progress.

A cost resource's assignment has 6 thousandths of a minute of work for each unit of
currency.

### 4.4 Rates and availability

A header, then an entry for each period: 44 bytes for a rate (values 61 to 65, tables A to
E; table A only when there is more than one rate) and 20 for availability (276). A period
ends where the next begins.

### 4.5 Custom fields and lookup lists

A table's own `Props` has them in `0x4400001`: the names, then 88 bytes for each field with
a lookup list. The lists' entries are rows of `TBkndOutlCode`: their number, level and
parent, their GUID and their list's, and the entry's text (value 22), place (23) and
description (8). A task keeps its choice in the field after the code's own: `01 07`, the
entry's number, its GUID and 4 bytes; or `01 04`, all ones and the GUID.

### 4.6 What drives a task

Project shows this in its Task Inspector and checks it when it opens a file.

| Field | What it holds |
|---|---|
| 1250 | Bits: 1 progress, 2 levelling, 4 constraint, 8 predecessor, 16 the project's start, 32 calendar, 64 its subtasks, 128 its summary's constraint |
| 1255 | The moment that decided the start |
| 387 | The start without levelling |
| 377, 380 | Whether it, or a task under it, has assignments; whether it has its own |

### 4.7 Views

`   214/CTable` has the tables with their columns, `CV_iew` the views, `CEdl` how each
sheet last looked. The Timeline's tasks are in XML in view value 47. A sheet's state
(value 6 in `CEdl`) names the file it was saved in (`0x26400031`) and lists the rows it
last drew (`0x26400035`, `0x2640003D`): with rows that aren't in the plan Project doesn't
show the sheet. The writer replaces both.

## 5. What is not read or written

- Formulas and graphical indicators of custom fields; the values they gave are read.
- Hyperlinks, the pattern of a recurring task, and the names given to baselines.
- Fields of Project Server, sprints and boards.
- The dates a task had before levelling. A plan's levelling delays are kept.
- Whether the project summary task is shown: the blank plan decides.
- Views, tables, filters and groups: read as far as `MPPDetails` goes, never written.
- Passwords.

## 6. How it is checked

- Every plan Project saved in `Conformance/project` is written as `.mpp`, read back and
  compared value by value (`RoundTripTests`); a plan with one of everything likewise.
- The tests' blank plan is made up in code (`MadeUpBlank`), as no plan saved by Project
  may be in this repository.
- Damaged files must be refused or read as far as they go, without a trap and without
  running out of memory. Privately, some 200,000 damaged copies of 120 plans were read,
  scheduled, levelled and written.
- Files made from a real blank plan are to be opened in Project before each release
  (CONFORMANCE.md).
