import Darwin
import XCTest
@testable import MenuMonitor

final class CPUUsageSamplerTests: XCTestCase {
    // Deliberately encode the documented ABI order independently of production.
    private func sample(_ user: UInt32, _ system: UInt32, _ idle: UInt32, _ nice: UInt32,
                        result: kern_return_t = KERN_SUCCESS,
                        count: mach_msg_type_number_t = 4) -> SystemCPUTicks? {
        SystemCPUTicks.read { buffer, returnedCount in
            XCTAssertEqual(returnedCount, 4)
            buffer[0] = Int32(bitPattern: user)
            buffer[1] = Int32(bitPattern: system)
            buffer[2] = Int32(bitPattern: idle)
            buffer[3] = Int32(bitPattern: nice)
            returnedCount = count
            return result
        }
    }

    func testMachStateOrderAndUnsignedBitPatterns() throws {
        let ticks = try XCTUnwrap(sample(11, 22, 33, .max))
        XCTAssertEqual(ticks.user, 11)
        XCTAssertEqual(ticks.system, 22)
        XCTAssertEqual(ticks.idle, 33)
        XCTAssertEqual(ticks.nice, .max)
    }

    func testFirstSampleOnlyEstablishesBaseline() {
        var sampler = CPUUsageSampler()
        XCTAssertNil(sampler.update(sample(500, 300, 900, 20)))
        XCTAssertEqual(sampler.update(sample(500, 300, 1000, 20)), 0)
    }

    func testIdleOnlyIsZeroAndEachBusyStateIsOneHundred() {
        let cases: [(UInt32, UInt32, UInt32, UInt32, Double)] = [
            (0, 0, 100, 0, 0),
            (100, 0, 0, 0, 100),
            (0, 100, 0, 0, 100),
            (0, 0, 0, 100, 100)
        ]
        for (user, system, idle, nice, expected) in cases {
            var sampler = CPUUsageSampler()
            XCTAssertNil(sampler.update(sample(0, 0, 0, 0)))
            XCTAssertEqual(sampler.update(sample(user, system, idle, nice)), expected)
        }
    }

    func testMixedUsage() throws {
        var sampler = CPUUsageSampler()
        XCTAssertNil(sampler.update(sample(1000, 2000, 3000, 4000)))
        let usage = try XCTUnwrap(sampler.update(sample(1010, 2020, 3060, 4010)))
        XCTAssertEqual(usage, 40, accuracy: 0.000001)
    }

    func testAllCountersWrap() throws {
        var sampler = CPUUsageSampler()
        XCTAssertNil(sampler.update(sample(.max - 4, .max - 4, .max - 4, .max - 4)))
        let usage = try XCTUnwrap(sampler.update(sample(5, 15, 55, 5)))
        XCTAssertEqual(usage, 40, accuracy: 0.000001)
    }

    func testSumExceedingUInt32Max() throws {
        var sampler = CPUUsageSampler()
        XCTAssertNil(sampler.update(sample(0, 0, 0, 0)))
        let usage = try XCTUnwrap(sampler.update(sample(.max, .max, .max, .max)))
        XCTAssertEqual(usage, 75, accuracy: 0.000001)
    }

    func testNoTicksDoesNotPublishNewValue() {
        var sampler = CPUUsageSampler()
        XCTAssertNil(sampler.update(sample(10, 10, 10, 10)))
        XCTAssertEqual(sampler.update(sample(20, 10, 10, 10)), 100)
        XCTAssertNil(sampler.update(sample(20, 10, 10, 10)))
        XCTAssertEqual(sampler.update(sample(20, 10, 20, 10)), 0)
    }

    func testFailedOrTruncatedReadDoesNotReplaceBaseline() {
        var sampler = CPUUsageSampler()
        XCTAssertNil(sampler.update(sample(10, 10, 10, 10, result: KERN_FAILURE)))
        XCTAssertNil(sampler.update(sample(100, 100, 100, 100)))
        let failed = sample(999, 999, 999, 999, result: KERN_FAILURE)
        let short = sample(999, 999, 999, 999, count: 3)
        let oversized = sample(999, 999, 999, 999, count: 5)
        XCTAssertNil(failed)
        XCTAssertNil(short)
        XCTAssertNil(oversized)
        XCTAssertNil(sampler.update(failed))
        XCTAssertNil(sampler.update(short))
        XCTAssertNil(sampler.update(oversized))
        XCTAssertEqual(sampler.update(sample(125, 100, 175, 100)), 25)
    }
}
