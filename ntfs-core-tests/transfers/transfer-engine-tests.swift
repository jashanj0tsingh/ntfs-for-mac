import XCTest
@testable import NTFSCore

final class TransferEngineTests: XCTestCase {
    private let local = LocalFileStore()

    func test_macToNTFSCopiesTreeByteForByte() throws {
        let tree = try makeTree()
        let ntfs = try ntfsStore()

        let report = try copy([tree.path + "/Docs", tree.path + "/big.bin"], from: local, to: ntfs, into: "/")

        XCTAssertEqual(try ntfs.list("/", showHidden: false).map(\.name), ["Docs", "big.bin"])
        try assertSameContent(local, tree.path + "/big.bin", ntfs, "/big.bin")
        try assertSameContent(local, tree.path + "/Docs/sub/note.txt", ntfs, "/Docs/sub/note.txt")
        try assertSameContent(local, tree.path + "/Docs/empty", ntfs, "/Docs/empty")
        XCTAssertEqual(try ntfs.item(at: "/big.bin").modified, try local.item(at: tree.path + "/big.bin").modified.map(truncatedToSeconds))
        XCTAssertEqual(report.completedFiles, 4)
        XCTAssertEqual(report.completedBytes, report.totalBytes)
    }

    func test_reportsEachFolderItAddedSomethingToOnce() throws {
        // The live refresh re-lists only these, instead of every open folder on every tick.
        let tree = try makeTree()
        let ntfs = try ntfsStore()
        let progress = TransferProgress()
        try ntfs.createDirectory("/Quiet")
        try TransferEngine(chunkSize: 1 << 20, depth: 3).run(sources: [tree.path + "/Docs"], from: local, into: "/",
                                                             on: ntfs, policy: .keepBoth, progress: progress)

        XCTAssertEqual(progress.takeChangedFolders(), ["/", "/Docs", "/Docs/sub"])
        XCTAssertEqual(progress.takeChangedFolders(), [], "drained")
    }

    func test_eachFileIsCreatedWithTheDateItWillEndUpWith() throws {
        // So an NTFS destination writes its bookkeeping once, not again when the file is closed.
        let tree = try makeTree()
        let out = try makeTemporaryDirectory()
        let recorder = DatedCreates(local)
        try copy([tree.path + "/Docs"], from: local, to: recorder, into: out.path)

        let report = tree.appendingPathComponent("Docs/report.pdf").path
        let created = try XCTUnwrap(recorder.dates[out.path + "/Docs/report.pdf"] ?? nil)
        XCTAssertEqual(created, try local.item(at: report).modified)
        XCTAssertEqual(recorder.dates.count, 3, "every file")
    }

    func test_ntfsToMac() throws {
        let ntfs = try ntfsStore()
        try write(randomData(2_500_000), to: "/movie.mkv", in: ntfs)
        let out = try makeTemporaryDirectory()

        _ = try copy(["/movie.mkv"], from: ntfs, to: local, into: out.path)

        try assertSameContent(ntfs, "/movie.mkv", local, out.path + "/movie.mkv")
    }

    func test_ntfsDriveAToNTFSDriveB() throws {
        let a = try ntfsStore(id: "a"), b = try ntfsStore(id: "b")
        try a.createDirectory("/Music")
        for i in 0..<25 { try write(randomData(i * 4_111), to: "/Music/track\(i).flac", in: a) }

        let report = try copy(["/Music"], from: a, to: b, into: "/", chunk: 32_768)

        XCTAssertEqual(try b.list("/Music", showHidden: false).count, 25)
        for i in 0..<25 { try assertSameContent(a, "/Music/track\(i).flac", b, "/Music/track\(i).flac") }
        XCTAssertEqual(report.completedFiles, 25)
    }

    func test_copyWithinOneNTFSVolume() throws {
        let ntfs = try ntfsStore()
        try write(randomData(300_000), to: "/a.bin", in: ntfs)
        try ntfs.createDirectory("/copy")
        _ = try copy(["/a.bin"], from: ntfs, to: ntfs, into: "/copy")
        try assertSameContent(ntfs, "/a.bin", ntfs, "/copy/a.bin")
    }

    func test_macToMac() throws {
        let tree = try makeTree()
        let out = try makeTemporaryDirectory()
        _ = try copy([tree.path + "/Docs"], from: local, to: local, into: out.path)
        try assertSameContent(local, tree.path + "/Docs/sub/note.txt", local, out.path + "/Docs/sub/note.txt")
    }

    func test_progressIsMonotonicAndComplete() throws {
        let tree = try makeTree()
        let progress = TransferProgress()
        let recorder = Recorder<Int64>()
        progress.onChange = { recorder.append($0.completedBytes) }
        let plan = try TransferPlanner.plan(sources: [tree.path + "/big.bin"], from: local, into: try makeTemporaryDirectory().path, on: local, policy: .keepBoth)

        try TransferEngine(chunkSize: 65_536, depth: 3).run(plan, from: local, to: local, progress: progress)
        let seen = recorder.values

        XCTAssertEqual(seen, seen.sorted())
        XCTAssertGreaterThan(seen.count, 10)
        XCTAssertEqual(progress.snapshot.completedBytes, plan.totalBytes)
        XCTAssertEqual(progress.snapshot.completedFiles, 1)
        XCTAssertEqual(progress.snapshot.state, .finished)
    }

    func test_cancellationStopsAndRemovesPartialFile() throws {
        let tree = try makeTree()
        let out = try makeTemporaryDirectory()
        let progress = TransferProgress()
        progress.onChange = { [unowned progress] snapshot in if snapshot.completedBytes > 0 { progress.cancel() } }
        let plan = try TransferPlanner.plan(sources: [tree.path + "/big.bin", tree.path + "/Docs"], from: local, into: out.path, on: local, policy: .keepBoth)

        XCTAssertThrowsError(try TransferEngine(chunkSize: 65_536, depth: 2).run(plan, from: local, to: local, progress: progress)) {
            XCTAssertEqual($0 as? TransferError, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + "/big.bin"), "partial file removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + "/Docs"), "nothing after the cancel point")
        XCTAssertEqual(progress.snapshot.state, .cancelled)
    }

    func test_cancelledBeforeStartTouchesNothing() throws {
        let tree = try makeTree()
        let out = try makeTemporaryDirectory()
        let progress = TransferProgress()
        progress.cancel()
        let plan = try TransferPlanner.plan(sources: [tree.path + "/Docs"], from: local, into: out.path, on: local, policy: .keepBoth)
        XCTAssertThrowsError(try TransferEngine().run(plan, from: local, to: local, progress: progress)) {
            XCTAssertEqual($0 as? TransferError, .cancelled)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [])
        XCTAssertEqual(progress.snapshot.state, .cancelled)
    }

    func test_destinationFullFailsCleanly() throws {
        let tree = try makeTemporaryDirectory()
        try randomData(80 * 1024 * 1024).write(to: tree.appendingPathComponent("huge.bin"))
        let ntfs = try ntfsStore()
        let progress = TransferProgress()
        let plan = try TransferPlanner.plan(sources: [tree.path + "/huge.bin"], from: local, into: "/", on: ntfs, policy: .keepBoth)

        XCTAssertThrowsError(try TransferEngine().run(plan, from: local, to: ntfs, progress: progress)) {
            XCTAssertEqual(($0 as? NTFSError)?.code, ENOSPC)
        }
        XCTAssertFalse(ntfs.exists("/huge.bin"))
        if case .failed = progress.snapshot.state {} else { XCTFail("state should be failed") }
    }

    func test_readOnlyDestinationIsRejectedUpFront() throws {
        let image = try NTFSImage.make(in: self)
        let ro = NTFSFileStore(volume: try image.mount(readOnly: true), id: "ro")
        let tree = try makeTree()
        let plan = try TransferPlanner.plan(sources: [tree.path + "/big.bin"], from: local, into: "/", on: ro, policy: .keepBoth)
        XCTAssertThrowsError(try TransferEngine().run(plan, from: local, to: ro, progress: TransferProgress())) {
            XCTAssertEqual($0 as? TransferError, .destinationReadOnly)
        }
    }

    func test_engineAndProgressDoNotLeak() throws {
        let tree = try makeTree()
        let engine = TransferEngine(chunkSize: 65_536, depth: 2)
        let progress = TransferProgress()
        let plan = try TransferPlanner.plan(sources: [tree.path + "/Docs"], from: local, into: try makeTemporaryDirectory().path, on: local, policy: .keepBoth)
        try engine.run(plan, from: local, to: local, progress: progress)
        trackForMemoryLeaks(engine)
        trackForMemoryLeaks(progress)
    }

    func test_currentItemShowsWhereTheFileIsWithinTheCopy() throws {
        let tree = try makeTree()
        let progress = TransferProgress()
        let names = Recorder<String>()
        progress.onChange = { names.append($0.currentName) }
        try TransferEngine(chunkSize: 65_536, depth: 3).run(sources: [tree.path + "/Docs", tree.path + "/big.bin"], from: local,
                                                            into: try makeTemporaryDirectory().path, on: local,
                                                            policy: .keepBoth, progress: progress)
        let seen = Set(names.values)
        XCTAssertTrue(seen.contains("Docs/sub/note.txt"), "\(seen)")
        XCTAssertTrue(seen.contains("Docs/report.pdf"))
        XCTAssertTrue(seen.contains("big.bin"), "a top-level file is just its name")
    }

    func test_progressSnapshotMath() {
        let progress = TransferProgress()
        progress.begin(totalBytes: 200, totalFiles: 2)
        progress.advance(bytes: 50)
        XCTAssertEqual(progress.snapshot.fractionCompleted, 0.25, accuracy: 0.0001)
        XCTAssertEqual(progress.snapshot.state, .running)
        XCTAssertEqual(TransferProgress().snapshot.fractionCompleted, 0)
    }

    func test_streamingWritesFilesBeforeTheScanFinishes() throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Slow/deep"), withIntermediateDirectories: true)
        try randomData(300_000).write(to: root.appendingPathComponent("first.bin"))
        try randomData(1_000).write(to: root.appendingPathComponent("Slow/deep/last.bin"))
        let source = GatedStore(gating: root.appendingPathComponent("Slow").path)    // scanning "Slow" hangs
        let out = try makeTemporaryDirectory()
        let progress = TransferProgress()
        let done = expectation(description: "copy finished")
        nonisolated(unsafe) var failure: Error?
        DispatchQueue.global().async {
            do { try TransferEngine(chunkSize: 65_536, depth: 3, countsAhead: false).run(sources: [root.path], from: source, into: out.path,
                                                                     on: LocalFileStore(), policy: .keepBoth, progress: progress) }
            catch { failure = error }
            done.fulfill()
        }

        source.waitUntilGateIsHitBlocking()
        let deadline = Date().addingTimeInterval(5)
        while progress.snapshot.completedFiles < 1 && Date() < deadline { usleep(5_000) }
        let midway = progress.snapshot
        XCTAssertTrue(midway.isScanning, "scan still blocked")
        XCTAssertEqual(midway.completedFiles, 1, "first.bin written while the scan was still running")
        XCTAssertNil(midway.secondsRemaining, "no time estimate until the total is known")
        try assertSameContent(local, root.path + "/first.bin", local, out.path + "/Root/first.bin")

        source.openGate()
        wait(for: [done], timeout: 10)
        XCTAssertNil(failure)
        XCTAssertEqual(progress.snapshot.totalFiles, 2)
        XCTAssertEqual(progress.snapshot.totalBytes, 301_000)
        XCTAssertFalse(progress.snapshot.isScanning)
        try assertSameContent(local, root.path + "/Slow/deep/last.bin", local, out.path + "/Root/Slow/deep/last.bin")
    }

    func test_cancelledCopyRemovesOnlyEmptyFoldersItCreated() throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Slow/deep"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("New"), withIntermediateDirectories: true)
        try randomData(1_000).write(to: root.appendingPathComponent("first.bin"))
        let source = GatedStore(gating: root.appendingPathComponent("Slow").path)
        let out = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: out.appendingPathComponent("Root/Slow"), withIntermediateDirectories: true)
        let destination = GatedStore(gating: "")                 // records the folders the copy creates
        let progress = TransferProgress()
        let done = expectation(description: "copy ended")
        DispatchQueue.global().async {
            _ = try? TransferEngine(chunkSize: 65_536, depth: 3).run(sources: [root.path], from: source, into: out.path,
                                                                     on: destination, policy: .replace, progress: progress)
            done.fulfill()
        }
        source.waitUntilGateIsHitBlocking()
        // Cancel only once the writer has really handled "New" (created, empty) and "Slow" (already there).
        let deadline = Date().addingTimeInterval(5)
        while destination.created.count < 3 && Date() < deadline { usleep(5_000) }
        XCTAssertEqual(destination.created.map { ($0 as NSString).lastPathComponent }, ["Root", "New", "Slow"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path + "/Root/New"))
        progress.cancel()
        source.openGate()
        wait(for: [done], timeout: 10)

        XCTAssertEqual(progress.snapshot.state, .cancelled)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: out.path + "/Root/first.bin"), "copied files stay")
        XCTAssertTrue(fm.fileExists(atPath: out.path + "/Root/Slow"), "a folder that already existed is never removed")
        XCTAssertFalse(fm.fileExists(atPath: out.path + "/Root/New"), "an empty folder this copy created is removed")
    }

    func test_streamingRejectsCopyIntoItselfBeforeWritingAnything() throws {
        let tree = try makeTree()
        let progress = TransferProgress()
        XCTAssertThrowsError(try TransferEngine().run(sources: [tree.path + "/big.bin", tree.path + "/Docs"], from: local,
                                                      into: tree.path + "/Docs/sub", on: LocalFileStore(), policy: .keepBoth,
                                                      progress: progress)) {
            XCTAssertEqual($0 as? TransferError, .destinationInsideSource)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: tree.path + "/Docs/sub/big.bin"), "checked every source first")
    }

    func test_scanningProgressGrowsAndEstimatesOnlyOnceTheTotalIsKnown() {
        let now = Recorder<TimeInterval>()
        let progress = TransferProgress(clock: { now.values.last ?? 0 })
        progress.beginScanning()
        progress.discovered(bytes: 100)
        progress.discovered(bytes: 300)
        now.append(1); progress.advance(bytes: 100)
        now.append(2); progress.advance(bytes: 100)
        XCTAssertEqual(progress.snapshot.state, .running)
        XCTAssertTrue(progress.snapshot.isScanning)
        XCTAssertEqual(progress.snapshot.totalFiles, 2)
        XCTAssertEqual(progress.snapshot.totalBytes, 400)
        XCTAssertNil(progress.snapshot.secondsRemaining)
        progress.finishScanning()
        now.append(3); progress.advance(bytes: 100)
        XCTAssertFalse(progress.snapshot.isScanning)
        XCTAssertNotNil(progress.snapshot.secondsRemaining)
    }

    func test_largeCopyPerformance() throws {
        // 64 MiB Mac → NTFS image through the full pipeline; guards against throughput regressions.
        let tree = try makeTemporaryDirectory()
        try randomData(40 * 1024 * 1024).write(to: tree.appendingPathComponent("big.bin"))
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
            let ntfs = try! ntfsStore()
            let plan = try! TransferPlanner.plan(sources: [tree.path + "/big.bin"], from: local, into: "/", on: ntfs, policy: .replace)
            try! TransferEngine().run(plan, from: local, to: ntfs, progress: TransferProgress())
        }
    }

    // MARK: helpers

    /// Passes everything through to `store`, noting the date each file was created with.
    private final class DatedCreates: FileStore, @unchecked Sendable {
        let store: FileStore
        private(set) var dates: [String: Date?] = [:]
        init(_ store: FileStore) { self.store = store }
        var id: String { "dated" }
        var isWritable: Bool { true }
        func list(_ path: String, showHidden: Bool) throws -> [FileItem] { try store.list(path, showHidden: showHidden) }
        func item(at path: String) throws -> FileItem { try store.item(at: path) }
        func exists(_ path: String) -> Bool { store.exists(path) }
        func createDirectory(_ path: String) throws { try store.createDirectory(path) }
        func remove(_ path: String) throws { try store.remove(path) }
        func rename(_ path: String, to name: String) throws { try store.rename(path, to: name) }
        func openForReading(_ path: String) throws -> ByteReader { try store.openForReading(path) }
        func createForWriting(_ path: String, size: Int64, modified: Date?) throws -> ByteWriter {
            dates[path] = modified
            return try store.createForWriting(path, size: size, modified: modified)
        }
    }

    private func ntfsStore(id: String = "ntfs") throws -> NTFSFileStore {
        NTFSFileStore(volume: try NTFSImage.make(in: self).mount(), id: id)
    }

    private func makeTree() throws -> URL {
        let root = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Docs/sub"), withIntermediateDirectories: true)
        try randomData(5_000_001).write(to: root.appendingPathComponent("big.bin"))
        try Data("hello".utf8).write(to: root.appendingPathComponent("Docs/sub/note.txt"))
        try Data().write(to: root.appendingPathComponent("Docs/empty"))
        try randomData(70_000).write(to: root.appendingPathComponent("Docs/report.pdf"))
        return root
    }

    @discardableResult
    private func copy(_ sources: [String], from: FileStore, to: FileStore, into: String, chunk: Int = 1 << 20) throws -> TransferProgress.Snapshot {
        let progress = TransferProgress()
        try TransferEngine(chunkSize: chunk, depth: 3).run(sources: sources, from: from, into: into, on: to,
                                                           policy: .keepBoth, progress: progress)
        XCTAssertFalse(progress.snapshot.isScanning)
        XCTAssertEqual(progress.snapshot.state, .finished)
        return progress.snapshot
    }

    private func write(_ data: Data, to path: String, in store: FileStore) throws {
        let writer = try store.createForWriting(path, size: Int64(data.count))
        if !data.isEmpty { try data.withUnsafeBytes { try writer.write($0.baseAddress!, count: data.count, at: 0) } }
        try writer.finish(modified: nil)
    }

    private func readAll(_ store: FileStore, _ path: String) throws -> Data {
        let reader = try store.openForReading(path)
        defer { reader.close() }
        var data = Data(count: Int(reader.size))
        if reader.size > 0 { _ = try data.withUnsafeMutableBytes { try reader.read(into: $0.baseAddress!, count: Int(reader.size), at: 0) } }
        return data
    }

    private func assertSameContent(_ a: FileStore, _ pa: String, _ b: FileStore, _ pb: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try readAll(a, pa), try readAll(b, pb), "\(pa) ≠ \(pb)", file: file, line: line)
    }

    private func truncatedToSeconds(_ date: Date) -> Date { Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)) }
}
