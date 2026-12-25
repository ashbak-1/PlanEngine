# PlanEngine

A Swift engine that opens, edits, schedules and saves Microsoft Project plans.
It is the calculation engine for Plan View on Mac and iPad.

PlanEngine reads and writes **Microsoft Project XML** (in Project: *File > Save
As > XML Format*) and Microsoft Project's own **`.mpp`** files (Project 2010 and
later; see [docs/MPP.md](docs/MPP.md)).

> Status: early development. The specification is in
> [docs/SPEC.md](docs/SPEC.md); how the code was written is recorded in
> [CLEANROOM.md](CLEANROOM.md).

## What's here

| Folder | What it is |
|---|---|
| `docs/` | The specification the code is built from, what is known of `.mpp` files, and the checklist of rules still to confirm against Microsoft Project |
| `Sources/PlanEngineMPP` | The reader and writer for `.mpp` files, on top of the engine |
| `Sources/PlanEngine` | The engine: model, Project XML reader and writer, calendars, scheduler, CSV export. Plain Swift and Foundation, builds on macOS, iOS and Linux |
| `Tests/` | Tests of both |
| `Conformance/`, `Tools/conformance` | Test plans, Microsoft Project's results for them, and the tools that make and check both |
| `Tools/bench` | Speed measurement |

## Building

### The engine

```sh
swift build
swift test
```

It needs Swift 5.9 or later and builds on macOS, iOS and Linux. The tests also need
Python 3: they unpack Microsoft Project's results from `Conformance/archives`.

### Continuous integration

- **Engine** (every push and pull request, Linux): builds and runs the tests.
- **Conformance** (pull requests that add Project results, and on request,
  Linux): PlanEngine must match every result Microsoft Project saved for the
  generated test plans; see [docs/CONFORMANCE.md](docs/CONFORMANCE.md).

- **No step back:** `Conformance/open-differences.txt` holds how many values still
  differ from Microsoft Project in each case, `open-recalculations.txt` in each file
  Project saved, opened and recalculated, and `open-as-opened.txt` in each plan as Project
  first opened it, before any edit. The tests fail if any case gets
  worse, and ask for the file to be lowered when one gets better.

## Licence

MIT. See [LICENSE](LICENSE), and [NOTICE.md](NOTICE.md) for work by others that
PlanEngine builds on.
