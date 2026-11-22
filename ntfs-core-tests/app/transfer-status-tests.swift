import XCTest
@testable import NTFSCore

final class TransferStatusTests: XCTestCase {
    private func status(_ s: TransferProgress.Snapshot, cancelling: Bool = false) -> TransferStatus {
        TransferStatus(s, isCancelling: cancelling, bytes: { "\($0)B" }, duration: { "\(Int($0))s" })
    }

    private func snapshot(_ state: TransferProgress.State = .running, scanning: Bool = false) -> TransferProgress.Snapshot {
        var s = TransferProgress.Snapshot()
        s.state = state
        s.isScanning = scanning
        s.totalFiles = 340; s.completedFiles = 12
        s.totalBytes = 4_000; s.completedBytes = 1_000
        s.bytesPerSecond = 250
        s.secondsRemaining = 12
        s.currentName = "movie.mkv"
        s.elapsed = 30
        return s
    }

    func test_aDeleteIsWordedAsADelete() {
        let done = TransferStatus(snapshot(.finished), isCancelling: false, kind: .delete, bytes: { "\($0)B" }, duration: { "\(Int($0))s" })
        XCTAssertEqual(done.detail, "Deleted 12 files (1000B)")
        let stopped = TransferStatus(snapshot(.cancelled), isCancelling: false, kind: .delete, bytes: { "\($0)B" }, duration: { "\(Int($0))s" })
        XCTAssertEqual(stopped.detail, "Deleted 12 files (1000B) before stopping")
        let stopping = TransferStatus(snapshot(), isCancelling: true, kind: .delete, bytes: { "\($0)B" }, duration: { "\(Int($0))s" })
        XCTAssertEqual(stopping.detail, "Stopping after the current file")
        let scanning = TransferStatus(snapshot(scanning: true), isCancelling: false, kind: .delete, bytes: { "\($0)B" }, duration: { "\(Int($0))s" })
        XCTAssertEqual(scanning.detail, "Found 340 files (4000B) · deleted 12 (1000B) · 250B/s")
    }

    func test_whileScanningShowsWhatHasBeenFoundAndCopiedWithoutAPercentage() {
        let st = status(snapshot(scanning: true))
        XCTAssertEqual(st.headline, "Scanning · 30s elapsed")
        XCTAssertNil(st.fraction, "total still growing: the bar slides instead of filling")
        XCTAssertNil(st.percent)
        XCTAssertEqual(st.detail, "Found 340 files (4000B) · copied 12 (1000B) · 250B/s")
        XCTAssertEqual(st.currentItem, "movie.mkv")
    }

    func test_onceTheTotalIsKnownShowsPercentageAmountsSpeedAndTimeLeft() {
        let st = status(snapshot())
        XCTAssertEqual(st.headline, "30s elapsed · 12s left")
        XCTAssertEqual(st.percent, "25%")
        XCTAssertEqual(st.fraction, 0.25)
        XCTAssertEqual(st.detail, "1000B of 4000B · 12 of 340 files · 250B/s")
        XCTAssertEqual(st.currentItem, "movie.mkv")
    }

    func test_speedAndTimeLeftAppearOnlyOnceMeasured() {
        var s = snapshot()
        s.bytesPerSecond = 0; s.secondsRemaining = nil; s.currentName = ""
        let st = status(s)
        XCTAssertEqual(st.headline, "30s elapsed")
        XCTAssertEqual(st.detail, "1000B of 4000B · 12 of 340 files")
        XCTAssertNil(st.currentItem)
    }

    func test_cancelPressedButStillWindingDown() {
        let st = status(snapshot(), cancelling: true)
        XCTAssertEqual(st.headline, "Cancelling…")
        XCTAssertEqual(st.percent, "25%")
        XCTAssertEqual(st.detail, "Finishing the current chunk and removing the partial file")
        XCTAssertNil(st.currentItem)
    }

    func test_pendingFailedAndCancelled() {
        XCTAssertEqual(status(snapshot(.pending)).headline, "Starting…")
        XCTAssertNil(status(snapshot(.pending)).fraction)
        XCTAssertNil(status(snapshot(.pending)).percent)

        let failed = status(snapshot(.failed("The drive is full.")))
        XCTAssertEqual(failed.headline, "Failed")
        XCTAssertEqual(failed.detail, "The drive is full.")
        XCTAssertNil(failed.currentItem)

        let cancelled = status(snapshot(.cancelled))
        XCTAssertEqual(cancelled.headline, "Cancelled after 30s")
        XCTAssertEqual(cancelled.detail, "Copied 12 files (1000B) before stopping")

        let done = status(snapshot(.finished))
        XCTAssertEqual(done.headline, "Done in 30s")
        XCTAssertEqual(done.percent, "100%")
        XCTAssertEqual(done.fraction, 1)
        XCTAssertEqual(done.detail, "Copied 12 files (1000B)")
    }

    func test_skippedItemsAreCounted() {
        var s = snapshot()
        s.skippedItems = 2
        XCTAssertEqual(status(s).detail, "1000B of 4000B · 12 of 340 files · 250B/s · 2 skipped")
        s.isScanning = true
        XCTAssertEqual(status(s).detail, "Found 340 files (4000B) · copied 12 (1000B) · 250B/s · 2 skipped")
        s.state = .finished
        XCTAssertEqual(status(s).detail, "Copied 12 files (1000B) · 2 skipped")
    }

    func test_percentageNeverRoundsUpToAFalse100() {
        var s = snapshot()
        s.completedBytes = 3_999
        XCTAssertEqual(status(s).percent, "99%")
    }
}
