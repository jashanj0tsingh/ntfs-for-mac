<p align="center"><img src="docs/icon-1024.png" width="160" alt="NTFS for Mac icon"></p>

<h1 align="center">NTFS for Mac</h1>

<p align="center">Read <b>and write</b> Windows (NTFS) USB drives on macOS — no kernel extensions, no macFUSE, no Homebrew.</p>

---

## What it does

- Lists your Mac and every external drive, with capacity, file system, bus and read/write state.
- Browses folders: sortable list, breadcrumbs, back/forward, filter, hidden-file toggle.
- Copies files and folders **Mac → NTFS**, **NTFS → Mac** and **NTFS drive A → NTFS drive B**.
  Use ⌘C / ⌘V, drag and drop from Finder, or copy in Finder and paste in the app.
- Shows progress with live speed and time remaining, and lets you cancel at any point. A cancelled
  or failed copy never leaves a half-written file behind.
- Quick Look (Space) and an info panel (⌘I) for files and folders, including folder totals.
- Creates new folders and deletes items.
- Themes: System, Light, Dark and Dracula.

Requires **macOS 26 Tahoe** (the last macOS release for Intel Macs). It's a universal app: Intel and Apple silicon.

## How it works

macOS can only *read* NTFS. When you click **Enable Writing**:

1. The app asks macOS to unmount the drive (it leaves Finder for now).
2. `authopen` shows the standard administrator-password prompt and hands the app a descriptor for the raw device (`/dev/rdiskNsM`).
3. The app mounts the volume **in-process** with [libntfs-3g](https://github.com/tuxera/ntfs-3g), the mature open-source NTFS engine behind ntfs-3g.

**Finish Writing** flushes everything, unmounts, and gives the drive back to macOS (read-only, visible in Finder again).
If Windows left the drive hibernated (Fast Startup), it opens read-only to protect your data. Shut Windows down fully to write to it.

### Fast copies

One pipeline handles every direction. A reader thread fills a ring of 8 MiB page-aligned buffers while
the writer drains them, so reading and writing overlap, even across file boundaries (file *N+1* is read
while file *N* is written). Two USB drives therefore work at the same time instead of taking turns.
NTFS destinations get their space preallocated in real clusters up front, so files land contiguously
and a full disk is reported before any data is written. Local files use `F_NOCACHE`/`F_RDAHEAD` and
`F_PREALLOCATE`. Raw `rdisk` devices bypass the buffer cache.

## Install

Download the DMG from [Releases](../../releases), drag the app to Applications, open it.
In-house builds are ad-hoc signed: right-click → **Open** the first time.

## Build from source

```sh
brew install xcodegen
make generate        # creates ntfs-for-mac.xcodeproj from project.yml
open ntfs-for-mac.xcodeproj
```

| Command | What it does |
|---|---|
| `make test` | All tests, with coverage |
| `make coverage` | Per-file coverage of our code; fails below 90% |
| `make leaks` | Whole suite under `leaks(1)`; fails on any leak |
| `make release` | Universal DMG (`DEVELOPER_ID=… NOTARY_PROFILE=…` to sign and notarise) |
| `make icon` | Re-render the app icon from `scripts/generate-icon.swift` |
| `make fixture` | Rebuild the NTFS test image with `mkntfs` |

## Quality

- **Test-driven.** Every behaviour started as a failing test.
- **Real NTFS in tests.** End-to-end tests mount a real NTFS volume, a 64 MiB image made with `mkntfs`,
  through the same C bridge and libntfs-3g the app uses. They cover persistence across remounts,
  Unicode names, disk-full, read-only and hibernated volumes, concurrency, and cancellation.
  No physical drive is touched.
- **Coverage gate.** CI fails if line coverage of our code drops below 90%. The vendored library is
  excluded from the count.
- **Leak-checked.** Objects are tracked per test, and the whole suite runs under `leaks(1)`.
- **Strict compiler.** Swift 6 strict concurrency, with warnings treated as errors.

## Project layout

```
ntfs-core/          Swift framework: drives, NTFS volume, copy engine, view models (all tested)
ntfs-core-tests/    XCTest suite + fixtures
ntfs-bridge/        Small C API over libntfs-3g (authopen, raw-device I/O, file handles)
vendor/ntfs-3g/     libntfs-3g 2022.10.3, unmodified (see VENDORED.md)
ntfs-for-mac/       SwiftUI app (thin views over ntfs-core)
scripts/            test, coverage, leaks, release, icon, fixture
```

## Distribution notes

- **GitHub / direct download:** sign with a Developer ID and notarise (`scripts/release.sh`, or push a
  `v*` tag with the signing secrets set for `.github/workflows/release.yml`).
- **Mac App Store:** not possible as designed. The App Sandbox forbids raw-device access through
  `authopen`, and App Store terms are widely considered incompatible with the GPL.

## Licence

GPL-2.0-or-later. See [LICENSE](LICENSE). libntfs-3g is © Tuxera Inc. and the ntfs-3g contributors,
also under GPL-2.0-or-later.
