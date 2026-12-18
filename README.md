# PlanKit

Open, edit, schedule and save Microsoft Project plans on Mac, iPad and iPhone,
in Swift and SwiftUI.

PlanKit works with **Microsoft Project XML** (in Project: *File > Save As >
XML Format*). It does not read or write `.mpp` files.

> Status: early development. The specification is in
> [docs/SPEC.md](docs/SPEC.md); how the code was written is recorded in
> [CLEANROOM.md](CLEANROOM.md).

## What's here

| Folder | What it is |
|---|---|
| `docs/` | The specification the code is built from |
| `Sources/PlanKit` | The engine: model, Project XML reader and writer, calendars, scheduler, CSV export, chart geometry. Plain Swift and Foundation, builds on macOS, iOS and Linux |
| `Tests/PlanKitTests` | Engine tests |
| `App/` | The SwiftUI app for macOS, iPadOS and iOS |

## Licence

MIT. See [LICENSE](LICENSE).
