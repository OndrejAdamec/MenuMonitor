import Foundation
import Darwin
import IOKit.ps

// No AppKit or main-actor state is accessed from the sampling queues.
enum SystemReaders {
    static func memory(total: UInt64) -> MemoryInfo? {
        let host = mach_host_self()
        defer { _ = mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        let capacity = MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { buffer in
                host_statistics64(host, HOST_VM_INFO64, buffer, &count)
            }
        }
        // Accept an older kernel's shorter reply if all fields we use exist.
        guard let offset = MemoryLayout<vm_statistics64_data_t>.offset(of: \.internal_page_count),
              result == KERN_SUCCESS, Int(count) <= capacity,
              Int(count) * MemoryLayout<integer_t>.stride >= offset + MemoryLayout<UInt32>.size else { return nil }
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        return MemoryInfo.estimate(internalPages: UInt64(stats.internal_page_count),
                                   wired: UInt64(stats.wire_count),
                                   compressed: UInt64(stats.compressor_page_count),
                                   purgeable: UInt64(stats.purgeable_count),
                                   pageSize: UInt64(pageSize), total: total)
    }

    static func disk() -> DiskInfo? {
        // APFS separates the boot system snapshot from the writable Data volume.
        for path in ["/System/Volumes/Data", "/"] {
            guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path),
                  let total = attrs[.systemSize] as? NSNumber,
                  let free = attrs[.systemFreeSize] as? NSNumber,
                  total.compare(NSNumber(value: 0)) == .orderedDescending,
                  free.compare(NSNumber(value: 0)) != .orderedAscending,
                  free.uint64Value <= total.uint64Value else { continue }
            return DiskInfo(totalBytes: total.uint64Value, freeBytes: free.uint64Value)
        }
        return nil
    }

    static func power() -> PowerInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let rawType = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let sourceType = rawType as String
        let onBattery = sourceType == kIOPSBatteryPowerValue
        for source in sources {
            guard let raw = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() else { continue }
            // Avoid the complex [String: Any] subscript expression from v13.
            let description = raw as NSDictionary
            let type = description.object(forKey: kIOPSTypeKey) as? String
            let present = (description.object(forKey: kIOPSIsPresentKey) as? NSNumber)?.boolValue ?? true
            guard type == kIOPSInternalBatteryType, present else { continue }
            let current = description.object(forKey: kIOPSCurrentCapacityKey) as? NSNumber
            let maxCapacity = description.object(forKey: kIOPSMaxCapacityKey) as? NSNumber
            let charging = (description.object(forKey: kIOPSIsChargingKey) as? NSNumber)?.boolValue ?? false
            let charged = (description.object(forKey: kIOPSIsChargedKey) as? NSNumber)?.boolValue ?? false
            let percentage = PowerFormatting.percentage(current: current?.doubleValue, maximum: maxCapacity?.doubleValue)
            let state = PowerFormatting.state(onBattery: onBattery, charging: charging,
                                              charged: charged, onAC: sourceType == kIOPSACPowerValue)
            return PowerInfo(isOnBattery: onBattery, percentage: percentage, stateText: state)
        }
        // Desktop Macs and UPS-only setups have no internal battery percentage.
        return PowerInfo(isOnBattery: onBattery, percentage: nil,
                         stateText: sourceType == kIOPSACPowerValue ? "Plugged In" : sourceType)
    }
}
