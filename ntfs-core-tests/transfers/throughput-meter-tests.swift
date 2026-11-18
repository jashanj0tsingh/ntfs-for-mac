import XCTest
@testable import NTFSCore

final class ThroughputMeterTests: XCTestCase {
    func test_rateOverSlidingWindow() {
        var meter = ThroughputMeter(window: 2)
        meter.record(totalBytes: 0, at: 0)
        meter.record(totalBytes: 100, at: 1)
        meter.record(totalBytes: 300, at: 2)
        XCTAssertEqual(meter.bytesPerSecond, 150, accuracy: 0.001)
        meter.record(totalBytes: 600, at: 3)   // sample at t=0 falls out of the window
        XCTAssertEqual(meter.bytesPerSecond, 250, accuracy: 0.001)
    }

    func test_noRateUntilTimePasses() {
        var meter = ThroughputMeter()
        XCTAssertEqual(meter.bytesPerSecond, 0)
        meter.record(totalBytes: 10, at: 5)
        XCTAssertEqual(meter.bytesPerSecond, 0)
        XCTAssertNil(meter.secondsRemaining(forBytes: 100))
    }

    func test_eta() {
        var meter = ThroughputMeter()
        meter.record(totalBytes: 0, at: 0)
        meter.record(totalBytes: 50, at: 1)
        XCTAssertEqual(meter.secondsRemaining(forBytes: 500) ?? -1, 10, accuracy: 0.001)
    }
}
