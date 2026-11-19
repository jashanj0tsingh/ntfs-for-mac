import XCTest
@testable import NTFSCore

/// Loads a fixture bundled into the test target.
enum Fixture {
    static func data(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let bundle = Bundle(for: BundleToken.self)
        let url = try XCTUnwrap(
            bundle.url(forResource: name, withExtension: nil, subdirectory: "fixtures"),
            "missing fixture \(name)", file: file, line: line)
        return try Data(contentsOf: url)
    }
}

private final class BundleToken {}

extension XCTestCase {
    /// Fails the test if `instance` is still alive once the test finishes (retain-cycle guard).
    func trackForMemoryLeaks(_ instance: AnyObject, file: StaticString = #filePath, line: UInt = #line) {
        let box = WeakBox(instance)
        addTeardownBlock {
            XCTAssertNil(box.value, "Instance should have been deallocated — possible retain cycle.", file: file, line: line)
        }
    }

    /// A fresh, self-cleaning temporary directory.
    func makeTemporaryDirectory(file: StaticString = #filePath, line: UInt = #line) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ntfs-core-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.resolvingSymlinksInPath()
    }
}

private final class WeakBox: @unchecked Sendable {
    weak var value: AnyObject?
    init(_ value: AnyObject) { self.value = value }
}

/// A scratch NTFS volume: the 64 MiB `ntfs-64m.img.lzfse` fixture (made with mkntfs, see
/// scripts/make-ntfs-fixture.sh) expanded into a temp file and mounted through the real bridge.
struct NTFSImage {
    let url: URL

    static func make(in test: XCTestCase) throws -> NTFSImage {
        let compressed = try Fixture.data("ntfs-64m.img.lzfse") as NSData
        let url = try test.makeTemporaryDirectory().appendingPathComponent("volume.img")
        try compressed.decompressed(using: .lzfse).write(to: url)
        return NTFSImage(url: url)
    }

    func mount(readOnly: Bool = false) throws -> NTFSVolume {
        let fd = Darwin.open(url.path, readOnly ? O_RDONLY : O_RDWR)
        guard fd >= 0 else { throw NTFSError(code: errno, operation: "open image") }
        return try NTFSVolume.mount(fileDescriptor: fd, name: url.path, readOnly: readOnly)
    }
}

extension NTFSVolume {
    /// Test convenience: write `data` as a whole file in `chunk`-sized pieces.
    func write(_ data: Data, to path: String, chunk: Int = 1 << 20, modified: Date? = nil) throws {
        let file = try createFile(path, size: Int64(data.count))
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < data.count {
                let n = min(chunk, data.count - offset)
                try file.write(raw.baseAddress! + offset, count: n, at: Int64(offset))
                offset += n
            }
        }
        try file.close(modified: modified)
    }

    func read(_ path: String) throws -> Data {
        let file = try openFile(path)
        defer { file.close() }
        var data = Data(count: Int(file.size))
        let got = try data.withUnsafeMutableBytes { try file.read(into: $0.baseAddress!, count: Int(file.size), at: 0) }
        XCTAssertEqual(got, Int(file.size))
        return data
    }
}

func randomData(_ count: Int) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, count) }
    return data
}

/// Thread-safe list for collecting values from callbacks on other threads.
final class Recorder<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [T] = []
    func append(_ value: T) { lock.withLock { storage.append(value) } }
    var values: [T] { lock.withLock { storage } }
}

/// Local store whose listing of one folder blocks until the test opens the gate.
final class GatedStore: FileStore, @unchecked Sendable {
    private let local = LocalFileStore()
    private let gated: String
    private let hit = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)
    init(gating path: String) { gated = path }

    func waitUntilGateIsHit() async {
        await withCheckedContinuation { done in DispatchQueue.global().async { [hit] in hit.wait(); done.resume() } }
    }
    func waitUntilGateIsHitBlocking() { hit.wait() }
    func openGate() { gate.signal() }

    var id: String { local.id }
    var isWritable: Bool { local.isWritable }
    private let lock = NSLock()
    private var _listed: [String] = []
    var listed: [String] { lock.withLock { _listed } }

    func list(_ path: String, showHidden: Bool) throws -> [FileItem] {
        // Only the copy's own walk is recorded and waits; the count running ahead of it passes straight through.
        guard Thread.current.name != TransferEngine.countingThreadName else { return try local.list(path, showHidden: showHidden) }
        lock.withLock { _listed.append(path) }
        if path == gated { hit.signal(); gate.wait() }
        return try local.list(path, showHidden: showHidden)
    }
    func item(at path: String) throws -> FileItem { try local.item(at: path) }
    func exists(_ path: String) -> Bool { local.exists(path) }
    private var _created: [String] = []
    /// Folders created through this store, in order.
    var created: [String] { lock.withLock { _created } }
    func createDirectory(_ path: String) throws {
        try local.createDirectory(path)
        lock.withLock { _created.append(path) }
    }
    func remove(_ path: String) throws { try local.remove(path) }
    func rename(_ path: String, to name: String) throws { try local.rename(path, to: name) }
    func openForReading(_ path: String) throws -> ByteReader { try local.openForReading(path) }
    func createForWriting(_ path: String, size: Int64, modified: Date?) throws -> ByteWriter {
        try local.createForWriting(path, size: size, modified: modified)
    }
}

/// Holds a test at a point until it opens the gate, without blocking the main actor.
final class Gate: @unchecked Sendable {
    private let hit = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
    func pass() async {
        hit.signal()
        await withCheckedContinuation { done in DispatchQueue.global().async { [gate] in gate.wait(); done.resume() } }
    }
    func waitUntilHit() async {
        await withCheckedContinuation { done in DispatchQueue.global().async { [hit] in hit.wait(); done.resume() } }
    }
    func open() { gate.signal() }
}

/// Command runner whose given command waits at a gate (e.g. a slow `diskutil mount`).
final class GatedRunner: CommandRunning, @unchecked Sendable {
    let inner = FakeCommandRunner()
    let gate = Gate()
    private let gated: [String]
    init(gating arguments: [String]) { gated = arguments }
    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        if arguments == gated { await gate.pass() }
        return try await inner.run(executable, arguments)
    }
    func launch(_ executable: String, _ arguments: [String]) { inner.launch(executable, arguments) }
}

/// Volume opener that waits at a gate first (the user typing their password).
final class GatedOpener: NTFSVolumeOpening, @unchecked Sendable {
    let inner: FakeOpener
    let gate = Gate()
    init(image: NTFSImage?) { inner = FakeOpener(image: image) }
    func open(device: String, writable: Bool) async throws -> NTFSVolume {
        await gate.pass()
        return try await inner.open(device: device, writable: writable)
    }
}
