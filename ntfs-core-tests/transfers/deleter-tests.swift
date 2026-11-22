import XCTest
@testable import NTFSCore

/// Deleting runs like a copy: counted first, then file by file with progress, and it can be cancelled.
final class DeleterTests: XCTestCase {
    /// Root/{a.txt, Sub/{b.bin, Deeper/c.txt}, Empty/}
    private func makeTree() throws -> URL {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Sub/Deeper"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data(count: 100).write(to: root.appendingPathComponent("a.txt"))
        try Data(count: 2_000).write(to: root.appendingPathComponent("Sub/b.bin"))
        try Data(count: 300).write(to: root.appendingPathComponent("Sub/Deeper/c.txt"))
        return root
    }

    func test_deletesEverythingCountingEachFile() throws {
        let root = try makeTree()
        let loose = try makeTemporaryDirectory().appendingPathComponent("loose.txt")
        try Data(count: 50).write(to: loose)
        let progress = TransferProgress()

        try Deleter.run(paths: [root.path, loose.path], in: LocalFileStore(), progress: progress)

        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: loose.path))
        let s = progress.snapshot
        XCTAssertEqual(s.state, .finished)
        XCTAssertEqual(s.totalFiles, 4)
        XCTAssertEqual(s.completedFiles, 4)
        XCTAssertEqual(s.totalBytes, 2_450)
        XCTAssertEqual(s.completedBytes, 2_450)
    }

    func test_aSymlinkIsDeletedNotFollowed() throws {
        let root = try makeTree()
        let outside = try makeTemporaryDirectory().appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)

        try Deleter.run(paths: [root.path], in: LocalFileStore(), progress: TransferProgress())

        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertEqual(try Data(contentsOf: outside), Data("keep".utf8))
    }

    func test_cancellingStopsBetweenFiles() throws {
        let root = try makeTree()
        let progress = TransferProgress()
        progress.onChange = { [weak progress] s in if s.completedFiles >= 1 { progress?.cancel() } }

        XCTAssertThrowsError(try Deleter.run(paths: [root.path], in: LocalFileStore(), progress: progress)) {
            XCTAssertEqual($0 as? TransferError, .cancelled)
        }
        XCTAssertEqual(progress.snapshot.state, .cancelled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path), "stopped part-way: the rest is still there")
        XCTAssertLessThan(progress.snapshot.completedFiles, 4)
    }

    func test_aMissingItemFails() throws {
        let progress = TransferProgress()
        XCTAssertThrowsError(try Deleter.run(paths: ["/nope/\(UUID())"], in: LocalFileStore(), progress: progress))
        if case .failed = progress.snapshot.state {} else { XCTFail("expected failure, got \(progress.snapshot.state)") }
    }

    func test_deletesOnAnNTFSDrive() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let store = NTFSFileStore(volume: volume, id: "ntfs")
        try TransferEngine().run(sources: [try makeTree().path], from: LocalFileStore(), into: "/", on: store,
                                 policy: .keepBoth, progress: TransferProgress())
        let progress = TransferProgress()

        try Deleter.run(paths: ["/Root"], in: store, progress: progress)

        XCTAssertFalse(store.exists("/Root"))
        XCTAssertEqual(progress.snapshot.completedFiles, 3)
    }
}
