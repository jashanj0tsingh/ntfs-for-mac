import XCTest
@testable import NTFSCore

/// The count that runs ahead of a streaming copy, so the total (and a time estimate) is known long before
/// the copy itself has walked the whole tree.
final class TransferCountTests: XCTestCase {
    // MARK: Progress bookkeeping

    func test_countFinishingFirstMakesTheTotalKnownWhileTheCopyIsStillWalking() {
        let progress = TransferProgress(clock: { 0 })
        progress.beginScanning()
        progress.discovered(bytes: 10)                      // the copy has found one file so far
        progress.counted(files: 2, bytes: 60)
        XCTAssertTrue(progress.snapshot.isScanning)
        XCTAssertEqual(progress.snapshot.totalFiles, 2, "shows the furthest of the two scans")
        XCTAssertEqual(progress.snapshot.totalBytes, 60)

        progress.counted(files: 1, bytes: 40)
        progress.finishCounting()
        XCTAssertFalse(progress.snapshot.isScanning)
        XCTAssertEqual(progress.snapshot.totalFiles, 3)
        XCTAssertEqual(progress.snapshot.totalBytes, 100)

        progress.discovered(bytes: 90)                      // the copy's own walk no longer moves the total
        XCTAssertEqual(progress.snapshot.totalBytes, 100)
    }

    func test_walkFinishingFirstGivesTheExactTotal() {
        let progress = TransferProgress(clock: { 0 })
        progress.beginScanning()
        progress.counted(files: 1, bytes: 5)
        progress.discovered(bytes: 30)
        progress.finishScanning()
        progress.counted(files: 9, bytes: 900)
        progress.finishCounting()
        XCTAssertFalse(progress.snapshot.isScanning)
        XCTAssertEqual(progress.snapshot.totalBytes, 30)
        XCTAssertEqual(progress.snapshot.totalFiles, 1)
    }

    func test_skippingTakesTheItemOffTheTotalRightAway() {
        let progress = TransferProgress(clock: { 0 })
        progress.beginScanning()
        progress.counted(files: 10, bytes: 1_000)
        progress.countedFolder("/V/A", files: 4, bytes: 400)
        progress.countedFolder("/V/A/B", files: 1, bytes: 50)
        progress.finishCounting()

        XCTAssertTrue(progress.skip("/V/A/B"))
        XCTAssertEqual(progress.snapshot.totalBytes, 950)
        XCTAssertTrue(progress.skip("/V/A"))
        XCTAssertEqual(progress.snapshot.totalBytes, 600, "B is inside A: not taken off twice")
        XCTAssertEqual(progress.snapshot.totalFiles, 6)
        XCTAssertTrue(progress.skip("/V/c.mov", size: 100))
        XCTAssertEqual(progress.snapshot.totalBytes, 500)
        XCTAssertEqual(progress.snapshot.totalFiles, 5)
        XCTAssertEqual(progress.snapshot.skippedItems, 3)
    }

    func test_skippingSomethingTheCopyAlreadyReachedIsRefused() {
        let progress = TransferProgress(clock: { 0 })
        progress.beginScanning()
        XCTAssertTrue(progress.reach("/V/A"), "not skipped: the copy goes ahead")
        XCTAssertFalse(progress.skip("/V/A"), "too late, it's being copied")
        XCTAssertFalse(progress.isSkipped("/V/A"))
        XCTAssertEqual(progress.snapshot.skippedItems, 0)

        XCTAssertTrue(progress.skip("/V/B"))
        XCTAssertFalse(progress.skip("/V/B"), "already skipped")
        XCTAssertFalse(progress.reach("/V/B/c"), "the copy leaves it out")
        XCTAssertEqual(progress.snapshot.skippedItems, 1)
    }

    func test_elapsedTimeRunsUntilTheCopyEnds() {
        let now = Recorder<TimeInterval>()
        let progress = TransferProgress(clock: { now.values.last ?? 0 })
        XCTAssertEqual(progress.snapshot.elapsed, 0)
        now.append(100); progress.beginScanning()
        now.append(160)
        XCTAssertEqual(progress.snapshot.elapsed, 60)
        now.append(190); progress.end(.finished)
        now.append(500)
        XCTAssertEqual(progress.snapshot.elapsed, 90)
    }

    func test_timeLeftUsesTheAverageSinceTheFirstByteSoSlowStretchesDontBlankIt() {
        let now = Recorder<TimeInterval>()
        let progress = TransferProgress(clock: { now.values.last ?? 0 })
        now.append(0); progress.beginScanning()
        progress.counted(files: 10, bytes: 1_000)
        progress.finishCounting()
        now.append(10); progress.advance(bytes: 100)
        now.append(20); progress.advance(bytes: 100)          // 200 bytes in the 10 s since the first byte
        XCTAssertEqual(progress.snapshot.secondsRemaining ?? -1, 40, accuracy: 0.001, "800 bytes left at 20 B/s")
    }

    // MARK: The count itself

    func test_countAddsUpFilesLikeTheCopyWouldAndRemembersEachFolder() throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("A/B"), withIntermediateDirectories: true)
        try Data(count: 10).write(to: root.appendingPathComponent("top.bin"))
        try Data(count: 20).write(to: root.appendingPathComponent("A/a.bin"))
        try Data(count: 30).write(to: root.appendingPathComponent("A/B/b.bin"))
        try Data(count: 99).write(to: root.appendingPathComponent("A/.DS_Store"))
        try FileManager.default.createSymbolicLink(atPath: root.path + "/link", withDestinationPath: root.path + "/top.bin")
        let store = LocalFileStore()
        let progress = TransferProgress(clock: { 0 })
        progress.beginScanning()

        TransferPlanner.count([try store.item(at: root.path)], in: store, progress: progress, shouldStop: { false })

        let s = progress.snapshot
        XCTAssertFalse(s.isScanning)
        XCTAssertEqual(s.totalFiles, 3, "junk and links aren't copied, so they aren't counted")
        XCTAssertEqual(s.totalBytes, 60)
        XCTAssertTrue(progress.skip(root.path + "/A"))
        XCTAssertEqual(progress.snapshot.totalBytes, 10, "A's 50 bytes were remembered")
    }

    func test_countDoesNotListSkippedFoldersAndStopsWhenAsked() throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Unwanted/deep"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Keep"), withIntermediateDirectories: true)
        try Data(count: 10).write(to: root.appendingPathComponent("Keep/k.bin"))
        try Data(count: 40).write(to: root.appendingPathComponent("Unwanted/deep/u.bin"))
        let store = GatedStore(gating: "")
        let progress = TransferProgress(clock: { 0 })
        progress.beginScanning()
        XCTAssertTrue(progress.skip(root.path + "/Unwanted"))

        TransferPlanner.count([try store.item(at: root.path)], in: store, progress: progress, shouldStop: { false })
        XCTAssertFalse(store.listed.contains { $0.hasPrefix(root.path + "/Unwanted") })
        XCTAssertEqual(progress.snapshot.totalBytes, 10)

        let stopped = TransferProgress(clock: { 0 })
        stopped.beginScanning()
        TransferPlanner.count([try store.item(at: root.path)], in: store, progress: stopped, shouldStop: { true })
        XCTAssertTrue(stopped.snapshot.isScanning, "an abandoned count never claims a total")
    }

    // MARK: In a real copy

    func test_aStreamingCopyKnowsItsTotalWhileTheCopyIsStillStalledOnAFolder() throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Slow/deep"), withIntermediateDirectories: true)
        try randomData(3_000).write(to: root.appendingPathComponent("first.bin"))
        try randomData(1_000).write(to: root.appendingPathComponent("Slow/deep/last.bin"))
        let source = GatedStore(gating: root.appendingPathComponent("Slow").path)   // only the copy's walk waits here
        let out = try makeTemporaryDirectory()
        let progress = TransferProgress()
        let done = expectation(description: "copy finished")
        DispatchQueue.global().async {
            _ = try? TransferEngine(chunkSize: 65_536, depth: 3).run(sources: [root.path], from: source, into: out.path,
                                                                     on: LocalFileStore(), policy: .keepBoth, progress: progress)
            done.fulfill()
        }
        source.waitUntilGateIsHitBlocking()
        let deadline = Date().addingTimeInterval(5)
        while progress.snapshot.isScanning && Date() < deadline { usleep(5_000) }
        XCTAssertFalse(progress.snapshot.isScanning, "the count finished while the copy waits")
        XCTAssertEqual(progress.snapshot.totalBytes, 4_000)
        XCTAssertEqual(progress.snapshot.totalFiles, 2)

        source.openGate()
        wait(for: [done], timeout: 10)
        XCTAssertEqual(progress.snapshot.state, .finished)
        XCTAssertEqual(progress.snapshot.completedBytes, 4_000)
    }
}
