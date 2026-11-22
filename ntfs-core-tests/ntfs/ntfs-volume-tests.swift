import XCTest
@testable import NTFSCore

/// End-to-end tests of libntfs-3g + ntfs-bridge.c + NTFSVolume against a real NTFS image.
final class NTFSVolumeTests: XCTestCase {
    func test_infoDescribesFreshVolume() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let info = try volume.info()
        XCTAssertEqual(info.label, "TESTNTFS")
        XCTAssertEqual(info.version, "3.1")
        XCTAssertEqual(info.clusterSize, 4096)
        XCTAssertEqual(info.sectorSize, 512)
        XCTAssertEqual(info.totalBytes, 64 * 1024 * 1024 - 4096, accuracy: 64 * 1024)
        XCTAssertGreaterThan(info.freeBytes, 50 * 1024 * 1024)
        XCTAssertFalse(info.isReadOnly)
        XCTAssertFalse(info.wasDirty)
    }

    /// Deleting must give the space back on the disk itself: what macOS (or Windows) sees after the drive is closed
    /// and opened again. Copies preallocate each file, so write through the store, as a real copy does.
    func test_deletingAFolderGivesItsSpaceBackAfterReopening() throws {
        let image = try NTFSImage.make(in: self)
        let before: Int64
        do {
            let volume = try image.mount()
            before = try volume.info().freeBytes
            let store = NTFSFileStore(volume: volume, id: "t")
            try store.createDirectory("/Big")
            try store.createDirectory("/Big/Inner")
            for (i, path) in ["/Big/a.bin", "/Big/Inner/b.bin", "/Big/Inner/c.bin"].enumerated() {
                let data = randomData(6_000_000 + i)
                let writer = try store.createForWriting(path, size: Int64(data.count), modified: nil)
                try data.withUnsafeBytes { try writer.write($0.baseAddress!, count: data.count, at: 0) }
                try writer.finish(modified: nil)
            }
            try volume.close()
        }
        do {
            let volume = try image.mount()
            XCTAssertLessThan(try volume.info().freeBytes, before - 18_000_000, "the files took space")
            try NTFSFileStore(volume: volume, id: "t").remove("/Big")
            try volume.close()
        }
        let again = try image.mount(readOnly: true)
        XCTAssertEqual(try again.list("/").map(\.name), [])
        XCTAssertEqual(try again.info().freeBytes, before, accuracy: 256 * 1024, "space back on the disk")
    }

    func test_rootHidesSystemFilesUnlessAsked() throws {
        let volume = try NTFSImage.make(in: self).mount()
        XCTAssertEqual(try volume.list("/").map(\.name), [])
        XCTAssertTrue(try volume.list("/", showSystem: true).map(\.name).contains("$MFT"))
    }

    func test_createDirectoriesAndList() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.createDirectory("/Photos")
        try volume.createDirectory("/Photos/2024")
        try volume.createDirectory("/Photos")  // existing folder merges

        let root = try volume.list("/")
        XCTAssertEqual(root.map(\.name), ["Photos"])
        XCTAssertTrue(root[0].isDirectory)
        XCTAssertEqual(root[0].path, "/Photos")
        XCTAssertEqual(try volume.list("/Photos").map(\.path), ["/Photos/2024"])
    }

    func test_writeReadRoundTripWithMetadata() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let payload = randomData(3 * 1024 * 1024 + 123)  // odd size crosses chunk + sector boundaries
        let modified = Date(timeIntervalSince1970: 1_700_000_000)

        try volume.write(payload, to: "/blob.bin", chunk: 1_000_001, modified: modified)

        XCTAssertEqual(try volume.read("/blob.bin"), payload)
        let entry = try volume.stat("/blob.bin")
        XCTAssertEqual(entry.size, Int64(payload.count))
        XCTAssertEqual(entry.modified, modified)
        XCTAssertFalse(entry.isDirectory)
        XCTAssertEqual(entry.name, "blob.bin")
    }

    func test_tinyAndEmptyFiles() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.write(Data(), to: "/empty")
        try volume.write(Data("hi".utf8), to: "/tiny")   // resident in the MFT record
        XCTAssertEqual(try volume.read("/empty"), Data())
        XCTAssertEqual(try volume.read("/tiny"), Data("hi".utf8))
    }

    func test_dataSurvivesRemount() throws {
        let image = try NTFSImage.make(in: self)
        let payload = randomData(700_000)
        do {
            let volume = try image.mount()
            try volume.createDirectory("/keep")
            try volume.write(payload, to: "/keep/file.dat")
            try volume.close()
        }
        let again = try image.mount(readOnly: true)
        XCTAssertEqual(try again.read("/keep/file.dat"), payload)
    }

    func test_overwriteReplacesContent() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.write(randomData(100_000), to: "/f")
        try volume.write(Data("short".utf8), to: "/f")
        XCTAssertEqual(try volume.read("/f"), Data("short".utf8))
    }

    func test_shortWriteIsTruncatedOnClose() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let file = try volume.createFile("/partial", size: 10_000)
        try Data(repeating: 7, count: 100).withUnsafeBytes { try file.write($0.baseAddress!, count: 100, at: 0) }
        try file.close(modified: nil)
        XCTAssertEqual(try volume.stat("/partial").size, 100)
    }

    func test_unicodeNamesRoundTrip() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let decomposed = "Cafe\u{301} Привет 🌟.txt"
        try volume.write(Data("x".utf8), to: "/" + decomposed)
        let name = try XCTUnwrap(volume.list("/").first?.name)
        XCTAssertEqual(name, decomposed, "canonically equivalent")
        XCTAssertEqual(try volume.read("/" + name), Data("x".utf8))
    }

    func test_removeFilesAndFolders() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.createDirectory("/d")
        try volume.createDirectory("/d/e")
        try volume.write(Data("1".utf8), to: "/d/e/f")
        try volume.write(Data("2".utf8), to: "/g")

        XCTAssertThrowsError(try volume.remove("/d")) { XCTAssertEqual(($0 as? NTFSError)?.code, ENOTEMPTY) }
        try volume.remove("/g")
        try volume.removeRecursively("/d")
        XCTAssertEqual(try volume.list("/"), [])
        XCTAssertThrowsError(try volume.remove("/")) { XCTAssertEqual(($0 as? NTFSError)?.code, EPERM) }
    }

    func test_renameFilesAndFoldersKeepingWhatsInThem() throws {
        let image = try NTFSImage.make(in: self)
        let payload = randomData(300_000)
        do {
            let volume = try image.mount()
            try volume.createDirectory("/Photos")
            try volume.write(payload, to: "/Photos/a.jpg")
            try volume.createDirectory("/Photos/2024")

            try volume.rename("/Photos/a.jpg", to: "beach.jpg")
            try volume.rename("/Photos", to: "Holiday ☀️")
            XCTAssertEqual(try volume.list("/").map(\.name), ["Holiday ☀️"])
            XCTAssertEqual(try volume.list("/Holiday ☀️").map(\.name).sorted(), ["2024", "beach.jpg"])
            try volume.close()
        }
        let again = try image.mount(readOnly: true)
        XCTAssertEqual(try again.read("/Holiday ☀️/beach.jpg"), payload, "survives a remount")
        XCTAssertEqual(try again.list("/Holiday ☀️/2024"), [])
    }

    func test_renameCanChangeJustTheCaseOfAName() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.write(Data("x".utf8), to: "/readme.txt")
        try volume.createDirectory("/docs")
        try volume.rename("/readme.txt", to: "README.txt")
        try volume.rename("/docs", to: "Docs")
        XCTAssertEqual(try volume.list("/").map(\.name).sorted(), ["Docs", "README.txt"])
        XCTAssertEqual(try volume.read("/README.txt"), Data("x".utf8))
    }

    func test_renameRefusesTakenAndInvalidNames() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.write(Data("1".utf8), to: "/a")
        try volume.write(Data("2".utf8), to: "/b")
        XCTAssertThrowsError(try volume.rename("/a", to: "b")) { XCTAssertEqual(($0 as? NTFSError)?.code, EEXIST) }
        XCTAssertThrowsError(try volume.rename("/a", to: "B")) { XCTAssertEqual(($0 as? NTFSError)?.code, EEXIST) }
        for bad in ["", ".", "..", "x/y", "x:y", "what?", String(repeating: "n", count: 256)] {
            XCTAssertThrowsError(try volume.rename("/a", to: bad), bad)
        }
        XCTAssertThrowsError(try volume.rename("/missing", to: "c")) { XCTAssertEqual(($0 as? NTFSError)?.code, ENOENT) }
        XCTAssertThrowsError(try volume.rename("/", to: "c")) { XCTAssertEqual(($0 as? NTFSError)?.code, EPERM) }
        XCTAssertThrowsError(try volume.rename("/$Extend", to: "c")) { XCTAssertEqual(($0 as? NTFSError)?.code, EPERM) }
        XCTAssertThrowsError(try volume.rename("/$MFT", to: "c")) { XCTAssertEqual(($0 as? NTFSError)?.code, EPERM) }
        try volume.rename("/a", to: "a")                                   // same name: nothing to do
        XCTAssertEqual(try volume.read("/a"), Data("1".utf8))
        XCTAssertEqual(try volume.read("/b"), Data("2".utf8))
    }

    func test_errorsCarryErrno() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.write(Data(), to: "/file")
        XCTAssertThrowsError(try volume.list("/missing")) { XCTAssertEqual(($0 as? NTFSError)?.code, ENOENT) }
        XCTAssertThrowsError(try volume.list("/file")) { XCTAssertEqual(($0 as? NTFSError)?.code, ENOTDIR) }
        XCTAssertThrowsError(try volume.openFile("/missing")) { XCTAssertEqual(($0 as? NTFSError)?.code, ENOENT) }
        XCTAssertThrowsError(try volume.createDirectory("/file")) { XCTAssertEqual(($0 as? NTFSError)?.code, EEXIST) }
        try volume.createDirectory("/dir")
        XCTAssertThrowsError(try volume.openFile("/dir")) { XCTAssertEqual(($0 as? NTFSError)?.code, EISDIR) }
        XCTAssertThrowsError(try volume.createFile("/dir", size: 0)) { XCTAssertEqual(($0 as? NTFSError)?.code, EISDIR) }
        XCTAssertThrowsError(try volume.createFile("/nope/x", size: 0)) { XCTAssertEqual(($0 as? NTFSError)?.code, ENOENT) }
        XCTAssertThrowsError(try volume.createFile("relative", size: 0)) { XCTAssertEqual(($0 as? NTFSError)?.code, EINVAL) }
    }

    func test_readOnlyMountRefusesWrites() throws {
        let volume = try NTFSImage.make(in: self).mount(readOnly: true)
        XCTAssertTrue(try volume.info().isReadOnly)
        XCTAssertThrowsError(try volume.createDirectory("/x")) { XCTAssertEqual(($0 as? NTFSError)?.code, EROFS) }
        XCTAssertThrowsError(try volume.createFile("/x", size: 1)) { XCTAssertEqual(($0 as? NTFSError)?.code, EROFS) }
        XCTAssertThrowsError(try volume.remove("/x")) { XCTAssertEqual(($0 as? NTFSError)?.code, EROFS) }
        XCTAssertThrowsError(try volume.rename("/x", to: "y")) { XCTAssertEqual(($0 as? NTFSError)?.code, EROFS) }
    }

    func test_preallocationFailsFastWhenVolumeIsFull() throws {
        let volume = try NTFSImage.make(in: self).mount()
        XCTAssertThrowsError(try volume.createFile("/huge", size: 200 * 1024 * 1024)) {
            XCTAssertEqual(($0 as? NTFSError)?.code, ENOSPC)
        }
        XCTAssertEqual(try volume.list("/"), [], "failed create leaves nothing behind")
    }

    func test_eachDataByteIsWrittenToTheDeviceOnce() throws {
        // Preallocation must not zero-fill: device writes ≈ payload + a little metadata.
        let volume = try NTFSImage.make(in: self).mount()
        let before = volume.ioStats()
        try volume.write(randomData(8 * 1024 * 1024), to: "/big", chunk: 4 << 20)
        try volume.sync()
        let written = volume.ioStats().writeBytes - before.writeBytes
        XCTAssertGreaterThanOrEqual(written, 8 * 1024 * 1024)
        XCTAssertLessThan(written, 9 * 1024 * 1024)
    }

    func test_creatingFilesDoesNotRereadTheDrivesBookkeepingForEachFile() throws {
        // Each new file needs free space ($Bitmap), a file record ($MFT) and a folder entry. On a
        // spinning USB drive every uncached read of those is a head seek away from the data being
        // written, which stalled 50 MB video copies at ~5 MB/s. They should come from memory.
        let volume = try NTFSImage.make(in: self).mount()
        try volume.createDirectory("/videos")
        let before = volume.ioStats()
        for i in 0..<100 { try volume.write(randomData(64 * 1024), to: "/videos/clip\(i).mp4") }
        let reads = volume.ioStats().reads - before.reads
        XCTAssertLessThan(reads, 10, "bookkeeping comes from memory, not ~19 device reads per file (was \(reads))")
    }

    func test_aFileDatedWhenCreatedNeedsNoMoreBookkeepingWritesWhenClosed() throws {
        // Closing used to rewrite the file record, its folder entry and the folder's record just to stamp
        // the date: three more seeks per file on a spinning drive.
        let image = try NTFSImage.make(in: self)
        let volume = try image.mount()
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        let payload = randomData(300_000)
        let writer = try volume.createFile("/clip.mp4", size: Int64(payload.count), modified: modified)
        try payload.withUnsafeBytes { try writer.write($0.baseAddress!, count: payload.count, at: 0) }
        let before = volume.ioStats()
        try writer.close(modified: modified)
        XCTAssertEqual(volume.ioStats().writes - before.writes, 0)

        XCTAssertEqual(try volume.stat("/clip.mp4").modified, modified)
        try volume.close()
        let again = try image.mount(readOnly: true)
        XCTAssertEqual(try again.read("/clip.mp4"), payload)
        XCTAssertEqual(try again.stat("/clip.mp4").modified, modified)
        XCTAssertEqual(try again.list("/").first?.size, Int64(payload.count), "folder entry has the final size")
    }

    func test_aFileThatEndsShortOrIsRedatedIsStillFixedUpWhenClosed() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let created = Date(timeIntervalSince1970: 1_600_000_000), changed = Date(timeIntervalSince1970: 1_650_000_000)
        let short = try volume.createFile("/short", size: 1_000, modified: created)
        try Data(count: 10).withUnsafeBytes { try short.write($0.baseAddress!, count: 10, at: 0) }
        try short.close(modified: created)
        XCTAssertEqual(try volume.stat("/short").size, 10)
        XCTAssertEqual(try volume.list("/").first { $0.name == "short" }?.size, 10)

        let redated = try volume.createFile("/redated", size: 0, modified: created)
        try redated.close(modified: changed)
        XCTAssertEqual(try volume.stat("/redated").modified, changed)
    }

    func test_bookkeepingReadFromMemoryStaysInStepWithWrites() throws {
        // Free space, records and folder entries change on every write; whatever is cached must too.
        let image = try NTFSImage.make(in: self)
        let payloads = (0..<40).map { _ in randomData(Int.random(in: 1...300_000)) }
        do {
            let volume = try image.mount()
            try volume.createDirectory("/d")
            for (i, p) in payloads.enumerated() { try volume.write(p, to: "/d/f\(i)") }
            for i in stride(from: 0, to: payloads.count, by: 2) { try volume.remove("/d/f\(i)") }
            for i in stride(from: 0, to: payloads.count, by: 2) { try volume.write(payloads[i], to: "/d/f\(i)") }
            XCTAssertEqual(try volume.list("/d").count, payloads.count)
            for (i, p) in payloads.enumerated() { XCTAssertEqual(try volume.read("/d/f\(i)"), p) }
            try volume.close()
        }
        let again = try image.mount(readOnly: true)     // what reached the disk, not the cache
        for (i, p) in payloads.enumerated() { XCTAssertEqual(try again.read("/d/f\(i)"), p, "f\(i)") }
        XCTAssertGreaterThan(try again.info().freeBytes, 0)
    }

    func test_concurrentCallsAreSerialisedSafely() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let payloads = (0..<8).map { _ in randomData(200_000) }
        DispatchQueue.concurrentPerform(iterations: payloads.count) { i in
            do { try volume.write(payloads[i], to: "/f\(i)", chunk: 65_536) } catch { XCTFail("\(error)") }
        }
        for (i, payload) in payloads.enumerated() { XCTAssertEqual(try volume.read("/f\(i)"), payload) }
    }

    func test_closeRefusesWhileFilesAreOpenAndIsIdempotent() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.write(Data("x".utf8), to: "/f")
        let reader = try volume.openFile("/f")
        XCTAssertThrowsError(try volume.close()) { XCTAssertEqual(($0 as? NTFSError)?.code, EBUSY) }
        reader.close()
        reader.close()
        try volume.close()
        try volume.close()
        XCTAssertThrowsError(try volume.list("/")) { XCTAssertEqual(($0 as? NTFSError)?.code, EBADF) }
    }

    func test_latestInfoNeverWaitsForTheLockAndFallsBackToTheLastKnownFigures() throws {
        let volume = try NTFSImage.make(in: self).mount()
        XCTAssertEqual(volume.latestInfo()?.label, "TESTNTFS")          // lock free: fresh figures
        let answered = expectation(description: "latestInfo answered")
        nonisolated(unsafe) var label: String?
        volume.lock.lock()                                               // a copy is mid-write
        DispatchQueue.global().async { label = volume.latestInfo()?.label; answered.fulfill() }
        wait(for: [answered], timeout: 1)
        volume.lock.unlock()
        XCTAssertEqual(label, "TESTNTFS")
        try volume.close()
        XCTAssertNil(volume.latestInfo())
    }

    func test_onceClosingStartsOtherOperationsFailAtOnceInsteadOfQueueing() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let holding = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {                          // a long operation (e.g. folder totals) holds the lock
            volume.lock.lock(); holding.signal(); release.wait(); volume.lock.unlock()
        }
        holding.wait()
        let closed = expectation(description: "closed")
        DispatchQueue.global().async { try? volume.close(); closed.fulfill() }
        let deadline = Date().addingTimeInterval(2)
        while !volume.isClosing && Date() < deadline { usleep(1_000) }

        let started = Date()
        XCTAssertThrowsError(try volume.list("/")) { XCTAssertEqual(($0 as? NTFSError)?.code, ECANCELED) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "didn't queue behind the lock")
        release.signal()
        wait(for: [closed], timeout: 5)
        XCTAssertThrowsError(try volume.list("/"))
    }

    func test_aFailedCloseLeavesTheVolumeUsable() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.write(Data([1, 2, 3]), to: "/a.bin")
        let reader = try volume.openFile("/a.bin")
        XCTAssertThrowsError(try volume.close()) { XCTAssertEqual(($0 as? NTFSError)?.code, EBUSY) }
        XCTAssertFalse(volume.isClosing)
        XCTAssertNoThrow(try volume.list("/"))
        reader.close()
        try volume.close()
    }

    func test_libntfs3gTraceLoggingIsOff() {
        // libntfs-3g built with DEBUG prints a line for every disk operation; it dominated real-drive copies.
        XCTAssertFalse(NTFSVolume.isLibraryTraceLoggingEnabled)
    }

    func test_volumeAndHandlesDoNotLeak() throws {
        let volume = try NTFSImage.make(in: self).mount()
        try volume.write(Data("x".utf8), to: "/f")
        let reader = try volume.openFile("/f")
        trackForMemoryLeaks(volume)
        trackForMemoryLeaks(reader)
        reader.close()
    }

    func test_mountRejectsBadDescriptorsAndNonNTFSData() throws {
        XCTAssertThrowsError(try NTFSVolume.mount(fileDescriptor: -1, name: "bad", readOnly: true))
        let junk = try makeTemporaryDirectory().appendingPathComponent("junk.img")
        try Data(repeating: 0, count: 1 << 20).write(to: junk)
        let fd = Darwin.open(junk.path, O_RDONLY)
        XCTAssertThrowsError(try NTFSVolume.mount(fileDescriptor: fd, name: junk.path, readOnly: true))
    }

    func test_authopenPassesBackADescriptor() async throws {
        // authopen only prompts when the caller can't open the path itself; a user-owned image needs no prompt.
        let image = try NTFSImage.make(in: self)
        let volume = try await NTFSVolume.open(device: image.url.path, writable: true)
        XCTAssertEqual(try volume.info().label, "TESTNTFS")
    }

    func test_errorMessages() {
        XCTAssertTrue(NTFSError(code: EPERM, operation: "mount").localizedDescription.contains("Windows"))
        XCTAssertTrue(NTFSError(code: EACCES, operation: "authorize").localizedDescription.contains("authoriz"))
        XCTAssertTrue(NTFSError(code: ENOSPC, operation: "copy").localizedDescription.contains("space"))
        XCTAssertTrue(NTFSError(code: EROFS, operation: "write").localizedDescription.contains("read-only"))
        XCTAssertTrue(NTFSError(code: ENOENT, operation: "open").localizedDescription.contains("No such file"))
    }
}
