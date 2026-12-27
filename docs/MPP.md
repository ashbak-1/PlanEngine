# Microsoft Project files (`.mpp`)

Microsoft doesn't publish how `.mpp` files are laid out. This is what is known of
those saved by Project 2010 and later, from comparing files Project saved: the same
plan before and after one change, and the same plan as `.mpp` and as XML. It is the
design input for `PlanEngineMPP`. Sources are listed in
[CLEANROOM.md](../CLEANROOM.md). Whole numbers are little-endian; offsets are in
bytes, from 0.

The reader turns a file into the elements Project's own XML has and reads those, so a
value means the same whichever way a plan was saved. What XML has no place for is on the
plan if it belongs to a row (how a task recurs, the screen tip of a link), and in `MPPDetails`
otherwise (tables, the Timeline, the user's document properties, the resource pool, whether
the file has a password).

The writer needs a **blank plan** saved by a current version of Project, with a summary
task and two tasks under it, the second linked to the first. It replaces every row and
setting and keeps the blank plan's views, tables and styles. It can also **save over a
file** of any version since 2010, which then keeps its own (section 5).

## 1. The container

An `.mpp` file is an OLE compound file ([MS-CFB]). The root's class is
`74B78F3A-C8C8-11D1-BE11-00C04FB6FAF1`. In it:

| Name | What it holds |
|---|---|
| `   114` (three spaces) | The plan. Project 2007 and earlier use other numbers (`   112`, `    19`); they are refused |
| `   214` | The views, tables, filters and their state |
| `\x05SummaryInformation`, `\x05DocumentSummaryInformation` | Document properties ([MS-OLEPS]); the user's own are in the second one's second section |
| `Props14` | The file's own name (`0x35400008`), window positions, how the file is protected (1.1) and which resource pool the plan uses (4.11) |
| `MsoDataStore` | Custom XML other programs put there; not looked at |

### 1.1 Files with a password

The container of a protected file stays as it is, and so does `Props14`, which says how it is protected:

| Number | What it is |
|---|---|
| `0x35400000` (a byte) | 1: the file takes a password to open. 2: Project asks for another one before it saves over the file. 4: Project suggests opening it read-only |
| `0x35400004` | With 1: the cipher, and the key as the password opens it. This is the `EncryptionInfo` of [MS-OFFCRYPTO] 2.3.4.10: 4, 4 (u16 each), `0x40` (u32) and XML |
| `0x35400005` | With 2: what Project checks the other password by, 40 bytes. How isn't known |

The password is checked and gives the key as in 2.3.4.11 and 2.3.4.13. Project takes AES with a
key of 256 bits, SHA-512 and 100,000 rounds. It takes passwords of up to 31 characters and can't
open a file with a longer one, so the writer refuses those (`passwordTooLong`); it counts them in
UTF-16. An Office package is then enciphered as a whole (`EncryptedPackage`), but Project does it
for each table of `   114` and `   214`:

- **`FixedData`, `Fixed2Data` and `Var2Data`** begin with their length (u64). Then come pieces of
  4,096 bytes, each enciphered by itself. The last one is filled up to a whole block of 16, with
  anything. In `FixedData` and `Fixed2Data` every byte is XORed with `0xFE` first.
- **The start value** of a piece (2.3.4.12) is the hash of `keyData`'s salt, the number of the
  piece from 0 (u32), the number of the table (u16) and that of the stream (u16): 1 `FixedData`,
  3 `Var2Data`, 4 `Fixed2Data`.
- **`Props`**, the plan's, the views' and each table's, isn't enciphered, but every byte is XORed
  with `0xFE`.
- **All the rest** can be read without the password: `FixedMeta`, `Fixed2Meta`, `VarMeta`, macros
  (`CVba`), what is embedded in a chart (`CEdl/2640003a_…`), and the document's properties with its
  title and author. An empty stream stays empty. No protected plan with an `MsoDataStore` was seen;
  the writer leaves that readable, too.

The tables' numbers: `TBkndTask` `0x14`, `TBkndRsc` `0x15`, `TBkndCal` `0x16`, `TBkndAssn` `0x17`,
as well as a resource pool's `TBkndAssn2`, `TBkndAssn3` and so on, `TBkndCons` `0x18`,
`TBkndOutlCode` `0x19`, `TBkndBoardColumn` `0xD9`, `TBkndSprint` `0xDB`, `CV_iew` `0x23`, `CTable`
`0x24`, `CFilter` `0x26`, `CReport` `0x2A`, `CEdl` `0x40`, `CMap` `0x6B`, `CGrouping` `0xA2` and
`CDrawing` `0xD0`. The other tables (`TBkndLabel`, `TBkndLabelAssociation`, `TBkndChecklistItem`,
`TBkndConversation` and `TBkndAttachment`) are empty in every plan seen, so theirs aren't known. If
one isn't empty it isn't opened. It stays in a file that is saved over with the same password and so
the same key; any other file with one can't be protected.

Every file the writer protects gets a key of its own. A password typed with accents apart from
their letters is put together first (NFC); the reader then tries it as it was typed, too.

## 2. `Props`: numbered values

`   114/Props`, `   214/Props`, and a `Props` in some tables. A header of 16 bytes
(length less 4 twice, a u32, the count as u16 at 12), then for each value: size,
number and type as u32, the bytes, and one byte of padding when the size is odd. Text
settings (type 0) end with two NUL characters.

The plan's settings are `0x24xxxxx`; those PlanEngine uses are named in `ProjectKey`.
Others that matter:

| Number | What it is |
|---|---|
| 131092 to 131097 | The field maps of tasks, resources, calendars, assignments, links and outline codes |
| `0x1000000 + n` | Rows in table n, those Project keeps at the front included |
| `0x10000 + n` | Length of the table's `Var2Data` |
| `0x800000 + n`, `0x2000000 + n` | Deleted rows, and unused bytes in `Var2Data` |
| `0x30000 + n`, `0x400000 + n`, `0x40000 + n` | How many fields the table's map has, and how long a row's values of fixed length are in its first and second block |
| `0x2400000`, `01`, `05`, `08`, `09`, `0C`, `0D` | Copies of the document's company, manager, comments, title, subject, author and keywords. Files that began in an older version have them all, others only the title |
| `0x240003E`, `0x240003F` | The first and the last date levelled, in a plan levelled for some dates only. Project's dialog stores the first with the default start time and the last with the default finish time |
| `0x24013AE` | The baseline for earned value: 1 for the first, n + 11 for baseline n |
| `0x240138C` | The shape of each lookup list's codes: a count; per list its GUID and number of levels, then (3, `.`, 0) as u32 per level and 6 bytes `04 01 00 00 00 00`. The first entry is the top of all lists, with no levels |
| `0x24013C5` | The custom fields with a lookup list, and the field each keeps its choice in |
| `0x24013C2`, `0x2401393`, `0x24013BD` | The GUID of the project's calendar, and the name and GUID of the one Project made for the baselines, if it did |
| `0x24000AE` | Counters of Project 2010. With them later versions number the tasks again; the writer removes it |

n is 1 for tasks, 2 resources, 3 calendars, 4 assignments, 5 links, 8 outline codes.
Project reads only as many rows as these say. `   214/Props` has the same for its own
tables: 1 is `CV_iew`, 2 `CFilter` and 7 `CEdl`.

## 3. Tables

`TBkndTask`, `TBkndRsc`, `TBkndAssn`, `TBkndCons` (links), `TBkndCal` and
`TBkndOutlCode` each hold:

| Stream | What it holds |
|---|---|
| `FixedMeta`, `Fixed2Meta` | 16 bytes: `0xFADFADBA`, 4, the number of rows, the length of the data. Then an entry per row |
| `FixedData`, `Fixed2Data` | The rows' values of fixed length, in two blocks |
| `VarMeta` | 24 bytes with the count at 8 and the data's length at 20. Then per value: the row's unique number, where it is in `Var2Data`, the field (u16) and the kind of row (u16) |
| `Var2Data` | Values of any length, each after its length |

An entry of `FixedMeta` says in byte 0 what the row is, in byte 2 how many values of any
length it has, where it is in the data (u32 at 4), and from byte 8 has a bit for each field
of the first block. One of `Fixed2Meta` has the same for the second. With n fields in its
block, an entry is 8 + n / 8 + 1 bytes long: in a current version tasks have 47 and 96,
resources 37 and 51, assignments 34 and 53, calendars and outline codes 10 and 10, and
links 10 and 9.

| Byte 0 | The row is |
|---|---|
| 0 | A task, a resource and so on. It has all the values of fixed length its map has, one after another, so one can be made up for any version: in a current one tasks have 202 and 64 bytes, in Project 2010 206 and 64 |
| 2, 6 | Deleted. Its data can still be there |
| 4 | A place without a row: one Project keeps at the front, or a blank line of a sheet |

The rows of every table, blank lines among them, are **in the order of their unique
numbers** in all 667 plans Project saved. It reads others as well and keeps their order, but
a closed summary task that comes after a row with a higher number is open then, with its
subtasks still hidden.

The **places at the front** are 16 bytes long: their number, 0xFFFF (u16 at 2) and zeros.
Tasks, resources and outline codes have three, calendars four, links and assignments none.
They are kept.

A **blank line** of the tasks or the resources has its unique number at 0, its ID at 4 and at
8 the number that puts it in order (a double), wherever the map has those, and 64 zeros in
the second block. How far its data goes on doesn't say anything. Some blank lines aren't in
the file at all: there is only a gap in the ID numbers, which Project keeps.

In a plan that takes its resources from a pool, the second block of the resources, the
calendars and the outline codes can state more rows than it has entries for. Those rows are
gone; their data is still there, before that of the others.

The plan has a row of its own among its tasks, with the number and ID 0: its dates, its cost
and its % complete, in which tasks that aren't active don't count. Its constraint says which
way the plan is scheduled: as soon as possible, or as late as possible (1) from its finish.
Where that doesn't agree with the plan's settings (`0x2400004`), Project takes the plan for one
that was just turned round, works it out anew and clears its levelling delays
(CONFORMANCE.md 3.28). Field 201 is 0x80 there, also with progress.

**Field maps** have 28 bytes per field: the offset (u16 at 4), the field's number (u32 at
12) and its kind (u16 at 20). Offset 65535 is a value of any length. Kinds `0x0B` and
`0x64` are yes or no. Kind 2 is a u16. Nothing may be assumed about where a field is: every
version moves them. The few fields that only Project 2010 has are 101 of tasks (the same as
Resume) and flag 396 (the duration is an estimate).

The map has the fields of the first block, then those of the second. The second starts at
the value whose offset is lower than the one before, or at the flags right before it: in a
current version after 305 fields of a task, 225 of a resource, 205 of an assignment, 9 of a
calendar, 8 of a link and 10 of an outline code. A field's bit has its place in its own
block, counted from there and not from the next whole byte.

The bit of a yes or no is its value. That of any other field says whether the row has a
value, in the second block as in the first: on for one of fixed length, and for one of any
length when there is one. Project takes a value without its bit for missing: it opened links
written that way with a lag of 0. In 513 plans Project saved, all of 330,118 values have
their bit and nothing else does. A few assignments in older plans have value 50 or 667
without it; those are good.

**Field numbers** are Project's own (`PjField`), less 188743680 for tasks and 205520896
for resources. Those Microsoft doesn't publish are in `Fields.swift`, with the flags that
are on in every row and whose meaning isn't known.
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
(u32), the lag's unit (u16): fields 0, 2, 5, 7, 9 and 10. Project 2010 has the last two the
other way round, as its map says. The second block has three GUIDs, fields 21 to 23: the
link's own and those of its tasks.

### 4.2 Calendars

12 bytes: the calendar it is based on (0 or −1 for a base calendar), whose it is (−1 for
nobody) and its number: fields 6, 7 and 9. Project 2010 has the number first, as its map
says. The second block has the GUIDs of the calendar, of the resource, and of the base
(27 to 29). Flag 0 says that it is a base calendar, and 34 that it is one of the three
Project comes with. Value 1 is the name and value 8 the hours, missing when every day is
Project's usual one:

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
as u16, where the steps start as u16 at 4, the first step's rate, all the work, all the
time in eightieths of a minute at 24), then a step for each change of pace: the work and
time added up so far, and its rate. The two bytes after the start of the steps can be
anything. A step with no rate is a stop, so these are where
splits and contours are. With no steps, the work goes at one pace. What comes after the
steps the header counts was left there by an earlier save and means nothing; some values
end right after the header.

A step of what is done has 20 bytes: work, rate and time. One of what is left has 28: work,
rate, 4 bytes of nothing, whether levelling made the stop (u32 at 20: 1, or 0 for one
someone made) and time. A stop that is partly someone's own is two steps, their part
first. Clearing levelling in Project takes away the stops marked 1 and no others.

- What is left of an assignment under way never begins with a stop: none of 899 that go on
  later does. The wait is between its Stop (264) and its Resume (24).
- Someone who is done before the others may have a stop at the end, until the others are
  done as well. It means nothing.
- Someone who stops for longer than the task does, because others have work then, has one
  stop. All of it is levelling's when the task's is (H-359 Task 5).
- A task's Stop (100) and Resume (99) are the earliest of its assignments', and a summary's
  the earliest of its subtasks'; one that is finished counts from its finish and one that
  hasn't begun from its start. Neither has them before anything in it has begun.
- A task or summary that has begun has no slack at its start (438), only at its finish (439).

Project works a plan out again from these values when it opens the file, so a wrong time in
one moves the task. They hold in 34,696 of 35,079 rows of 950 files. Of the 383 others 320 are
people on manually scheduled tasks under way:

- **Someone's time** is their working time between their dates, without the stops. On a
  manually scheduled task it is their work over their units, whatever the task's dates; the
  day off it starts on counts (SPEC 6.9).
- **Material** takes the time in which any of the people on the task has time, also those who
  are done, and also on a fixed duration (H-119 Task 6, H-201 Task 17, H-1500 Task 18).
  Without people it is the task's own time, and on a manually scheduled task the longest of
  its people's (H-026 Task 25). Its work is an hour for each unit, parts of one included:
  0.33 units are 19.8 minutes.
- **What is done** goes by one moment for everyone: when the task's time done is over, in the
  time in which any of its people works, or on its own calendar for a fixed duration. Each has
  done what they had time for until then (H-642 Task 13, H-405 Task 8). [open] On a manually
  scheduled task Project gives what is done to one person after the other.
- **A longer duration** under way that took in a wait (SPEC 6.5): its people stop there. The
  row of a material, or the one for nobody, has only the time done and the time after the
  wait, and its Resume says when it goes on (H-604 Task 10, H-1500 Task 17, H-1560 Task 9).
  In a plan scheduled from its finish an elapsed task's links don't say so (H-096 Task 3,
  H-545 Task 10).
- **A task without people** has a row for nobody (resource −65535) with the task's time as its
  work. One that was put on a day off begins on the next working day (H-309 Task 4).
- **Someone with no work**, or a material without units, on a task that lasts has an empty
  value, without a rate or time (H-301 Task 24), and starts and finishes when the task starts,
  or in a plan scheduled from its finish has the task's dates. They have begun and finished
  (flags 41 and 42) once the task is finished.
- **A task that has begun and done nothing** has an empty value 50 and no value 87. Its Stop
  is its start, and its Resume is later where it waits (H-264 Task 6). That goes for everyone
  who starts with the task, whatever they do on it, and money beside them: they have all begun
  (flag 41 on, 42 off). Project takes the task's actual start from there and loses it where
  they haven't. Someone who starts later hasn't begun, and once anything on the task is done,
  neither has anyone else who has done nothing.
- **A material on a milestone** has its units, its work and its cost, and an empty value 49 with
  the rate its units give. When the milestone is reached it has an empty value 50 and flags 41
  and 42, all of the cost is spent and none of the work is done. Project keeps all that when it
  opens a file, though it never makes one itself: with units put on it a milestone gets a
  length of 480 minutes, and the cost goes when one that has a material is marked as reached.
- **A material's units** (7) are its work (8) divided by 6, to the last digit, in all 913 rows
  of Project's own. [open] Where they were one digit off, Project seems to have worked the row
  out again: a reached milestone lost the cost of its material.

These say what levelling did, and why something waits:

| Field | What it says |
|---|---|
| Task 378 | Levelling moved or stopped the task. Without this Project keeps the delay when levelling is cleared, also an earlier start in a plan scheduled from its finish |
| Task 388 | It moved what is left of a task under way: the wait between Stop and Resume is levelling's |
| Task 382 | What is left goes on at a date of its own, which levelling or someone gave it. Without this Project lets it go on as soon as its links allow when it opens the file. It stays on when levelling is cleared. It is off where a link explains the wait, or the task goes on as late as possible in a plan scheduled from its start |
| Task 456, 386 | On and off for a task with stops and for a summary. Many other tasks have them the same way, it isn't known why, and Project shows both alike |
| Assignment 258, 265 | Both: whether any of its stops is levelling's |

Value 87 has the hours worked on the first day with progress: the count (u16), twice the
count, 16, 8 bytes of nothing and the times. Without it Project doesn't take the progress.

**Material used by the day or the week** has that unit of time in field 270 (3 for days, 4 for
weeks, otherwise 0). Its units (7) are then what is used in an hour, and its work is for all
of it.

**Money**, the assignment of a cost resource, has 6 units (hundredths of a per cent) and a
little work that nobody does, over which Project spreads its cost:

| | Work | Rate (652) | Flag 644 | Flag 651 |
|---|---|---|---|---|
| An amount | 6 thousandths of a minute for each unit of currency | 1 | on | on |
| No amount | 0.6 thousandths for each minute it lasts | 0 | off | on |
| An amount on a milestone | none | 1 | on | off |
| No amount, on a milestone | none | 0 | off | off |

The rate has the layout of a resource's (4.4). That of an amount ends with its time: after the
working minutes from its start to its finish, stops among them, counted from 1 January 1984.
Then comes one of 0. Project spends nothing after the end, so one that comes too early loses
some of the amount when the plan is worked out again; one that comes late does no harm. A rate
of 0 has no end, nor has one on a milestone or of a resource whose cost is due at the start or
at the end. People and material have a rate of 0 here, or none.

- **By itself**, or beside other money, it goes with the task's progress.
- **Beside people or material** nothing of it is spent, however much of the task is done, until
  someone types an actual cost. Its Stop and Resume stay at its start, and they don't count
  for the task's.
- **Its marks** (81) say what was typed on it: 0x4000 an actual cost, 0x10000 a % complete,
  0x100 a start and 0x1000 a delay.
- **On a summary task** it has a progress of its own, as people have there. How Project works
  that out isn't known [open]: with the task set to 40% they were at 26.7%.
- **Its time** is the task's duration from the task's start, in the working time of the task or
  the plan and not in its people's. It stops where the task does, but what is left of it
  doesn't wait for a later Resume.
- Project leaves it at the time its task took when the money was put on it, whatever becomes of
  the task, so it can end after its task. In a new file it gets its task's time.

### 4.4 Resources, their rates and availability

The rows are in the order the resources were made; the Resource Sheet goes by their ID
(field 0).

Rates and availability have a header, then an entry for each period: 44 bytes for a rate
(values 61 to 65, tables A to E; table A only when there is more than one rate) and 20 for
availability (276). A period ends where the next begins. The resource's own rates (6, 7 and
18) are those that apply on the day. Fields 70 and 71 say whether the standard and the
overtime rate are shown by the hour, the week and so on, numbered as in XML; all ones is by
the hour. Material has 8.

Project shows these as it finds them and works them out again only when it schedules the
plan: a resource's cost (12, 11 and 21), its peak units (26) and whether it is overallocated
(flag 25). Material and money have a peak of 0 here, though Project writes 1 to XML.

Flag 199 of a task and flag 84 of a resource say that it has notes; without it the sheets
don't show their icon. The document's comments are the notes of the project's own row (0).

### 4.5 Custom fields and lookup lists

The `Props` of the tasks, the resources and the assignments each have a block `0x4400001`:

- three parts, each its size (u32, twice) and a count. The first has the names: the field
  and where its text is, for each. The texts can be in another order, and some are empty.
  The other two have been empty in every file.
- a count, the length of an entry (88), and an entry for each field that has a name or a
  list: the field, its type, the field that goes with it in assignments (all ones: none),
  what kind it is (u16 at 12) and whether it has a list (u16 at 16), its list's GUID at 36
  and that of the value it starts with at 52. An outline code says 0 for its own list, and 1
  in the assignments' block.

A field of tasks with a name, a formula or a roll-up has an entry among the tasks and one
among the assignments, for the field that goes with it there, and a pair in `0x24013C5`. Some
of Project's own files leave out the last two where a field has only a formula. A resource's
field with a formula or a roll-up has an entry among the resources and one among the
assignments, but no pair; one with only a name has no entry at all. The assignments' fields
for the resources' come in the same order as the resources' own: Text1 to Text5 go with
`0x58` to `0x5C`, those from 97 on with the number four lower, and those from 166 on with the
one seven lower.

Three settings of the plan go with them:

| Setting | What it has |
|---|---|
| `0x24013C5` | Two lists of pairs: a field and the one that goes with it in assignments. The first has fields of Project Server, the second those of tasks |
| `0x240138C` | For each lookup list: its GUID, how many levels it has, and 12 bytes for each: what may stand there (0 numbers, 1 capital letters, 3 anything, 7 a list of numbers), how much of it, and what separates it from the next. After the levels: whether other values can be typed in (4) or not (5), and in which order they are shown (u16) |
| `0x2401390` | The formulas, the roll-ups and the graphical indicators |

The last one has its own length (u32), a count, and for each field, in the order of their
numbers, the field and where its entry begins. An entry has:

- **At 0,** bits (u32): 1 the values are shown as tooltips, 2 as indicators, 4 summary tasks
  go by the other tasks' indicators and 8 the project by the summary tasks', `10` the field
  has a formula, `20` and `10000` it has a list, `40` summary tasks roll up the values under
  them, `80` they use the formula. The four bits from `1000` on are the kind of roll-up,
  numbered as `RollupType` in XML.
- **At 4,** all ones.
- **At 8,** seven places in the entry: four times the end of the formula's part, where the
  indicators for tasks begin, then where those for summary tasks and for the project begin,
  and the end of the entry.
- **At 36,** the formula as text, with a NUL, filled up to eight bytes. Fields are named by
  their number, as in XML: `[MSPJ188743694]`. A date between two # has the month first,
  `#5/1/2027#`, also where Project shows the day first; in XML it is as that computer shows
  dates (SPEC 5.12). Without a formula there is nothing.
- **The indicators,** row after row: the picture (u32), the test (u32, 1000 more than
  `CustomFieldIndicatorAdd` has), how many values it takes (u32), and for each its type (u16)
  and the value. A row for "is any value" ends after a zero in place of the test.

The lists' values are rows of `TBkndOutlCode`: their number (1), level (11) and parent (13),
their GUID (19) and their list's (25), of what type they are (21: 21 text, 15 a number, 9 a
cost, 6 a duration, 27 a finish, 4 any other date), the value as in a field of that type (22),
their place in the list (23) and description (8). Behind a duration there is its unit (u16).
Field 0 counts all of them, one list after another. One row has no value and stands above
every list; its list's GUID is the same in every file, and its number usually 0.

A task keeps its choice of an outline code in the field after the code's own, and that from
the list of any other field in the field itself: `01 07`, the value's number, its GUID and
4 bytes; or `01 04`, all ones and the GUID.

Duration1 to Duration10 each have their unit in another field (u16), numbered as in XML: 183 to
185 and 337 to 343 in tasks, 120 to 122 and 245 to 251 in resources. All ones, -1 in XML, is the
plan's own unit. For a duration from a list it means nothing. A duration that a formula makes can be less than nothing. It is a number like
any other here, and `PT-8H0M0S` in XML.

Where Flag1 of a task is on, so are flags 659 and 969, which are Project Server's by their
names; for a resource it is 507. That is so in every file, and for no other flag.

### 4.6 What drives a task

Project shows this in its Task Inspector and checks it when it opens a file.

| Field | What it holds |
|---|---|
| 1250 | Bits: 1 progress, 2 levelling (not in a plan scheduled from its finish), 4 constraint, 8 predecessor, 16 the project's start, 32 calendar, 64 its subtasks, 128 its summary's constraint |
| 1255 | The moment that decided the start |
| 387 | The start without levelling; in a plan scheduled from its finish, where levelling makes a task earlier, the finish |
| 377, 380 | Whether it, or a task under it, has assignments; whether it has its own |

### 4.7 The outline

| Flag | What it says |
|---|---|
| Task 211 | The task is closed. One with nothing but assignments under it can be, too: *Task Usage* hides them |
| Task 210 | The outline shows the task: none of those it is under is closed |
| Resource 93 | *Resource Usage* is closed at the resource |
| Assignment 83, 84 | Shown: its task is and isn't closed; its resource isn't closed. Those with nobody on them have both on |

### 4.8 Views

`   214/CTable` has the tables with their columns, `CV_iew` the views, `CFilter`,
`CGrouping`, `CMap`, `CReport`, `CDrawing` and `CVba` what their names say, and `CEdl` how
each sheet was left. Only `CV_iew` and `CEdl` name rows of the plan.

A **view**'s value 6 has its settings, numbered values as in section 2. All of these are
lists of entries of one length that start with a unique number (u32), but for the first:

| Number | Length | What it is |
|---|---|---|
| `0x22400007` | 37 | Whose rows it shows (u16 at 10, `0x0B40` for tasks, `0x0C40` for resources) and where its chart was scrolled to (u32 at 31): tenths of a minute since 31 December 1983, or the day in the upper half for a Calendar. 0 before it is first shown |
| `0x2240000C`, `0x22400031` | 44 | How single cells and rows look |
| `0x2240000D` | 71 | How single bars look |
| `0x2240001B` | 20 | The Network Diagram's boxes: number, place (two u32), rank among all from 0 (u32), −1 |
| `0x22400010`, `0x2240000F` | 4, 6 | The Calendar's tasks, and as many entries of its own beside them. The first number can be 0 |
| `0x2240002F` | | The Timeline's XML |

In a usage view numbers from `0x100000` are assignments, `0x100000` more than their own.
When Project deletes a task it drops the entries, and the whole value with the last of them.

The **Timeline**'s XML is in value 47 too, the same text; Project 2010 has it only among the
settings. `fltSet` has the callouts, `mlSet` the places and `tskSet` the tasks: a bar is in
the last two, a callout in the first, with its task not `onTL`. `uid` 4294967295 is the
pattern for new ones, and a `uidSrc` other than 0 a task of an inserted project. Tasks that
are gone may stay there. A plan can have more than one timeline; Project's own has `dfltTLView`.

A **sheet**'s state is value 6 in `CEdl`:

| Number | What it is |
|---|---|
| `0x26400018`, `0x26400019`, `0x26400017` | The view's name, its table's, and the numbers of its columns, whose upper half says whose fields they are |
| `0x26400035`, `0x2640003D`, `0x26400024` | The rows it last drew, where each was, and the row on each line. With rows that aren't in the plan Project doesn't show the sheet. It also saves sheets without them, and draws those again |
| `0x26400036` | The row it was left at: a unique number, an assignment as above, or `0xFA400000` and more for a group's heading |
| `0x2640002A`, `2B`, `2D` | From when to when the chart beside it was drawn, and where it was scrolled to, in tenths of a minute since 1983 |
| `0x26400031` | The file it was saved in, and the view |

Project opens a chart where it was scrolled to, even if nothing of the plan is there.

### 4.9 Document properties

In `DocumentSummaryInformation`, 12 and 13 have headings with the plan's dates, duration,
work and cost as text. Among the user's own are seven more of Project's, such as
"% Complete": each has a twin, its number + `0x1000000`, with the name of what it is linked
to, which is its own name. Project makes both again whenever it saves. One of the user's own
that is linked to a cell has a twin with another name.

### 4.10 Recurring tasks

A recurring task is a summary task with an occurrence under it for each date. All have flag
129 (`Recurring` in XML) and in value 202 (u16) the number of their series in the file. Only
the summary task has flags 204 and 455 and, in value 203, what the dates were made from, which
XML has no place for. It is what Project's Recurring Task Information dialog shows, in 76
bytes, each a u16 unless it says otherwise:

| At | What it is |
|---|---|
| 0 | The number of the series |
| 4 | The first day, a date with the default start time |
| 8 | The last day, a date with the default finish time. With a number of occurrences the time is 65535, and the day is one Project worked out, which can be later than the last occurrence |
| 12, 16 | How long each takes (u32), and its unit |
| 18 | How many there are, also where the last day was given |
| 20 | 1 daily, 4 weekly, 8 monthly, 16 yearly |
| 24 | 1 where the last day was given |
| 26 | 1 for working days only (daily) |
| 28 to 40 | 1 for each day of the week that counts, from Sunday (weekly) |
| 42 | 1 for a weekday of the month, 0 for a day of the month (monthly) |
| 44 | 1 for a date, 0 for a weekday of a month (yearly) |
| 46, 48 | Every so many days, and weeks |
| 50, 52, 54 | Which weekday of the month: the first to the fourth or the last (5), the day from Sunday (0), and every so many months |
| 56, 58 | The day of the month, and every so many months |
| 60, 62, 64 | Which weekday of which month, every year |
| 68 | A date, of which the day and the month count, every year |
| 72 | 1 |

The bytes at 2, 66 and 74 can be anything. What the kind of rule doesn't use has what the
dialog begins with: 1, a Monday, and the day the plan starts. The pattern stays as it was made
when the occurrences are moved, or the whole plan is.

Project names the occurrences after the series, with a number, and gives each a constraint not
to start before the start of its day, also when that is a day off. It is then scheduled on the
next working day (CONFORMANCE.md 3.30).

### 4.11 The resource pool

A plan can use the resources of another one, its pool. Six settings (section 2) say so in both files:

| Number | What it is |
|---|---|
| `0x240000F` (u16) | 1 in a pool, 2 in a plan that uses one, 4 in one that was saved while its pool wasn't open, and 3 in all others |
| `0x240000B` | The pool's path, in a plan that uses one; others don't have it |
| `0x24000A2` | The files it is linked with, below |
| `0x2400024` (u16) | 1 in a plan that uses a pool, if that was open when it was saved |
| `0x24000A5` (u32) | 1 in a pool |
| `0x24000AF` (u32) | 1 in a pool and in a plan that uses one |

`Props14` has `0x240000F` and `0x240000B` as well. XML has no place for any of them.

A path is a file moniker: its class, `00000303-0000-0000-C000-000000000046`, then what
[MS-OSHARED] 2.3.7.8 describes. That is the number of steps up it starts with (u16), the length
of its short form with a NUL (u32) and that form in the computer's code page, the length of the
server's part (u16, `0xFFFF` if there is none), `0xDEAD` and 20 bytes of zeros. Then comes the
length of what follows (u32), which is nothing, or the length of the whole path (u32), 3 (u16)
and that path in UTF-16.

The list, `0x24000A2`, starts with its length, the number of its parts and where the first is
(u32 each). For each other part it has where that is and a number that doesn't matter here (u16
each). With one link there are four parts:

| At | What it is |
|---|---|
| 24 | How many links there are (u32) |
| 28 | The GUID of the other plan (`0x2400029` there), zeros if it wasn't open; and what that plan is to this one, twice (u16 each): 4 the pool, 2 a plan that uses this one |
| 48 | Its path |
| After that | The way to it from this plan's file. The first step up is from the file to its folder |

A pool has a link for every plan that uses it. How a list of several is laid out hasn't been
seen, so the reader only looks for the paths. In a pool's file, `TBkndAssn2` has the work its
resources do in those plans. A resource that both plans had before they were linked has
`0x800000` + its number in the pool in value 152, and its calendar the same in value 19.
Project's dialog also asks which of the two decides where they differ. That isn't in the file.

A new file gets the link as a plan has it whose pool wasn't open. It doesn't become anybody's
pool. The other plan is never read.

### 4.12 Hyperlinks

A task, a resource and an assignment can each have one. It is in one value, and a flag says so:

| | Value | Flag |
|---|---|---|
| Task | 215 | 231 |
| Resource | 136 | 149 |
| Assignment | 150 | 157 |

The value starts with its length (u32), a u16 that says nothing, 1 (u16, or `0x8001` where the
link was made in Project's dialog), the number of its parts (u16) and another u16 that says
nothing. Every part has the length of its text with a NUL (u32), its kind (u32), 12 (u32, the
length of the part's header) and the text in UTF-16. The kinds are 0 for the text that is shown,
1 for the address, 2 for the place in it and 3 for the screen tip. All four are there, also when
they are empty, or only those the link has, where it was made in the dialog.

Where the text is empty Project shows the address without its `https://` (or `http://`, `ftp://`,
`file:///`) and without a slash at its end, and its XML has that as the text. XML has no place for
the screen tip.

## 5. Saving over a file

A new file is the blank plan with other rows. When a file is saved over, that file takes the
blank plan's place, and only what the plan says is changed. The rows still begin as copies of
the blank plan's, laid out by the file's own maps, so a file of any version since 2010 stays
one of that version.

- **The same row** is one with the same unique number and the same name or GUID; an
  assignment needs the same task and resource, a link both tasks. Saving under another name
  in Project gives every row a new GUID, which is why the name will do.
- **Its values** stay, too, those PlanEngine doesn't know of included, unless the plan has
  changed them. To find out, the plan as it was read from the file (`readAs:`) is put into
  rows in the same way as the new one: a value that is the same in both hasn't changed, and
  the file's own stays. So a value that is only read roughly isn't rounded by being written
  back.
  - Its unique number, its ID and the number that puts it in order are always the plan's.
  - Values that belong together change together: a baseline with how its work is spread and
    its budget, a resource's rates and their units, how far a task has got with the dates and
    the work that go by it, a task's slack at its start and at its finish with whether it has
    started, an assignment's work and its spread, a task's levelling delay with whether it was
    levelled and the dates it had before, the dates a task was scheduled on with whether it is
    scheduled by hand, and whether levelling made what is left of one wait (378 and 388) with
    when that goes on: the marks can be there without any wait.
  - All of money's row changes together, because its time in the file can be another than its
    task's (4.3). A material's units go with the time they are for.
  - A task stops only where everybody on it does, so the spreads of its assignments are judged
    together. If those that would stay and those that have changed gave the task other stops
    than the plan has, all of them are the plan's. The row of a task nobody is assigned to is
    judged in the same way: it can say more exactly than the % complete how much is done.
  - A resource's own calendar goes on building on the calendar it did in the file, whichever
    that was. If that one is gone, it gets the plan's: from a number that names no calendar
    Project makes a standard one and works all tasks out again, also finished ones.
  - What Project says twice goes with the plan: some files have the outline number as every
    task's WBS code, and resources' names in their calendars.
  - The plan's own row always says so if the plan is scheduled from its finish (section 3), also
    in a file that didn't: without it Project would clear the levelling delays.
  - The lists of what drives a task (1251 to 1253) name other rows. Project makes them again.
  - A list's value is written as a choice if the field has a list with that value.
  - The GUIDs a row has for other rows stay, though Project's own are often out of date.
- **Blank lines** stay above the row they were above, and count in the ID numbers. One whose
  unique number is a new row's now gets another. The numbers that put the rows in order stay
  as long as their order does; new rows get one in between.
- **Rows the plan has no place for**, such as an assignment whose resource wasn't read, stay
  if what they belong to does. So does a resource without assignments that isn't in `readAs:`,
  such as one without a name, with its calendar and where it was in the sheet. If its unique
  number is a new resource's now, it gets another.
- **A recurring task** keeps the number of its series, and its pattern as long as the plan has the
  same one, or none because it couldn't be read. New series get the numbers after the highest.
- **The resource pool** stays, with what the rows say of it, unless `MPPDetails` names another. A
  file that is a pool stays one.
- **Custom fields** keep their definitions, formulas and indicators. A new name leaves a
  field its list, and another formula its indicators. If the file had another plan, with none
  of the new one's tasks, the fields the plan uses are defined anew.
- **Views** stay as they are, except for what names rows and dates. Entries of rows that are
  gone go too, and the Network Diagram's ranks close up. The Timeline keeps what was done to
  its tasks; one the plan adds goes to Project's own timeline. A file without a Timeline gets
  none, so it doesn't say which tasks are on it. A sheet loses the rows it drew last, for
  Project to work out again. A chart stays where it was scrolled to unless that is more than
  60 days before the plan or after its end; then it opens three days before it.
- **The password** to open the file is the one the writer is given, or none, whatever the file
  had (1.1). The one to change it stays.
- **Settings and document properties** the plan hasn't changed, or says nothing about, stay.
  An empty text clears one. Project's own dates and costs among them go. Another plan's
  baselines don't get the dates on which those in the file were saved.
- Everything else stays as it is: tables, filters, groups, maps, reports, macros, pictures,
  and the settings and tables PlanEngine doesn't know.
- A map with a kind of value that isn't among those in section 3, or with a gap, isn't
  known. Saving over such a file is refused rather than guessed. A row that is shorter than
  its map, as some that other programs wrote are, is written anew.

In a new file the same is done to what the blank plan's views remember, so that none of its
rows' looks or dates are given to the plan.

## 6. What is not read or written

- Graphical indicators of custom fields.
- The names given to baselines.
- Fields of Project Server, sprints and boards.
- The dates a task had before levelling. A plan's levelling delays are kept, and which
  stops levelling made.
- Notes on assignments, and the mark of an assignment whose work was edited by hand.
- Which value of a list was chosen for a text or number field: only the value is read.
- Blank lines between tasks and between resources.
- Whether the project summary task is shown: the blank plan decides, or the file saved over.
- The resources and assignments a resource pool or a plan that uses it has in its own file.
- Views, tables, filters and groups: read as far as `MPPDetails` goes.
- The password to change a file: that it has one is read, not whether one is right (1.1).

A file that is saved over keeps all of these for the tasks, resources and
assignments that are still there. The value of a field that has a formula is written as the
plan has it.

## 7. How it is checked

- Every plan Project saved in `Conformance/project` is written as `.mpp`, read back and
  compared value by value (`RoundTripTests`); a plan with one of everything likewise.
- The tests' blank plan is made up in code (`MadeUpBlank`), as no plan saved by Project
  may be in this repository. It is also made as an older version lays it out.
- Every row written must say exactly which values it has (`FileTests`).
- Plans are written over files with made-up views, laid out as a current and as an older
  version does it (`SavingOverTests`).
- Damaged files must be refused or read as far as they go, without a trap and without
  running out of memory. Privately, some 200,000 damaged copies of 120 plans were read,
  scheduled, levelled and written.
- Files made from a real blank plan are opened in Project before a release that changes the
  writer, and Project's own files as well, because it changes some plans on opening. Reading
  a file back here isn't enough. The reader goes by the offsets and doesn't need the bits that
  say whether there is a value, so every check here passed while Project lost the lags of
  links (CONFORMANCE.md 3.28).
