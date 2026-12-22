# PlanEngine

A Swift engine that opens, edits, schedules and saves Microsoft Project plans.
It is the calculation engine for Plan View on Mac and iPad.

PlanEngine works with **Microsoft Project XML** (in Project: *File > Save As >
XML Format*). It does not read or write `.mpp` files.

> PlanEngine was called PlanKit until December 2026.
>
> Status: early development. The specification is in
> [docs/SPEC.md](docs/SPEC.md); how the code was written is recorded in
> [CLEANROOM.md](CLEANROOM.md).

## What's here

| Folder | What it is |
|---|---|
| `docs/` | The specification the code is built from, and the checklist of rules still to confirm against Microsoft Project |
| `Sources/PlanEngine` | The engine: model, Project XML reader and writer, calendars, scheduler, CSV export. Plain Swift and Foundation, builds on macOS, iOS and Linux |
| `Tests/PlanEngineTests` | Engine tests |
| `Conformance/`, `Tools/conformance` | Test plans, Microsoft Project's results for them, and the tools that make and check both |
| `Tools/bench` | Speed measurement |

## Building

### The engine

```sh
swift build
swift test
```

It needs Swift 5.9 or later and builds on macOS, iOS and Linux.

### Continuous integration

- **Engine** (every push and pull request, Linux): builds and runs the tests.
- **Conformance** (pull requests that add Project results, and on request,
  Linux): PlanEngine must match every result Microsoft Project saved for the
  generated test plans; see [docs/CONFORMANCE.md](docs/CONFORMANCE.md).

- **No step back:** `Conformance/open-differences.txt` holds how many values still
  differ from Microsoft Project in each case. The tests fail if any case gets
  worse, and ask for the file to be lowered when one gets better.

## Licence

MIT. See [LICENSE](LICENSE).
