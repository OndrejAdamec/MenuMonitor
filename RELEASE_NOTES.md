# Release Notes

## v1.2.0

- Automatic sampling pauses while all windows are hidden, minimized or fully covered.
- Removed duplicate startup sampling and reset CPU measurements after wake.
- Added CPU/RAM shortcuts in the health summary, clearer warmup feedback and Command-R refresh.
- Added 12 regression tests.

Requires macOS 13 or later. The download is locally signed and not notarized by Apple. macOS may block it on first launch.

## v1.1.0

MenuMonitor v1.1.0 makes the app more useful as a quick "what is slowing down my Mac?" utility.

### New

- Added a health summary for CPU, memory, disk, and battery pressure.
- Added native window and Dock behavior so the app is visible like a normal macOS app.
- Improved the README with a clearer pitch, privacy note, screenshot, and build instructions.

### Changed

- Removed the menu-bar mode and menu-bar display picker.
- Removed network monitoring because it was unreliable in this build.
- Kept the Top list picker focused on CPU and RAM.
- Removed unsupported GPU and Power options from the top-app ranking picker.
- Kept GPU and Power as normal system summary rows instead of rankings.

### Build

The app version is now `1.1.0` with build number `2`.

To package it locally:

```bash
cd MenuMonitor-1
./build_app.sh
zip -r MenuMonitor-v1.1.0.zip MenuMonitor.app
```
