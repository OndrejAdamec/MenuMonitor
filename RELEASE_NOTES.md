# Release Notes

## v1.1.0

MenuMonitor v1.1.0 makes the app more useful as a quick "what is slowing down my Mac?" utility.

### New

- Added a health summary for CPU, memory, disk, and battery pressure.
- Added custom menu bar display options: CPU/RAM, CPU, RAM, disk, battery, or network speed.
- Added live network download and upload speed in the main panel.
- Improved the README with a clearer pitch, privacy note, screenshot, and build instructions.

### Changed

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
