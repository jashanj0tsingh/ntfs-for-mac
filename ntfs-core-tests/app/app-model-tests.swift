import XCTest
import AppKit
@testable import NTFSCore

@MainActor
final class AppModelTests: XCTestCase {
    private var home: URL!
    private var board: NSPasteboard!

    override func setUp() async throws {
        home = try makeTemporaryDirectory()
        board = NSPasteboard(name: .init("app-model-\(UUID())"))
    }

    override func tearDown() async throws {
        board.releaseGlobally()
    }

    func test_refreshListsTheMacAndExternalDrivesAndSelectsTheFirstNTFS() async {
        let sut = makeSUT(externals: [.stub(id: "disk4s1", fileSystem: .fat), .stub(id: "disk5s1")])
        await sut.refresh()
        XCTAssertEqual(sut.drives.map(\.id), [Drive.macID, "disk4s1", "disk5s1"])
        XCTAssertEqual(sut.selectedDriveID, "disk5s1")
        XCTAssertFalse(sut.isRefreshing)
    }

    func test_refreshFailureStillShowsTheMac() async {
        let sut = makeSUT(externals: nil)
        await sut.refresh()
        XCTAssertEqual(sut.drives.map(\.id), [Drive.macID])
        XCTAssertNotNil(sut.errorMessage)
    }

    func test_readOnlyNTFSBrowsesThroughMacOSMount() async throws {
        let mount = try makeTemporaryDirectory()
        let sut = makeSUT(externals: [.stub(id: "disk5s1", mountPoint: mount)])
        await sut.refresh()
        let browser = try XCTUnwrap(sut.browser(for: sut.selectedDrive!))
        XCTAssertEqual(browser.currentPath, mount.path)
        XCTAssertFalse(browser.isWritable)
        XCTAssertFalse(sut.isWriting(sut.selectedDrive!))
    }

    func test_unmountedDriveWithoutSessionHasNoBrowser() async {
        let sut = makeSUT(externals: [.stub(id: "disk5s1", mountPoint: nil)])
        await sut.refresh()
        XCTAssertNil(sut.browser(for: sut.selectedDrive!))
    }

    func test_enableWritingSwitchesToTheInProcessVolume() async throws {
        let sut = makeSUT(externals: [.stub(id: "disk5s1")], image: try NTFSImage.make(in: self))
        await sut.refresh()
        let drive = try XCTUnwrap(sut.selectedDrive)

        await sut.enableWriting(drive)

        XCTAssertNil(sut.errorMessage)
        XCTAssertEqual(sut.activity(for: drive), .idle)
        XCTAssertTrue(sut.isWriting(drive))
        let browser = try XCTUnwrap(sut.browser(for: drive))
        XCTAssertEqual(browser.currentPath, "/")
        XCTAssertTrue(browser.isWritable)
        XCTAssertEqual(sut.volumeInfo(for: drive)?.label, "TESTNTFS")
    }

    func test_enableWritingFailureIsReported() async throws {
        let failure = NTFSError(code: EIO, operation: "mount")
        let sut = makeSUT(listing: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")]), runner: makeRunner(),
                          opener: FakeOpener(image: nil, failure: failure))
        await sut.refresh()
        await sut.enableWriting(sut.selectedDrive!)
        XCTAssertEqual(sut.errorMessage, failure.localizedDescription)
        XCTAssertFalse(sut.isWriting(sut.selectedDrive!))
    }

    func test_cancellingThePasswordPromptQuietlyGivesTheDriveBack() async throws {
        let runner = GatedRunner(gating: ["mount", "/dev/disk5s1"])
        runner.inner.respond(["unmount", "/dev/disk5s1"], with: Data())
        runner.inner.respond(["mount", "/dev/disk5s1"], with: Data())
        let sut = makeSUT(listing: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")]), runner: runner,
                          opener: FakeOpener(image: nil))                      // the user presses Cancel
        await sut.refresh()
        let drive = sut.selectedDrive!
        let enabling = Task { await sut.enableWriting(drive) }
        await runner.gate.waitUntilHit()
        XCTAssertEqual(sut.activity(for: drive), .remounting, "says the drive is being mounted again, not 'opening'")
        runner.gate.open()
        await enabling.value
        XCTAssertEqual(sut.activity(for: drive), .idle)
        XCTAssertNil(sut.errorMessage, "cancelling is not an error")
        XCTAssertFalse(sut.isWriting(drive))
        XCTAssertEqual(runner.inner.calls.map(\.1), [["unmount", "/dev/disk5s1"], ["mount", "/dev/disk5s1"]])
    }

    func test_cancelledPromptButFailedRemountIsReported() async throws {
        let runner = makeRunner()
        runner.respond(["mount", "/dev/disk5s1"], with: Data(), status: 1)
        let sut = makeSUT(listing: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")]), runner: runner,
                          opener: FakeOpener(image: nil))
        await sut.refresh()
        await sut.enableWriting(sut.selectedDrive!)
        XCTAssertEqual(sut.errorMessage, "macOS couldn’t mount “Stub” again (Command failed (1).). Click Mount, or unplug and reconnect it.")
        XCTAssertEqual(sut.activity(for: sut.selectedDrive!), .idle)
    }

    func test_mountCannotRunTwiceAtOnce() async throws {
        let runner = GatedRunner(gating: ["mount", "/dev/disk5s1"])
        runner.inner.respond(["mount", "/dev/disk5s1"], with: Data())
        let sut = makeSUT(listing: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1", mountPoint: nil)]), runner: runner,
                          opener: FakeOpener(image: nil))
        await sut.refresh()
        let drive = sut.selectedDrive!
        let first = Task { await sut.mount(drive) }
        await runner.gate.waitUntilHit()
        XCTAssertEqual(sut.activity(for: drive), .remounting)
        await sut.mount(drive)                                  // a second click while macOS is still mounting
        await sut.enableWriting(drive)                          // …or Enable Writing
        runner.gate.open()
        await first.value
        XCTAssertEqual(runner.inner.calls.map(\.1), [["mount", "/dev/disk5s1"]], "nothing else ran meanwhile")
        XCTAssertEqual(sut.activity(for: drive), .idle)
    }

    func test_copyFromNTFSPasteOntoTheMac() async throws {
        let image = try NTFSImage.make(in: self)
        let sut = makeSUT(externals: [.stub(id: "disk5s1")], image: image)
        await sut.refresh()
        let ntfs = try XCTUnwrap(sut.selectedDrive)
        await sut.enableWriting(ntfs)
        let ntfsBrowser = try XCTUnwrap(sut.browser(for: ntfs))
        try write(Data("from windows".utf8), "/notes.txt", ntfsBrowser.store)
        await ntfsBrowser.reload()

        sut.copy(ntfsBrowser.visibleItems, from: ntfsBrowser)
        XCTAssertEqual(board.readObjects(forClasses: [NSURL.self])?.count ?? 0, 0, "NTFS-internal paths aren't offered to other apps")
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        XCTAssertTrue(sut.canPaste(into: mac))
        let maybeJob = await sut.paste(into: mac)
        let job = try XCTUnwrap(maybeJob)
        await job.finished()

        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("notes.txt"), encoding: .utf8), "from windows")
        XCTAssertTrue(mac.visibleItems.contains { $0.name == "notes.txt" }, "destination refreshed")
        XCTAssertEqual(job.progress.snapshot.state, .finished)
    }

    func test_copyOnTheMacPutsFileURLsOnThePasteboardForFinder() async throws {
        try Data("x".utf8).write(to: home.appendingPathComponent("doc.txt"))
        let sut = makeSUT(externals: [])
        await sut.refresh()
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        await mac.reload()
        sut.copy(mac.visibleItems, from: mac)
        XCTAssertEqual(SystemPasteboard(board).readFileURLs().map(\.path), [home.path + "/doc.txt"])
    }

    func test_pasteFilesCopiedInFinderOntoNTFS() async throws {
        let outside = try makeTemporaryDirectory()
        try Data("finder".utf8).write(to: outside.appendingPathComponent("f.txt"))
        let sut = makeSUT(externals: [.stub(id: "disk5s1")], image: try NTFSImage.make(in: self))
        await sut.refresh()
        await sut.enableWriting(sut.selectedDrive!)
        let ntfs = try XCTUnwrap(sut.browser(for: sut.selectedDrive!))
        SystemPasteboard(board).writeFileURLs([outside.appendingPathComponent("f.txt")])   // as Finder would

        let maybeJob = await sut.paste(into: ntfs)
        let job = try XCTUnwrap(maybeJob)
        await job.finished()

        XCTAssertEqual(try ntfs.store.list("/", showHidden: false).map(\.name), ["f.txt"])
    }

    func test_dropURLsImportsThem() async throws {
        let outside = try makeTemporaryDirectory()
        try Data("drop".utf8).write(to: outside.appendingPathComponent("d.txt"))
        let sut = makeSUT(externals: [.stub(id: "disk5s1")], image: try NTFSImage.make(in: self))
        await sut.refresh()
        await sut.enableWriting(sut.selectedDrive!)
        let ntfs = try XCTUnwrap(sut.browser(for: sut.selectedDrive!))

        let maybeJob = await sut.importURLs([outside.appendingPathComponent("d.txt")], into: ntfs)
        let job = try XCTUnwrap(maybeJob)
        await job.finished()
        XCTAssertTrue(ntfs.store.exists("/d.txt"))
    }

    func test_pasteIntoReadOnlyIsRefused() async throws {
        let mount = try makeTemporaryDirectory()
        let sut = makeSUT(externals: [.stub(id: "disk5s1", mountPoint: mount)])
        await sut.refresh()
        let ro = try XCTUnwrap(sut.browser(for: sut.selectedDrive!))
        SystemPasteboard(board).writeFileURLs([home])
        XCTAssertFalse(sut.canPaste(into: ro))
        let job = await sut.paste(into: ro)
        XCTAssertNil(job)
        XCTAssertNotNil(sut.errorMessage)
    }

    func test_pasteWithNothingCopiedDoesNothing() async throws {
        let sut = makeSUT(externals: [])
        await sut.refresh()
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        board.clearContents()
        XCTAssertFalse(sut.canPaste(into: mac))
        let job = await sut.paste(into: mac)
        XCTAssertNil(job)
    }

    func test_finishWritingHandsTheDriveBack() async throws {
        let sut = makeSUT(externals: [.stub(id: "disk5s1")], image: try NTFSImage.make(in: self))
        await sut.refresh()
        let drive = sut.selectedDrive!
        await sut.enableWriting(drive)
        await sut.finishWriting(drive)
        XCTAssertFalse(sut.isWriting(drive))
        XCTAssertNil(sut.errorMessage)
    }

    func test_reenablingWritingBrowsesTheNewVolume() async throws {
        let sut = makeSUT(externals: [.stub(id: "disk5s1")], image: try NTFSImage.make(in: self))
        await sut.refresh()
        let drive = sut.selectedDrive!
        await sut.enableWriting(drive)
        let first = try XCTUnwrap(sut.browser(for: drive))
        await sut.finishWriting(drive)
        await sut.enableWriting(drive)

        let second = try XCTUnwrap(sut.browser(for: drive))
        await second.reload()
        XCTAssertFalse(first === second)
        XCTAssertNil(second.errorMessage)
    }

    func test_remountedDriveBrowsesItsNewMountPoint() async throws {
        let (a, b) = (try makeTemporaryDirectory(), try makeTemporaryDirectory())
        let listing = FakeDriveListing(home: home, externals: [.stub(id: "disk5s1", mountPoint: a)])
        let sut = makeSUT(listing: listing, image: nil)
        await sut.refresh()
        XCTAssertEqual(sut.browser(for: sut.selectedDrive!)?.currentPath, a.path)
        listing.externals = [.stub(id: "disk5s1", mountPoint: b)]
        await sut.refresh()
        XCTAssertEqual(sut.browser(for: sut.selectedDrive!)?.currentPath, b.path)
    }

    func test_whileThePasswordPromptIsUpTheDriveShowsAsOpening() async throws {
        let opener = GatedOpener(image: try NTFSImage.make(in: self))
        let sut = makeSUT(listing: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")]), runner: makeRunner(), opener: opener)
        await sut.refresh()
        let drive = sut.selectedDrive!
        let enabling = Task { await sut.enableWriting(drive) }
        await opener.gate.waitUntilHit()
        XCTAssertEqual(sut.activity(for: drive), .openingForWriting)
        opener.gate.open()
        await enabling.value
        XCTAssertEqual(sut.activity(for: drive), .idle)
        XCTAssertTrue(sut.isWriting(drive))
    }

    func test_afterFinishWritingTheDriveShowsAsHandedBackUntilMacOSHasMountedIt() async throws {
        let runner = GatedRunner(gating: ["mount", "/dev/disk5s1"])
        runner.inner.respond(["unmount", "/dev/disk5s1"], with: Data())
        runner.inner.respond(["mount", "/dev/disk5s1"], with: Data())
        let sut = makeSUT(listing: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")]), runner: runner,
                          opener: FakeOpener(image: try NTFSImage.make(in: self)))
        await sut.refresh()
        let drive = sut.selectedDrive!
        await sut.enableWriting(drive)
        let finishing = Task { await sut.finishWriting(drive) }
        await runner.gate.waitUntilHit()                      // macOS is checking the volume
        XCTAssertEqual(sut.activity(for: drive), .handingBack)
        runner.gate.open()
        await finishing.value
        XCTAssertEqual(sut.activity(for: drive), .idle)
        XCTAssertFalse(sut.isWriting(drive))
        XCTAssertNil(sut.errorMessage)
    }

    func test_aFailedRemountIsReportedInsteadOfIgnored() async throws {
        let runner = makeRunner()
        runner.respond(["mount", "/dev/disk5s1"], with: Data(), status: 1)
        let sut = makeSUT(listing: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")]), runner: runner,
                          opener: FakeOpener(image: try NTFSImage.make(in: self)))
        await sut.refresh()
        let drive = sut.selectedDrive!
        await sut.enableWriting(drive)
        await sut.finishWriting(drive)
        XCTAssertFalse(sut.isWriting(drive), "the session is closed and saved either way")
        XCTAssertEqual(sut.activity(for: drive), .idle)
        XCTAssertEqual(sut.errorMessage, "Your changes to “Stub” are saved, but macOS couldn’t mount it again (Command failed (1).). Click Mount, or unplug and reconnect it.")
    }

    func test_mountAsksMacOSToMountTheDrive() async throws {
        let runner = makeRunner()
        let sut = makeSUT(listing: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1", mountPoint: nil)]), runner: runner,
                          opener: FakeOpener(image: nil))
        await sut.refresh()
        await sut.mount(sut.selectedDrive!)
        XCTAssertEqual(runner.calls.last?.1, ["mount", "/dev/disk5s1"])
        XCTAssertNil(sut.errorMessage)

        runner.respond(["mount", "/dev/disk5s1"], with: Data(), status: 1)
        await sut.mount(sut.selectedDrive!)
        XCTAssertEqual(sut.errorMessage, "macOS couldn’t mount “Stub”: Command failed (1).")
    }

    func test_capacityStaysKnownWhileTheDriveIsBrieflyUnmounted() async throws {
        let listing = FakeDriveListing(home: home, externals: [.stub(id: "disk5s1", total: 1_000, free: 400)])
        let sut = makeSUT(listing: listing, image: nil)
        await sut.refresh()
        XCTAssertEqual(sut.usage(for: sut.selectedDrive!), DriveUsage(total: 1_000, free: 400))
        listing.externals = [.stub(id: "disk5s1", total: 1_000, free: 0, mountPoint: nil)]   // unmounted: no free-space figure
        await sut.refresh()
        XCTAssertEqual(sut.usage(for: sut.selectedDrive!), DriveUsage(total: 1_000, free: 400), "last known figures")
        XCTAssertNil(makeSUT(externals: []).usage(for: .stub(id: "disk7s1", mountPoint: nil)), "never seen mounted: unknown")
    }

    func test_ejectRefusesWhileCopying() async throws {
        let sut = makeSUT(externals: [.stub(id: "disk5s1")], image: try NTFSImage.make(in: self))
        await sut.refresh()
        let drive = sut.selectedDrive!
        await sut.enableWriting(drive)
        let job = sut.startTransfer(sources: [], from: LocalFileStore(), into: "/", on: sut.browser(for: drive)!.store, title: "t")
        job.markRunningForTesting()
        await sut.eject(drive)
        XCTAssertNotNil(sut.errorMessage)
        XCTAssertTrue(sut.isWriting(drive))
    }

    func test_enableWritingRefusesWhileCopyingFromTheDrivesMacOSMount() async throws {
        let mount = try makeTemporaryDirectory()
        let sut = makeSUT(externals: [.stub(id: "disk5s1", mountPoint: mount)], image: try NTFSImage.make(in: self))
        await sut.refresh()
        let drive = sut.selectedDrive!
        let job = sut.startTransfer(sources: [mount.path + "/photo.jpg"], from: LocalFileStore(), into: home.path,
                                    on: LocalFileStore(), title: "t")
        job.markRunningForTesting()
        await sut.enableWriting(drive)
        XCTAssertEqual(sut.errorMessage, "“Stub” is busy copying. Wait for it to finish or cancel the copy.")
        XCTAssertFalse(sut.isWriting(drive))
    }

    func test_ejectRefusesWhileCopyingOntoAMountedDrive() async throws {
        let mount = try makeTemporaryDirectory()
        let sut = makeSUT(externals: [.stub(id: "disk5s1", fileSystem: .exfat, writable: true, mountPoint: mount)])
        await sut.refresh()
        let drive = try XCTUnwrap(sut.drives.first { $0.id == "disk5s1" })
        let job = sut.startTransfer(sources: [], from: LocalFileStore(), into: mount.path + "/Backups", on: LocalFileStore(), title: "t")
        job.markRunningForTesting()
        await sut.eject(drive)
        XCTAssertEqual(sut.errorMessage, "“Stub” is busy copying. Wait for it to finish or cancel the copy.")
    }

    func test_unpluggedDriveSessionIsClosed() async throws {
        let listing = FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")])
        let sut = makeSUT(listing: listing, image: try NTFSImage.make(in: self))
        await sut.refresh()
        await sut.enableWriting(sut.selectedDrive!)
        listing.externals = []
        await sut.refresh()
        XCTAssertEqual(sut.drives.map(\.id), [Drive.macID])
        XCTAssertEqual(sut.selectedDriveID, Drive.macID)
        XCTAssertFalse(sut.isWriting(.stub(id: "disk5s1")))
    }

    func test_listingFailureKeepsWriteSessionsAndDrives() async throws {
        let listing = FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")])
        let sut = makeSUT(listing: listing, image: try NTFSImage.make(in: self))
        await sut.refresh()
        await sut.enableWriting(sut.selectedDrive!)
        listing.externals = nil                          // diskutil hiccup
        await sut.refresh()
        XCTAssertNotNil(sut.errorMessage)
        XCTAssertEqual(sut.drives.map(\.id), [Drive.macID, "disk5s1"])
        XCTAssertTrue(sut.isWriting(.stub(id: "disk5s1")))
    }

    func test_driveMissingFromListingButStillAttachedKeepsItsSession() async throws {
        let listing = FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")])
        let sut = makeSUT(listing: listing, image: try NTFSImage.make(in: self))
        await sut.refresh()
        await sut.enableWriting(sut.selectedDrive!)
        listing.externals = []                           // `diskutil info` failed for this one drive
        listing.attachedDevices = ["/dev/disk5s1"]
        await sut.refresh()
        XCTAssertEqual(sut.drives.map(\.id), [Drive.macID, "disk5s1"])
        XCTAssertTrue(sut.isWriting(.stub(id: "disk5s1")))
    }

    func test_unpluggingMidCopyCancelsTheCopy() async throws {
        let listing = FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")])
        let sut = makeSUT(listing: listing, image: try NTFSImage.make(in: self))
        await sut.refresh()
        let drive = sut.selectedDrive!
        await sut.enableWriting(drive)
        let job = sut.startTransfer(sources: [], from: LocalFileStore(), into: "/", on: sut.browser(for: drive)!.store, title: "t")
        job.markRunningForTesting()
        listing.externals = []
        await sut.refresh()
        XCTAssertFalse(sut.isWriting(drive))
        XCTAssertTrue(job.progress.isCancelled)
    }

    func test_cancellingWhilePreparingStopsTheWalkPromptly() async throws {
        for sub in ["D/a", "D/b"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        let folder = home.appendingPathComponent("D").path
        let source = GatedStore(gating: folder)                   // listing D hangs: a slow scan
        let out = try makeTemporaryDirectory()
        let sut = makeSUT(externals: [])
        let job = sut.startTransfer(sources: [folder], from: source, into: out.path, on: LocalFileStore(), title: "t")
        await source.waitUntilGateIsHit()

        job.cancel()
        source.openGate()
        await job.finished()

        XCTAssertEqual(job.progress.snapshot.state, .cancelled)
        XCTAssertEqual(source.listed, [folder], "stopped before scanning D/a and D/b")
        XCTAssertTrue(sut.transfersHaveStopped)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [], "nothing written")
    }

    func test_copiesAreLoggedWithMetricsButNoNames() async throws {
        let tree = try makeTemporaryDirectory().appendingPathComponent("Private Folder")
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        try randomData(3_000_000).write(to: tree.appendingPathComponent("secret-name.bin"))
        let log = RecordingTransferLog()
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk5s1"], with: Data())
        let sut = AppModel(drives: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")]),
                           sessions: WriteSessionManager(runner: runner, opener: FakeOpener(image: try NTFSImage.make(in: self))),
                           pasteboard: SystemPasteboard(board),
                           previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".previews")),
                           log: log, logInterval: 0)
        await sut.refresh()
        let drive = try XCTUnwrap(sut.selectedDrive)
        await sut.enableWriting(drive)
        let ntfs = try XCTUnwrap(sut.browser(for: drive))

        let job = sut.startTransfer(sources: [tree.path], from: LocalFileStore(), into: "/", on: ntfs.store, title: "t")
        await job.finished()

        let lines = log.lines
        XCTAssertTrue(lines.first?.hasSuffix("start local → disk5s1 · 1 item") == true, lines.first ?? "no lines")
        XCTAssertTrue(lines.contains { $0.contains("running") && $0.contains("MB/s") }, "heartbeat while copying")
        XCTAssertTrue(lines.contains { $0.contains("finished in") && $0.contains("1 files · 3.0 MB") })
        XCTAssertTrue(lines.contains { $0.contains("disk5s1 I/O:") && $0.contains("writes (") }, "NTFS raw I/O reported")
        XCTAssertFalse(lines.contains { $0.contains("secret") || $0.contains("Private") }, "no file or folder names")
        let ids = Set(lines.map { $0.prefix(10) })
        XCTAssertEqual(ids.count, 1, "every line tagged with the same job id")
    }

    func test_theDestinationFolderShowsNewItemsWhileTheCopyIsStillRunning() async throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Slow"), withIntermediateDirectories: true)
        try randomData(10_000).write(to: root.appendingPathComponent("first.bin"))
        let source = GatedStore(gating: root.appendingPathComponent("Slow").path)      // the copy stalls here
        let sut = AppModel(drives: FakeDriveListing(home: home, externals: []),
                           sessions: WriteSessionManager(runner: FakeCommandRunner(), opener: FakeOpener(image: nil)),
                           pasteboard: SystemPasteboard(board),
                           previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".previews")),
                           log: RecordingTransferLog(), liveRefreshInterval: .milliseconds(50))
        await sut.refresh()
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        await mac.reload()
        XCTAssertFalse(mac.items.contains { $0.name == "Root" })

        let job = sut.startTransfer(sources: [root.path], from: source, into: mac.currentPath, on: mac.store, title: "t")
        await source.waitUntilGateIsHit()
        let deadline = Date().addingTimeInterval(3)
        while !mac.items.contains(where: { $0.name == "Root" }) && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }

        XCTAssertTrue(job.isActive, "copy still running")
        XCTAssertTrue(mac.items.contains { $0.name == "Root" }, "new folder visible before the copy finishes")
        source.openGate()
        await job.finished()
    }

    func test_aFolderTheCopyAddsNothingToIsNotReListedWhileItRuns() async throws {
        // Re-listing a big folder every tick held the drive lock and stalled the copy writing next to it.
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Slow"), withIntermediateDirectories: true)
        try randomData(10_000).write(to: root.appendingPathComponent("first.bin"))
        let quiet = home.appendingPathComponent("Quiet")
        try FileManager.default.createDirectory(at: quiet, withIntermediateDirectories: true)
        let source = GatedStore(gating: root.appendingPathComponent("Slow").path)      // the copy stalls here
        let sut = AppModel(drives: FakeDriveListing(home: home, externals: []),
                           sessions: WriteSessionManager(runner: FakeCommandRunner(), opener: FakeOpener(image: nil)),
                           pasteboard: SystemPasteboard(board),
                           previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".previews")),
                           log: RecordingTransferLog(), liveRefreshInterval: .milliseconds(20))
        await sut.refresh()
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        await mac.navigate(to: quiet.path)
        let before = mac.revision

        let job = sut.startTransfer(sources: [root.path], from: source, into: home.path, on: mac.store, title: "t")
        await source.waitUntilGateIsHit()
        try await Task.sleep(for: .milliseconds(300))                                // ~15 ticks

        XCTAssertTrue(job.isActive, "copy still running")
        XCTAssertEqual(mac.revision, before, "nothing landed in Quiet, so it wasn't re-listed")
        source.openGate()
        await job.finished()
    }

    func test_aDrivesFreeSpaceUpdatesWhileACopyWritesToIt() async throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Slow"), withIntermediateDirectories: true)
        try randomData(10_000).write(to: root.appendingPathComponent("first.bin"))
        let source = GatedStore(gating: root.appendingPathComponent("Slow").path)      // the copy stalls here
        let probe = FakeVolumeProbe(free: 50)
        let sut = AppModel(drives: FakeDriveListing(home: home, externals: []),
                           sessions: WriteSessionManager(runner: FakeCommandRunner(), opener: FakeOpener(image: nil)),
                           pasteboard: SystemPasteboard(board),
                           previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".previews")),
                           log: RecordingTransferLog(), liveRefreshInterval: .milliseconds(50), volumes: probe)
        await sut.refresh()
        let mac = sut.drives[0]
        XCTAssertEqual(sut.usage(for: mac)?.free, 50)
        let redrawn = Recorder<Bool>()
        withObservationTracking { _ = sut.usage(for: mac) } onChange: { redrawn.append(true) }

        let job = sut.startTransfer(sources: [root.path], from: source, into: home.path,
                                    on: LocalFileStore(), title: "t")
        await source.waitUntilGateIsHit()
        probe.free = 30                                                              // the copy has used 20 bytes
        let deadline = Date().addingTimeInterval(3)
        while sut.usage(for: mac)?.free != 30 && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }

        XCTAssertTrue(job.isActive, "copy still running")
        XCTAssertEqual(sut.usage(for: mac)?.free, 30)
        XCTAssertEqual(sut.usage(for: mac)?.total, 100)
        XCTAssertFalse(redrawn.values.isEmpty, "the header is told to redraw")
        source.openGate()
        await job.finished()
    }

    func test_skipInCurrentCopyIsOfferedOnlyForItemsTheCopyHasNotReached() async throws {
        let src = home.appendingPathComponent("Src")
        let a = src.appendingPathComponent("A")
        for sub in ["Unwanted", "Keep"] {
            try FileManager.default.createDirectory(at: a.appendingPathComponent(sub), withIntermediateDirectories: true)
            try randomData(500).write(to: a.appendingPathComponent(sub + "/f.bin"))
        }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Other"), withIntermediateDirectories: true)
        let out = try makeTemporaryDirectory()
        let sut = makeSUT(externals: [])
        await sut.refresh()
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))      // browsing the source
        let local = LocalFileStore()
        let unwanted = try local.item(at: a.path + "/Unwanted"), started = try local.item(at: src.path)
        let outside = try local.item(at: home.appendingPathComponent("Other").path)
        XCTAssertFalse(sut.canSkip(unwanted, in: mac), "no copy running")

        let source = GatedStore(gating: a.path)
        let job = sut.startTransfer(sources: [src.path], from: source, into: out.path, on: LocalFileStore(), title: "t")
        await source.waitUntilGateIsHit()

        XCTAssertTrue(sut.canSkip(unwanted, in: mac))
        XCTAssertFalse(sut.canSkip(started, in: mac), "the copy is already inside it")
        XCTAssertFalse(sut.canSkip(outside, in: mac), "not part of the copy")
        sut.skip(unwanted, in: mac)
        XCTAssertFalse(sut.canSkip(unwanted, in: mac), "already skipped")

        source.openGate()
        await job.finished()
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path + "/Src/A/Keep/f.bin"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + "/Src/A/Unwanted"))
        XCTAssertFalse(sut.canSkip(try local.item(at: a.path + "/Keep"), in: mac), "copy over: nothing to offer")
    }

    func test_itemsARunningCopyStillNeedsCannotBeRenamed() async throws {
        let src = home.appendingPathComponent("Src")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("A"), withIntermediateDirectories: true)
        try randomData(500).write(to: src.appendingPathComponent("A/f.bin"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Other"), withIntermediateDirectories: true)
        let out = home.appendingPathComponent("Out")
        try FileManager.default.createDirectory(at: out.appendingPathComponent("Older"), withIntermediateDirectories: true)
        let sut = makeSUT(externals: [])
        await sut.refresh()
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        let local = LocalFileStore()

        let source = GatedStore(gating: src.appendingPathComponent("A").path)
        let job = sut.startTransfer(sources: [src.path], from: source, into: out.path, on: LocalFileStore(), title: "t")
        await source.waitUntilGateIsHit()

        for busy in [src.path + "/A/f.bin", src.path, out.path, out.path + "/Src"] {
            let item = FileItem(path: busy, name: (busy as NSString).lastPathComponent, isDirectory: true, isSymlink: false,
                                isHidden: false, size: nil, modified: nil)          // the copy may not have made it yet
            let renamed = await mac.rename(item, to: "Renamed")
            XCTAssertFalse(renamed, busy)
            XCTAssertEqual(mac.errorMessage, "“\((busy as NSString).lastPathComponent)” is part of a copy that’s still running. Rename it when the copy finishes.")
            mac.errorMessage = nil
        }
        for free in [home.appendingPathComponent("Other").path, out.path + "/Older"] {
            let renamed = await mac.rename(try local.item(at: free), to: "Renamed " + UUID().uuidString)
            XCTAssertTrue(renamed, free)
        }

        source.openGate()
        await job.finished()
        let afterwards = await mac.rename(try local.item(at: out.path + "/Src"), to: "Done")
        XCTAssertTrue(afterwards, "copy over: free to rename")
    }

    func test_failedTransfersStayVisibleUntilDismissed() async throws {
        let sut = makeSUT(endedCopyLingers: .milliseconds(50))
        await sut.refresh()
        let job = sut.startTransfer(sources: ["/nope/\(UUID())"], from: LocalFileStore(), into: home.path, on: LocalFileStore(), title: "x")
        await job.finished()
        if case .failed = job.progress.snapshot.state {} else { XCTFail("expected failure") }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(sut.transfers.count, 1, "a failure never goes away on its own")
        sut.dismiss(job)
        XCTAssertTrue(sut.transfers.isEmpty)
    }

    func test_aFinishedJobStaysHalfAMinuteByDefault() {
        XCTAssertEqual(AppModel.endedJobStays, .seconds(30))
    }

    /// The panel is a stack: the job started last is on top.
    func test_theNewestJobIsFirst() async throws {
        let sut = makeSUT(endedCopyLingers: .seconds(60))
        await sut.refresh()
        let first = sut.startTransfer(sources: ["/nope/\(UUID())"], from: LocalFileStore(), into: home.path, on: LocalFileStore(), title: "first")
        let second = sut.startTransfer(sources: ["/nope/\(UUID())"], from: LocalFileStore(), into: home.path, on: LocalFileStore(), title: "second")
        XCTAssertTrue(sut.transfers.first === second)
        XCTAssertTrue(sut.transfers.last === first)
        await first.finished(); await second.finished()
    }

    func test_aFinishedOrCancelledCopyStaysAWhileThenGoesAway() async throws {
        let sut = makeSUT(endedCopyLingers: .milliseconds(300))
        await sut.refresh()
        let out = try makeTemporaryDirectory()

        let done = sut.startTransfer(sources: [try smallFile().path], from: LocalFileStore(), into: out.path,
                                     on: LocalFileStore(), title: "done")
        await done.finished()
        XCTAssertEqual(done.progress.snapshot.state, .finished)
        XCTAssertTrue(sut.transfers.contains { $0 === done }, "still on screen right after finishing")

        let (stopped, gated) = try startGatedCopy(on: sut, into: out)
        await gated.waitUntilGateIsHit()
        stopped.cancel()
        gated.openGate()
        await stopped.finished()
        XCTAssertEqual(stopped.progress.snapshot.state, .cancelled)
        XCTAssertTrue(sut.transfers.contains { $0 === stopped }, "still on screen right after cancelling")

        try await waitUntil { sut.transfers.isEmpty }
        XCTAssertTrue(sut.transfers.isEmpty, "gone on their own after a while")
    }

    func test_clearFinishedRemovesEveryEndedCopyButNotARunningOne() async throws {
        let sut = makeSUT(endedCopyLingers: .seconds(60))
        await sut.refresh()
        let out = try makeTemporaryDirectory()
        let failed = sut.startTransfer(sources: ["/nope/\(UUID())"], from: LocalFileStore(), into: out.path,
                                       on: LocalFileStore(), title: "failed")
        await failed.finished()
        let done = sut.startTransfer(sources: [try smallFile().path], from: LocalFileStore(), into: out.path,
                                     on: LocalFileStore(), title: "done")
        await done.finished()
        let (running, gated) = try startGatedCopy(on: sut, into: out)
        await gated.waitUntilGateIsHit()

        XCTAssertEqual(sut.endedTransferCount, 2)
        sut.dismissEnded()
        XCTAssertEqual(sut.transfers.map(\.title), ["gated"])
        XCTAssertEqual(sut.endedTransferCount, 0)

        gated.openGate()
        await running.finished()
    }

    func test_cancellingEveryCopyLeavesEndedOnesAlone() async throws {
        let sut = makeSUT(endedCopyLingers: .seconds(60))
        await sut.refresh()
        let out = try makeTemporaryDirectory()
        let done = sut.startTransfer(sources: [try smallFile().path], from: LocalFileStore(), into: out.path,
                                     on: LocalFileStore(), title: "done")
        await done.finished()
        sut.cancelAllTransfers()
        XCTAssertFalse(done.progress.isCancelled, "a finished copy is not marked as cancelled")
    }

    func test_compressZipsBesideTheItemAndTheFolderShowsIt() async throws {
        let sut = makeSUT(externals: [])
        await sut.refresh()
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        let name = "Zippy-\(UUID().uuidString.prefix(6))"
        let folder = home.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(String(repeating: "zip me ", count: 1000).utf8).write(to: folder.appendingPathComponent("a.txt"))
        await mac.reload()
        let item = try XCTUnwrap(mac.items.first { $0.name == name })

        let job = try XCTUnwrap(sut.compress([item], in: mac))
        XCTAssertEqual(job.title, "Compressing “\(name)”")
        await job.finished()

        XCTAssertEqual(job.progress.snapshot.state, .finished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path + ".zip"))
        XCTAssertTrue(mac.items.contains { $0.name == name + ".zip" }, "listed without a manual refresh")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path + "/a.txt"), "the original stays")
    }

    func test_compressOnAReadOnlyDriveSaysWhy() async throws {
        let sut = makeSUT(externals: [])
        await sut.refresh()
        try Data("x".utf8).write(to: home.appendingPathComponent("ro.txt"))
        let readOnly = BrowserModel(store: LocalFileStore(isWritable: false), rootPath: home.path, rootName: "RO")
        await readOnly.reload()
        let item = try XCTUnwrap(readOnly.items.first { $0.name == "ro.txt" })
        XCTAssertNil(sut.compress([item], in: readOnly))
        XCTAssertEqual(sut.errorMessage, TransferError.destinationReadOnly.localizedDescription)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path + "/ro.txt.zip"))
    }

    func test_deleteRunsAsAJobWithProgressAndTheFolderUpdates() async throws {
        let sut = makeSUT(externals: [])
        await sut.refresh()
        let mac = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        let name = "Doomed-\(UUID().uuidString.prefix(6))"
        let folder = home.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("In"), withIntermediateDirectories: true)
        for i in 0..<5 { try Data(count: 10).write(to: folder.appendingPathComponent("In/f\(i)")) }
        await mac.reload()
        let item = try XCTUnwrap(mac.items.first { $0.name == name })

        let job = try XCTUnwrap(sut.delete([item], in: mac))
        XCTAssertEqual(job.title, "Deleting “\(name)”")
        XCTAssertEqual(job.kind, .delete)
        XCTAssertFalse(sut.canSkip(item, in: mac), "Skip in Current Copy is for copies")
        await job.finished()

        XCTAssertEqual(job.progress.snapshot.state, .finished)
        XCTAssertEqual(job.progress.snapshot.completedFiles, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(mac.items.contains { $0.name == name }, "gone from the list without a manual refresh")
    }

    func test_deleteOnAReadOnlyDriveSaysWhy() async throws {
        let sut = makeSUT(externals: [])
        await sut.refresh()
        try Data("x".utf8).write(to: home.appendingPathComponent("keep.txt"))
        let readOnly = BrowserModel(store: LocalFileStore(isWritable: false), rootPath: home.path, rootName: "RO")
        await readOnly.reload()
        let item = try XCTUnwrap(readOnly.items.first { $0.name == "keep.txt" })
        XCTAssertNil(sut.delete([item], in: readOnly))
        XCTAssertEqual(sut.errorMessage, TransferError.destinationReadOnly.localizedDescription)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.path + "/keep.txt"))
    }

    func test_doesNotLeak() async {
        let sut = makeSUT(externals: [])
        await sut.refresh()
        trackForMemoryLeaks(sut)
    }

    // MARK: helpers

    private func makeSUT(endedCopyLingers: Duration) -> AppModel {
        AppModel(drives: FakeDriveListing(home: home, externals: []),
                 sessions: WriteSessionManager(runner: makeRunner(), opener: FakeOpener(image: nil)),
                 pasteboard: SystemPasteboard(board),
                 previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".previews")),
                 log: RecordingTransferLog(), endedCopyLingers: endedCopyLingers)
    }

    private func smallFile() throws -> URL {
        let file = try makeTemporaryDirectory().appendingPathComponent("small.txt")
        try Data("hi".utf8).write(to: file)
        return file
    }

    /// A copy titled "gated" that holds once it reaches its "Slow" folder, until the gate opens.
    private func startGatedCopy(on sut: AppModel, into out: URL) throws -> (TransferJob, GatedStore) {
        let root = try makeTemporaryDirectory().appendingPathComponent("Root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Slow"), withIntermediateDirectories: true)
        let source = GatedStore(gating: root.appendingPathComponent("Slow").path)
        let job = sut.startTransfer(sources: [root.path], from: source, into: out.path, on: LocalFileStore(), title: "gated")
        return (job, source)
    }

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func makeSUT(externals: [Drive]?, image: NTFSImage? = nil) -> AppModel {
        makeSUT(listing: FakeDriveListing(home: home, externals: externals), image: image)
    }

    private func makeSUT(listing: FakeDriveListing, image: NTFSImage?) -> AppModel {
        makeSUT(listing: listing, runner: makeRunner(), opener: FakeOpener(image: image))
    }

    private func makeSUT(listing: FakeDriveListing, runner: CommandRunning, opener: NTFSVolumeOpening) -> AppModel {
        AppModel(drives: listing,
                 sessions: WriteSessionManager(runner: runner, opener: opener),
                 pasteboard: SystemPasteboard(board),
                 previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".previews")))
    }

    private func makeRunner() -> FakeCommandRunner {
        let runner = FakeCommandRunner()
        for verb in ["unmount", "mount"] { runner.respond([verb, "/dev/disk5s1"], with: Data()) }
        runner.respond(["eject", "disk9"], with: Data())
        return runner
    }

    private func write(_ data: Data, _ path: String, _ store: FileStore) throws {
        let w = try store.createForWriting(path, size: Int64(data.count))
        try data.withUnsafeBytes { try w.write($0.baseAddress!, count: data.count, at: 0) }
        try w.finish(modified: nil)
    }
}

final class RecordingTransferLog: TransferLogging, @unchecked Sendable {
    private let recorder = Recorder<String>()
    func log(_ line: String) { recorder.append(line) }
    var lines: [String] { recorder.values }
}

final class FakeVolumeProbe: VolumeProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var _free: Int64
    var free: Int64 { get { lock.withLock { _free } } set { lock.withLock { _free = newValue } } }
    init(free: Int64) { _free = free }
    func stats(at url: URL) -> VolumeStats? {
        VolumeStats(isReadOnly: false, totalBytes: 100, freeBytes: free, fileSystemTypeName: "apfs")
    }
}

final class FakeDriveListing: DriveListing, @unchecked Sendable {
    let home: URL
    var externals: [Drive]?
    var attachedDevices: Set<String> = []
    init(home: URL, externals: [Drive]?) { self.home = home; self.externals = externals }

    func isAttached(_ drive: Drive) -> Bool { drive.deviceNode.map(attachedDevices.contains) ?? false }

    func externalDrives() async throws -> [Drive] {
        guard let externals else { throw CommandError.failed(status: 1, message: "diskutil exploded") }
        return externals
    }

    func macDrive() -> Drive {
        Drive(id: Drive.macID, name: "Mac", kind: .mac, fileSystem: .apfs, mountPoint: home, deviceNode: nil,
              wholeDisk: nil, busProtocol: nil, totalBytes: 100, freeBytes: 50, isWritable: true)
    }
}

@MainActor
final class AppModelInspectorTests: XCTestCase {
    func test_folderSummaryStopsWalkingWhenTheInspectorMovesOn() async throws {
        let home = try makeTemporaryDirectory()
        for sub in ["D/a", "D/b", "D/c"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        let folderPath = home.appendingPathComponent("D").path
        let store = GatedStore(gating: folderPath)
        let board = NSPasteboard(name: .init("sizer-\(UUID())"))
        defer { board.releaseGlobally() }
        let sut = AppModel(drives: FakeDriveListing(home: home, externals: []),
                           sessions: WriteSessionManager(runner: FakeCommandRunner(), opener: FakeOpener(image: nil)),
                           pasteboard: SystemPasteboard(board),
                           previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".p")))
        let browser = BrowserModel(store: store, rootPath: home.path, rootName: "Home")
        let folder = FileItem(path: folderPath, name: "D", isDirectory: true, isSymlink: false, isHidden: false, size: nil, modified: nil)

        let measuring = Task { await sut.summary(of: folder, in: browser) }
        await store.waitUntilGateIsHit()
        measuring.cancel()                                   // selection changed
        store.openGate()
        let result = await measuring.value

        XCTAssertNil(result)
        XCTAssertEqual(store.listed, [folderPath], "walk stopped instead of listing D/a, D/b, D/c")
    }

    func test_folderSummaryAndPreviewThroughTheModel() async throws {
        let home = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: home.appendingPathComponent("D"), withIntermediateDirectories: false)
        try Data(count: 7).write(to: home.appendingPathComponent("D/x"))
        let board = NSPasteboard(name: .init("inspector-\(UUID())"))
        defer { board.releaseGlobally() }
        let sut = AppModel(drives: FakeDriveListing(home: home, externals: []),
                           sessions: WriteSessionManager(runner: FakeCommandRunner(), opener: FakeOpener(image: nil)),
                           pasteboard: SystemPasteboard(board), previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".p")))
        await sut.refresh()
        let browser = try XCTUnwrap(sut.browser(for: sut.drives[0]))
        await browser.reload()
        let folder = try XCTUnwrap(browser.visibleItems.first { $0.name == "D" })

        let summary = await sut.summary(of: folder, in: browser)
        XCTAssertEqual(summary, FolderSummary(files: 1, folders: 0, bytes: 7))

        let none = await sut.previewURL(for: folder, in: browser)
        XCTAssertNil(none)
        XCTAssertNotNil(sut.errorMessage)
        _ = await browser.open(folder)
        let file = try XCTUnwrap(browser.visibleItems.first)
        let url = await sut.previewURL(for: file, in: browser)
        XCTAssertEqual(url?.path, home.path + "/D/x")
        sut.shutdown()
    }
}

@MainActor
final class AppModelTerminationTests: XCTestCase {
    func test_quitCancelsCopiesThenFlushesClosesAndHandsDrivesBack() async throws {
        let home = try makeTemporaryDirectory()
        try randomData(30 * 1024 * 1024).write(to: home.appendingPathComponent("big.bin"))
        let board = NSPasteboard(name: .init("terminate-\(UUID())"))
        defer { board.releaseGlobally() }
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk5s1"], with: Data())
        let image = try NTFSImage.make(in: self)
        let sut = AppModel(drives: FakeDriveListing(home: home, externals: [.stub(id: "disk5s1")]),
                           sessions: WriteSessionManager(runner: runner, opener: FakeOpener(image: image)),
                           pasteboard: SystemPasteboard(board), previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".p")))
        await sut.refresh()
        let drive = try XCTUnwrap(sut.selectedDrive)
        await sut.enableWriting(drive)
        let ntfs = try XCTUnwrap(sut.browser(for: drive))
        let maybeJob = await sut.importURLs([home.appendingPathComponent("big.bin")], into: ntfs)
        let job = try XCTUnwrap(maybeJob)

        // What the app delegate's run-loop timer does while AppKit waits to terminate.
        let deadline = Date().addingTimeInterval(10)
        while !sut.readyToTerminate() && Date() < deadline { usleep(10_000) }

        XCTAssertTrue(sut.readyToTerminate(), "stays ready; safe to call again")
        XCTAssertTrue(job.progress.isCancelled)
        XCTAssertFalse(sut.isWriting(drive))
        XCTAssertEqual(runner.launches, [["mount", "/dev/disk5s1"]], "drive handed back to macOS exactly once")
        // The volume was cleanly unmounted: it remounts, and no half-written file is left behind.
        let reopened = try image.mount(readOnly: true)
        XCTAssertFalse(try reopened.info().wasDirty)
        let leftovers = try reopened.list("/")
        XCTAssertTrue(leftovers.isEmpty || leftovers.allSatisfy { $0.size == 30 * 1024 * 1024 }, "either cancelled cleanly or finished")
        await job.finished()
    }

    func test_cancelAllTransfersAndPollUntilStoppedWithoutTheMainQueue() async throws {
        let home = try makeTemporaryDirectory()
        try randomData(40 * 1024 * 1024).write(to: home.appendingPathComponent("big.bin"))
        let board = NSPasteboard(name: .init("quit-\(UUID())"))
        defer { board.releaseGlobally() }
        let sut = AppModel(drives: FakeDriveListing(home: home, externals: []),
                           sessions: WriteSessionManager(runner: FakeCommandRunner(), opener: FakeOpener(image: nil)),
                           pasteboard: SystemPasteboard(board), previews: PreviewStager(cacheDirectory: home.appendingPathComponent(".p")))
        XCTAssertTrue(sut.transfersHaveStopped, "nothing running")
        let out = try makeTemporaryDirectory()
        let job = sut.startTransfer(sources: [home.path + "/big.bin"], from: LocalFileStore(), into: out.path, on: LocalFileStore(), title: "t")

        sut.cancelAllTransfers()
        // Polling must work from a plain thread loop, i.e. without awaiting MainActor work.
        let deadline = Date().addingTimeInterval(10)
        while !sut.transfersHaveStopped && Date() < deadline { usleep(10_000) }

        XCTAssertTrue(sut.transfersHaveStopped)
        XCTAssertTrue(job.progress.isCancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + "/big.bin"), "partial file removed before 'stopped' is reported")
        await job.finished()
    }
}
