import Foundation
import AppKit
import Combine
import Metal

// Owns notification tokens so they are removed when the monitor goes away.
private final class ObserverBag: @unchecked Sendable {
    var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    deinit { for (center, token) in tokens { center.removeObserver(token) } }
}

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot = MonitoringSnapshot()
    @Published private(set) var rankings = Reading<ProcessRankings>()
    @Published private(set) var topMode: TopMode = .cpu
    let gpuInfo: GPUInfo?

    private let totalMemory = ProcessInfo.processInfo.physicalMemory
    private let systemQueue = DispatchQueue(label: "menu.monitor.system", qos: .utility)
    private let processQueue = DispatchQueue(label: "menu.monitor.processes", qos: .utility)
    private var planner = SamplePlanner()
    private var cpuTracker = CPUReadingTracker()
    private var timerTask: Task<Void, Never>?
    private let observers = ObserverBag()

    init() {
        // One-time device discovery, no GPU utilization claim.
        if let device = MTLCreateSystemDefaultDevice() {
            gpuInfo = GPUInfo(name: device.name, isLowPower: device.isLowPower,
                              isHeadless: device.isHeadless, hasUnifiedMemory: device.hasUnifiedMemory)
        } else { gpuInfo = nil }
        refresh()
        observe(NotificationCenter.default, [
            NSWindow.didChangeOcclusionStateNotification,
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
            NSApplication.didBecomeActiveNotification
        ]) { $0.updateSchedule() }
        observe(NSWorkspace.shared.notificationCenter, [NSWorkspace.didWakeNotification]) { $0.didWake() }
        // The window may not exist yet; the first tick stops the timer if nothing is visible.
        startTimer()
    }

    deinit { timerTask?.cancel() }

    var topRows: [RankedAppUsage] { rankings.value?.rows(for: topMode) ?? [] }
    func setTopMode(_ mode: TopMode) { if mode != topMode { topMode = mode } }
    func refresh() { requestSamples(force: true) }

    private func observe(_ center: NotificationCenter, _ names: [Notification.Name],
                         _ handler: @escaping @MainActor (SystemMonitor) -> Void) {
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { handler(self) } }
            }
            observers.tokens.append((center, token))
        }
    }

    private var isVisible: Bool {
        let app = NSApplication.shared
        return !app.isHidden && app.windows.contains {
            $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
        }
    }

    // No timer runs while hidden/occluded; visibility notifications restart it.
    private func updateSchedule() {
        if isVisible {
            guard timerTask == nil else { return }
            // Not forced: cadences already make anything older than its interval due.
            requestSamples(force: false)
            startTimer()
        } else {
            stopTimer()
        }
    }

    private func didWake() {
        cpuTracker.markDiscontinuity()
        if isVisible { refresh() }
    }

    private func startTimer() {
        guard timerTask == nil else { return }
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                guard self.isVisible else { self.stopTimer(); return }
                self.requestSamples(force: false)
            }
        }
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func requestSamples(force: Bool) {
        let plan = planner.plan(at: MonotonicClock.now(), force: force)
        if plan.system {
            let total = totalMemory
            systemQueue.async { [weak self] in
                let sampledAt = MonotonicClock.now()
                let ticks = SystemCPUTicks.read()
                let memory = SystemReaders.memory(total: total)
                let disk = plan.disk ? SystemReaders.disk() : nil
                let power = plan.power ? SystemReaders.power() : nil
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.planner.systemFinished()
                    var next = self.snapshot
                    self.cpuTracker.apply(ticks, at: sampledAt, to: &next.cpu)
                    next.memory.record(memory)
                    if plan.disk { next.disk.record(disk) }
                    if plan.power { next.power.record(power) }
                    if next != self.snapshot { self.snapshot = next }
                }
            }
        }

        // Slow process enumeration cannot block the CPU/RAM queue. Only one
        // request of each kind may be in flight; manual refreshes are coalesced.
        if plan.processes {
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
                    self.planner.processesFinished()
                    var next = self.rankings
                    next.record(result)
                    if next != self.rankings { self.rankings = next }
                }
            }
        }
    }
}
