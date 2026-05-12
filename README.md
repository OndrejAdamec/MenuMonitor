# MenuMonitor

MenuMonitor is a lightweight macOS app that helps you quickly see what is slowing down your Mac.

It shows CPU, memory, disk, battery, GPU, and top app usage from a compact window. The app is designed for people who want a fast answer without opening Activity Monitor.

<img width="442" height="662" alt="MenuMonitor screenshot" src="https://github.com/user-attachments/assets/7f9e769f-004c-4b84-81da-5a3199475871" />

## Features

- Quick health summary that highlights CPU, memory, disk, or battery pressure
- CPU usage monitoring
- Memory usage monitoring
- Disk usage and free-space overview
- Battery and power status
- GPU information
- Top running apps by:
  - CPU
  - RAM
- Native macOS window and Dock integration
- Private by design: stats stay on your Mac

## Requirements

- macOS 13 or newer
- Xcode / Swift toolchain with Swift 6 support

## Build

```bash
cd MenuMonitor-1
swift build --configuration release
```

To create the `.app` bundle:

```bash
cd MenuMonitor-1
./build_app.sh
```

## Privacy

MenuMonitor reads local macOS system information only. It does not upload, track, or sell usage data.
