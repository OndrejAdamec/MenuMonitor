import Foundation
import XCTest
@testable import MenuMonitor

final class MonitoringTests: XCTestCase {
    func testCadenceAndForcedRefresh() {
        var cadence = Cadence()
        XCTAssertTrue(cadence.due(at: 100, interval: 3))
        XCTAssertFalse(cadence.due(at: 102.99, interval: 3))
        XCTAssertTrue(cadence.due(at: 103, interval: 3))
        XCTAssertTrue(cadence.due(at: 104, interval: 3, force: true))
        XCTAssertFalse(cadence.due(at: 106, interval: 3))
        XCTAssertTrue(cadence.due(at: 107, interval: 3))
    }

    func testInFlightRefreshesAreCoalesced() {
        var gate = RefreshGate()
        XCTAssertTrue(gate.begin(at: 1, interval: 1))
        for i in 2...100 {
            XCTAssertFalse(gate.begin(at: Double(i), interval: 1, force: true))
        }
        gate.finish()
        XCTAssertTrue(gate.begin(at: 101, interval: 1))
        XCTAssertFalse(gate.begin(at: 102, interval: 1))
        gate.finish()
    }

    func testReadingRetainsValueOnFailureButNotAsCurrent() {
        var reading = Reading<Double>()
        reading.record(nil)
        XCTAssertNil(reading.current)
        XCTAssertFalse(reading.isStale)
        reading.record(0)
        XCTAssertEqual(reading.current, 0)
        reading.record(nil)
        XCTAssertEqual(reading.value, 0)
        XCTAssertNil(reading.current)
        XCTAssertTrue(reading.isStale)
        reading.record(33)
        XCTAssertEqual(reading.current, 33)
        XCTAssertFalse(reading.isStale)
    }

    func testHealthCannotBeHealthyWithoutFreshData() {
        var snapshot = MonitoringSnapshot()
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .unavailable)
        snapshot.cpu.record(95)
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .heavyCPU)
        snapshot.cpu.record(20)
        snapshot.memory.record(MemoryInfo(usedBytes: 40, totalBytes: 100))
        snapshot.disk.record(DiskInfo(totalBytes: 100, freeBytes: 50))
        snapshot.power.record(PowerInfo(isOnBattery: false, percentage: nil, stateText: "Plugged In"))
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .normal)
        snapshot.power.record(PowerInfo(isOnBattery: true, percentage: nil, stateText: "On Battery"))
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .unavailable)
        snapshot.power.record(PowerInfo(isOnBattery: false, percentage: nil, stateText: "Plugged In"))
        snapshot.cpu.record(nil)
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .unavailable)
        snapshot.disk.record(DiskInfo(totalBytes: 100, freeBytes: 5))
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .lowDisk)
    }

    func testMemoryEstimateExcludesPurgeableAndWidensSums() throws {
        let usage = try XCTUnwrap(MemoryInfo.estimate(internalPages: 100, wired: 30, compressed: 20,
                                                    purgeable: 10, pageSize: 4096, total: 4096 * 200))
        XCTAssertEqual(usage.usedBytes, 140 * 4096)
        XCTAssertEqual(usage.usedFraction, 0.7, accuracy: 1e-9)
        let big = UInt64(UInt32.max)
        XCTAssertEqual(MemoryInfo.estimate(internalPages: big, wired: big, compressed: big,
                                           purgeable: 0, pageSize: 1, total: .max)?.usedBytes, big * 3)
    }

    func testMemoryEstimateRejectsInvalidAndClamps() {
        XCTAssertNil(MemoryInfo.estimate(internalPages: 1, wired: 0, compressed: 0,
                                          purgeable: 0, pageSize: 0, total: 100))
        XCTAssertNil(MemoryInfo.estimate(internalPages: .max, wired: 1, compressed: 0,
                                          purgeable: 0, pageSize: 1, total: .max))
        XCTAssertNil(MemoryInfo.estimate(internalPages: .max, wired: 0, compressed: 0,
                                          purgeable: 0, pageSize: 2, total: .max))
        XCTAssertEqual(MemoryInfo.estimate(internalPages: 2, wired: 3, compressed: 4,
                                           purgeable: 99, pageSize: 1, total: 5)?.usedBytes, 5)
    }

    func testPowerFormatting() {
        XCTAssertEqual(PowerFormatting.percentage(current: 50, maximum: 100), 50)
        XCTAssertEqual(PowerFormatting.percentage(current: 120, maximum: 100), 100)
        XCTAssertNil(PowerFormatting.percentage(current: 50, maximum: 0))
        XCTAssertNil(PowerFormatting.percentage(current: -.infinity, maximum: 100))
        XCTAssertEqual(PowerFormatting.state(onBattery: true, charging: true, charged: false, onAC: false), "On Battery")
        XCTAssertEqual(PowerFormatting.state(onBattery: false, charging: true, charged: false, onAC: true), "Charging")
        XCTAssertEqual(PowerFormatting.state(onBattery: false, charging: false, charged: true, onAC: true), "Charged")
        XCTAssertEqual(PowerFormatting.state(onBattery: false, charging: false, charged: false, onAC: true), "Plugged In")
    }

    func testProcessParserHandlesTabsSpacesNamesAndInvalidValues() {
        let text = """
           10  12.5  1024  /Applications/Name With Spaces
        \t11\t250.0\t2048\t/usr/bin/worker
        12 nan 100 bad
        13 -2 100 bad
        14 1 18446744073709551615 bad
        15 1 100 excluded
        16 1 100
        0 1 100 bad
        17 2 300 /usr/bin/test
        """
        let rows = ProcessSampler.parse(text, appByPID: [11: "Worker App"], excluding: [15])
        XCTAssertEqual(rows.map(\.pid), [10, 11, 17])
        XCTAssertEqual(rows[0].name, "Name With Spaces")
        XCTAssertEqual(rows[0].memoryBytes, 1024 * 1024)
        XCTAssertEqual(rows[1].name, "Worker App")
        XCTAssertEqual(rows[1].cpuPercent, 250)
    }

    func testRankingUsesBothMetricsAndStableTies() {
        let snapshots = [
            ProcessSnapshot(pid: 3, name: "C", cpuPercent: 70, memoryBytes: 100),
            ProcessSnapshot(pid: 2, name: "B", cpuPercent: 70, memoryBytes: 100),
            ProcessSnapshot(pid: 1, name: "A", cpuPercent: 10, memoryBytes: 200),
            ProcessSnapshot(pid: 4, name: "D", cpuPercent: 5, memoryBytes: 1000)
        ]
        let ranks = ProcessSampler.rankings(snapshots, limit: 2)
        XCTAssertEqual(ranks.cpu.map(\.id), [2, 3])
        XCTAssertEqual(ranks.ram.map(\.id), [4, 1])
        XCTAssertTrue(ProcessSampler.rankings(snapshots, limit: 0).cpu.isEmpty)
    }

    func testBoundedRankingMatchesFullSort() {
        let rows = (1...500).map { n in
            ProcessSnapshot(pid: Int32(n), name: "P\(n)", cpuPercent: Double(n % 31), memoryBytes: UInt64(n % 41) * 1024)
        }
        let fullCPU = rows.sorted {
            if $0.cpuPercent != $1.cpuPercent { return $0.cpuPercent > $1.cpuPercent }
            if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
            return $0.pid < $1.pid
        }.prefix(5).map(\.pid)
        let fullRAM = rows.sorted {
            if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
            if $0.cpuPercent != $1.cpuPercent { return $0.cpuPercent > $1.cpuPercent }
            return $0.pid < $1.pid
        }.prefix(5).map(\.pid)
        let ranks = ProcessSampler.rankings(rows)
        XCTAssertEqual(ranks.cpu.map(\.id), fullCPU)
        XCTAssertEqual(ranks.ram.map(\.id), fullRAM)
    }

    func testDisplayEqualityIncludesAllVisibleFields() {
        let old = RankedAppUsage(id: 1, name: "A", primaryText: "10%", secondaryText: "1 MB")
        XCTAssertNotEqual(old, RankedAppUsage(id: 1, name: "B", primaryText: "10%", secondaryText: "1 MB"))
        XCTAssertNotEqual(old, RankedAppUsage(id: 1, name: "A", primaryText: "10%", secondaryText: "2 MB"))
    }

    func testLargePipeIsDrainedBeforeWait() throws {
        // 1 MiB exceeds ordinary pipe capacity. stderr is also larger than a pipe.
        let result = try XCTUnwrap(CommandOutput.read(executable: "/bin/sh",
            arguments: ["-c", "head -c 1048576 /dev/zero >&2; head -c 1048576 /dev/zero"], timeout: 10))
        XCTAssertEqual(result.data.count, 1_048_576)
    }

    func testCommandFailureAndWatchdog() {
        XCTAssertNil(CommandOutput.read(executable: "/not/a/real/executable", arguments: []))
        XCTAssertNil(CommandOutput.read(executable: "/bin/sh", arguments: ["-c", "exit 7"]))
        // exec replaces the shell, so no child inherits the output pipe.
        XCTAssertNil(CommandOutput.read(executable: "/bin/sh", arguments: ["-c", "exec sleep 30"], timeout: 0.1))
    }

    func testCPUResetAfterPause() {
        var sampler = CPUUsageSampler()
        XCTAssertNil(sampler.update(SystemCPUTicks(user: 0, system: 0, idle: 0, nice: 0)))
        XCTAssertEqual(sampler.update(SystemCPUTicks(user: 10, system: 0, idle: 0, nice: 0)), 100)
        sampler.reset()
        XCTAssertNil(sampler.update(SystemCPUTicks(user: 200, system: 0, idle: 1000, nice: 0)))
        XCTAssertEqual(sampler.update(SystemCPUTicks(user: 200, system: 0, idle: 1010, nice: 0)), 0)
    }
}
