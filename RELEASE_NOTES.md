# Release Notes

## v1.1.0 — Unreleased

MenuMonitor v1.1.0 makes the app more useful as a quick "what is slowing down my Mac?" utility. The app remains version `1.1.0`, build `2`, with a minimum macOS version of `13.0`.

### New

- Added a health summary for CPU, memory, disk, and battery pressure.
- Added native window and Dock behavior so the app is visible like a normal macOS app.
- Improved the README with a clearer pitch, privacy note, screenshot, and build instructions.

### Changed

- Removed the menu-bar mode and menu-bar display picker.
- Removed network monitoring because it was unreliable in this build.
- Kept the Top list picker focused on CPU and RAM.
- Removed unsupported GPU and Power options from the top-app ranking picker.
- Kept GPU and Power as normal system summary rows instead of rankings. GPU reports device information, not utilization.

### Performance and reliability

- Corrected overall CPU sampling using successive Mach counter readings, native state order, unsigned counters, and wrap-aware differences. A missing or invalid sample retains the last value rather than publishing a synthetic zero.
- Moved system and process sampling onto separate background queues, coalesced overlapping refresh requests, and used separate update intervals for process, disk, and power data.
- Paused automatic sampling when the app is hidden or all windows are closed/minimized; reset the CPU baseline after a long sampling gap.
- Marked failed readings as stale and excluded them from healthy-state decisions.
- Clarified the RAM estimate and process RSS values, read disk space from the writable Data volume with a root-volume fallback, and read battery/power state through IOKit.
- Improved process parsing and bounded CPU/RAM rankings, and added a timeout to command execution.
- Added regression tests for counter wrapping and errors, refresh scheduling, stale data, memory estimates, process parsing/rankings, and command failures.

### Universal packaging

- Added explicit release builds for Apple Silicon (`arm64`) and Intel (`x86_64`) and combined them into one universal app for machines such as Mac mini M2 Pro and Mac Pro 2019.
- Added `package_dmg.sh` to produce a compressed read-only DMG containing the app and an Applications link.
- Added checks for each input architecture, the final universal architecture set, and code signatures across both slices.
- Added DMG integrity verification and a read-only mount check of the packaged app.
- Added a SHA-256 checksum of the finished DMG, checksum verification, and `BUILD-INFO.txt` with build provenance and verification status.
- Kept ad hoc app signing and an unsigned DMG container as the local default, with an explicit Developer ID Application option to sign both. No notarization upload or public release is performed.
- Documented an optional manual CI workflow for native unit tests on both architectures and storage of the verified installer as an Actions artifact. That workflow is a separate opt-in change; public-repository artifacts are not private.

### Build locally

From the repository root on macOS with a Swift 6 toolchain and macOS SDK:

```bash
swift test --package-path MenuMonitor-1
bash MenuMonitor-1/package_dmg.sh
```

Expected files, created only after successful packaging:

```text
MenuMonitor-1/dist/MenuMonitor-1.1.0-universal/
  MenuMonitor-1.1.0-universal.dmg
  MenuMonitor-1.1.0-universal.dmg.sha256
  BUILD-INFO.txt
```

The output directory must be new. Use `--output-dir` to select another destination. See the README for signing and verification commands.

### Validation status

The [macOS CI run from 6 December 2026](https://github.com/OndrejAdamec/MenuMonitor/actions/runs/47637738971) succeeded for commit `1049298e3c53d2057d96cc2ae5da91fc6f65204c`: unit tests, the then-current app build, and its signature check. That run did not build a universal DMG or upload an installer artifact.

**The new packaging flow has not yet been validated on macOS.** Native application checks on Mac mini M2 Pro and Mac Pro 2019 are also pending. A successful architecture/signature/DMG check does not demonstrate correct telemetry or Gatekeeper acceptance. No notarization or public 1.1.0 release is claimed here.
