# MenuMonitor

MenuMonitor is a lightweight macOS app that helps you quickly see what is slowing down your Mac.

It shows CPU, memory, disk, battery, GPU, and top process usage from a compact window. The app is designed for people who want a fast answer without opening Activity Monitor.

<img width="442" height="662" alt="MenuMonitor screenshot" src="https://github.com/user-attachments/assets/7f9e769f-004c-4b84-81da-5a3199475871" />

## Features

- Quick health summary that highlights CPU, memory, disk, or battery pressure, with a one-click jump to the matching process list
- Refresh with the button or ⌘R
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

## Monitoring details

- Overall CPU is the difference between successive Mach CPU tick samples (0-100% across all logical cores).
- CPU and RAM refresh approximately every second, process rankings every 3 seconds, power every 10 seconds, and disk every 15 seconds. Cadences use a monotonic clock that includes sleep, so readings that went past their interval while the app was hidden or the Mac slept are re-read on the next tick; only the launch refresh, wake from sleep and Refresh (⌘R) force every reader.
- Automatic sampling stops when no app window is visible (closed, minimized, fully covered, or the app hidden): the timer is cancelled rather than waking every second, and window/app visibility notifications restart it. CPU/RAM/disk/power and `ps` run on separate queues with at most one request of each kind in flight; refresh requests are coalesced.
- Overall CPU needs two samples. Until the first values arrive the window shows "Measuring…" instead of "Unavailable". After wake from sleep or a gap over 10 seconds the CPU baseline is reset, so the value is never averaged across sleep; the previous value is shown as a last sample until a fresh one arrives.
- RAM usage estimates non-purgeable anonymous, wired and compressed resident memory; it is not the macOS memory pressure metric. Disk usage is measured on the writable Data volume (with a root-volume fallback).
- Process CPU is the recent `ps` average; a multicore process can exceed 100%. Process memory is RSS, not Activity Monitor's memory footprint. GPU is identification only, not utilization. Battery state uses IOKit, without a periodic `pmset` subprocess.
- Invalid or failed measurements retain the last value and are marked stale; the health summary does not treat stale data as healthy, and distinguishes warming up from unavailable data.

## Tests

```bash
cd MenuMonitor-1
swift test
```

The tests use XCTest, which requires a full Xcode installation; with Command Line Tools only, `swift test` cannot resolve the `XCTest` module.

Run the app on macOS 13 through 27 (Intel and Apple Silicon where supported) to verify Mach/IOKit behavior, power states, wake from sleep, and Activity Monitor comparisons. The macOS CI workflow runs the tests and a signed local app build; it does not publish releases.
