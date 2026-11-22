import XCTest
@testable import NTFSCore

/// Compress: every archive is checked with macOS's own tools (unzip -t, ditto, zipinfo).
final class ZipArchiverTests: XCTestCase {
    func test_zipsAFolderSoMacOSExtractsExactlyTheSameFiles() throws {
        let root = try makeTree()
        let out = try makeTemporaryDirectory().appendingPathComponent("Root.zip")
        let progress = TransferProgress()
        try ZipArchiver.run(sources: [root.path], from: LocalFileStore(), to: out.path, on: LocalFileStore(), progress: progress)

        XCTAssertEqual(progress.snapshot.state, .finished)
        XCTAssertEqual(progress.snapshot.completedFiles, 4)
        try assertValid(out)
        let extracted = try extract(out)
        XCTAssertEqual(try tree(extracted.appendingPathComponent("Root")), try tree(root))
    }

    func test_alreadyCompressedFilesAreStoredOthersDeflated() throws {
        let dir = try makeTemporaryDirectory().appendingPathComponent("Mixed")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try randomData(100_000).write(to: dir.appendingPathComponent("photo.JPG"))
        try Data(repeating: 65, count: 100_000).write(to: dir.appendingPathComponent("notes.txt"))
        let out = try makeTemporaryDirectory().appendingPathComponent("Mixed.zip")
        try ZipArchiver.run(sources: [dir.path], from: LocalFileStore(), to: out.path, on: LocalFileStore(), progress: TransferProgress())

        let listing = try run("/usr/bin/zipinfo", [out.path])
        let line = { (name: String) in listing.split(separator: "\n").first { $0.hasSuffix(name) }.map(String.init) ?? "" }
        XCTAssertTrue(line("photo.JPG").contains("stor"), line("photo.JPG"))
        XCTAssertTrue(line("notes.txt").contains("def"), line("notes.txt"))
        XCTAssertLessThan(try FileManager.default.attributesOfItem(atPath: out.path)[.size] as! Int, 120_000)
    }

    func test_zipsSeveralItemsSideBySide() throws {
        let root = try makeTree()
        let other = try makeTemporaryDirectory().appendingPathComponent("loose.txt")
        try Data("loose".utf8).write(to: other)
        let out = try makeTemporaryDirectory().appendingPathComponent("Archive.zip")
        try ZipArchiver.run(sources: [root.path, other.path], from: LocalFileStore(), to: out.path, on: LocalFileStore(),
                            progress: TransferProgress())
        let extracted = try extract(out)
        XCTAssertEqual(try tree(extracted.appendingPathComponent("Root")), try tree(root))
        XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("loose.txt")), Data("loose".utf8))
    }

    func test_zipsFromAndIntoAnNTFSDrive() throws {
        let volume = try NTFSImage.make(in: self).mount()
        let store = NTFSFileStore(volume: volume, id: "ntfs")
        let local = try makeTree()
        try TransferEngine().run(sources: [local.path], from: LocalFileStore(), into: "/", on: store, policy: .keepBoth,
                                 progress: TransferProgress())

        try ZipArchiver.run(sources: ["/Root"], from: store, to: "/Root.zip", on: store, progress: TransferProgress())

        let copied = try makeTemporaryDirectory().appendingPathComponent("Root.zip")
        try volume.read("/Root.zip").write(to: copied)
        try assertValid(copied)
        XCTAssertEqual(try tree(try extract(copied).appendingPathComponent("Root")), try tree(local))
    }

    /// Past 4 GB a zip needs ZIP64. A sparse file of zeros costs no disk space and deflates to almost nothing.
    func test_aFileOver4GBGoesInWithZIP64() throws {
        let dir = try makeTemporaryDirectory().appendingPathComponent("Big")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let big = dir.appendingPathComponent("huge.bin")
        let size: Int64 = 4_300_000_000
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
        let out = try makeTemporaryDirectory().appendingPathComponent("Big.zip")

        try ZipArchiver.run(sources: [dir.path], from: LocalFileStore(), to: out.path, on: LocalFileStore(), progress: TransferProgress())

        try assertValid(out)
        let listing = try run("/usr/bin/unzip", ["-l", out.path])
        XCTAssertTrue(listing.contains("\(size)"), listing)
    }

    func test_aCancelledZipLeavesNothingBehind() throws {
        let root = try makeTree()
        let out = try makeTemporaryDirectory().appendingPathComponent("Root.zip")
        let progress = TransferProgress()
        progress.onChange = { [weak progress] snapshot in if snapshot.completedFiles >= 1 { progress?.cancel() } }

        XCTAssertThrowsError(try ZipArchiver.run(sources: [root.path], from: LocalFileStore(), to: out.path,
                                                 on: LocalFileStore(), progress: progress)) {
            XCTAssertEqual($0 as? TransferError, .cancelled)
        }
        XCTAssertEqual(progress.snapshot.state, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func test_aFailedReadLeavesNothingBehindAndSaysWhy() throws {
        let out = try makeTemporaryDirectory().appendingPathComponent("Gone.zip")
        let progress = TransferProgress()
        XCTAssertThrowsError(try ZipArchiver.run(sources: ["/nope/\(UUID())"], from: LocalFileStore(), to: out.path,
                                                 on: LocalFileStore(), progress: progress))
        if case .failed = progress.snapshot.state {} else { XCTFail("expected failure, got \(progress.snapshot.state)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func test_namesTheZipLikeFinder() throws {
        let dir = try makeTemporaryDirectory()
        let store = LocalFileStore()
        let folder = dir.appendingPathComponent("Photos").path
        let file = dir.appendingPathComponent("a.txt").path
        XCTAssertEqual(ZipArchiver.archivePath(for: [folder], on: store), dir.appendingPathComponent("Photos.zip").path)
        XCTAssertEqual(ZipArchiver.archivePath(for: [file], on: store), dir.appendingPathComponent("a.txt.zip").path)
        XCTAssertEqual(ZipArchiver.archivePath(for: [folder, file], on: store), dir.appendingPathComponent("Archive.zip").path)
        try Data().write(to: dir.appendingPathComponent("Photos.zip"))
        try Data().write(to: dir.appendingPathComponent("Photos 2.zip"))
        XCTAssertEqual(ZipArchiver.archivePath(for: [folder], on: store), dir.appendingPathComponent("Photos 3.zip").path)
    }

    // MARK: helpers

    /// Root/{a.txt, zero.txt, Café ünï.txt, Sub/b.bin, Empty/}
    private func makeTree() throws -> URL {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data(String(repeating: "hello zip ", count: 5000).utf8).write(to: root.appendingPathComponent("a.txt"))
        try Data().write(to: root.appendingPathComponent("zero.txt"))
        try Data("accents".utf8).write(to: root.appendingPathComponent("Café ünï.txt"))
        try randomData(300_000).write(to: root.appendingPathComponent("Sub/b.bin"))
        return root
    }

    /// Relative path → contents (nil for folders), Unicode-normalised so names compare the same however stored.
    private func tree(_ root: URL) throws -> [String: Data?] {
        var result: [String: Data?] = [:]
        let base = root.standardizedFileURL.path
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])!
        for case let url as URL in walker {
            let relative = String(url.standardizedFileURL.path.dropFirst(base.count)).precomposedStringWithCanonicalMapping
            let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false
            result[relative] = isDirectory ? .some(nil) : try Data(contentsOf: url)
        }
        return result
    }

    private func assertValid(_ zip: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let report = try run("/usr/bin/unzip", ["-t", zip.path])
        XCTAssertTrue(report.contains("No errors detected"), report, file: file, line: line)
    }

    private func extract(_ zip: URL) throws -> URL {
        let dir = try makeTemporaryDirectory()
        _ = try run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        return dir
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if process.terminationStatus != 0 { XCTFail("\(tool) failed: \(output)") }
        return output
    }
}
