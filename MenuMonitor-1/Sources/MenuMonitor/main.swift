import SwiftUI
import AppKit
import Foundation
import IOKit.ps
import Metal
import Darwin

struct RankedAppUsage: Identifiable {
    let id: Int32
    let name: String
    let primaryText: String
    let secondaryText: String?
    let sortValue: Double
}

struct ProcessSnapshot {
    let pid: Int32
    let name: String
    let cpuPercent: Double
    let memoryBytes: UInt64
}

struct GPUInfo {
    let name: String
    let isLowPower: Bool
    let isHeadless: Bool
    let hasUnifiedMemory: Bool
}

struct PowerInfo {
    let isOnBattery: Bool
    let percentage: Int?
    let stateText: String
}

struct DiskInfo {
    let totalBytes: UInt64
    let freeBytes: UInt64

    var usedBytes: UInt64 {
        totalBytes > freeBytes ? totalBytes - freeBytes : 0
    }

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes), 0), 1)
    }
}

enum TopMode: String, CaseIterable, Identifiable {
    case cpu
    case ram

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .ram: return "RAM"
        }
    }
}

struct SystemHealth {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color

    static func current(
        cpuUsage: Double,
        ramFraction: Double,
        diskFraction: Double,
        powerInfo: PowerInfo
    ) -> SystemHealth {
        if cpuUsage >= 90 {
            return SystemHealth(
                title: "CPU is under heavy load",
                detail: "Check the top CPU apps below.",
                systemImage: "exclamationmark.triangle.fill",
                color: .red
            )
        }

        if ramFraction >= 0.9 {
            return SystemHealth(
                title: "Memory is almost full",
                detail: "Sort by RAM to find the biggest apps.",
                systemImage: "memorychip.fill",
                color: .orange
            )
        }

        if diskFraction >= 0.9 {
            return SystemHealth(
                title: "Disk space is running low",
                detail: "Free space soon to keep macOS responsive.",
                systemImage: "externaldrive.fill",
                color: .orange
            )
        }

        if powerInfo.isOnBattery, let percentage = powerInfo.percentage, percentage <= 20 {
            return SystemHealth(
                title: "Battery is low",
                detail: "Plug in soon or reduce heavy apps.",
                systemImage: "battery.25",
                color: .orange
            )
        }

        switch cpuUsage {
        case 70..<90:
            return SystemHealth(
                title: "Mac is working hard",
                detail: "A few apps are using more resources.",
                systemImage: "gauge.medium",
                color: .orange
            )
        default:
            return SystemHealth(
                title: "Mac looks healthy",
                detail: "No major resource pressure right now.",
                systemImage: "checkmark.circle.fill",
                color: .green
            )
        }
    }
}

final class SystemMonitor: ObservableObject, @unchecked Sendable {
    @Published var cpuUsage: Double = 0
    @Published var memoryUsedBytes: UInt64 = 0
    @Published var memoryTotalBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    @Published var diskInfo = DiskInfo(totalBytes: 0, freeBytes: 0)
    @Published var powerInfo = PowerInfo(isOnBattery: false, percentage: nil, stateText: "Unknown")
    @Published var gpuInfo: GPUInfo?
    @Published var topRows: [RankedAppUsage] = []
    @Published var topMode: TopMode = .cpu

    private let processLimit = 5
    private let samplingQueue = DispatchQueue(label: "menu.monitor.sample")
    private var timer: Timer?
    private var previousCPUTicks: [UInt32]?

    init() {
        gpuInfo = Self.currentGPUInfo()

        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        timer?.invalidate()
    }

    func refresh() {
        let totalMemory = memoryTotalBytes
        let processLimit = processLimit
        let topMode = topMode
        let runningApps = NSWorkspace.shared.runningApplications
        let appPairs: [(Int32, String)] = runningApps.compactMap { app in
            guard app.processIdentifier > 0 else { return nil }
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "PID \(app.processIdentifier)"
            return (app.processIdentifier, name)
        }
        let appByPID = Dictionary(uniqueKeysWithValues: appPairs)

        samplingQueue.async { [weak self] in
            guard let self else { return }

            let cpuUsage = Self.readSystemCPUUsage(previousTicks: &self.previousCPUTicks)
            let memory = Self.readMemoryUsage(totalMemory: totalMemory)
            let diskInfo = Self.readDiskInfo()
            let powerInfo = Self.readPowerInfo()
            let topRows = Self.readTopRows(mode: topMode, limit: processLimit, appByPID: appByPID)

            DispatchQueue.main.async {
                self.cpuUsage = cpuUsage
                self.memoryUsedBytes = memory.used
                self.memoryTotalBytes = memory.total
                self.diskInfo = diskInfo
                self.powerInfo = powerInfo
                self.topRows = topRows
            }
        }
    }

    func setTopMode(_ mode: TopMode) {
        topMode = mode
        refresh()
    }

    private static func currentGPUInfo() -> GPUInfo? {
        guard let device = MTLCopyAllDevices().first else { return nil }
        return GPUInfo(
            name: device.name,
            isLowPower: device.isLowPower,
            isHeadless: device.isHeadless,
            hasUnifiedMemory: device.hasUnifiedMemory
        )
    }

    private static func readSystemCPUUsage(previousTicks: inout [UInt32]?) -> Double {
        var loadInfo = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)

        let result = withUnsafeMutablePointer(to: &loadInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }

        guard result == KERN_SUCCESS else { return 0 }

        let ticks = [
            UInt32(loadInfo.cpu_ticks.0),
            UInt32(loadInfo.cpu_ticks.1),
            UInt32(loadInfo.cpu_ticks.2),
            UInt32(loadInfo.cpu_ticks.3)
        ]

        guard let oldTicks = previousTicks else {
            previousTicks = ticks
            return 0
        }

        let deltas = zip(ticks, oldTicks).map { max(Int64($0) - Int64($1), 0) }
        previousTicks = ticks

        let total = deltas.reduce(0, +)
        let idleIndex = Int(CPU_STATE_IDLE)
        let idle = deltas.indices.contains(idleIndex) ? deltas[idleIndex] : 0
        guard total > 0 else { return 0 }

        return (Double(total - idle) / Double(total)) * 100.0
    }

    private static func readMemoryUsage(totalMemory: UInt64) -> (used: UInt64, total: UInt64) {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)

        let result = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        guard result == KERN_SUCCESS else { return (0, totalMemory) }

        var pageSize: vm_size_t = 0
        let pageSizeResult = host_page_size(mach_host_self(), &pageSize)
        guard pageSizeResult == KERN_SUCCESS else { return (0, totalMemory) }

        let usedPages = UInt64(vmStats.active_count + vmStats.inactive_count + vmStats.wire_count + vmStats.compressor_page_count)
        return (usedPages * UInt64(pageSize), totalMemory)
    }

    private static func readDiskInfo() -> DiskInfo {
        do {
            let attributes = try FileManager.default.attributesOfFileSystem(forPath: "/")
            let total = (attributes[.systemSize] as? NSNumber)?.uint64Value ?? 0
            let free = (attributes[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
            return DiskInfo(totalBytes: total, freeBytes: free)
        } catch {
            return DiskInfo(totalBytes: 0, freeBytes: 0)
        }
    }

    private static func readPowerInfo() -> PowerInfo {
        if let info = readPowerInfoFromIOKit() {
            return info
        }
        if let info = readPowerInfoFromPMSet() {
            return info
        }
        return PowerInfo(isOnBattery: false, percentage: nil, stateText: "Unavailable")
    }

    private static func readPowerInfoFromIOKit() -> PowerInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sourceType = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? else {
            return nil
        }

        let list = (IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]) ?? []
        let details = list.compactMap { source in
            IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any]
        }

        let batteryDetails = details.first { detail in
            let type = detail[kIOPSTransportTypeKey as String] as? String
            return type == kIOPSInternalType
        } ?? details.first

        let current = batteryDetails?[kIOPSCurrentCapacityKey as String] as? Int
        let max = batteryDetails?[kIOPSMaxCapacityKey as String] as? Int
        let isCharging = (batteryDetails?[kIOPSIsChargingKey as String] as? Bool) ?? false
        let isCharged = ((batteryDetails?[kIOPSIsChargedKey as String] as? Bool) ?? false)
        let isOnBattery = sourceType == kIOPSBatteryPowerValue

        let percentage: Int?
        if let current, let max, max > 0 {
            percentage = Int((Double(current) / Double(max)) * 100.0)
        } else {
            percentage = nil
        }

        let stateText: String
        if isCharging {
            stateText = "Charging"
        } else if isCharged {
            stateText = "Charged"
        } else if isOnBattery {
            stateText = "On Battery"
        } else if sourceType == kIOPSACPowerValue {
            stateText = "Plugged In"
        } else {
            stateText = "Power"
        }

        return PowerInfo(isOnBattery: isOnBattery, percentage: percentage, stateText: stateText)
    }

    private static func readPowerInfoFromPMSet() -> PowerInfo? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "batt"]

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return nil
        }

        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) else {
            return nil
        }

        let lowercased = text.lowercased()
        let isOnBattery = lowercased.contains("battery power")
        let isCharging = lowercased.contains("charging")
        let isCharged = lowercased.contains("charged")

        let percentage = text.firstMatch(using: #"(\d+)%"#).flatMap(Int.init)

        let stateText: String
        if isCharging {
            stateText = "Charging"
        } else if isCharged {
            stateText = "Charged"
        } else if isOnBattery {
            stateText = "On Battery"
        } else if lowercased.contains("ac power") {
            stateText = "Plugged In"
        } else {
            stateText = "Power"
        }

        return PowerInfo(isOnBattery: isOnBattery, percentage: percentage, stateText: stateText)
    }

    private static func readTopRows(mode: TopMode, limit: Int, appByPID: [Int32: String]) -> [RankedAppUsage] {
        switch mode {
        case .cpu:
            return readCPURows(limit: limit, appByPID: appByPID)
        case .ram:
            return readRAMRows(limit: limit, appByPID: appByPID)
        }
    }

    private static func readCPURows(limit: Int, appByPID: [Int32: String]) -> [RankedAppUsage] {
        let snapshots = readProcessSnapshots(appByPID: appByPID)
        return snapshots
            .sorted { lhs, rhs in
                if lhs.cpuPercent == rhs.cpuPercent {
                    return lhs.memoryBytes > rhs.memoryBytes
                }
                return lhs.cpuPercent > rhs.cpuPercent
            }
            .prefix(limit)
            .map { snapshot in
                RankedAppUsage(
                    id: snapshot.pid,
                    name: snapshot.name,
                    primaryText: percentString(snapshot.cpuPercent),
                    secondaryText: byteString(snapshot.memoryBytes),
                    sortValue: snapshot.cpuPercent
                )
            }
    }

    private static func readRAMRows(limit: Int, appByPID: [Int32: String]) -> [RankedAppUsage] {
        let snapshots = readProcessSnapshots(appByPID: appByPID)
        return snapshots
            .sorted { lhs, rhs in
                if lhs.memoryBytes == rhs.memoryBytes {
                    return lhs.cpuPercent > rhs.cpuPercent
                }
                return lhs.memoryBytes > rhs.memoryBytes
            }
            .prefix(limit)
            .map { snapshot in
                RankedAppUsage(
                    id: snapshot.pid,
                    name: snapshot.name,
                    primaryText: byteString(snapshot.memoryBytes),
                    secondaryText: percentString(snapshot.cpuPercent),
                    sortValue: Double(snapshot.memoryBytes)
                )
            }
    }

    private static func readProcessSnapshots(appByPID: [Int32: String]) -> [ProcessSnapshot] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-arcxo", "pid=,%cpu=,rss=,comm="]

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return []
        }

        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }

        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return [] }

        let lines = text.split(whereSeparator: \.isNewline)
        let selfPID = ProcessInfo.processInfo.processIdentifier

        return lines.compactMap { line in
            let parts = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 4,
                  let pid = Int32(parts[0]),
                  pid != selfPID,
                  let cpu = Double(parts[1]),
                  let rssKB = UInt64(parts[2]) else {
                return nil
            }

            let rawName = String(parts[3])
            let cleanedName = cleanedProcessName(rawName)
            let displayName = appByPID[pid] ?? cleanedName

            return ProcessSnapshot(
                pid: pid,
                name: displayName,
                cpuPercent: cpu,
                memoryBytes: rssKB * 1024
            )
        }
    }

    private static func cleanedProcessName(_ rawName: String) -> String {
        let url = URL(fileURLWithPath: rawName)
        let lastComponent = url.lastPathComponent
        if !lastComponent.isEmpty && lastComponent != "/" {
            return lastComponent
        }
        return rawName
    }

    private static func percentString(_ value: Double) -> String {
        String(format: "%.1f%%", value)
    }

    private static func byteString(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

}

extension String {
    func firstMatch(using pattern: String) -> String? {
        let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
        let range = NSRange(startIndex..<endIndex, in: self)
        guard let match = regex?.firstMatch(in: self, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: self) else {
            return nil
        }
        return String(self[captureRange])
    }
}

struct MetricRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

struct UsageBarRow: View {
    let label: String
    let fraction: Double
    let summaryText: String
    let secondaryText: String
    let mode: Mode

    enum Mode {
        case usage
        case battery
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)

            GeometryReader { geometry in
                let width = max(geometry.size.width, 1)
                let clamped = min(max(fraction, 0), 1)
                let fillWidth = width * clamped

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.16))
                    RoundedRectangle(cornerRadius: 6)
                        .fill(barColor(for: clamped))
                        .frame(width: fillWidth)
                }
            }
            .frame(height: 12)

            VStack(alignment: .trailing, spacing: 1) {
                Text(summaryText)
                    .monospacedDigit()
                Text(secondaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(width: 116, alignment: .trailing)
        }
    }

    private func barColor(for value: Double) -> Color {
        switch mode {
        case .usage:
            switch value {
            case 0.9...:
                return .red
            case 0.75...:
                return .orange
            default:
                return .green
            }
        case .battery:
            switch value {
            case ..<0.2:
                return .red
            case ..<0.5:
                return .orange
            default:
                return .green
            }
        }
    }
}

struct HealthSummaryRow: View {
    let health: SystemHealth

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: health.systemImage)
                .foregroundStyle(health.color)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(health.title)
                    .font(.subheadline.weight(.semibold))
                Text(health.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

struct ContentView: View {
    @EnvironmentObject private var monitor: SystemMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("MenuMonitor")
                    .font(.headline)
                Text("Find what is slowing down your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HealthSummaryRow(health: health)

            VStack(spacing: 8) {
                UsageBarRow(
                    label: "CPU",
                    fraction: monitor.cpuUsage / 100,
                    summaryText: "\(Int(monitor.cpuUsage.rounded()))% used",
                    secondaryText: percentString(monitor.cpuUsage),
                    mode: .usage
                )
                UsageBarRow(
                    label: "RAM",
                    fraction: ramFraction,
                    summaryText: "\(Int((ramFraction * 100).rounded()))% used",
                    secondaryText: "\(Self.byteString(monitor.memoryUsedBytes)) used",
                    mode: .usage
                )
                UsageBarRow(
                    label: "Disk",
                    fraction: monitor.diskInfo.usedFraction,
                    summaryText: monitor.diskInfo.totalBytes > 0 ? "\(Int((monitor.diskInfo.usedFraction * 100).rounded()))% used" : "Unavailable",
                    secondaryText: monitor.diskInfo.totalBytes > 0 ? "\(Self.byteString(monitor.diskInfo.freeBytes)) free" : "",
                    mode: .usage
                )
                UsageBarRow(
                    label: "Power",
                    fraction: powerFraction,
                    summaryText: powerSummaryText(monitor.powerInfo),
                    secondaryText: powerSecondaryText(monitor.powerInfo),
                    mode: .battery
                )
                MetricRow(label: "GPU", value: gpuText(monitor.gpuInfo))
            }

            Divider()

            Picker("Top list", selection: Binding(
                get: { monitor.topMode },
                set: { monitor.setTopMode($0) }
            )) {
                ForEach(TopMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)

            Text("Top 5 apps by \(monitor.topMode.title)")
                .font(.subheadline.weight(.semibold))

            if monitor.topRows.isEmpty {
                Text("No active apps found right now.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(monitor.topRows) { row in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                                .lineLimit(1)
                            if let secondaryText = row.secondaryText {
                                Text(secondaryText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(row.primaryText)
                            .monospacedDigit()
                    }
                }
            }

            Divider()

            HStack {
                Button("Refresh") {
                    monitor.refresh()
                }
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 380)
    }

    private var health: SystemHealth {
        SystemHealth.current(
            cpuUsage: monitor.cpuUsage,
            ramFraction: ramFraction,
            diskFraction: monitor.diskInfo.usedFraction,
            powerInfo: monitor.powerInfo
        )
    }

    private var ramFraction: Double {
        guard monitor.memoryTotalBytes > 0 else { return 0 }
        return min(max(Double(monitor.memoryUsedBytes) / Double(monitor.memoryTotalBytes), 0), 1)
    }

    private var powerFraction: Double {
        guard let percentage = monitor.powerInfo.percentage else { return 0 }
        return min(max(Double(percentage) / 100, 0), 1)
    }

    private func percentString(_ value: Double) -> String {
        String(format: "%.1f%%", value)
    }

    private func powerSummaryText(_ info: PowerInfo) -> String {
        if let percentage = info.percentage {
            return "\(percentage)%"
        }
        return info.stateText
    }

    private func powerSecondaryText(_ info: PowerInfo) -> String {
        if info.percentage != nil {
            return info.stateText
        }
        return info.stateText == "Unknown" ? "Unavailable" : info.stateText
    }

    private func gpuText(_ info: GPUInfo?) -> String {
        guard let info else { return "Unavailable" }
        var tags: [String] = []
        if info.isLowPower { tags.append("Low Power") }
        if info.hasUnifiedMemory { tags.append("Unified Memory") }
        if info.isHeadless { tags.append("Headless") }
        return tags.isEmpty ? info.name : "\(info.name) • \(tags.joined(separator: ", "))"
    }

    private static func byteString(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct MenuMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var monitor = SystemMonitor()

    var body: some Scene {
        WindowGroup("MenuMonitor") {
            ContentView()
                .environmentObject(monitor)
        }
        .windowResizability(.contentSize)
    }
}
