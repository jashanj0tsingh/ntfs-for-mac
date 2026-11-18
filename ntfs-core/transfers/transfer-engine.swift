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

    /// 8 MiB × 4 keeps both a USB 3 SSD and a spinning disk saturated with ~32 MiB of RAM.
    public init(chunkSize: Int = 8 << 20, depth: Int = 4) {
        precondition(chunkSize > 0 && depth >= 2)
        self.chunkSize = chunkSize; self.depth = depth
    }

    /// Runs synchronously on the calling thread (call it from a background task).
    public func run(_ plan: TransferPlan, from source: FileStore, to destination: FileStore, progress: TransferProgress) throws {
        guard destination.isWritable else { progress.end(.failed(TransferError.destinationReadOnly.localizedDescription)); throw TransferError.destinationReadOnly }
        if progress.isCancelled { progress.end(.cancelled); throw TransferError.cancelled }
        progress.begin(totalBytes: plan.totalBytes, totalFiles: plan.fileCount)
        do {
            try execute(plan, source, destination, progress)
            progress.end(.finished)
        } catch {
            progress.end(error as? TransferError == .cancelled ? .cancelled : .failed(error.localizedDescription))
            throw error
        }
    }

    private func execute(_ plan: TransferPlan, _ source: FileStore, _ destination: FileStore, _ progress: TransferProgress) throws {
        let ring = BufferRing(count: depth, size: chunkSize)
        let channel = Channel(capacity: depth)
        let steps = plan.steps

        // Producer: read every file, in order, into free buffers.
        let producer = Thread { [chunkSize] in
            defer { channel.close() }
            for (index, step) in steps.enumerated() where !step.isDirectory {
                if progress.isCancelled || channel.isAborted { return }
                do {
                    let reader = try source.openForReading(step.sourcePath)
                    defer { reader.close() }
                    var offset: Int64 = 0
                    repeat {
                        guard let buffer = ring.take(), !channel.isAborted else { return }
                        let n = try reader.read(into: buffer, count: chunkSize, at: offset)
                        let last = n == 0 || offset + Int64(n) >= reader.size
                        guard channel.send(Chunk(step: index, buffer: buffer, count: n, offset: offset, isLast: last)) else { ring.give(buffer); return }
                        offset += Int64(n)
                        if last { break }
                    } while true
                } catch {
                    channel.fail(error)
                    return
                }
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
        var writing = -1
        var next = 0   // next step to materialise
        func createFolders(upTo index: Int) throws {
            while next < index {
                if steps[next].isDirectory { try destination.createDirectory(steps[next].destinationPath) }
                next += 1
            }
        }
        do {
            while let chunk = try channel.receive() {
                defer { ring.give(chunk.buffer) }
                if progress.isCancelled { throw TransferError.cancelled }
                let step = steps[chunk.step]
                if chunk.step != writing {
                    try createFolders(upTo: chunk.step)
                    next = chunk.step + 1
                    progress.startFile(step.name)
                    writer = try destination.createForWriting(step.destinationPath, size: step.size)
                    writing = chunk.step
                }
                if chunk.count > 0 {
                    try writer!.write(chunk.buffer, count: chunk.count, at: chunk.offset)
                    progress.advance(bytes: Int64(chunk.count))
                }
                if chunk.isLast {
                    try writer!.finish(modified: step.modified)
                    writer = nil
                    progress.finishFile()
                }
            }
            if progress.isCancelled { throw TransferError.cancelled }
            try createFolders(upTo: steps.count)   // trailing (or only) empty folders
        } catch {
            writer?.abort()
            throw error
        }
    }
}

private extension TransferStep {
    var name: String { (destinationPath as NSString).lastPathComponent }
}

private extension Thread {
    func waitForExit(_ channel: Channel) { channel.waitUntilProducerDone() }
}

// MARK: - Pipeline plumbing

private struct Chunk: @unchecked Sendable {
    var step: Int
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
    private var queue: [Chunk] = []
    private let capacity: Int
    private let condition = NSCondition()
    private var finished = false
    private var aborted = false
    private var error: Error?
    private var producerDone = false

    init(capacity: Int) { self.capacity = capacity }

    var isAborted: Bool { condition.lock(); defer { condition.unlock() }; return aborted }

    func send(_ chunk: Chunk) -> Bool {
        condition.lock(); defer { condition.unlock() }
        while queue.count >= capacity && !aborted { condition.wait() }
        guard !aborted else { return false }
        queue.append(chunk)
        condition.broadcast()
        return true
    }

    /// nil when the producer is done.
    func receive() throws -> Chunk? {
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
