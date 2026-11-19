import XCTest
@testable import NTFSCore

@MainActor
final class WriteSessionManagerTests: XCTestCase {
    func test_enableWritingUnmountsThenOpensRawDevice() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        let opener = FakeOpener(image: try NTFSImage.make(in: self))
        let sut = WriteSessionManager(runner: runner, opener: opener)

        let volume = try await sut.enableWriting(.stub(id: "disk9s1"))

        XCTAssertEqual(runner.calls.map(\.1), [["unmount", "/dev/disk9s1"]])
        XCTAssertEqual(opener.opened, ["/dev/rdisk9s1"])
        XCTAssertTrue(sut.isWriting("disk9s1"))
        XCTAssertTrue(sut.volume(for: "disk9s1") === volume)
        XCTAssertEqual(try volume.info().label, "TESTNTFS")
    }

    func test_enableWritingTwiceReusesTheSession() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        let opener = FakeOpener(image: try NTFSImage.make(in: self))
        let sut = WriteSessionManager(runner: runner, opener: opener)

        let first = try await sut.enableWriting(.stub(id: "disk9s1"))
        let second = try await sut.enableWriting(.stub(id: "disk9s1"))
        XCTAssertTrue(first === second)
        XCTAssertEqual(opener.opened.count, 1)
    }

    func test_unmountedDriveSkipsUnmount() async throws {
        let runner = FakeCommandRunner()
        let sut = WriteSessionManager(runner: runner, opener: FakeOpener(image: try NTFSImage.make(in: self)))
        _ = try await sut.enableWriting(.stub(id: "disk9s1", mountPoint: nil))
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func test_busyVolumeIsReportedAndNotOpened() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data(), status: 1)
        let opener = FakeOpener(image: try NTFSImage.make(in: self))
        do { _ = try await WriteSessionManager(runner: runner, opener: opener).enableWriting(.stub(id: "disk9s1")); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? WriteSessionError, .volumeBusy("Stub")) }
        XCTAssertTrue(opener.opened.isEmpty)
    }

    func test_failedOpenGivesTheDriveBackToMacOS() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        runner.respond(["mount", "/dev/disk9s1"], with: Data())
        let opener = FakeOpener(image: nil)
        var restoring = 0
        do {
            _ = try await WriteSessionManager(runner: runner, opener: opener).enableWriting(.stub(id: "disk9s1")) { restoring += 1 }
            XCTFail("expected throw")
        } catch { XCTAssertEqual((error as? NTFSError)?.code, EACCES) }
        XCTAssertEqual(runner.calls.map(\.1), [["unmount", "/dev/disk9s1"], ["mount", "/dev/disk9s1"]])
        XCTAssertEqual(restoring, 1, "caller told the drive is being remounted")
    }

    func test_failedOpenThenFailedRemountSaysSo() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        runner.respond(["mount", "/dev/disk9s1"], with: Data(), status: 1)
        do { _ = try await WriteSessionManager(runner: runner, opener: FakeOpener(image: nil)).enableWriting(.stub(id: "disk9s1")); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? WriteSessionError, .remountFailed("Command failed (1).")) }
    }

    func test_anUnmountedDriveIsNotMountedAfterAFailedOpen() async throws {
        let runner = FakeCommandRunner()
        do { _ = try await WriteSessionManager(runner: runner, opener: FakeOpener(image: nil)).enableWriting(.stub(id: "disk9s1", mountPoint: nil)); XCTFail("expected throw") }
        catch { XCTAssertEqual((error as? NTFSError)?.code, EACCES) }
        XCTAssertTrue(runner.calls.isEmpty, "it wasn't mounted before, so it isn't mounted after")
    }

    func test_finishWritingClosesTheVolumeOffTheMainThread() async throws {
        let runner = FakeCommandRunner()
        for verb in ["unmount", "mount"] { runner.respond([verb, "/dev/disk9s1"], with: Data()) }
        let sut = WriteSessionManager(runner: runner, opener: FakeOpener(image: try NTFSImage.make(in: self)))
        let volume = try await sut.enableWriting(.stub(id: "disk9s1"))
        let released = Recorder<Date>()
        let holding = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {                          // another user of the volume, mid-operation
            volume.lock.lock(); holding.signal(); usleep(600_000); released.append(Date()); volume.lock.unlock()
        }
        await withCheckedContinuation { done in DispatchQueue.global().async { holding.wait(); done.resume() } }
        let finishing = Task { try await sut.finishWriting("disk9s1") }
        try await Task.sleep(for: .milliseconds(100))
        let mainActorFree = Date()                              // we got the main actor back while close waited
        try await finishing.value
        XCTAssertLessThan(mainActorFree, try XCTUnwrap(released.values.first), "the UI thread wasn't blocked by close()")
    }

    func test_nonNTFSOrDevicelessDrivesAreRejected() async {
        let sut = WriteSessionManager(runner: FakeCommandRunner(), opener: FakeOpener(image: nil))
        do { _ = try await sut.enableWriting(.stub(fileSystem: .exfat)); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? WriteSessionError, .notNTFS) }
        var drive = Drive.stub()
        drive.deviceNode = nil
        do { _ = try await sut.enableWriting(drive); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? WriteSessionError, .noDevice) }
    }

    func test_finishWritingFlushesUnmountsAndRemounts() async throws {
        let image = try NTFSImage.make(in: self)
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        runner.respond(["mount", "/dev/disk9s1"], with: Data())
        let sut = WriteSessionManager(runner: runner, opener: FakeOpener(image: image))
        let volume = try await sut.enableWriting(.stub(id: "disk9s1"))
        try volume.write(Data("persist".utf8), to: "/a.txt")

        try await sut.finishWriting("disk9s1")

        XCTAssertFalse(sut.isWriting("disk9s1"))
        XCTAssertEqual(runner.calls.last?.1, ["mount", "/dev/disk9s1"])
        XCTAssertEqual(try image.mount(readOnly: true).read("/a.txt"), Data("persist".utf8))
        try await sut.finishWriting("disk9s1")  // no session: no-op
    }

    func test_ejectClosesSessionWithoutRemounting() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        runner.respond(["eject", "disk9"], with: Data())
        let sut = WriteSessionManager(runner: runner, opener: FakeOpener(image: try NTFSImage.make(in: self)))
        _ = try await sut.enableWriting(.stub(id: "disk9s1"))

        try await sut.eject(.stub(id: "disk9s1"))

        XCTAssertFalse(sut.isWriting("disk9s1"))
        XCTAssertEqual(runner.calls.map(\.1), [["unmount", "/dev/disk9s1"], ["eject", "disk9"]])
    }

    func test_ejectFailureSurfacesDiskutilMessage() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["eject", "disk9"], with: Data(), status: 1)
        do { try await WriteSessionManager(runner: runner, opener: FakeOpener(image: nil)).eject(.stub()); XCTFail("expected throw") }
        catch { XCTAssertNotNil(error as? CommandError) }
    }

    func test_closeAllReleasesEverySession() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        let sut = WriteSessionManager(runner: runner, opener: FakeOpener(image: try NTFSImage.make(in: self)))
        let volume = try await sut.enableWriting(.stub(id: "disk9s1"))
        sut.closeAll()
        XCTAssertFalse(sut.isWriting("disk9s1"))
        XCTAssertThrowsError(try volume.list("/"))
    }

    func test_finishWritingReportsAFailedRemountAfterSaving() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        runner.respond(["mount", "/dev/disk9s1"], with: Data(), status: 1)
        let sut = WriteSessionManager(runner: runner, opener: FakeOpener(image: try NTFSImage.make(in: self)))
        _ = try await sut.enableWriting(.stub(id: "disk9s1"))
        do {
            try await sut.finishWriting("disk9s1")
            XCTFail("expected the remount failure")
        } catch {
            XCTAssertEqual(error as? CommandError, .failed(status: 1, message: ""))
        }
        XCTAssertFalse(sut.isWriting("disk9s1"), "closed and saved before mounting")
    }

    func test_closeAllHandsEachDriveBackToMacOS() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        let sut = WriteSessionManager(runner: runner, opener: FakeOpener(image: try NTFSImage.make(in: self)))
        _ = try await sut.enableWriting(.stub(id: "disk9s1"))
        sut.closeAll()
        XCTAssertEqual(runner.launches, [["mount", "/dev/disk9s1"]])
    }

    func test_discardDropsASessionWhoseDriveVanished() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["unmount", "/dev/disk9s1"], with: Data())
        let sut = WriteSessionManager(runner: runner, opener: FakeOpener(image: try NTFSImage.make(in: self)))
        let volume = try await sut.enableWriting(.stub(id: "disk9s1"))
        sut.discard("disk9s1")
        XCTAssertFalse(sut.isWriting("disk9s1"))
        XCTAssertThrowsError(try volume.list("/"))
        XCTAssertEqual(runner.calls.count, 1, "no remount attempt for a vanished drive")
    }

    func test_errorMessages() {
        XCTAssertTrue(WriteSessionError.volumeBusy("X").errorDescription!.contains("X"))
        XCTAssertNotNil(WriteSessionError.notNTFS.errorDescription)
        XCTAssertNotNil(WriteSessionError.noDevice.errorDescription)
    }

    func test_doesNotLeak() {
        trackForMemoryLeaks(WriteSessionManager(runner: FakeCommandRunner(), opener: FakeOpener(image: nil)))
    }
}

final class FakeOpener: NTFSVolumeOpening, @unchecked Sendable {
    let image: NTFSImage?
    let failure: NTFSError
    private(set) var opened: [String] = []
    /// No image: opening fails with `failure`, by default a cancelled password prompt.
    init(image: NTFSImage?, failure: NTFSError = NTFSError(code: EACCES, operation: "authorize")) {
        self.image = image; self.failure = failure
    }

    func open(device: String, writable: Bool) async throws -> NTFSVolume {
        opened.append(device)
        guard let image else { throw failure }
        return try image.mount(readOnly: !writable)
    }
}
