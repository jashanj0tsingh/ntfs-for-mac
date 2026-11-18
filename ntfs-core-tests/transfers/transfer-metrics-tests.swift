import XCTest
@testable import NTFSCore

final class TransferMetricsTests: XCTestCase {
    func test_reportTimesTheScanFirstByteAndWholeCopy() {
        let now = Recorder<TimeInterval>()
        let progress = TransferProgress(clock: { now.values.last ?? 0 })
        now.append(10); progress.beginScanning()
        progress.discovered(bytes: 300_000_000)
        now.append(10.5); progress.advance(bytes: 100_000_000)
        now.append(12); progress.finishScanning()
        now.append(13.5); progress.advance(bytes: 200_000_000)
        progress.finishFile()
        now.append(14); progress.end(.finished)

        let report = progress.report
        XCTAssertEqual(report.state, .finished)
        XCTAssertEqual(report.files, 1)
        XCTAssertEqual(report.bytes, 300_000_000)
        XCTAssertEqual(report.duration, 4)
        XCTAssertEqual(report.scanDuration, 2)
        XCTAssertEqual(report.timeToFirstByte, 0.5)
        XCTAssertEqual(report.averageBytesPerSecond, 300_000_000 / 3.5, accuracy: 0.001)   // first byte → end
    }

    func test_reportForAPlanKnownUpFrontHasNoScan() {
        let progress = TransferProgress(clock: { 0 })
        progress.begin(totalBytes: 10, totalFiles: 1)
        progress.end(.cancelled)
        XCTAssertEqual(progress.report.scanDuration, 0)
        XCTAssertNil(progress.report.timeToFirstByte)
        XCTAssertEqual(progress.report.averageBytesPerSecond, 0)
    }

    func test_heartbeatLineHasNumbersOnly() {
        var s = TransferProgress.Snapshot()
        s.state = .running
        s.isScanning = true
        s.completedFiles = 12; s.totalFiles = 340
        s.completedBytes = 1_250_000_000; s.totalBytes = 45_000_000_000
        s.bytesPerSecond = 98_300_000
        s.currentName = "secret.txt"
        XCTAssertEqual(s.metricsLine, "running (scanning) · 12/340 files · 1250.0/45000.0 MB · 98.3 MB/s")
        s.isScanning = false
        s.secondsRemaining = 452
        XCTAssertEqual(s.metricsLine, "running · 12/340 files · 1250.0/45000.0 MB · 98.3 MB/s · 452 s left")
    }

    func test_summaryLine() {
        let report = TransferReport(state: .finished, files: 340, bytes: 45_100_000_000, duration: 401.25,
                                    scanDuration: 31.2, timeToFirstByte: 0.4, averageBytesPerSecond: 112_400_000)
        XCTAssertEqual(report.summaryLine,
                       "finished in 401.2 s · 340 files · 45100.0 MB · 112.4 MB/s from first byte · scan 31.2 s · first byte after 0.40 s")
        let failed = TransferReport(state: .failed("Disk full at /Volumes/secret"), files: 0, bytes: 0, duration: 1,
                                    scanDuration: nil, timeToFirstByte: nil, averageBytesPerSecond: 0)
        XCTAssertEqual(failed.summaryLine, "failed in 1.0 s · 0 files · 0.0 MB · 0.0 MB/s from first byte")
    }

    func test_ioStatsDeltaAndLine() {
        let before = NTFSIOStats(reads: 10, writes: 2, readBytes: 1_000, writeBytes: 4_096)
        let after = NTFSIOStats(reads: 1_010, writes: 102, readBytes: 102_401_000, writeBytes: 838_865_096)
        let delta = after.since(before)
        XCTAssertEqual(delta, NTFSIOStats(reads: 1_000, writes: 100, readBytes: 102_400_000, writeBytes: 838_861_000))
        XCTAssertEqual(delta.line, "1000 reads (102.4 MB, avg 102.4 KB) · 100 writes (838.9 MB, avg 8388.6 KB)")
        XCTAssertEqual(NTFSIOStats(reads: 0, writes: 0, readBytes: 0, writeBytes: 0).line, "0 reads · 0 writes")
    }
}
