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
        return s
    }

    func test_whileScanningShowsWhatHasBeenFoundAndCopiedWithoutAPercentage() {
        let st = status(snapshot(scanning: true))
        XCTAssertEqual(st.headline, "Scanning…")
        XCTAssertNil(st.fraction, "total still growing: the bar slides instead of filling")
        XCTAssertEqual(st.detail, "Found 340 files (4000B) · copied 12 (1000B) · 250B/s")
        XCTAssertEqual(st.currentItem, "movie.mkv")
    }

    func test_onceTheTotalIsKnownShowsPercentageAmountsSpeedAndTimeLeft() {
        let st = status(snapshot())
        XCTAssertEqual(st.headline, "25%")
        XCTAssertEqual(st.fraction, 0.25)
        XCTAssertEqual(st.detail, "1000B of 4000B · 12 of 340 files · 250B/s · 12s left")
        XCTAssertEqual(st.currentItem, "movie.mkv")
    }

    func test_speedAndTimeLeftAppearOnlyOnceMeasured() {
        var s = snapshot()
        s.bytesPerSecond = 0; s.secondsRemaining = nil; s.currentName = ""
        let st = status(s)
        XCTAssertEqual(st.detail, "1000B of 4000B · 12 of 340 files")
        XCTAssertNil(st.currentItem)
    }

    func test_cancelPressedButStillWindingDown() {
        let st = status(snapshot(), cancelling: true)
        XCTAssertEqual(st.headline, "Cancelling…")
        XCTAssertEqual(st.detail, "Finishing the current chunk and removing the partial file")
        XCTAssertNil(st.currentItem)
    }

    func test_pendingFailedAndCancelled() {
        XCTAssertEqual(status(snapshot(.pending)).headline, "Starting…")
        XCTAssertNil(status(snapshot(.pending)).fraction)

        let failed = status(snapshot(.failed("The drive is full.")))
        XCTAssertEqual(failed.headline, "Failed")
        XCTAssertEqual(failed.detail, "The drive is full.")
        XCTAssertNil(failed.currentItem)

        let cancelled = status(snapshot(.cancelled))
        XCTAssertEqual(cancelled.headline, "Cancelled")
        XCTAssertEqual(cancelled.detail, "Copied 12 files (1000B) before stopping")

        let done = status(snapshot(.finished))
        XCTAssertEqual(done.headline, "Done")
        XCTAssertEqual(done.fraction, 1)
        XCTAssertEqual(done.detail, "Copied 12 files (1000B)")
    }

    func test_skippedItemsAreCounted() {
        var s = snapshot()
        s.skippedItems = 2
        XCTAssertEqual(status(s).detail, "1000B of 4000B · 12 of 340 files · 250B/s · 12s left · 2 skipped")
        s.isScanning = true
        XCTAssertEqual(status(s).detail, "Found 340 files (4000B) · copied 12 (1000B) · 250B/s · 2 skipped")
        s.state = .finished
        XCTAssertEqual(status(s).detail, "Copied 12 files (1000B) · 2 skipped")
    }

    func test_percentageNeverRoundsUpToAFalse100() {
        var s = snapshot()
        s.completedBytes = 3_999
        XCTAssertEqual(status(s).headline, "99%")
    }
}
