import XCTest
@testable import NTFSCore

final class PreviewStagerTests: XCTestCase {
    func test_localFilesPreviewInPlace() throws {
        let dir = try makeTemporaryDirectory()
        let file = dir.appendingPathComponent("photo.jpg")
        try Data("jpg".utf8).write(to: file)
        let stager = PreviewStager(cacheDirectory: try makeTemporaryDirectory())
        let item = try LocalFileStore().item(at: file.path)

        XCTAssertEqual(try stager.previewURL(for: item, in: LocalFileStore()).path, file.path)
    }

    func test_ntfsFilesAreStagedIntoTheCacheWithTheirName() throws {
        let store = NTFSFileStore(volume: try NTFSImage.make(in: self).mount(), id: "n")
        let payload = randomData(123_456)
        let w = try store.createForWriting("/report.pdf", size: Int64(payload.count))
        try payload.withUnsafeBytes { try w.write($0.baseAddress!, count: payload.count, at: 0) }
        try w.finish(modified: nil)
        let cache = try makeTemporaryDirectory()
        let stager = PreviewStager(cacheDirectory: cache)

        let url = try stager.previewURL(for: try store.item(at: "/report.pdf"), in: store)

        XCTAssertEqual(url.lastPathComponent, "report.pdf")
        XCTAssertTrue(url.path.hasPrefix(cache.path))
        XCTAssertEqual(try Data(contentsOf: url), payload)

        stager.purge()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func test_tooLargeAndFolderItemsAreRejected() throws {
        let store = NTFSFileStore(volume: try NTFSImage.make(in: self).mount(), id: "n")
        let w = try store.createForWriting("/big", size: 2_000)
        try Data(count: 2_000).withUnsafeBytes { try w.write($0.baseAddress!, count: 2_000, at: 0) }
        try w.finish(modified: nil)
        try store.createDirectory("/dir")
        let stager = PreviewStager(cacheDirectory: try makeTemporaryDirectory(), maxBytes: 1_000)

        XCTAssertThrowsError(try stager.previewURL(for: try store.item(at: "/big"), in: store)) {
            XCTAssertEqual($0 as? PreviewError, .tooLarge(limit: 1_000))
        }
        XCTAssertThrowsError(try stager.previewURL(for: try store.item(at: "/dir"), in: store)) {
            XCTAssertEqual($0 as? PreviewError, .notAFile)
        }
        XCTAssertNotNil(PreviewError.notAFile.errorDescription)
        XCTAssertTrue(PreviewError.tooLarge(limit: 1_000).errorDescription!.contains("1 KB"))
    }
}
