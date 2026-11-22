import XCTest
@testable import NTFSCore

final class TransferSkipTests: XCTestCase {
    func test_skippingAFolderCoversEverythingInsideIt() {
        let progress = TransferProgress()
        progress.skip("/V/A")
        XCTAssertTrue(progress.isSkipped("/V/A"))
        XCTAssertTrue(progress.isSkipped("/V/A/b/c.txt"))
        XCTAssertFalse(progress.isSkipped("/V/AB"), "a similar name isn't inside it")
        XCTAssertFalse(progress.isSkipped("/V"))
    }

    func test_startedTracksWhatTheCopyHasReached() {
        let progress = TransferProgress()
        XCTAssertFalse(progress.hasStarted("/V/A"))
        XCTAssertTrue(progress.reach("/V/A"))
        XCTAssertTrue(progress.hasStarted("/V/A"))
        XCTAssertFalse(progress.hasStarted("/V/A/b"))
    }

    /// A copy can reach tens of thousands of paths; an ended one (kept on screen) mustn't hold on to them.
    func test_anEndedCopyDropsItsRecordOfReachedPaths() {
        let progress = TransferProgress()
        progress.begin(totalBytes: 0, totalFiles: 0)
        XCTAssertTrue(progress.reach("/V/A"))
        progress.end(.finished)
        XCTAssertFalse(progress.hasStarted("/V/A"))
        XCTAssertEqual(progress.snapshot.state, .finished)
    }

    func test_plannerLeavesOutWhatIsSkipped() throws {
        let root = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos/Nested"), withIntermediateDirectories: true)
        try Data(count: 5).write(to: root.appendingPathComponent("Photos/one.jpg"))
        try Data(count: 7).write(to: root.appendingPathComponent("Photos/Nested/two.jpg"))
        try Data(count: 9).write(to: root.appendingPathComponent("a.txt"))
        let out = try makeTemporaryDirectory()
        var asked: [String] = []
        let plan = try TransferPlanner.plan(sources: [root.path + "/Photos", root.path + "/a.txt"], from: LocalFileStore(),
                                            into: out.path, on: LocalFileStore(), policy: .keepBoth,
                                            skip: { asked.append($0); return $0.hasSuffix("/Nested") || $0.hasSuffix("/a.txt") })
        XCTAssertEqual(plan.steps.map { ($0.sourcePath as NSString).lastPathComponent }, ["Photos", "one.jpg"])
        XCTAssertFalse(asked.contains(root.path + "/Photos/Nested/two.jpg"), "a skipped folder isn't even listed")
    }

    func test_skippingAFolderTheCopyHasNotReachedLeavesItOut() throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        let a = root.appendingPathComponent("A")
        try FileManager.default.createDirectory(at: a.appendingPathComponent("Unwanted/deep"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: a.appendingPathComponent("Keep"), withIntermediateDirectories: true)
        try randomData(4_000).write(to: a.appendingPathComponent("Unwanted/deep/big.bin"))
        try randomData(1_000).write(to: a.appendingPathComponent("Keep/k.bin"))
        let source = GatedStore(gating: a.path)                       // the copy stalls just before listing A
        let out = try makeTemporaryDirectory()
        let progress = TransferProgress()
        let done = expectation(description: "copy finished")
        DispatchQueue.global().async {
            _ = try? TransferEngine(chunkSize: 65_536, depth: 3).run(sources: [root.path], from: source, into: out.path,
                                                                     on: LocalFileStore(), policy: .keepBoth, progress: progress)
            done.fulfill()
        }
        source.waitUntilGateIsHitBlocking()
        XCTAssertTrue(progress.hasStarted(a.path))
        XCTAssertFalse(progress.hasStarted(a.path + "/Unwanted"))

        progress.skip(a.path + "/Unwanted")
        source.openGate()
        wait(for: [done], timeout: 10)

        XCTAssertEqual(progress.snapshot.state, .finished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path + "/Root/A/Keep/k.bin"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + "/Root/A/Unwanted"), "nothing from it is written")
        XCTAssertEqual(progress.snapshot.totalBytes, 1_000, "the total doesn't count it")
        XCTAssertEqual(progress.snapshot.skippedItems, 1)
    }
}
