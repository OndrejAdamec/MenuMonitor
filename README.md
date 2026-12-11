# MenuMonitor

MenuMonitor is a lightweight macOS app that helps you quickly see what is slowing down your Mac.

It shows CPU, memory, disk, battery, GPU, and top process usage from a compact window. The app is designed for people who want a fast answer without opening Activity Monitor.

<img width="442" height="662" alt="MenuMonitor screenshot" src="https://github.com/user-attachments/assets/7f9e769f-004c-4b84-81da-5a3199475871" />

## Features

- Quick health summary that highlights CPU, memory, disk, or battery pressure
- CPU usage monitoring
- Memory usage monitoring
- Disk usage and free-space overview
- Battery and power status
- GPU information
- Top running processes by:
  - CPU
  - RAM
- Native macOS window and Dock integration
- Private by design: stats stay on your Mac

## Requirements

- To run: macOS 13 or newer on Apple Silicon (`arm64`) or Intel (`x86_64`).
- To build/package: macOS, an active Xcode / Swift toolchain with Swift 6 support, and the macOS SDK. The scripts use the macOS tools `lipo`, `codesign`, `plutil`, `ditto`, `hdiutil`, and `shasum`.

## Build a universal app

From the repository root:

```bash
swift test --package-path MenuMonitor-1
bash MenuMonitor-1/build_app.sh
```

The build script compiles release binaries separately for `arm64` and `x86_64`, verifies each architecture, combines them, and signs the assembled `MenuMonitor-1/MenuMonitor.app`. It verifies that the final executable contains exactly both architectures and verifies the signature across both slices. The default signature is ad hoc, for local testing.

An existing app with the same bundle identifier is replaced only after the new app passes verification. A per-output lock prevents overlapping builds. If a process is killed without cleanup, remove its `.MenuMonitor-build.lock` directory only after confirming that no build is using it.

A direct `swift build --package-path MenuMonitor-1 --configuration release` is still useful for development, but is not the universal packaging command.

## Package a universal DMG

```bash
bash MenuMonitor-1/package_dmg.sh
```

For version `1.1.0`, build `2`, the default output directory is `MenuMonitor-1/dist/MenuMonitor-1.1.0-universal/`. It contains:

| File | Purpose |
| --- | --- |
| `MenuMonitor-1.1.0-universal.dmg` | Compressed read-only disk image containing `MenuMonitor.app` and a link to Applications |
| `MenuMonitor-1.1.0-universal.dmg.sha256` | SHA-256 checksum of the finished DMG |
| `BUILD-INFO.txt` | Build provenance and packaging verification results |

The DMG script builds in a temporary location. It verifies both executable slices and signatures, creates and verifies the disk image, mounts it read-only to recheck the enclosed app, and writes/verifies the SHA-256 checksum after the DMG is finished. These checks do not launch the app or test its telemetry on either Mac.

An existing output directory is rejected. To keep several builds, select a new destination:

```bash
bash MenuMonitor-1/package_dmg.sh --output-dir "$PWD/MenuMonitor-1/dist/local-check-2"
```

After transferring the DMG and checksum file to either Mac, verify them from their shared directory:

```bash
shasum -a 256 -c MenuMonitor-1.1.0-universal.dmg.sha256
hdiutil verify MenuMonitor-1.1.0-universal.dmg
```

Open the DMG and drag `MenuMonitor.app` into Applications. Quit an older running copy first. The same image includes native code for a Mac mini M2 Pro and a Mac Pro 2019; no Rosetta execution is needed for either native architecture.

### Signing

The default `CODESIGN_IDENTITY=-` creates an ad hoc app signature; the local DMG container itself is unsigned and checked with `hdiutil` and SHA-256. Signature verification checks internal code integrity; it does not establish a trusted developer identity or Gatekeeper acceptance. A downloaded ad hoc build may be blocked by macOS.

To use an installed Developer ID Application certificate, choose it explicitly:

```bash
CODESIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
  bash MenuMonitor-1/package_dmg.sh --output-dir "$PWD/MenuMonitor-1/dist/developer-id-check"
```

Developer ID signing signs the app and DMG and requires the certificate and private key in an accessible keychain. The scripts do not upload to Apple's notarization service or claim a notarization ticket. Signing alone does not make the package ready for unrestricted public distribution. Any later signing, notarization, or stapling that changes the DMG requires a new checksum of the final bytes.

Developer ID signing requests Apple's secure timestamp and therefore needs network access. The default ad hoc mode does not request a timestamp.

## Privacy

MenuMonitor reads local macOS system information only. It does not upload, track, or sell usage data.

## Monitoring details

- Overall CPU is the difference between successive Mach CPU tick samples (0-100% across all logical cores).
- CPU and RAM refresh approximately every second, process rankings every 3 seconds, power every 10 seconds, and disk every 15 seconds. Automatic sampling pauses when all app windows are closed, minimized or the app is hidden. Refresh requests are coalesced while sampling is in flight.
- RAM usage estimates non-purgeable anonymous, wired and compressed resident memory; it is not the macOS memory pressure metric. Disk usage is measured on the writable Data volume (with a root-volume fallback).
- Process CPU is the recent `ps` average; a multicore process can exceed 100%. Process memory is RSS, not Activity Monitor's memory footprint. GPU is identification only, not utilization. Battery state uses IOKit, without a periodic `pmset` subprocess.
- Invalid or failed measurements retain the last value and are marked stale; the health summary does not treat stale data as healthy.

## Validation and CI

```bash
swift test --package-path MenuMonitor-1
```

Run the app on supported macOS versions on both Intel and Apple Silicon to verify Mach/IOKit behavior, desktop power reporting, wake from sleep, and Activity Monitor comparisons. For the target machines, check native launch and CPU/RAM/process readings on both the Mac mini M2 Pro and Mac Pro 2019, and confirm sampling pauses while the app is hidden or all windows are minimized/closed. Packaging checks do not replace these manual checks.

The existing `.github/workflows/macos.yml` runs tests and an app build; it does not upload an installer or publish releases.

An optional, separately reviewed `.github/workflows/package-dmg.yml` can add a manual **Package universal DMG** workflow. It runs native tests on `macos-15` (Apple Silicon) and `macos-15-intel` (Intel), then builds one ad hoc universal DMG and uploads its checksum and build information with it. Upload happens only after tests and packaging verification succeed. The workflow retains artifacts for seven days and has no release or tag creation step.

**Artifact access follows repository access. This repository is public, so an uploaded Actions artifact must not be treated as private.** Adding the optional workflow does not run it automatically; request approval before dispatching it if public artifact access is not intended. Local packaging remains available without the optional workflow.

The [successful CI run on 6 December 2026](https://github.com/OndrejAdamec/MenuMonitor/actions/runs/47637738971) belongs to commit `1049298e3c53d2057d96cc2ae5da91fc6f65204c` and predates these universal DMG scripts. It is not evidence that the new DMG flow or either target Mac has been tested. Packaging and target-machine validation remain pending until their own results are recorded.
