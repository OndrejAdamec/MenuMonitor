import Foundation
import XCTest
@testable import MenuMonitor

final class WorkflowTests: XCTestCase {
    // Regression: the launch refresh must not be followed by a second forced
    // ps/disk/power read on the first timer tick.
    func testFirstTickAfterLaunchRefreshOnlySamplesCPUAndRAM() {
        var planner = SamplePlanner()
        XCTAssertEqual(planner.plan(at: 100, force: true),
                       SamplePlan(system: true, disk: true, power: true, processes: true))
        planner.systemFinished()
        planner.processesFinished()
        XCTAssertEqual(planner.plan(at: 101), SamplePlan(system: true))
        planner.systemFinished()
        XCTAssertEqual(planner.plan(at: 103), SamplePlan(system: true, processes: true))
    }

    func testResumeAfterLongPauseSamplesEverythingWithoutForce() {
        var planner = SamplePlanner()
        _ = planner.plan(at: 0, force: true)
        planner.systemFinished()
        planner.processesFinished()
        XCTAssertEqual(planner.plan(at: 60), SamplePlan(system: true, disk: true, power: true, processes: true))
    }

    func testPlannerKeepsQueuesIndependentAndCoalesced() {
        var planner = SamplePlanner()
        _ = planner.plan(at: 0, force: true)
        // A stuck ps does not block CPU/RAM; an in-flight system read blocks only itself.
        planner.systemFinished()
        XCTAssertEqual(planner.plan(at: 5, force: true), SamplePlan(system: true, disk: true, power: true))
        XCTAssertEqual(planner.plan(at: 6, force: true), SamplePlan())
        planner.processesFinished()
        XCTAssertEqual(planner.plan(at: 7), SamplePlan(processes: true))
    }

    func testMonotonicClockIsNonDecreasing() {
        let a = MonotonicClock.now()
        let b = MonotonicClock.now()
        XCTAssertGreaterThan(a, 0)
        XCTAssertGreaterThanOrEqual(b, a)
    }

    private func ticks(busy: UInt32, idle: UInt32) -> SystemCPUTicks {
        SystemCPUTicks(user: busy, system: 0, idle: idle, nice: 0)
    }

    func testCPUWarmupIsPendingNotUnavailable() {
        var tracker = CPUReadingTracker()
        var reading = Reading<Double>()
        tracker.apply(ticks(busy: 0, idle: 0), at: 0, to: &reading)
        XCTAssertTrue(reading.isPending)
        XCTAssertNil(reading.value)
        tracker.apply(ticks(busy: 25, idle: 75), at: 1, to: &reading)
        XCTAssertEqual(reading.current, 25)
        XCTAssertFalse(reading.isPending)
    }

    func testCPUFailureIsUnavailableNotPending() {
        var tracker = CPUReadingTracker()
        var reading = Reading<Double>()
        tracker.apply(nil, at: 0, to: &reading)
        XCTAssertFalse(reading.isPending)
        XCTAssertNil(reading.current)
    }

    // Regression: a gap (sleep counted by the monotonic clock, or a hidden window)
    // must rebaseline instead of averaging across it, and the old value is stale.
    func testCPURebaselinesAfterGapAndMarksOldValueStale() {
        var tracker = CPUReadingTracker()
        var reading = Reading<Double>()
        tracker.apply(ticks(busy: 0, idle: 0), at: 0, to: &reading)
        tracker.apply(ticks(busy: 100, idle: 0), at: 1, to: &reading)
        XCTAssertEqual(reading.current, 100)
        tracker.apply(ticks(busy: 100, idle: 10_000), at: 1 + CPUReadingTracker.maxGap + 1, to: &reading)
        XCTAssertNil(reading.current)
        XCTAssertTrue(reading.isStale)
        XCTAssertEqual(reading.value, 100)
        tracker.apply(ticks(busy: 110, idle: 10_030), at: 13, to: &reading)
        XCTAssertEqual(reading.current, 25)
    }

    func testCPUWakeDiscontinuityRebaselines() {
        var tracker = CPUReadingTracker()
        var reading = Reading<Double>()
        tracker.apply(ticks(busy: 0, idle: 0), at: 0, to: &reading)
        tracker.apply(ticks(busy: 50, idle: 50), at: 1, to: &reading)
        tracker.markDiscontinuity()
        tracker.apply(ticks(busy: 50, idle: 5_000), at: 2, to: &reading)
        XCTAssertTrue(reading.isStale)
        tracker.apply(ticks(busy: 60, idle: 5_010), at: 3, to: &reading)
        XCTAssertEqual(reading.current, 50)
    }

    func testCPUClockGoingBackwardsRebaselines() {
        var tracker = CPUReadingTracker()
        var reading = Reading<Double>()
        tracker.apply(ticks(busy: 0, idle: 0), at: 10, to: &reading)
        tracker.apply(ticks(busy: 10, idle: 0), at: 5, to: &reading)
        XCTAssertNil(reading.value)
        tracker.apply(ticks(busy: 10, idle: 10), at: 6, to: &reading)
        XCTAssertEqual(reading.current, 0)
    }

    func testHealthWarmingUpVersusUnavailable() {
        var snapshot = MonitoringSnapshot()
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .warmingUp)
        snapshot.memory.record(MemoryInfo(usedBytes: 40, totalBytes: 100))
        snapshot.disk.record(DiskInfo(totalBytes: 100, freeBytes: 50))
        snapshot.power.record(PowerInfo(isOnBattery: false, percentage: nil, stateText: "Plugged In"))
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .warmingUp, "CPU needs two samples")
        snapshot.cpu.record(nil)
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .unavailable)
        snapshot.cpu.record(10)
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .normal)
        snapshot.cpu.markStale()
        XCTAssertEqual(HealthStatus.evaluate(snapshot), .unavailable)
    }

    func testHealthSuggestsMatchingProcessList() {
        var snapshot = MonitoringSnapshot()
        snapshot.cpu.record(95)
        XCTAssertEqual(HealthStatus.evaluate(snapshot).suggestedTopMode, .cpu)
        snapshot.cpu.record(75)
        XCTAssertEqual(HealthStatus.evaluate(snapshot).suggestedTopMode, .cpu)
        snapshot.cpu.record(10)
        snapshot.memory.record(MemoryInfo(usedBytes: 95, totalBytes: 100))
        XCTAssertEqual(HealthStatus.evaluate(snapshot).suggestedTopMode, .ram)
        snapshot.memory.record(MemoryInfo(usedBytes: 10, totalBytes: 100))
        snapshot.disk.record(DiskInfo(totalBytes: 100, freeBytes: 1))
        XCTAssertNil(HealthStatus.evaluate(snapshot).suggestedTopMode)
    }

    func testReadingMarkStaleWithoutValueStaysPending() {
        var reading = Reading<Double>()
        reading.markStale()
        XCTAssertTrue(reading.isPending)
        XCTAssertFalse(reading.isStale)
    }
}
