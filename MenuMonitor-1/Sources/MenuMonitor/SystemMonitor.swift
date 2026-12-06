import Foundation
import AppKit
import Combine
import Metal

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot = MonitoringSnapshot()
    @Published private(set) var rankings = Reading<ProcessRankings>()
    @Published private(set) var topMode: TopMode = .cpu
    let gpuInfo: GPUInfo?

    private let totalMemory = ProcessInfo.processInfo.physicalMemory
    private let systemQueue = DispatchQueue(label: "menu.monitor.system", qos: .utility)
    private let processQueue = DispatchQueue(label: "menu.monitor.processes", qos: .utility)
    private var systemGate = RefreshGate()
    private var processGate = RefreshGate()
    private var diskCadence = Cadence()
    private var powerCadence = Cadence()
    private var cpuSampler = CPUUsageSampler()
    private var lastCPUTime: TimeInterval?
    private var timerTask: Task<Void, Never>?
    private var wasVisible = false

    init() {
        // One-time device discovery, no GPU utilization claim.
        if let device = MTLCreateSystemDefaultDevice() {
            gpuInfo = GPUInfo(name: device.name, isLowPower: device.isLowPower,
                              isHeadless: device.isHeadless, hasUnifiedMemory: device.hasUnifiedMemory)
        } else { gpuInfo = nil }
        refresh()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    deinit { timerTask?.cancel() }

    var topRows: [RankedAppUsage] { rankings.value?.rows(for: topMode) ?? [] }
    func setTopMode(_ mode: TopMode) { if mode != topMode { topMode = mode } }
    func refresh() { requestSamples(force: true) }

    private func tick() {
        let app = NSApplication.shared
        let visible = !app.isHidden && app.windows.contains { $0.isVisible && !$0.isMiniaturized }
        guard visible else { wasVisible = false; return }
        let resumed = !wasVisible
        wasVisible = true
        requestSamples(force: resumed)
    }

    private func requestSamples(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if systemGate.begin(at: now, interval: 1, force: force) {
            let readDisk = diskCadence.due(at: now, interval: 15, force: force)
            let readPower = powerCadence.due(at: now, interval: 10, force: force)
            let total = totalMemory
            systemQueue.async { [weak self] in
                let sampledAt = ProcessInfo.processInfo.systemUptime
                let ticks = SystemCPUTicks.read()
                let memory = SystemReaders.memory(total: total)
                let disk = readDisk ? SystemReaders.disk() : nil
                let power = readPower ? SystemReaders.power() : nil
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.systemGate.finish()
                    var next = self.snapshot
                    // Rebaseline after long sleep/pause or a long statistics outage.
                    if let last = self.lastCPUTime, sampledAt - last > 10 { self.cpuSampler.reset() }
                    next.cpu.record(self.cpuSampler.update(ticks))
                    if ticks != nil { self.lastCPUTime = sampledAt }
                    next.memory.record(memory)
                    if readDisk { next.disk.record(disk) }
                    if readPower { next.power.record(power) }
                    if next != self.snapshot { self.snapshot = next }
                }
            }
        }

        // Slow process enumeration cannot block the CPU/RAM queue. Only one
        // request of each kind may be in flight; manual refreshes are coalesced.
        if processGate.begin(at: now, interval: 3, force: force) {
            let pairs: [(Int32, String)] = NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.processIdentifier > 0 else { return nil }
                let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent
                    ?? "PID \(app.processIdentifier)"
                return (app.processIdentifier, name)
            }
            let names = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
            processQueue.async { [weak self] in
                let result = ProcessSampler.read(appByPID: names)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.processGate.finish()
                    var next = self.rankings
                    next.record(result)
                    if next != self.rankings { self.rankings = next }
                }
            }
        }
    }
}
