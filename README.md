<div align="center">

<img src="docs/icon-1024.png" width="148" alt="NTFS for Mac app icon">

# NTFS for Mac

**Write to Windows (NTFS) USB drives on macOS. No driver, no macFUSE, no kernel extension.**

[![macOS 26+](https://img.shields.io/badge/macOS-26%20Tahoe-black?logo=apple)](#requirements)
[![Intel and Apple silicon](https://img.shields.io/badge/Intel%20%2B%20Apple%20silicon-universal-555)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](#quality)
[![License: GPL-2.0-or-later](https://img.shields.io/badge/license-GPL--2.0--or--later-blue)](LICENSE)

<!-- TODO: hero screenshot (docs/screenshot.png, ~1600 px wide): a drive open in the browser with a copy running in the panel.
     Capture it with drives and folders whose names you don't mind publishing. -->

</div>

macOS can read NTFS but not write to it. NTFS for Mac is a native SwiftUI app that mounts the drive **inside the app**
with [libntfs-3g](https://github.com/tuxera/ntfs-3g), the long-established open-source NTFS engine. You can then browse it,
copy to and from it, and give it back to macOS when you're done. There's nothing to install system-wide, and nothing
to approve in Privacy & Security.

## Why NTFS for Mac?

- **Nothing extra to install.** No macFUSE, kernel extension or system extension, so security settings stay untouched
  and there's nothing to break on the next macOS update. You type your administrator password once per drive and
  that's it.
- **Copies drive-to-drive directly.** NTFS → NTFS, Mac → NTFS and NTFS → Mac all use the same pipeline, which reads
  one drive while writing the other.
- **Starts copying in seconds, even for huge folders.** Files start landing right away. A second thread counts the
  rest, so you get a percentage and time left within minutes, not at the end.
- **Change your mind mid-copy.** Right-click a folder the copy hasn't reached yet and choose **Skip in Current Copy**.
- **Safe by default.** Cancelled or failed copies leave no half-written files behind. Drives that Windows left
  hibernated open read-only, and quitting flushes and returns every drive to macOS.

## Quick start

1. Download the DMG from the [latest release](../../releases/latest), open it and drag **NTFS for Mac** to
   Applications.
2. The first time, open the app, then go to **System Settings → Privacy & Security** and click **Open Anyway**.
   Releases aren't notarised by Apple yet. The release notes have the details.
3. Plug in an NTFS drive. It shows up in the sidebar, readable straight away. Click **Enable Writing**, enter your
   password, and then drop files onto it or paste with ⌘V. Click **Finish Writing** when you're done and the drive
   goes back to Finder.

Or build it yourself. You need Xcode 26 and [Homebrew](https://brew.sh):

```bash
git clone https://github.com/jashanj0tsingh/ntfs-for-mac.git
cd ntfs-for-mac
brew install xcodegen
make app
open "build/derived/Build/Products/Debug/NTFS for Mac.app"
```

## Features

### ✍️ Write without a driver

When you click **Enable Writing**, macOS lets go of the drive. The standard `authopen` password prompt then gives
the app access to that one device, and libntfs-3g mounts it inside the app. Nothing is loaded into the kernel and
nothing stays installed after you quit.

**Finish Writing** flushes everything, unmounts the drive and asks macOS to mount it again (read-only, back in
Finder). If you cancel the password prompt, the drive quietly goes back to macOS exactly as it was.

> [!NOTE]
> Writing happens inside the app: you copy, create folders and delete in its browser. Finder and other apps still
> see the drive as read-only. If you need every app to write to NTFS, you want a file system driver instead
> (see [Comparison](#comparison)).

### 🚀 Copies that start immediately and overlap both drives

A reader thread fills four 8 MiB page-aligned buffers while the writer empties them. Reading and writing overlap,
even across files (file *N+1* is read while file *N* is written), so two USB drives work at the same time instead of
taking turns.

The copy walks the source as it goes, so the first file starts within seconds whether you picked one folder or
300 GB. Meanwhile a second thread counts the source, so the panel switches from "Scanning" to a real percentage and
time left as soon as the count is done.

NTFS destinations get their clusters preallocated up front. Files land in one piece, and a full disk is reported
before any data is written.

### ⏭️ Skip in Current Copy

Started a big copy and spotted a folder you don't need? Right-click it in the source drive's browser and choose
**Skip in Current Copy**. You can also select several items and choose **Skip N Items in Current Copy**. The item
comes off the total straight away, and the copy never even scans a skipped folder.

The menu item only appears while a copy is running and hasn't reached that item. Once a file or folder has started
copying, it's too late to skip.

### 📊 A progress panel you can read at a glance

Copies, compressions and deletes all show up in one panel, newest on top:

- A ring with the percentage inside, and a bar that fills as data lands
- Time elapsed and time left
- Copied and total amounts, file counts, current speed, and the path of the file being written
- **Cancel** on every running job. A cancelled delete stops after the file it's on.

Time left uses the average speed since the first byte, so a run of tiny files doesn't blank it. Finished jobs clear
themselves 30 seconds after they end (or all at once with **Clear Finished**). Failed ones stay until you dismiss
them, so you never miss an error.

### 🗂️ Browse like Finder

- **Icons, List and Columns** views (⌘1 / ⌘2 / ⌘3), with arrow-key navigation in each
- **Back, Forward and Enclosing Folder** (⌘↑). The window title shows where you are; click it to jump to any folder
  above
- **Quick Look** (Space) and an **info panel** (⌘I) with folder totals
- **Copy and paste** with ⌘C / ⌘V, drag in from Finder, or copy in Finder and paste in the app
- **New folders, rename and delete**, from the File menu or a right-click, as in Finder: right-click empty space for
  New Folder and Paste. Deletes show progress and can be cancelled
- **Compress** to a `.zip` beside the items, as Finder does, on the Mac or straight onto an NTFS drive (photos and
  videos are stored as they are, so they zip at copy speed)
- The folder you're copying into **refreshes live** while the copy runs
- **Native look**: Apple's system colours and your accent colour throughout, in Light and Dark (or following the
  system)

## Requirements

- **macOS 26 Tahoe** or later. This is the last macOS release for Intel Macs.
- **Intel or Apple silicon.** It's a universal app.
- **An administrator password**, to enable writing on a drive.
- **Building:** Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## How it works

```mermaid
flowchart LR
    A[Drive plugged in] --> B[macOS mounts it read-only]
    B -->|Enable Writing| C[App unmounts it from macOS]
    C --> D["authopen password prompt<br/>hands over /dev/rdiskNsM"]
    D --> E["libntfs-3g mounts it<br/>inside the app"]
    E -->|copy · new folder · delete| E
    E -->|Finish Writing or Quit| F[Flush and unmount]
    F --> G[macOS mounts it again]
```

The app talks to the raw device (`/dev/rdisk…`) through a small C bridge over libntfs-3g. Drives that Windows left
hibernated (Fast Startup) are opened read-only to protect your data. Shut Windows down fully to write to them.

## Comparison

| | NTFS for Mac | macOS built-in | macFUSE + ntfs-3g | Commercial drivers |
|---|:---:|:---:|:---:|:---:|
| Read NTFS | ✅ | ✅ | ✅ | ✅ |
| Write NTFS | ✅ in the app | ❌ | ✅ | ✅ |
| Write from Finder and every app | ❌ | ❌ | ✅ | ✅ |
| Nothing to install system-wide | ✅ | ✅ | ❌ | ❌ |
| Free and open source | ✅ | n/a | ✅ | ❌ |
| Skip items in a running copy | ✅ | ❌ | ❌ | ❌ |

If you want NTFS drives writable everywhere, like any other disk, a driver is the better fit. NTFS for Mac is
for when you want to move files on and off NTFS drives without installing anything system-wide.

## FAQ

**Why does Enable Writing take the drive out of Finder?**
Only one thing can write to a disk at a time. While the app is writing, macOS must not have the drive mounted.
**Finish Writing** gives it back.

**What happens if I quit mid-copy?**
Quitting cancels copies and then flushes and returns every drive to macOS. The partly written file is removed, and
files that finished copying stay. If the app is force-quit or crashes, it can't do that: the drive stays unmounted
until you unplug and reconnect it.

**Why isn't it on the Mac App Store?**
The App Sandbox doesn't allow raw device access through `authopen`, and App Store terms are widely considered
incompatible with the GPL.

**Is a hibernated Windows drive safe?**
It opens read-only. Writing to a hibernated NTFS volume can corrupt it when Windows resumes.

## Development

```bash
brew install xcodegen
make generate
open ntfs-for-mac.xcodeproj
```

| Command | What it does |
|---|---|
| `make app` | Build the app (Debug) into `build/derived` |
| `make test` | All tests, with coverage |
| `make coverage` | Per-file coverage of our code; fails below 90% |
| `make leaks` | Whole suite under `leaks(1)`; fails on any leak |
| `make release` | Universal DMG in `dist/` (`VERSION=… BUILD=…` to stamp; `DEVELOPER_ID=… NOTARY_PROFILE=…` to sign and notarise) |
| `make release-tag VERSION=x.y.z` | Publish a release: tags main as `vx.y.z` once its CI has passed |
| `make icon` | Re-render the app icon from `scripts/generate-icon.swift` |
| `make fixture` | Rebuild the NTFS test image with `mkntfs` |

### Quality

- **Test-driven.** Every behaviour started as a failing test.
- **Real NTFS in tests.** End-to-end tests mount a real 64 MiB NTFS image (made with `mkntfs`) through the same C
  bridge and libntfs-3g the app uses. They cover Unicode names, a full disk, read-only and hibernated volumes,
  concurrency and cancellation. No physical drive is touched.
- **Coverage gate.** CI fails if line coverage of our code drops below 90%. The vendored library isn't counted.
- **Leak-checked.** Objects are tracked per test, and the whole suite runs under `leaks(1)`.
- **Strict compiler.** Swift 6 strict concurrency, with warnings treated as errors.

### Releases

The tag is the version. `make release-tag VERSION=0.2.0` checks that you're on an up-to-date main whose CI passed,
then pushes `v0.2.0`. The Release workflow checks the tag is on main, runs the full CI again, builds a universal
DMG stamped 0.2.0, and publishes it with a checksum and notes drawn from the merged pull requests. Releases 0.x are
marked pre-release. You can also start it from the Actions tab with a version. Every push to main leaves a DMG as a
CI artifact for 30 days.

Builds are ad-hoc signed until Developer ID secrets are added to the repo (`DEVELOPER_ID_P12`,
`DEVELOPER_ID_P12_PASSWORD`, `DEVELOPER_ID`, `APPLE_ID`, `TEAM_ID`, `APP_SPECIFIC_PASSWORD`). After that the same
workflow signs and notarises.

### Project layout

```text
ntfs-core/          Swift framework: drives, NTFS volume, copy engine, view models (all tested)
ntfs-core-tests/    XCTest suite and fixtures
ntfs-bridge/        Small C APIs over libntfs-3g (authopen, raw-device I/O, file handles) and miniz (zip writing)
vendor/ntfs-3g/     libntfs-3g 2022.10.3, unmodified (see vendor/ntfs-3g/VENDORED.md)
vendor/miniz/       miniz 3.1.2 for zip archives, unmodified (see vendor/miniz/VENDORED.md)
ntfs-for-mac/       SwiftUI app (thin views over ntfs-core)
scripts/            test, coverage, leaks, release, icon, fixture
```

## Roadmap

- Signed and notarised releases (no more Open Anyway)
- Show Hidden Files toggle (⌘⇧.)
- Keep the Mac awake while a copy runs
- Faster copies of folders with many small files

## Contributing

Issues and pull requests are welcome. Please keep to the house style: a failing test first, small commits, and
`make test` and `make leaks` passing before you open a pull request.

## License

[GPL-2.0-or-later](LICENSE).

## Acknowledgements

Built on [libntfs-3g](https://github.com/tuxera/ntfs-3g), © Tuxera Inc. and the ntfs-3g contributors, also
under GPL-2.0-or-later. Without their decades of work on NTFS, this app wouldn't exist.

Compress uses [miniz](https://github.com/richgel999/miniz) by Rich Geldreich and contributors, under the MIT licence.
