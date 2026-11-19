import XCTest
@testable import NTFSCore

final class FolderSizerTests: XCTestCase {
    func test_measuresNestedTreeOnNTFS() throws {
        let store = NTFSFileStore(volume: try NTFSImage.make(in: self).mount(), id: "n")
        try store.createDirectory("/A")
        try store.createDirectory("/A/B")
        try put(Data(count: 1_000), "/A/x", store)
        try put(Data(count: 2_345), "/A/B/y", store)

        let summary = try FolderSizer.measure("/A", in: store)

        XCTAssertEqual(summary, FolderSummary(files: 2, folders: 1, bytes: 3_345))
    }

    func test_measuresLocalFolderIncludingHiddenFiles() throws {
        let dir = try makeTemporaryDirectory()
        try Data(count: 10).write(to: dir.appendingPathComponent(".hidden"))
        try Data(count: 5).write(to: dir.appendingPathComponent("shown"))
        XCTAssertEqual(try FolderSizer.measure(dir.path, in: LocalFileStore()), FolderSummary(files: 2, folders: 0, bytes: 15))
    }

    func test_cancellation() throws {
        let dir = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("a"), withIntermediateDirectories: false)
        XCTAssertThrowsError(try FolderSizer.measure(dir.path, in: LocalFileStore(), isCancelled: { true })) {
            XCTAssertEqual($0 as? TransferError, .cancelled)
        }
    }

    private func put(_ data: Data, _ path: String, _ store: FileStore) throws {
        let w = try store.createForWriting(path, size: Int64(data.count))
        try data.withUnsafeBytes { try w.write($0.baseAddress!, count: data.count, at: 0) }
        try w.finish(modified: nil)
    }
}
