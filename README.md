# PlanKit

Open, edit, schedule and save Microsoft Project plans on Mac, iPad and iPhone,
in Swift and SwiftUI.

PlanKit works with **Microsoft Project XML** (in Project: *File > Save As >
XML Format*). It does not read or write `.mpp` files.

> The repository is now **PlanEngine**; the Swift module is renamed from
> PlanKit to PlanEngine in the next pull request.
>
> Status: early development. The specification is in
> [docs/SPEC.md](docs/SPEC.md); how the code was written is recorded in
> [CLEANROOM.md](CLEANROOM.md).

## What's here

| Folder | What it is |
|---|---|
| `docs/` | The specification the code is built from, and the checklist of rules still to confirm against Microsoft Project |
| `Sources/PlanKit` | The engine: model, Project XML reader and writer, calendars, scheduler, CSV export, chart geometry. Plain Swift and Foundation, builds on macOS, iOS and Linux |
| `Tests/PlanKitTests` | Engine tests |
| `App/` | The SwiftUI app for macOS, iPadOS and iOS |

## Building

### The engine

```sh
swift build
swift test
```

It needs Swift 5.9 or later and builds on macOS, iOS and Linux.

### The app (macOS 14, iPadOS 17, iOS 17)

The Xcode project is generated from `App/project.yml`, so it never has merge
conflicts:

```sh
brew install xcodegen
cd App
xcodegen generate
open Plans.xcodeproj
```

Choose the **PlansMac** or **PlansiOS** scheme. To run on a device, pick your
team under *Signing & Capabilities* (the bundle ID is `com.ashbak.plans`;
change it there if you need to).

### Continuous integration

- **Engine** (every push and pull request, Linux): builds and runs the tests.
- **App** (pull requests that touch the app or engine, macOS): builds the app
  for Mac and for the iPhone/iPad simulator.
- **Screenshots** (on request from the Actions tab, or a pull request with
  `[screenshots]` in its title, macOS): runs the app in the iPhone and iPad
  simulators on a built-in sample plan and publishes the pictures to the
  `screenshots` branch.
- **Mac screenshots** (on request, or a pull request with `[mac-shots]` in its
  title, macOS): takes the same pictures of the Mac app, opens the sample plan
  as XML in the real Mac app, and publishes the results to the
  `screenshots-mac` branch.

- **Conformance** (pull requests that add Project results, and on request,
  Linux): PlanKit must match every result Microsoft Project saved for the
  generated test plans; see [docs/CONFORMANCE.md](docs/CONFORMANCE.md).

Engine and App comment their result on the pull request. The repository is
public, so GitHub's standard Linux and macOS runners cost nothing; on a private
repository macOS runners would use ten times the Actions minutes of Linux.

## Licence

MIT. See [LICENSE](LICENSE).
