import Foundation
import Synchronization

/// Thread-safe progress shared between the copy threads and the UI.
public final class TransferProgress: Sendable {
    public enum State: Equatable, Sendable { case pending, running, finished, cancelled, failed(String) }

    public struct Snapshot: Equatable, Sendable {
        public var state: State = .pending
        public var totalBytes: Int64 = 0
        public var completedBytes: Int64 = 0
        public var totalFiles = 0
        public var completedFiles = 0
        /// The file being copied, as its path within the copy (e.g. "Movies/2015/clip.mkv").
        public var currentName = ""
        public var bytesPerSecond: Double = 0
        public var secondsRemaining: TimeInterval?
        /// True while the source is still being scanned: totals are still growing and there's no time estimate.
        public var isScanning = false
        /// Items the user skipped that the copy then left out.
        public var skippedItems = 0
        /// Time since the copy started, frozen once it ends.
        public var elapsed: TimeInterval = 0

        public var fractionCompleted: Double { totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 0 }
    }

    private struct Inner {
        var snapshot = Snapshot()
        var meter = ThroughputMeter()
        var cancelled = false
        var startedAt: TimeInterval?, scanFinishedAt: TimeInterval?, firstByteAt: TimeInterval?, endedAt: TimeInterval?
        var skipList: Set<String> = []
        /// Size of each skipped file, given when it was skipped (folders' sizes come from the count).
        var skippedFileSizes: [String: Int64] = [:]
        var reached: Set<String> = []
        /// What the copy's own walk has found, and what the count running ahead of it has found.
        var walked = Totals(), counted = Totals()
        var folderTotals: [String: Totals] = [:]
        var walkDone = false, countDone = false
        /// Destination folders the copy has put something new in since the last `takeChangedFolders()`.
        var changedFolders: Set<String> = []
        var onChange: (@Sendable (Snapshot) -> Void)?
    }

    private let inner = Mutex(Inner())
    private let clock: @Sendable () -> TimeInterval

    public init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    /// Called (on the copy thread) after every change.
    public var onChange: (@Sendable (Snapshot) -> Void)? {
        get { inner.withLock { $0.onChange } }
        set { inner.withLock { $0.onChange = newValue } }
    }

    public var snapshot: Snapshot {
        let now = clock()
        return inner.withLock { Self.stamped($0, now) }
    }

    private static func stamped(_ inner: Inner, _ now: TimeInterval) -> Snapshot {
        var s = inner.snapshot
        if let started = inner.startedAt { s.elapsed = (inner.endedAt ?? now) - started }
        return s
    }
    public var isCancelled: Bool { inner.withLock { $0.cancelled } }
    public func cancel() { inner.withLock { $0.cancelled = true } }

    // MARK: Skipping part of a running copy

    /// Leaves `sourcePath` (and everything inside it) out of the copy, unless the copy has already reached it.
    /// `size` is a skipped file's size; a folder's comes from the count. Returns false if it's too late
    /// or it was already skipped.
    @discardableResult
    public func skip(_ sourcePath: String, size: Int64? = nil) -> Bool {
        var accepted = false
        update { s, _, inner in
            guard !inner.reached.contains(sourcePath), !Self.isSkipped(sourcePath, in: inner) else { return }
            inner.skipList.insert(sourcePath)
            if let size { inner.skippedFileSizes[sourcePath] = size }
            s.skippedItems += 1
            accepted = true
        }
        return accepted
    }

    /// True if `sourcePath` or a folder containing it was skipped.
    public func isSkipped(_ sourcePath: String) -> Bool { inner.withLock { Self.isSkipped(sourcePath, in: $0) } }

    private static func isSkipped(_ sourcePath: String, in inner: Inner) -> Bool {
        guard !inner.skipList.isEmpty else { return false }
        var path = Substring(sourcePath)
        while true {
            if inner.skipList.contains(String(path)) { return true }
            guard let slash = path.lastIndex(of: "/"), slash > path.startIndex else { return false }
            path = path[..<slash]
        }
    }

    /// True once the copy has reached `sourcePath` (created the folder or started the file). Only while it runs.
    public func hasStarted(_ sourcePath: String) -> Bool { inner.withLock { $0.reached.contains(sourcePath) } }

    /// The copy is about to take `sourcePath`: returns false if it was skipped, otherwise marks it as reached
    /// so it can no longer be skipped. One step, so a skip can't slip in between.
    func reach(_ sourcePath: String) -> Bool {
        inner.withLock { inner in
            if Self.isSkipped(sourcePath, in: inner) { return false }
            inner.reached.insert(sourcePath)
            return true
        }
    }

    // MARK: Counting ahead of the copy

    /// The count found `files` more files holding `bytes`.
    func counted(files: Int, bytes: Int64) { update { _, _, inner in inner.counted.add(files, bytes) } }

    /// Everything the count found inside `folder`, so skipping it later can take it off the total.
    func countedFolder(_ folder: String, files: Int, bytes: Int64) {
        inner.withLock { $0.folderTotals[folder] = Totals(files: files, bytes: bytes) }
    }

    /// The count is complete: the total is known even though the copy is still walking.
    func finishCounting() {
        let now = clock()
        update { _, _, inner in
            inner.countDone = true
            if inner.scanFinishedAt == nil { inner.scanFinishedAt = now }
        }
    }

    /// Timings and totals for the log.
    public var report: TransferReport {
        let now = clock()
        return inner.withLock { inner in
            let started = inner.startedAt ?? now, ended = inner.endedAt ?? now
            let sending = inner.firstByteAt.map { ended - $0 } ?? 0
            return TransferReport(state: inner.snapshot.state, files: inner.snapshot.completedFiles,
                                  bytes: inner.snapshot.completedBytes, duration: ended - started,
                                  scanDuration: inner.scanFinishedAt.map { $0 - started },
                                  timeToFirstByte: inner.firstByteAt.map { $0 - started },
                                  averageBytesPerSecond: sending > 0 ? Double(inner.snapshot.completedBytes) / sending : 0)
        }
    }

    func begin(totalBytes: Int64, totalFiles: Int) {
        let now = clock()
        update { s, _, inner in
            inner.startedAt = now; inner.scanFinishedAt = now
            inner.walked = Totals(files: totalFiles, bytes: totalBytes); inner.walkDone = true
            s.state = .running
        }
    }

    /// Starts a copy whose totals grow as the source is scanned (`discovered`) until `finishScanning`.
    func beginScanning() {
        let now = clock()
        update { s, _, inner in inner.startedAt = now; s.state = .running }
    }

    func discovered(bytes: Int64) { update { _, _, inner in inner.walked.add(1, bytes) } }

    /// The copy's walk is complete: its own count is exact.
    func finishScanning() {
        let now = clock()
        update { _, _, inner in
            inner.walkDone = true
            if inner.scanFinishedAt == nil { inner.scanFinishedAt = now }
        }
    }

    /// The destination folders that gained an item since the last call (the live refresh re-lists only these).
    public func takeChangedFolders() -> Set<String> {
        inner.withLock { inner in defer { inner.changedFolders = [] }; return inner.changedFolders }
    }

    /// Something new now exists in `folder` at the destination.
    func added(to folder: String) { inner.withLock { _ = $0.changedFolders.insert(folder) } }

    func startFile(_ name: String) { update { s, _, _ in s.currentName = name } }

    func advance(bytes: Int64) {
        let now = clock()
        update { s, meter, inner in
            if inner.firstByteAt == nil { inner.firstByteAt = now }
            s.completedBytes += bytes
            meter.record(totalBytes: s.completedBytes, at: now)
            s.bytesPerSecond = meter.bytesPerSecond
        }
    }

    func finishFile() { update { s, _, _ in s.completedFiles += 1 } }

    /// Ends the copy. Its record of reached paths goes too: it's only needed while the copy runs, and an ended
    /// copy may stay on screen for a while.
    func end(_ state: State) {
        let now = clock()
        update { s, _, inner in inner.endedAt = now; s.state = state; inner.reached = [] }
    }

    /// Applies a change, then works out the totals and time estimate again.
    private func update(_ body: (inout Snapshot, inout ThroughputMeter, inout Inner) -> Void) {
        let now = clock()
        let (snapshot, callback) = inner.withLock { inner -> (Snapshot, (@Sendable (Snapshot) -> Void)?) in
            var s = inner.snapshot, meter = inner.meter
            body(&s, &meter, &inner)
            inner.meter = meter
            Self.settleTotals(&s, inner, now)
            inner.snapshot = s
            return (Self.stamped(inner, now), inner.onChange)
        }
        callback?(snapshot)   // outside the lock so the callback may call cancel()
    }

    /// The walk's own count once it's complete (exact); else the finished count ahead, less what was skipped since;
    /// else whichever has found more so far, still growing.
    private static func settleTotals(_ s: inout Snapshot, _ inner: Inner, _ now: TimeInterval) {
        let totals: Totals
        if inner.walkDone {
            totals = inner.walked
        } else if inner.countDone {
            var t = inner.counted
            for path in inner.skipList where !hasSkippedAncestor(path, inner) {
                if let size = inner.skippedFileSizes[path] { t.add(-1, -size) }
                else if let folder = inner.folderTotals[path] { t.add(-folder.files, -folder.bytes) }
            }
            totals = t
        } else {
            totals = Totals(files: max(inner.walked.files, inner.counted.files), bytes: max(inner.walked.bytes, inner.counted.bytes))
        }
        s.totalFiles = max(totals.files, 0)
        s.totalBytes = max(totals.bytes, 0)
        s.isScanning = s.state == .running && !inner.walkDone && !inner.countDone
        // Time left from the average since the first byte, not the 3-second speed: a run of tiny files can stall
        // the speed at zero for minutes, and big files would swing it the other way.
        let sending = inner.firstByteAt.map { now - $0 } ?? 0
        let average = sending > 0 ? Double(s.completedBytes) / sending : 0
        s.secondsRemaining = s.state == .running && !s.isScanning && average > 0
            ? Double(max(s.totalBytes - s.completedBytes, 0)) / average : nil
    }

    private static func hasSkippedAncestor(_ path: String, _ inner: Inner) -> Bool {
        guard let slash = path.lastIndex(of: "/"), slash > path.startIndex else { return false }
        return isSkipped(String(path[..<slash]), in: inner)
    }
}

/// Files and bytes found by a scan.
struct Totals: Equatable, Sendable {
    var files = 0
    var bytes: Int64 = 0
    mutating func add(_ files: Int, _ bytes: Int64) { self.files += files; self.bytes += bytes }
}
