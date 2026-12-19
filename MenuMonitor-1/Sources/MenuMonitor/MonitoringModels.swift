import Foundation

struct RankedAppUsage: Identifiable, Equatable, Sendable {
    let id: Int32
    let name: String
    let primaryText: String
    let secondaryText: String?
}

struct ProcessSnapshot: Equatable, Sendable {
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

struct PowerInfo: Equatable, Sendable {
    let isOnBattery: Bool
    let percentage: Int?
    let stateText: String
}

struct DiskInfo: Equatable, Sendable {
    let totalBytes: UInt64
    let freeBytes: UInt64

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(totalBytes - min(freeBytes, totalBytes)) / Double(totalBytes)
    }
}

struct MemoryInfo: Equatable, Sendable {
    let usedBytes: UInt64
    let totalBytes: UInt64

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(min(usedBytes, totalBytes)) / Double(totalBytes)
    }

    // Estimate resident, non-purgeable memory; not Apple's pressure metric.
    static func estimate(internalPages: UInt64, wired: UInt64, compressed: UInt64,
                         purgeable: UInt64, pageSize: UInt64, total: UInt64) -> Self? {
        guard pageSize > 0, total > 0 else { return nil }
        let anonymous = internalPages - min(internalPages, purgeable)
        let (first, overflow1) = anonymous.addingReportingOverflow(wired)
        let (pages, overflow2) = first.addingReportingOverflow(compressed)
        let (bytes, overflow3) = pages.multipliedReportingOverflow(by: pageSize)
        guard !overflow1, !overflow2, !overflow3 else { return nil }
        return Self(usedBytes: min(bytes, total), totalBytes: total)
    }
}

enum TopMode: String, CaseIterable, Identifiable, Sendable {
    case cpu, ram
    var id: String { rawValue }
    var title: String { self == .cpu ? "CPU" : "RAM" }
}

// A failed refresh never turns a real measurement into a synthetic zero.
struct Reading<Value: Equatable & Sendable>: Equatable, Sendable {
    private(set) var value: Value?
    private(set) var isStale = false
    private(set) var lastAttemptFailed = false
    var current: Value? { isStale ? nil : value }
    // No value yet and nothing has failed: the first measurement is still warming up.
    var isPending: Bool { value == nil && !lastAttemptFailed }

    mutating func record(_ newValue: Value?) {
        if let newValue {
            value = newValue
            isStale = false
            lastAttemptFailed = false
        } else {
            isStale = value != nil
            lastAttemptFailed = true
        }
    }

    // The source restarted (e.g. after wake); keep the value but stop calling it current.
    mutating func markStale() { isStale = value != nil }
}

struct MonitoringSnapshot: Equatable, Sendable {
    var cpu = Reading<Double>()
    var memory = Reading<MemoryInfo>()
    var disk = Reading<DiskInfo>()
    var power = Reading<PowerInfo>()
}

// Monotonic time is supplied by the caller so cadence/backpressure are testable.
struct Cadence {
    private var lastStart: TimeInterval?

    mutating func due(at now: TimeInterval, interval: TimeInterval, force: Bool = false) -> Bool {
        if !force, let lastStart, now - lastStart < interval { return false }
        lastStart = now
        return true
    }
}

struct RefreshGate {
    private var cadence = Cadence()
    private(set) var isInFlight = false

    mutating func begin(at now: TimeInterval, interval: TimeInterval, force: Bool = false) -> Bool {
        guard !isInFlight, cadence.due(at: now, interval: interval, force: force) else { return false }
        isInFlight = true
        return true
    }

    mutating func finish() { isInFlight = false }
}

struct SamplePlan: Equatable, Sendable {
    var system = false
    var disk = false
    var power = false
    var processes = false
}

// Decides which readers run on a tick. Disk/power are only read together with a
// system sample; each queue has at most one request in flight.
struct SamplePlanner {
    static let systemInterval: TimeInterval = 1
    static let processInterval: TimeInterval = 3
    static let powerInterval: TimeInterval = 10
    static let diskInterval: TimeInterval = 15

    private var systemGate = RefreshGate()
    private var processGate = RefreshGate()
    private var diskCadence = Cadence()
    private var powerCadence = Cadence()

    mutating func plan(at now: TimeInterval, force: Bool = false) -> SamplePlan {
        var plan = SamplePlan()
        if systemGate.begin(at: now, interval: Self.systemInterval, force: force) {
            plan.system = true
            plan.disk = diskCadence.due(at: now, interval: Self.diskInterval, force: force)
            plan.power = powerCadence.due(at: now, interval: Self.powerInterval, force: force)
        }
        plan.processes = processGate.begin(at: now, interval: Self.processInterval, force: force)
        return plan
    }

    mutating func systemFinished() { systemGate.finish() }
    mutating func processesFinished() { processGate.finish() }
}

// Includes time spent asleep (unlike ProcessInfo.systemUptime), so cadences and
// the CPU rebaseline gap see a sleep as elapsed time.
enum MonotonicClock {
    static func now() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }
}

func formattedBytes(_ value: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
}

enum PowerFormatting {
    static func percentage(current: Double?, maximum: Double?) -> Int? {
        guard let current, let maximum, current.isFinite, maximum.isFinite,
              current >= 0, maximum > 0 else { return nil }
        return Int((min(current, maximum) / maximum * 100).rounded())
    }

    static func state(onBattery: Bool, charging: Bool, charged: Bool, onAC: Bool) -> String {
        if onBattery { return "On Battery" }
        if charging { return "Charging" }
        if charged { return "Charged" }
        return onAC ? "Plugged In" : "Power"
    }
}

enum HealthStatus: Equatable {
    case heavyCPU, highMemory, lowDisk, lowBattery, busyCPU, warmingUp, unavailable, normal

    static func evaluate(_ snapshot: MonitoringSnapshot) -> Self {
        if let cpu = snapshot.cpu.current, cpu >= 90 { return .heavyCPU }
        if let ram = snapshot.memory.current, ram.usedFraction >= 0.9 { return .highMemory }
        if let disk = snapshot.disk.current, disk.usedFraction >= 0.9 { return .lowDisk }
        if let power = snapshot.power.current, power.isOnBattery,
           let percentage = power.percentage, percentage <= 20 { return .lowBattery }
        if let cpu = snapshot.cpu.current, cpu >= 70 { return .busyCPU }
        if let power = snapshot.power.current, power.isOnBattery, power.percentage == nil { return .unavailable }
        // (has a current value, still waiting for its first sample)
        let states = [(snapshot.cpu.current != nil, snapshot.cpu.isPending),
                      (snapshot.memory.current != nil, snapshot.memory.isPending),
                      (snapshot.disk.current != nil, snapshot.disk.isPending),
                      (snapshot.power.current != nil, snapshot.power.isPending)]
        if states.allSatisfy({ $0.0 }) { return .normal }
        // Missing data only because first samples are still arriving is not a failure.
        if states.contains(where: { !$0.0 && !$0.1 }) { return .unavailable }
        return .warmingUp
    }

    // The process list that explains this warning, if any.
    var suggestedTopMode: TopMode? {
        switch self {
        case .heavyCPU, .busyCPU: return .cpu
        case .highMemory: return .ram
        default: return nil
        }
    }
}
