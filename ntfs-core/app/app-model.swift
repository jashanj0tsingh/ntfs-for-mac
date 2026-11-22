import Foundation
import Synchronization

/// A copy on screen: running, or ended. A finished or cancelled copy goes away after a while; a failed one stays
/// until the user dismisses it.
@MainActor
@Observable
public final class TransferJob: Identifiable {
    public let id = UUID()
    public let title: String
    public let progress: TransferProgress
    /// Every drive this copy reads from or writes to.
    let driveIDs: Set<String>
    /// What's being copied: the source store's id and the items picked (for "Skip in Current Copy").
    let sourceStoreID: String
    let sourcePaths: [String]
    /// Where it writes: the destination store's id and the folder it copies into (for blocking Rename).
    let destinationStoreID: String
    let destinationDirectory: String
    /// Copy, compress or delete: how the panel words it, and whether Skip in Current Copy applies.
    public let kind: TransferKind
    public internal(set) var isActive = true
    @ObservationIgnored var task: Task<Void, Never>?

    init(title: String, driveIDs: Set<String>, sourceStoreID: String = "", sourcePaths: [String] = [],
         destinationStoreID: String = "", destinationDirectory: String = "", kind: TransferKind = .copy,
         progress: TransferProgress = TransferProgress()) {
        self.title = title; self.driveIDs = driveIDs; self.sourceStoreID = sourceStoreID; self.sourcePaths = sourcePaths
        self.destinationStoreID = destinationStoreID; self.destinationDirectory = destinationDirectory; self.kind = kind
        self.progress = progress
    }

    public func cancel() { progress.cancel() }
    public func finished() async { await task?.value }
    func markRunningForTesting() { isActive = true }
}

/// What's happening to a drive between states, so the UI can say so instead of showing "Not mounted".
public enum DriveActivity: Equatable, Sendable {
    case idle
    /// Unmounted from macOS; waiting for the password prompt and the in-process mount.
    case openingForWriting
    /// Session closed; waiting for macOS to check and mount the drive again.
    case handingBack
    /// Waiting for macOS to mount the drive (Mount, or after the password prompt was cancelled).
    case remounting
}

/// A drive's size and free space.
public struct DriveUsage: Equatable, Sendable {
    public var total: Int64
    public var free: Int64
    public var used: Int64 { max(0, total - free) }
    public var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

/// App-wide state: drives, write sessions, clipboard and transfers.
@MainActor
@Observable
public final class AppModel {
    public private(set) var drives: [Drive] = []
    public var selectedDriveID: String?
    public private(set) var isRefreshing = false
    public var errorMessage: String?
    private var activities: [String: DriveActivity] = [:]
    @ObservationIgnored private var lastUsage: [String: DriveUsage] = [:]
    /// Free space re-read while a copy uses the drive, so its header follows the copy.
    private var freshUsage: [String: DriveUsage] = [:]
    public private(set) var transfers: [TransferJob] = []
    private var writingDriveIDs: Set<String> = []

    @ObservationIgnored private let driveListing: DriveListing
    @ObservationIgnored private let sessions: WriteSessionManager
    @ObservationIgnored private let pasteboard: PasteboardClient
    @ObservationIgnored public let previews: PreviewStager
    @ObservationIgnored private let log: TransferLogging
    @ObservationIgnored private let logInterval: TimeInterval
    @ObservationIgnored private let liveRefreshInterval: Duration
    @ObservationIgnored private let volumes: VolumeProbing
    @ObservationIgnored private let endedCopyLingers: Duration
    @ObservationIgnored private var browsers: [String: BrowserModel] = [:]
    @ObservationIgnored private var clipboard: (store: FileStore, paths: [String], changeCount: Int)?

    /// `logInterval`: seconds between heartbeat lines while a copy runs. `liveRefreshInterval`: how often a folder
    /// being copied into is re-listed (and the free space of the drives it uses re-read), so the window follows the
    /// copy. `volumes` reads free space of drives macOS has mounted. `endedCopyLingers`: how long a finished or
    /// cancelled copy stays on screen.
    public init(drives: DriveListing = DriveService(), sessions: WriteSessionManager = WriteSessionManager(),
                pasteboard: PasteboardClient = SystemPasteboard(), previews: PreviewStager = PreviewStager(),
                log: TransferLogging = SystemTransferLog(), logInterval: TimeInterval = 5,
                liveRefreshInterval: Duration = .seconds(2), volumes: VolumeProbing = StatfsVolumeProbe(),
                endedCopyLingers: Duration = AppModel.endedJobStays) {
        self.driveListing = drives; self.sessions = sessions; self.pasteboard = pasteboard; self.previews = previews
        self.log = log; self.logInterval = logInterval; self.liveRefreshInterval = liveRefreshInterval
        self.volumes = volumes; self.endedCopyLingers = endedCopyLingers
    }

    /// How long a finished or cancelled job stays in the panel before it goes by itself (a failed one stays until
    /// dismissed).
    public static let endedJobStays: Duration = .seconds(30)

    public var selectedDrive: Drive? { drives.first { $0.id == selectedDriveID } }

    // MARK: Drives

    public func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        var externals: [Drive]
        do {
            externals = try await driveListing.externalDrives()
        } catch {
            errorMessage = error.localizedDescription
            externals = Array(drives.dropFirst())         // keep what we knew; never act on a failed listing
        }

        // A writing drive missing from the listing is only gone if its device node is gone too
        // (`diskutil info` can fail for one drive). Dropping a live session would let a second
        // writer open the same device.
        for drive in drives where writingDriveIDs.contains(drive.id) && !externals.contains(where: { $0.id == drive.id }) {
            if driveListing.isAttached(drive) {
                externals.append(drive)
            } else {
                for job in transfers where job.isActive && job.driveIDs.contains(drive.id) { job.cancel() }
                sessions.discard(drive.id)    // unplugged mid-session
                writingDriveIDs.remove(drive.id)
            }
        }
        drives = [driveListing.macDrive()] + externals
        // The new listing's figures are current again, except for drives a running copy is still filling.
        freshUsage = freshUsage.filter { id, _ in transfers.contains { $0.isActive && $0.driveIDs.contains(id) } }
        let live = Set(drives.compactMap(browserKey))
        browsers = browsers.filter { live.contains($0.key) }     // drop browsers bound to closed volumes or old mounts
        if selectedDrive == nil {
            selectedDriveID = externals.first(where: { $0.fileSystem == .ntfs })?.id ?? drives.first?.id
        }
    }

    public func isWriting(_ drive: Drive) -> Bool { writingDriveIDs.contains(drive.id) }

    public func volumeInfo(for drive: Drive) -> NTFSVolumeInfo? { sessions.volume(for: drive.id)?.latestInfo() }

    public func activity(for drive: Drive) -> DriveActivity { activities[drive.id] ?? .idle }

    /// Live figures from the write session or macOS's mount; otherwise the last ones seen, so the header keeps its
    /// capacity bar while the drive is briefly unmounted. Nil if never seen mounted.
    public func usage(for drive: Drive) -> DriveUsage? {
        let fresh = freshUsage[drive.id]          // read first: a copy updating it redraws whoever shows this
        if let info = volumeInfo(for: drive), info.totalBytes > 0 {
            lastUsage[drive.id] = DriveUsage(total: info.totalBytes, free: info.freeBytes)
        } else if let fresh {
            lastUsage[drive.id] = fresh
        } else if drive.isMounted, drive.totalBytes > 0 {
            lastUsage[drive.id] = DriveUsage(total: drive.totalBytes, free: drive.freeBytes)
        }
        return lastUsage[drive.id]
    }

    /// Re-reads the free space of drives a copy is using: from the write session if open, else from macOS's mount.
    private func refreshUsage(of driveIDs: Set<String>) async {
        let volumes = volumes
        for drive in drives where driveIDs.contains(drive.id) {
            let usage: DriveUsage?
            if let info = volumeInfo(for: drive), info.totalBytes > 0 {
                usage = DriveUsage(total: info.totalBytes, free: info.freeBytes)
            } else if let mount = drive.mountPoint {
                usage = await Task.detached { volumes.stats(at: mount) }.value
                    .flatMap { $0.totalBytes > 0 ? DriveUsage(total: $0.totalBytes, free: $0.freeBytes) : nil }
            } else {
                usage = nil
            }
            if let usage, freshUsage[drive.id] != usage { freshUsage[drive.id] = usage }
        }
    }

    /// The browser for a drive: the in-process volume during a write session, otherwise macOS's own mount.
    public func browser(for drive: Drive) -> BrowserModel? {
        guard let key = browserKey(drive) else { return nil }
        if let cached = browsers[key] { return cached }
        let browser: BrowserModel
        if let volume = sessions.volume(for: drive.id) {
            browser = BrowserModel(store: NTFSFileStore(volume: volume, id: drive.id), rootPath: "/", rootName: drive.name)
        } else if let mount = drive.mountPoint {
            browser = BrowserModel(store: LocalFileStore(isWritable: drive.isWritable), rootPath: mount.path, rootName: drive.name)
        } else {
            return nil
        }
        let storeID = browser.store.id
        browser.renameBlocker = { [weak self] path in self?.renameBlockReason(path, storeID: storeID) }
        browsers[key] = browser
        return browser
    }

    /// Identifies what a browser is bound to — this session's volume, or the current mount point — so a
    /// new session or a remount never reuses a browser holding a closed volume or a stale path.
    private func browserKey(_ drive: Drive) -> String? {
        if let volume = sessions.volume(for: drive.id) { return "\(drive.id)#volume-\(ObjectIdentifier(volume).hashValue)" }
        return drive.mountPoint.map { "\(drive.id)#mount-\($0.path)" }
    }

    public func enableWriting(_ drive: Drive) async {
        guard activity(for: drive) == .idle, !isBusy(drive) else { return }   // unmounting would pull the drive out from under a copy
        activities[drive.id] = .openingForWriting
        defer { activities[drive.id] = nil }
        do {
            _ = try await sessions.enableWriting(drive) { [weak self] in self?.activities[drive.id] = .remounting }
            writingDriveIDs.insert(drive.id)
        } catch let error as NTFSError where error.code == EACCES && error.operation == "authorize" {
            await refresh()                                   // the user cancelled the password prompt: not an error
        } catch WriteSessionError.remountFailed(let why) {
            errorMessage = "macOS couldn’t mount “\(drive.name)” again (\(why)). Click Mount, or unplug and reconnect it."
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
            await refresh()
        }
    }

    public func finishWriting(_ drive: Drive) async {
        guard activity(for: drive) == .idle, !isBusy(drive) else { return }
        activities[drive.id] = .handingBack
        defer { activities[drive.id] = nil }
        do {
            try await sessions.finishWriting(drive.id, deviceNode: drive.deviceNode)
            writingDriveIDs.remove(drive.id)
            previews.purge()
        } catch where !sessions.isWriting(drive.id) {
            writingDriveIDs.remove(drive.id)             // saved and closed; only macOS's mount failed
            previews.purge()
            errorMessage = "Your changes to “\(drive.name)” are saved, but macOS couldn’t mount it again "
                + "(\(error.localizedDescription)). Click Mount, or unplug and reconnect it."
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    /// Asks macOS to mount a drive it left unmounted (read-only for NTFS).
    public func mount(_ drive: Drive) async {
        guard activity(for: drive) == .idle else { return }    // already mounting: don't race diskutil
        activities[drive.id] = .remounting
        defer { activities[drive.id] = nil }
        do {
            try await sessions.mount(drive)
        } catch {
            errorMessage = "macOS couldn’t mount “\(drive.name)”: \(error.localizedDescription)"
        }
        await refresh()
    }

    public func eject(_ drive: Drive) async {
        guard activity(for: drive) == .idle, !isBusy(drive) else { return }
        do {
            try await sessions.eject(drive)
            writingDriveIDs.remove(drive.id)
            previews.purge()
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    public func cancelAllTransfers() { for job in transfers where job.isActive { job.cancel() } }

    /// True once every copy has ended and released its files. Thread-safe state only — safe to poll
    /// from a run-loop timer while AppKit waits to terminate (the main queue may be blocked then).
    public var transfersHaveStopped: Bool {
        transfers.allSatisfy { job in
            switch job.progress.snapshot.state {
            case .finished, .cancelled, .failed: true
            case .pending, .running: false
            }
        }
    }

    /// The quit path. Cancels every copy; once they have all let go of their files, flushes and closes every
    /// volume and hands the drives back to macOS. Returns true when the app may exit.
    /// Synchronous and repeatable: the app delegate polls it from a run-loop timer while AppKit waits to
    /// terminate, when the main queue may not drain.
    public func readyToTerminate() -> Bool {
        cancelAllTransfers()
        guard transfersHaveStopped else { return false }
        shutdown()
        return true
    }

    /// Releases every drive synchronously.
    public func shutdown() {
        sessions.closeAll()
        writingDriveIDs.removeAll()
        previews.purge()
    }

    private func isBusy(_ drive: Drive) -> Bool {
        let busy = transfers.contains { $0.isActive && $0.driveIDs.contains(drive.id) }
        if busy { errorMessage = "“\(drive.name)” is busy copying. Wait for it to finish or cancel the copy." }
        return busy
    }

    // MARK: Clipboard

    public func copy(_ items: [FileItem], from browser: BrowserModel) {
        guard !items.isEmpty else { return }
        if browser.store is LocalFileStore {
            pasteboard.writeFileURLs(items.map(\.url))     // Finder can paste these too
        } else {
            pasteboard.clear()                              // in-process NTFS paths mean nothing to other apps
        }
        clipboard = (browser.store, items.map(\.path), pasteboard.changeCount)
    }

    private var pasteSource: (store: FileStore, paths: [String])? {
        if let clipboard, clipboard.changeCount == pasteboard.changeCount { return (clipboard.store, clipboard.paths) }
        let urls = pasteboard.readFileURLs()
        return urls.isEmpty ? nil : (LocalFileStore(), urls.map(\.path))
    }

    public func canPaste(into browser: BrowserModel) -> Bool { browser.isWritable && pasteSource != nil }

    @discardableResult
    public func paste(into browser: BrowserModel) async -> TransferJob? {
        guard browser.isWritable else { errorMessage = TransferError.destinationReadOnly.localizedDescription; return nil }
        guard let source = pasteSource else { return nil }
        return startTransfer(sources: source.paths, from: source.store, into: browser.currentPath, on: browser.store,
                             title: title(count: source.paths.count, into: browser))
    }

    /// Files dropped from Finder.
    @discardableResult
    public func importURLs(_ urls: [URL], into browser: BrowserModel) async -> TransferJob? {
        guard browser.isWritable else { errorMessage = TransferError.destinationReadOnly.localizedDescription; return nil }
        return startTransfer(sources: urls.map(\.path), from: LocalFileStore(), into: browser.currentPath, on: browser.store,
                             title: title(count: urls.count, into: browser))
    }

    /// Compress: zips `items` (all in one folder of `browser`) into "Name.zip", or "Archive.zip" for several,
    /// beside them, as Finder does. Runs in the transfer panel like a copy.
    @discardableResult
    public func compress(_ items: [FileItem], in browser: BrowserModel) -> TransferJob? {
        guard !items.isEmpty else { return nil }
        guard browser.isWritable else { errorMessage = TransferError.destinationReadOnly.localizedDescription; return nil }
        let store = browser.store
        let sources = items.map(\.path)
        let zip = ZipArchiver.archivePath(for: sources, on: store)
        let what = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
        return startJob(sources: sources, from: store, into: (zip as NSString).deletingLastPathComponent, on: store,
                        title: "Compressing \(what)", kind: .compress) { progress in
            try ZipArchiver.run(sources: sources, from: store, to: zip, on: store, progress: progress)
        }
    }

    /// Deletes `items` (all in one folder of `browser`) as a job in the transfer panel, so a big delete shows its
    /// progress and can be stopped. The folder re-lists as items go.
    @discardableResult
    public func delete(_ items: [FileItem], in browser: BrowserModel) -> TransferJob? {
        guard !items.isEmpty else { return nil }
        guard browser.isWritable else { errorMessage = TransferError.destinationReadOnly.localizedDescription; return nil }
        let store = browser.store
        let paths = items.map(\.path)
        let what = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
        browser.selection = []
        return startJob(sources: paths, from: store, into: (paths[0] as NSString).deletingLastPathComponent, on: store,
                        title: "Deleting \(what)", kind: .delete) { progress in
            try Deleter.run(paths: paths, in: store, progress: progress)
        }
    }

    private func title(count: Int, into browser: BrowserModel) -> String {
        "Copying \(count) item\(count == 1 ? "" : "s") to “\(browser.breadcrumbs.last?.name ?? browser.rootName)”"
    }

    // MARK: Transfers

    @discardableResult
    public func startTransfer(sources: [String], from source: FileStore, into directory: String, on destination: FileStore, title: String) -> TransferJob {
        startJob(sources: sources, from: source, into: directory, on: destination, title: title) { progress in
            try TransferEngine().run(sources: sources, from: source, into: directory, on: destination,
                                     policy: .keepBoth, progress: progress)
        }
    }

    /// Runs `run` (a copy, or a compress) as a job in the transfer panel: off the main actor, with the folder it
    /// writes into re-listed as it goes and the drives' free space kept current.
    private func startJob(sources: [String], from source: FileStore, into directory: String, on destination: FileStore,
                          title: String, kind: TransferKind = .copy,
                          run: @escaping @Sendable (TransferProgress) throws -> Void) -> TransferJob {
        let job = TransferJob(title: title,
                              driveIDs: driveIDs(of: source, paths: sources).union(driveIDs(of: destination, paths: [directory])),
                              sourceStoreID: source.id, sourcePaths: sources,
                              destinationStoreID: destination.id, destinationDirectory: directory, kind: kind)
        transfers.insert(job, at: 0)        // a stack: the newest on top
        let progress = job.progress
        let metrics = TransferMetricsLog(log: log, interval: logInterval, source: source, destination: destination)
        metrics.start(items: sources.count, progress: progress)
        // The copy starts right away on its own thread — it must never wait for the main actor
        // (which may be busy, or blocked while AppKit waits to terminate).
        let work = Task.detached(priority: .userInitiated) {
            defer { metrics.finish(progress) }
            do {
                try run(progress)
            } catch {
                if progress.snapshot.state == .pending {
                    progress.end(error as? TransferError == .cancelled ? .cancelled : .failed(error.localizedDescription))
                }
            }
        }
        let interval = liveRefreshInterval
        job.task = Task { [weak self] in
            // Re-list the destination while the copy runs, so new items show up as they land. Only folders the
            // copy has added something to: re-listing a big folder holds the drive lock the copy writes under.
            let liveRefresh = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled, let self else { return }
                    await self.reloadBrowsers(on: destination, showing: progress.takeChangedFolders())
                    await self.refreshUsage(of: job.driveIDs)
                }
            }
            await work.value
            liveRefresh.cancel()
            job.isActive = false
            guard let self else { return }
            self.dismissLater(job)
            await self.reloadBrowsers(on: destination, under: directory)
            await self.refreshUsage(of: job.driveIDs)
        }
        return job
    }

    /// An in-process NTFS store belongs to one drive. Local paths may live on any macOS-mounted drive, so
    /// match them against mount points (every local store shares the id "local").
    private func driveIDs(of store: FileStore, paths: [String]) -> Set<String> {
        guard store is LocalFileStore else { return [store.id] }
        let urls = paths.map { URL(fileURLWithPath: $0) }
        return Set(drives.filter { drive in
            guard let mount = drive.mountPoint else { return false }
            return urls.contains { Breadcrumbs.isInside($0, root: mount) }
        }.map(\.id))
    }

    /// Browsers showing the copy's destination folder or anything inside it.
    private func reloadBrowsers(on store: FileStore, under directory: String) async {
        let root = URL(fileURLWithPath: directory)
        for browser in browsers.values where browser.store === store
            && Breadcrumbs.isInside(URL(fileURLWithPath: browser.currentPath), root: root) {
            await browser.reload()
        }
    }

    /// Lets every browser on `store` re-list whichever of `folders` it has on screen.
    private func reloadBrowsers(on store: FileStore, showing folders: Set<String>) async {
        guard !folders.isEmpty else { return }
        for browser in browsers.values where browser.store === store { await browser.refresh(changed: folders) }
    }

    // MARK: Skipping part of a running copy

    /// The running copy that includes `item` (seen in `browser`) and hasn't reached it yet.
    private func copyAhead(of item: FileItem, in browser: BrowserModel) -> TransferJob? {
        let url = URL(fileURLWithPath: item.path)
        return transfers.first { job in
            job.isActive && job.kind == .copy && job.sourceStoreID == browser.store.id && !job.progress.isCancelled
                && job.sourcePaths.contains { Breadcrumbs.isInside(url, root: URL(fileURLWithPath: $0)) }
                && !job.progress.hasStarted(item.path) && !job.progress.isSkipped(item.path)
        }
    }

    /// Why `path` can't be renamed right now: a running copy still reads from it, writes into it, or is making it.
    func renameBlockReason(_ path: String, storeID: String) -> String? {
        let url = URL(fileURLWithPath: path)
        let busy = transfers.contains { job in
            guard job.isActive else { return false }
            let related = { (other: String) -> Bool in
                let other = URL(fileURLWithPath: other)
                return Breadcrumbs.isInside(url, root: other) || Breadcrumbs.isInside(other, root: url)
            }
            if job.sourceStoreID == storeID && job.sourcePaths.contains(where: related) { return true }
            guard job.destinationStoreID == storeID else { return false }
            let directory = URL(fileURLWithPath: job.destinationDirectory)
            if Breadcrumbs.isInside(directory, root: url) { return true }           // the folder it copies into, or one above
            // What it's making there: "Src", or "Src 2" when a "Src" was already there.
            let below = url.standardizedFileURL.pathComponents.dropFirst(directory.standardizedFileURL.pathComponents.count)
            guard Breadcrumbs.isInside(url, root: directory), let top = below.first else { return false }
            return job.sourcePaths.contains { source in
                let name = (source as NSString).lastPathComponent
                return top == name || top.hasPrefix((name as NSString).deletingPathExtension + " ")
            }
        }
        guard busy else { return nil }
        return "“\(url.lastPathComponent)” is part of a copy that’s still running. Rename it when the copy finishes."
    }

    /// True if a running copy will get to `item` later, so it can still be left out.
    public func canSkip(_ item: FileItem, in browser: BrowserModel) -> Bool { copyAhead(of: item, in: browser) != nil }

    /// Leaves `item` (and everything inside it) out of the running copy.
    public func skip(_ item: FileItem, in browser: BrowserModel) {
        copyAhead(of: item, in: browser)?.progress.skip(item.path, size: item.isDirectory ? nil : item.size ?? 0)
    }

    public func dismiss(_ job: TransferJob) {
        transfers.removeAll { $0 === job }
    }

    /// Copies that have ended and are still on screen.
    public var endedTransferCount: Int { transfers.count { !$0.isActive } }

    /// Clears every ended copy off the screen; running ones stay.
    public func dismissEnded() {
        transfers.removeAll { !$0.isActive }
    }

    /// A finished or cancelled copy shows its result for a while, then goes; a failed one waits for the user.
    private func dismissLater(_ job: TransferJob) {
        if case .failed = job.progress.snapshot.state { return }
        Task { [weak self, endedCopyLingers] in
            try? await Task.sleep(for: endedCopyLingers)
            self?.dismiss(job)
        }
    }

    // MARK: Inspector & preview

    /// Totals a folder off the main actor. Cancelling the caller (the inspector moving on) stops the walk.
    public func summary(of item: FileItem, in browser: BrowserModel) async -> FolderSummary? {
        let store = browser.store
        let walk = Task.detached(priority: .utility) {
            try FolderSizer.measure(item.path, in: store, isCancelled: { Task.isCancelled })
        }
        return try? await withTaskCancellationHandler { try await walk.value } onCancel: { walk.cancel() }
    }

    public func previewURL(for item: FileItem, in browser: BrowserModel) async -> URL? {
        let (store, previews) = (browser.store, previews)
        do {
            return try await Task.detached(priority: .userInitiated) { try previews.previewURL(for: item, in: store) }.value
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    #if DEBUG
    /// Debug builds only: puts a made-up copy in the panel (`scanning`, `copying`, `done`, `failed`), for snapshots.
    public func showDemoTransfer(_ phase: String) {
        let now = Mutex<TimeInterval>(0)
        let progress = TransferProgress(clock: { now.withLock { $0 } })
        let job = TransferJob(title: "Copying “Archive” to “Backup”", driveIDs: [], progress: progress)
        progress.beginScanning()
        progress.counted(files: 53_663, bytes: 377_500_000_000)
        if phase != "scanning" { progress.finishCounting() }
        now.withLock { $0 = 2_460 }
        progress.startFile("Movies/2015/Summer trip/clip-0042.mkv")
        progress.advance(bytes: 41_200_000_000)
        for _ in 0..<12_845 { progress.finishFile() }
        now.withLock { $0 = 2_463 }
        progress.advance(bytes: 82_000_000)
        switch phase {
        case "done": progress.end(.finished); job.isActive = false
        case "failed": progress.end(.failed("The destination drive is full.")); job.isActive = false
        default: break
        }
        transfers.insert(job, at: 0)        // a stack: the newest on top
    }
    #endif
}
