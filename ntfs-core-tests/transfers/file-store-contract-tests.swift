import XCTest
@testable import NTFSCore

/// One behavioural contract, run against every FileStore implementation.
class FileStoreContractTests: XCTestCase {
    override class var defaultTestSuite: XCTestSuite {
        self == FileStoreContractTests.self ? XCTestSuite(name: "FileStoreContract (abstract)") : super.defaultTestSuite
    }

    /// Subclasses return a fresh, empty store and the path of a writable root folder in it.
    func makeStore() throws -> (FileStore, String) { fatalError("abstract") }

    func test_writeReadRoundTripAcrossManyChunks() throws {
        let (store, root) = try makeStore()
        let payload = randomData(1_234_567)
        let path = root + "/data.bin"
        let modified = Date(timeIntervalSince1970: 1_600_000_000)

        let writer = try store.createForWriting(path, size: Int64(payload.count))
        try payload.withUnsafeBytes { raw in
            var offset = 0
            while offset < payload.count {
                let n = min(100_000, payload.count - offset)
                try writer.write(raw.baseAddress! + offset, count: n, at: Int64(offset))
                offset += n
            }
        }
        try writer.finish(modified: modified)

        let reader = try store.openForReading(path)
        defer { reader.close() }
        XCTAssertEqual(reader.size, Int64(payload.count))
        var back = Data(count: payload.count)
        var offset = 0
        try back.withUnsafeMutableBytes { raw in
            while true {
                let n = try reader.read(into: raw.baseAddress! + offset, count: min(77_777, payload.count - offset), at: Int64(offset))
                if n == 0 { break }
                offset += n
            }
        }
        XCTAssertEqual(back, payload)
        let item = try store.item(at: path)
        XCTAssertEqual(item.size, Int64(payload.count))
        XCTAssertEqual(item.modified, modified)
        XCTAssertEqual(item.name, "data.bin")
    }

    func test_finishTrimsToBytesWritten() throws {
        let (store, root) = try makeStore()
        let writer = try store.createForWriting(root + "/f", size: 50_000)
        try Data("abc".utf8).withUnsafeBytes { try writer.write($0.baseAddress!, count: 3, at: 0) }
        try writer.finish(modified: nil)
        XCTAssertEqual(try store.item(at: root + "/f").size, 3)
    }

    func test_abortRemovesPartialFile() throws {
        let (store, root) = try makeStore()
        let writer = try store.createForWriting(root + "/partial", size: 10)
        try Data("abc".utf8).withUnsafeBytes { try writer.write($0.baseAddress!, count: 3, at: 0) }
        writer.abort()
        XCTAssertFalse(store.exists(root + "/partial"))
    }

    func test_directoriesListMergeAndRemoveRecursively() throws {
        let (store, root) = try makeStore()
        try store.createDirectory(root + "/A")
        try store.createDirectory(root + "/A")   // merge
        try store.createDirectory(root + "/A/B")
        let writer = try store.createForWriting(root + "/A/B/c.txt", size: 1)
        try Data("c".utf8).withUnsafeBytes { try writer.write($0.baseAddress!, count: 1, at: 0) }
        try writer.finish(modified: nil)

        XCTAssertEqual(try store.list(root, showHidden: false).map(\.name), ["A"])
        XCTAssertTrue(try store.item(at: root + "/A").isDirectory)
        XCTAssertEqual(try store.list(root + "/A/B", showHidden: false).map(\.path), [root + "/A/B/c.txt"])
        XCTAssertTrue(store.exists(root + "/A/B/c.txt"))

        try store.remove(root + "/A")
        XCTAssertFalse(store.exists(root + "/A"))
        XCTAssertEqual(try store.list(root, showHidden: false), [])
    }

    func test_renameKeepsContentsAndRefusesATakenName() throws {
        let (store, root) = try makeStore()
        try store.createDirectory(root + "/Trip")
        let writer = try store.createForWriting(root + "/Trip/a.txt", size: 1)
        try Data("a".utf8).withUnsafeBytes { try writer.write($0.baseAddress!, count: 1, at: 0) }
        try writer.finish(modified: nil)
        try store.createDirectory(root + "/Other")

        try store.rename(root + "/Trip", to: "Paris 2024")
        XCTAssertEqual(try store.list(root, showHidden: false).map(\.name).sorted(), ["Other", "Paris 2024"])
        XCTAssertEqual(try store.list(root + "/Paris 2024", showHidden: false).map(\.name), ["a.txt"])

        try store.rename(root + "/Paris 2024/a.txt", to: "A.txt")             // only the case changes
        XCTAssertEqual(try store.list(root + "/Paris 2024", showHidden: false).map(\.name), ["A.txt"])

        XCTAssertThrowsError(try store.rename(root + "/Other", to: "Paris 2024"))
        XCTAssertThrowsError(try store.rename(root + "/Other", to: "paris 2024"))
        XCTAssertThrowsError(try store.rename(root + "/Other", to: "a/b"))
        XCTAssertThrowsError(try store.rename(root + "/nope", to: "x"))
        XCTAssertTrue(store.exists(root + "/Other"))
    }

    func test_hiddenItemsAreFilteredUnlessAsked() throws {
        let (store, root) = try makeStore()
        try store.createDirectory(root + "/.hidden")
        try store.createDirectory(root + "/shown")
        XCTAssertEqual(try store.list(root, showHidden: false).map(\.name), ["shown"])
        XCTAssertEqual(try store.list(root, showHidden: true).map(\.name), [".hidden", "shown"])
    }

    func test_missingItemsThrow() throws {
        let (store, root) = try makeStore()
        XCTAssertThrowsError(try store.item(at: root + "/nope"))
        XCTAssertThrowsError(try store.openForReading(root + "/nope"))
        XCTAssertThrowsError(try store.list(root + "/nope", showHidden: false))
        XCTAssertThrowsError(try store.createForWriting(root + "/nope/x", size: 0))
        XCTAssertFalse(store.exists(root + "/nope"))
    }
}

final class LocalFileStoreContractTests: FileStoreContractTests {
    override func makeStore() throws -> (FileStore, String) {
        (LocalFileStore(), try makeTemporaryDirectory().path)
    }

    func test_identityAndWritability() {
        XCTAssertEqual(LocalFileStore().id, "local")
        XCTAssertTrue(LocalFileStore().isWritable)
    }
}

final class NTFSFileStoreContractTests: FileStoreContractTests {
    override func makeStore() throws -> (FileStore, String) {
        let store = NTFSFileStore(volume: try NTFSImage.make(in: self).mount(), id: "disk9s1")
        try store.createDirectory("/root")
        return (store, "/root")
    }

    func test_identityAndWritability() throws {
        let image = try NTFSImage.make(in: self)
        XCTAssertEqual(NTFSFileStore(volume: try image.mount(readOnly: true), id: "x").id, "x")
        XCTAssertFalse(NTFSFileStore(volume: try image.mount(readOnly: true), id: "x").isWritable)
    }

    func test_writabilityDoesNotWaitForTheVolumeLock() throws {
        // The UI reads isWritable constantly; it must not queue behind an 8 MiB chunk write holding the lock.
        let volume = try NTFSImage.make(in: self).mount()
        let store = NTFSFileStore(volume: volume, id: "x")
        let answered = expectation(description: "isWritable answered")
        nonisolated(unsafe) var writable = false
        volume.lock.lock()                                   // a copy is mid-write
        DispatchQueue.global().async { writable = store.isWritable; answered.fulfill() }
        wait(for: [answered], timeout: 1)
        volume.lock.unlock()
        XCTAssertTrue(writable)
    }

    func test_rootPathWorks() throws {
        let store = NTFSFileStore(volume: try NTFSImage.make(in: self).mount(), id: "x")
        XCTAssertEqual(try store.list("/", showHidden: false), [])
    }
}
