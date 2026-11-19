import Foundation
import Synchronization

/// Copies a TransferPlan between any two FileStores at full speed.
///
/// A reader thread fills a ring of large, page-aligned buffers while the calling thread drains
/// them to the destination, so reads and writes overlap — across file boundaries, too: file N+1
/// is read while file N is still being written. Two USB drives therefore run concurrently instead
/// of taking turns, and per-file latency on small files is hidden.
public final class TransferEngine: Sendable {
    public let chunkSize: Int
    public let depth: Int
    /// Streaming copies also count the source on a second thread, so the total is known early.
    public let countsAhead: Bool

    /// Name of the thread that counts ahead of a streaming copy.
    public static let countingThreadName = "io.github.ntfs-for-mac.count-ahead"

    /// 8 MiB × 4 keeps both a USB 3 SSD and a spinning disk saturated with ~32 MiB of RAM.
    public init(chunkSize: Int = 8 << 20, depth: Int = 4, countsAhead: Bool = true) {
        precondition(chunkSize > 0 && depth >= 2)
        self.chunkSize = chunkSize; self.depth = depth; self.countsAhead = countsAhead
    }

    /// Copies a plan whose steps are all known up front. Runs synchronously; call it from a background task.
    public func run(_ plan: TransferPlan, from source: FileStore, to destination: FileStore, progress: TransferProgress) throws {
        try guarded(destination, progress) {
            progress.begin(totalBytes: plan.totalBytes, totalFiles: plan.fileCount)
            try execute(source, destination, progress) { emit, isCancelled in
                for step in plan.steps {
                    if isCancelled() { throw TransferError.cancelled }
                    try emit(step)
                }
            }
        }
    }

    /// Scans and copies at the same time: the reader thread walks the source and starts reading the first file as
    /// soon as it's found, so data reaches the destination within moments however large the tree is. Totals grow
    /// as the scan goes (`TransferProgress.Snapshot.isScanning`), and a second thread counts the source ahead of
    /// the copy so the total is usually known within minutes. Runs synchronously; call it from a background task.
    public func run(sources: [String], from source: FileStore, into directory: String, on destination: FileStore,
                    policy: ConflictPolicy, progress: TransferProgress) throws {
        let counter = Counter()
        defer { counter.stopAndWait() }
        try guarded(destination, progress) {
            progress.beginScanning()
            try execute(source, destination, progress) { [countsAhead] emit, isCancelled in
                try TransferPlanner.walk(sources: sources, from: source, into: directory, on: destination, policy: policy,
                                         isCancelled: isCancelled,
                                         skip: { !progress.reach($0) },
                                         resolved: { roots in if countsAhead { counter.start(roots, in: source, progress: progress) } }) { step in
                    if !step.isDirectory { progress.discovered(bytes: step.size) }
                    try emit(step)
                }
                progress.finishScanning()
            }
        }
    }

    private func guarded(_ destination: FileStore, _ progress: TransferProgress, _ body: () throws -> Void) throws {
        guard destination.isWritable else { progress.end(.failed(TransferError.destinationReadOnly.localizedDescription)); throw TransferError.destinationReadOnly }
        if progress.isCancelled { progress.end(.cancelled); throw TransferError.cancelled }
        do {
            try body()
            progress.end(.finished)
        } catch {
            progress.end(error as? TransferError == .cancelled ? .cancelled : .failed(error.localizedDescription))
            throw error
        }
    }

    /// Feeds the reader thread its steps: `produce` calls `emit` for each step, in order, folders before contents.
    private typealias Producer = @Sendable (_ emit: (TransferStep) throws -> Void, _ isCancelled: () -> Bool) throws -> Void

    private func execute(_ source: FileStore, _ destination: FileStore, _ progress: TransferProgress, produce: @escaping Producer) throws {
        let ring = BufferRing(count: depth, size: chunkSize)
        let channel = Channel(capacity: depth)

        // Producer: walk the steps; send folders as-is and read every file, in order, into free buffers.
        let producer = Thread { [chunkSize] in
            defer { channel.close() }
            let stopped = { progress.isCancelled || channel.isAborted }
            var file = 0
            do {
                try produce({ step in
                    if stopped() { throw ProducerStopped() }
                    if step.isDirectory {
                        guard channel.send(.folder(step)) else { throw ProducerStopped() }
                        return
                    }
                    file += 1
                    let reader = try source.openForReading(step.sourcePath)
                    defer { reader.close() }
                    var offset: Int64 = 0
                    repeat {
                        guard let buffer = ring.take(), !channel.isAborted else { throw ProducerStopped() }
                        let n: Int
                        do { n = try reader.read(into: buffer, count: chunkSize, at: offset) } catch { ring.give(buffer); throw error }
                        let last = n == 0 || offset + Int64(n) >= reader.size
                        guard channel.send(.chunk(Chunk(file: file, step: step, buffer: buffer, count: n, offset: offset, isLast: last))) else {
                            ring.give(buffer); throw ProducerStopped()
                        }
                        offset += Int64(n)
                        if last { break }
                    } while true
                }, stopped)
            } catch is ProducerStopped {
            } catch let error as TransferError where error == .cancelled && stopped() {
                // The scan noticed the cancellation; the consumer reports it.
            } catch {
                channel.fail(error)
            }
        }
        producer.qualityOfService = .userInitiated
        producer.start()
        defer {
            channel.abort()     // stops the producer if we leave early
            ring.shutdown()
            producer.waitForExit(channel)
        }

        // Consumer (this thread): create folders, write chunks.
        var writer: ByteWriter?
        var writing = 0
        var createdFolders: [String] = []
        do {
            while let item = try channel.receive() {
                let buffer = item.buffer
                defer { if let buffer { ring.give(buffer) } }
                if progress.isCancelled { throw TransferError.cancelled }
                switch item {
                case .folder(let step):
                    let existed = destination.exists(step.destinationPath)
                    try destination.createDirectory(step.destinationPath)
                    if !existed {
                        createdFolders.append(step.destinationPath)
                        progress.added(to: (step.destinationPath as NSString).deletingLastPathComponent)
                    }
                case .chunk(let chunk):
                    if chunk.file != writing {
                        progress.startFile(chunk.step.relativePath.isEmpty ? chunk.step.name : chunk.step.relativePath)
                        writer = try destination.createForWriting(chunk.step.destinationPath, size: chunk.step.size,
                                                                  modified: chunk.step.modified)
                        writing = chunk.file
                        progress.added(to: (chunk.step.destinationPath as NSString).deletingLastPathComponent)
                    }
                    if chunk.count > 0 {
                        try writer!.write(chunk.buffer, count: chunk.count, at: chunk.offset)
                        progress.advance(bytes: Int64(chunk.count))
                    }
                    if chunk.isLast {
                        try writer!.finish(modified: chunk.step.modified)
                        writer = nil
                        progress.finishFile()
                    }
                }
            }
            if progress.isCancelled { throw TransferError.cancelled }
        } catch {
            writer?.abort()
            // Don't leave behind empty folders this copy created (e.g. cancelled while scanning). Folders holding
            // copied files stay, and nothing that existed before the copy is touched.
            for folder in createdFolders.reversed() where (try? destination.list(folder, showHidden: true).isEmpty) == true {
                try? destination.remove(folder)
            }
            throw error
        }
    }
}

private struct ProducerStopped: Error {}

/// The thread counting ahead of a streaming copy. Stopped and waited for when the copy ends, so it never
/// touches the source after the copy returns (the drive may be closed right after).
private final class Counter: @unchecked Sendable {
    private let stopped = Atomic(false)
    private let exited = DispatchSemaphore(value: 0)
    private var thread: Thread?

    func start(_ roots: [FileItem], in source: FileStore, progress: TransferProgress) {
        let thread = Thread { [self] in
            TransferPlanner.count(roots, in: source, progress: progress,
                                  shouldStop: { progress.isCancelled || stopped.load(ordering: .relaxed) })
            exited.signal()
        }
        thread.name = TransferEngine.countingThreadName
        thread.qualityOfService = .utility
        self.thread = thread
        thread.start()
    }

    func stopAndWait() {
        stopped.store(true, ordering: .relaxed)
        if thread != nil { exited.wait() }
    }
}

private extension TransferStep {
    var name: String { (destinationPath as NSString).lastPathComponent }
}

private extension Thread {
    func waitForExit(_ channel: Channel) { channel.waitUntilProducerDone() }
}

// MARK: - Pipeline plumbing

private enum Item: @unchecked Sendable {
    case folder(TransferStep)
    case chunk(Chunk)

    var buffer: UnsafeMutableRawPointer? { if case .chunk(let chunk) = self { chunk.buffer } else { nil } }
}

private struct Chunk: @unchecked Sendable {
    var file: Int               // increments per file, so the writer knows when a new one starts
    var step: TransferStep
    var buffer: UnsafeMutableRawPointer
    var count: Int
    var offset: Int64
    var isLast: Bool
}

/// Fixed pool of page-aligned buffers, allocated once per transfer and freed at the end.
private final class BufferRing: @unchecked Sendable {
    private var free: [UnsafeMutableRawPointer]
    private let all: [UnsafeMutableRawPointer]
    private let condition = NSCondition()
    private var closed = false

    init(count: Int, size: Int) {
        all = (0..<count).map { _ in UnsafeMutableRawPointer.allocate(byteCount: size, alignment: Int(getpagesize())) }
        free = all
    }

    deinit { all.forEach { $0.deallocate() } }

    func take() -> UnsafeMutableRawPointer? {
        condition.lock(); defer { condition.unlock() }
        while free.isEmpty && !closed { condition.wait() }
        return closed ? nil : free.removeLast()
    }

    func give(_ buffer: UnsafeMutableRawPointer) {
        condition.lock(); free.append(buffer); condition.signal(); condition.unlock()
    }

    func shutdown() {
        condition.lock(); closed = true; condition.broadcast(); condition.unlock()
    }
}

/// Bounded single-producer / single-consumer queue that also carries the producer's error.
private final class Channel: @unchecked Sendable {
    private var queue: [Item] = []
    private let capacity: Int
    private let condition = NSCondition()
    private var finished = false
    private var aborted = false
    private var error: Error?
    private var producerDone = false

    init(capacity: Int) { self.capacity = capacity }

    var isAborted: Bool { condition.lock(); defer { condition.unlock() }; return aborted }

    func send(_ chunk: Item) -> Bool {
        condition.lock(); defer { condition.unlock() }
        while queue.count >= capacity && !aborted { condition.wait() }
        guard !aborted else { return false }
        queue.append(chunk)
        condition.broadcast()
        return true
    }

    /// nil when the producer is done.
    func receive() throws -> Item? {
        condition.lock(); defer { condition.unlock() }
        while queue.isEmpty && !finished { condition.wait() }
        if !queue.isEmpty { let chunk = queue.removeFirst(); condition.broadcast(); return chunk }
        if let error { throw error }
        return nil
    }

    func fail(_ error: Error) {
        condition.lock(); self.error = error; condition.unlock()
    }

    func close() {
        condition.lock(); finished = true; producerDone = true; condition.broadcast(); condition.unlock()
    }

    func abort() {
        condition.lock(); aborted = true; condition.broadcast(); condition.unlock()
    }

    func waitUntilProducerDone() {
        condition.lock(); while !producerDone { condition.wait() }; condition.unlock()
    }
}
