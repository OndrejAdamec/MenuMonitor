import Darwin
import Foundation

struct SystemCPUTicks: Sendable {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    static func read() -> Self? {
        let host = mach_host_self()
        defer { _ = mach_port_deallocate(mach_task_self_, host) }
        return read { buffer, count in
            host_statistics(host, HOST_CPU_LOAD_INFO, buffer, &count)
        }
    }

    // Injectable Mach call: tests can exercise errors and truncated responses.
    static func read(using statistics: (UnsafeMutablePointer<integer_t>, inout mach_msg_type_number_t) -> kern_return_t) -> Self? {
        var info = host_cpu_load_info()
        let expected = mach_msg_type_number_t(Int(CPU_STATE_MAX))
        var count = expected
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(expected)) { buffer in
                statistics(buffer, &count)
            }
        }
        guard result == KERN_SUCCESS, count == expected else { return nil }

        // Read the native unsigned 32-bit counters without copying or assuming
        // the Swift-imported tuple member types. Use XNU's state indices.
        return withUnsafeBytes(of: info.cpu_ticks) { bytes -> Self? in
            guard bytes.count == Int(expected) * MemoryLayout<UInt32>.stride else { return nil }
            func tick(_ state: Int) -> UInt32 {
                bytes.loadUnaligned(fromByteOffset: state * MemoryLayout<UInt32>.stride, as: UInt32.self)
            }
            return Self(user: tick(Int(CPU_STATE_USER)),
                        system: tick(Int(CPU_STATE_SYSTEM)),
                        idle: tick(Int(CPU_STATE_IDLE)),
                        nice: tick(Int(CPU_STATE_NICE)))
        }
    }
}

struct CPUUsageSampler {
    private var previousTicks: SystemCPUTicks?

    mutating func reset() { previousTicks = nil }

    // nil means no new measurement; the caller retains its displayed value.
    mutating func update(_ ticks: SystemCPUTicks?) -> Double? {
        guard let ticks else { return nil }
        let previous = previousTicks
        previousTicks = ticks
        guard let previous else { return nil }

        // Subtract in the counter's original width (one wrap is allowed),
        // then widen before summing so four large deltas cannot overflow.
        let busy = UInt64(ticks.user &- previous.user)
            + UInt64(ticks.system &- previous.system)
            + UInt64(ticks.nice &- previous.nice)
        let idle = UInt64(ticks.idle &- previous.idle)
        let total = busy + idle
        guard total > 0 else { return nil }
        return Double(busy) / Double(total) * 100.0
    }
}

// Turns raw tick reads into a Reading: fails only when ticks are unavailable,
// rebaselines after a long gap (sleep, hidden window, outage) or an explicit
// discontinuity, and never shows a pre-gap value as current.
struct CPUReadingTracker {
    static let maxGap: TimeInterval = 10
    private var sampler = CPUUsageSampler()
    private var lastSampleTime: TimeInterval?
    private var hasBaseline = false

    mutating func markDiscontinuity() {
        sampler.reset()
        lastSampleTime = nil
        hasBaseline = false
    }

    mutating func apply(_ ticks: SystemCPUTicks?, at time: TimeInterval, to reading: inout Reading<Double>) {
        guard let ticks else { reading.record(nil); return }
        if let last = lastSampleTime, time - last > Self.maxGap || time < last { markDiscontinuity() }
        lastSampleTime = time
        let hadBaseline = hasBaseline
        hasBaseline = true
        if let usage = sampler.update(ticks) {
            reading.record(usage)
        } else if !hadBaseline {
            reading.markStale()
        }
    }
}
