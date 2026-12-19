import SwiftUI
import AppKit

struct SystemHealth {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color
    var suggestedTopMode: TopMode? = nil

    static func current(_ snapshot: MonitoringSnapshot) -> Self {
        let status = HealthStatus.evaluate(snapshot)
        var health = describe(status)
        health.suggestedTopMode = status.suggestedTopMode
        return health
    }

    private static func describe(_ status: HealthStatus) -> Self {
        switch status {
        case .heavyCPU:
            return Self(title: "CPU is under heavy load", detail: "Check the top CPU processes below.",
                        systemImage: "exclamationmark.triangle.fill", color: .red)
        case .highMemory:
            return Self(title: "RAM usage is high", detail: "Estimated used RAM; check memory pressure in Activity Monitor.",
                        systemImage: "memorychip.fill", color: .orange)
        case .lowDisk:
            return Self(title: "Disk space is running low", detail: "Free space soon to keep macOS responsive.",
                        systemImage: "externaldrive.fill", color: .orange)
        case .lowBattery:
            return Self(title: "Battery is low", detail: "Plug in soon or reduce heavy usage.",
                        systemImage: "battery.25", color: .orange)
        case .busyCPU:
            return Self(title: "Mac is working hard", detail: "Check the top CPU processes below.",
                        systemImage: "gauge.medium", color: .orange)
        case .warmingUp:
            return Self(title: "Measuring…", detail: "Collecting the first samples.",
                        systemImage: "clock", color: .secondary)
        case .unavailable:
            return Self(title: "Waiting for system data", detail: "Some statistics are unavailable or stale.",
                        systemImage: "clock", color: .secondary)
        case .normal:
            return Self(title: "Mac looks healthy", detail: "No major resource usage warnings right now.",
                        systemImage: "checkmark.circle.fill", color: .green)
        }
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
    let fraction: Double?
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
                let clamped = min(max(fraction ?? 0, 0), 1)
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
    var currentTopMode: TopMode? = nil
    var showTopMode: (TopMode) -> Void = { _ in }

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

            // Make the advice actionable when the list below shows the other metric.
            if let mode = health.suggestedTopMode, mode != currentTopMode {
                Button("Show \(mode.title)") { showTopMode(mode) }
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }
}

@MainActor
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

            HealthSummaryRow(health: SystemHealth.current(monitor.snapshot),
                             currentTopMode: monitor.topMode,
                             showTopMode: { monitor.setTopMode($0) })

            VStack(spacing: 8) {
                UsageBarRow(
                    label: "CPU",
                    fraction: monitor.snapshot.cpu.value.map { $0 / 100 },
                    summaryText: monitor.snapshot.cpu.value.map { "\(Int($0.rounded()))% used" } ?? missingText(monitor.snapshot.cpu),
                    secondaryText: monitor.snapshot.cpu.isStale ? "Last sample" : monitor.snapshot.cpu.value.map { _ in coresText } ?? "",
                    mode: .usage
                )
                UsageBarRow(
                    label: "RAM",
                    fraction: monitor.snapshot.memory.value?.usedFraction,
                    summaryText: monitor.snapshot.memory.value.map { "\(Int(($0.usedFraction * 100).rounded()))% used" } ?? missingText(monitor.snapshot.memory),
                    secondaryText: monitor.snapshot.memory.isStale ? "Last sample" : monitor.snapshot.memory.value.map { "\(formattedBytes($0.usedBytes)) used" } ?? "",
                    mode: .usage
                )
                UsageBarRow(
                    label: "Disk",
                    fraction: monitor.snapshot.disk.value?.usedFraction,
                    summaryText: monitor.snapshot.disk.value.map { "\(Int(($0.usedFraction * 100).rounded()))% used" } ?? missingText(monitor.snapshot.disk),
                    secondaryText: monitor.snapshot.disk.isStale ? "Last sample" : monitor.snapshot.disk.value.map { "\(formattedBytes($0.freeBytes)) free" } ?? "",
                    mode: .usage
                )
                if let power = monitor.snapshot.power.value, let percentage = power.percentage {
                    UsageBarRow(
                        label: "Power",
                        fraction: Double(percentage) / 100,
                        summaryText: "\(percentage)%",
                        secondaryText: monitor.snapshot.power.isStale ? "Last sample" : power.stateText,
                        mode: .battery
                    )
                } else {
                    MetricRow(label: "Power", value: monitor.snapshot.power.isStale ? "Last: \(monitor.snapshot.power.value?.stateText ?? "Unavailable")" : monitor.snapshot.power.value?.stateText ?? missingText(monitor.snapshot.power))
                }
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
            .pickerStyle(.segmented)

            Text("Top 5 processes by \(monitor.topMode.title)")
                .font(.subheadline.weight(.semibold))

            Text(monitor.topMode == .cpu ? "Recent CPU average (per logical core)" : "Resident memory (RSS)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if monitor.rankings.isStale {
                Text("Last available process list")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if monitor.topRows.isEmpty {
                Text(monitor.rankings.value != nil ? "No processes found."
                     : monitor.rankings.isPending ? "Measuring…" : "Process statistics unavailable.")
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
                .keyboardShortcut("r", modifiers: .command)
                .help("Refresh now (⌘R)")
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 380)
    }

    private var coresText: String {
        "\(ProcessInfo.processInfo.activeProcessorCount) cores avg"
    }

    private func missingText<Value>(_ reading: Reading<Value>) -> String {
        reading.isPending ? "Measuring…" : "Unavailable"
    }

    private func gpuText(_ info: GPUInfo?) -> String {
        guard let info else { return "Unavailable" }
        var tags: [String] = []
        if info.isLowPower { tags.append("Low Power") }
        if info.hasUnifiedMemory { tags.append("Unified Memory") }
        if info.isHeadless { tags.append("Headless") }
        return tags.isEmpty ? info.name : "\(info.name) • \(tags.joined(separator: ", "))"
    }


}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
@MainActor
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
