import Foundation
import XCTest
@_spi(HostJournalPreview) @testable import GotSync

/// Receiving while the application is suspended, and launches on a locked device.
@MainActor
extension HostEngineTests {
    private func delivered(_ engine: SyncEngine) -> UInt64 { engine.hostView?.journal?.delivered ?? 0 }

    private func submitAndUpload(_ engine: SyncEngine, _ name: String, _ payloads: [String]) async throws {
        try await submit(engine, name, payloads)
        try await wait("uploaded") { engine.hostJournalView?.journal?.unuploaded == 0 }
    }

    private func suspendedPair() async throws -> (sender: SyncEngine, receiver: SyncEngine, scheduler: RecordingBackgroundMailboxScheduler) {
        let scheduler = RecordingBackgroundMailboxScheduler()
        schedulers["b"] = scheduler
        let (a, b) = try await completedPair()
        try await wait("quiet") { a.hostView?.isQuiescent == true && b.hostView?.isQuiescent == true }
        b.applicationDidEnterBackground()
        await b.waitForBackgroundWork()
        return (a, b, scheduler)
    }

    func testSuspendedMemberReceivesWithNothingToUpload() async throws {
        let (a, b, scheduler) = try await suspendedPair()
        XCTAssertEqual(scheduler.refreshScheduleCount, 1)
        try await submitAndUpload(a, "a", ["four", "five"])
        XCTAssertEqual(delivered(b), 3)

        let received = await scheduler.refresh?()

        XCTAssertEqual(received, .newData)
        let applied = try await applyAll(b, "b")
        XCTAssertEqual(applied.map { String(decoding: $0, as: UTF8.self) }, ["four", "five"])
        XCTAssertEqual(scheduler.refreshScheduleCount, 2)
        let again = await b.performBackgroundReceive()
        XCTAssertEqual(again, .noData)
        XCTAssertEqual(scheduler.refreshScheduleCount, 3)
    }

    func testReceiveThatLaunchedTheProcessWaitsForStorage() async throws {
        let (a, b, scheduler) = try await suspendedPair()
        await b.stop()
        engines.removeAll { $0 === b }
        try await submitAndUpload(a, "a", ["four"])

        let launched = engine("b")
        launched.applicationDidEnterBackground()
        XCTAssertEqual(launched.hostLifecycle, .opening)
        XCTAssertEqual(scheduler.refreshScheduleCount, 2)
        let received = await launched.performBackgroundReceive()

        XCTAssertEqual(received, .newData)
        XCTAssertEqual(delivered(launched), 4)
    }

    func testFailedReceiveKeepsTheEntryForTheNextOne() async throws {
        let (a, b, scheduler) = try await suspendedPair()
        try await submitAndUpload(a, "a", ["four"])
        let member = try await authorization(b)
        await relay.setOffline(member, true)
        let offline = await b.performBackgroundReceive()
        XCTAssertEqual(offline, .failed)
        XCTAssertEqual(delivered(b), 3)
        XCTAssertEqual(scheduler.refreshScheduleCount, 2)

        await relay.setOffline(member, false)
        let online = await b.performBackgroundReceive()
        XCTAssertEqual(online, .newData)
        XCTAssertEqual(delivered(b), 4)
    }

    func testCancelledReceiveReplaysOnce() async throws {
        let (a, b, _) = try await suspendedPair()
        try await submitAndUpload(a, "a", ["four"])
        let gate = ReceiveGate()
        b.inboxReadHookForTesting = { await gate.pause() }
        let run = Task { await b.performBackgroundReceive() }
        try await wait("receive paused") { gate.isPaused }
        run.cancel()
        b.inboxReadHookForTesting = nil
        gate.release()
        let cancelled = await run.value
        XCTAssertEqual(cancelled, .failed)
        XCTAssertEqual(delivered(b), 3)

        let replayed = await b.performBackgroundReceive()
        XCTAssertNotEqual(replayed, .failed)
        XCTAssertEqual(delivered(b), 4)
        let applied = try await applyAll(b, "b")
        XCTAssertEqual(applied.map { String(decoding: $0, as: UTF8.self) }, ["four"])
    }

    func testBecomingActiveDuringAReceiveContinuesOneCycleAtATime() async throws {
        let (a, b, _) = try await suspendedPair()
        try await submitAndUpload(a, "a", ["four"])
        let gate = ReceiveGate()
        var readers = 0
        var mostReaders = 0
        b.inboxReadHookForTesting = {
            readers += 1
            mostReaders = max(mostReaders, readers)
            await gate.pause()
            readers -= 1
        }
        let run = Task { await b.performBackgroundReceive() }
        try await wait("receive paused") { gate.isPaused }
        b.applicationDidBecomeActive()
        try await Task.sleep(for: .milliseconds(200))
        gate.open()
        let received = await run.value
        XCTAssertEqual(received, .newData)

        try await submitAndUpload(a, "a", ["five"])
        try await wait("foreground loop continues") { self.delivered(b) == 5 }
        XCTAssertEqual(mostReaders, 1)
    }

    func testStoppingDuringAReceiveStartsNoOtherCycle() async throws {
        let (a, b, _) = try await suspendedPair()
        try await submitAndUpload(a, "a", ["four"])
        let gate = ReceiveGate()
        b.receiveCursorHookForTesting = { await gate.pause() }
        let run = Task { await b.performBackgroundReceive() }
        try await wait("receive paused") { gate.isPaused }
        await b.stop()
        var cyclesAfterStop = 0
        b.inboxReadHookForTesting = { cyclesAfterStop += 1 }
        gate.release()
        let stopped = await run.value
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(stopped, .failed)
        XCTAssertEqual(cyclesAfterStop, 0)
    }

    func testAReceiveRequestedWhileStoppingIsRefused() async throws {
        let (a, b, scheduler) = try await suspendedPair()
        try await submitAndUpload(a, "a", ["four"])
        let gate = ReceiveGate()
        b.inboxReadHookForTesting = { await gate.pause() }
        b.requestSyncCycle(force: true, allowInactive: true)
        try await wait("cycle paused") { gate.isPaused }
        let stop = Task { await b.stop() }
        try await Task.sleep(for: .milliseconds(50))
        let schedules = scheduler.refreshScheduleCount
        let refused = await b.performBackgroundReceive()
        XCTAssertEqual(refused, .failed)
        XCTAssertEqual(scheduler.refreshScheduleCount, schedules)
        gate.open()
        await stop.value
    }

    func testExpirationEndsACycleTheReceiveJoined() async throws {
        let (a, b, _) = try await suspendedPair()
        try await submitAndUpload(a, "a", ["four"])
        let gate = ReceiveGate()
        b.inboxReadHookForTesting = { await gate.pause() }
        b.requestSyncCycle(force: true, allowInactive: true)
        try await wait("cycle paused") { gate.isPaused }
        let run = Task { await b.performBackgroundReceive() }
        try await Task.sleep(for: .milliseconds(50))
        run.cancel()
        try await Task.sleep(for: .milliseconds(50))
        var readsAfterExpiration = 0
        b.inboxReadHookForTesting = { readsAfterExpiration += 1 }
        gate.release()
        let expired = await run.value
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(expired, .failed)
        XCTAssertEqual(readsAfterExpiration, 0)
    }

    func testSlowForegroundPollingDoesNotHoldAReceive() async throws {
        let (a, b, _) = try await suspendedPair()
        try await submitAndUpload(a, "a", ["four"])
        b.settleReadHookForTesting = { try? await Task.sleep(for: .milliseconds(150)) }
        var received: BackgroundReceiveResult?
        let run = Task { received = await b.performBackgroundReceive() }
        try await Task.sleep(for: .milliseconds(20))
        b.applicationDidBecomeActive()
        try await wait("receive returned", timeout: .seconds(5)) { received != nil }
        XCTAssertNotEqual(received, .failed)
        await run.value
    }

    func testUnlinkDuringALockedLaunchIsNotUndone() async throws {
        let (_, b, _) = try await suspendedPair()
        let journalID = try store(b).view.journalID
        await b.stop()
        engines.removeAll { $0 === b }
        let base = try XCTUnwrap(stores["b"])
        let key = try XCTUnwrap(base.read(account: SecretStoreMLSStateKey.account))
        try base.write(key, account: SecretStoreMLSStateKey.account)
        base.setLocked(true)
        let (launched, gate) = gatedEngine("b", holding: .read)
        try await wait("building") { gate.isWaiting }
        launched.unlinkAndKeepTasks()
        gate.open()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(launched.isStorageLocked)
        XCTAssertEqual(launched.hostLifecycle, .failed(.unlink))
        await launched.stop()
        engines.removeAll { $0 === launched }

        base.setLocked(false)
        let relaunched = engine("b")
        try await wait("unlinked") { relaunched.hostLifecycle == .active && !relaunched.isPaired }
        let url = HostJournalStore.fileURL(in: directory("b"), journalID: journalID)
        XCTAssertEqual(try HostJournalStore.open(url).view.retirement, .unlink)
    }

    func testAnOpenInvitationDoesNotEndTheRefreshChain() async throws {
        let scheduler = RecordingBackgroundMailboxScheduler()
        schedulers["a"] = scheduler
        let (a, _) = try await completedPair()
        try await wait("invitation admitted") { a.canInviteToGroup }
        a.inviteToGroup()
        try await wait("invitation") { a.invitationURL != nil }
        a.applicationDidEnterBackground()
        XCTAssertEqual(scheduler.refreshScheduleCount, 1)
        let received = await a.performBackgroundReceive()
        XCTAssertEqual(received, .noData)
        XCTAssertEqual(scheduler.refreshScheduleCount, 2)
    }

    func testNothingIsScheduledOrReceivedWithoutAnotherMember() async throws {
        let scheduler = RecordingBackgroundMailboxScheduler()
        schedulers["a"] = scheduler
        let unlinked = engine("a")
        await opened(unlinked)
        unlinked.applicationDidEnterBackground()
        let beforeLinking = await unlinked.performBackgroundReceive()
        XCTAssertEqual(beforeLinking, .noData)
        XCTAssertEqual(scheduler.refreshScheduleCount, 0)
        await unlinked.stop()
        engines = []

        let (a, b) = try await completedPair()
        let member = try await fingerprint(b)
        try await wait("removal allowed") { a.removeDevice(fingerprint: member) }
        try await wait("alone") { a.linkedMemberCount == 1 && b.linkEndedReason == .removedFromGroup }
        a.applicationDidEnterBackground()
        let alone = await a.performBackgroundReceive()
        XCTAssertEqual(alone, .noData)
        XCTAssertEqual(scheduler.refreshScheduleCount, 0)
    }

    func testBlockedHistoryIsNotRetriedInTheBackground() async throws {
        let scheduler = RecordingBackgroundMailboxScheduler()
        schedulers["b"] = scheduler
        let (_, b) = try await completedPair()
        let group = try XCTUnwrap(store(b).view.group)
        await relay.expireHistory(group: group)
        try await wait("blocked") { b.mailboxError == .syncHistoryExpired }
        b.applicationDidEnterBackground()
        let received = await b.performBackgroundReceive()
        XCTAssertEqual(received, .noData)
        XCTAssertEqual(scheduler.refreshScheduleCount, 0)
    }

    func testLaunchOnALockedDeviceKeepsTheLinkAndRecovers() async throws {
        let (a, b, scheduler) = try await suspendedPair()
        let deviceID = b.localDeviceID
        await b.stop()
        engines.removeAll { $0 === b }
        let store = try XCTUnwrap(stores["b"])
        let identity = try XCTUnwrap(store.read(account: InstallIdentity.account))
        try store.write(identity, account: InstallIdentity.account)
        try await submitAndUpload(a, "a", ["four"])
        store.setLocked(true)

        let launched = engine("b")
        XCTAssertTrue(launched.isStorageLocked)
        XCTAssertTrue(launched.state.isStorageLocked)
        XCTAssertEqual(launched.phase, .offline)
        let schedules = scheduler.refreshScheduleCount
        let cancels = scheduler.cancelCount
        let locked = await launched.performBackgroundReceive()
        await scheduler.fireHandlerForTesting()
        XCTAssertEqual(locked, .failed)
        XCTAssertEqual(scheduler.refreshScheduleCount, schedules + 1)
        XCTAssertEqual(scheduler.cancelCount, cancels)

        store.setLocked(false)
        launched.applicationDidBecomeActive()
        XCTAssertFalse(launched.isStorageLocked)
        try await wait("received") { self.delivered(launched) == 4 }
        XCTAssertEqual(launched.localDeviceID, deviceID)
        XCTAssertTrue(launched.isPaired)

        store.setLocked(true)
        let relaunched = await restart(launched, "b")
        XCTAssertFalse(relaunched.isStorageLocked)
        XCTAssertEqual(relaunched.localDeviceID, deviceID)
        XCTAssertTrue(relaunched.isPaired)
    }

    func testLaunchThatCannotReadTheStateKeyYetRecovers() async throws {
        let (a, b, _) = try await suspendedPair()
        let member = try await fingerprint(b)
        await b.stop()
        engines.removeAll { $0 === b }
        let store = try XCTUnwrap(stores["b"])
        let key = try XCTUnwrap(store.read(account: SecretStoreMLSStateKey.account))
        try store.write(key, account: SecretStoreMLSStateKey.account)
        store.setLocked(true)
        try await submitAndUpload(a, "a", ["four"])

        let launched = engine("b")
        await opened(launched)
        XCTAssertTrue(launched.isStorageLocked)
        XCTAssertNil(launched.hostRepair)

        store.setLocked(false)
        launched.applicationDidBecomeActive()
        try await wait("received") { self.delivered(launched) == 4 }
        let recovered = try await fingerprint(launched)
        XCTAssertEqual(recovered, member)
    }

    func testUnreadableStateDirectoryNeverReplacesTheLink() async throws {
        let (_, b, _) = try await suspendedPair()
        let member = try await fingerprint(b)
        await b.stop()
        engines.removeAll { $0 === b }
        let store = try XCTUnwrap(stores["b"])
        let identity = try XCTUnwrap(store.read(account: InstallIdentity.account))
        let states = MLSSession.directory(in: directory("b"))
        func setReadable(_ readable: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: readable ? 0o700 : 0], ofItemAtPath: states.path)
        }
        defer { try? setReadable(true) }

        try setReadable(false)
        let refused = engine("b")
        await opened(refused)
        XCTAssertEqual(refused.phase, .failed)
        XCTAssertFalse(refused.isStorageLocked)
        await refused.stop()
        engines.removeAll { $0 === refused }

        try store.write(identity, account: InstallIdentity.account)
        store.setLocked(true)
        let launched = engine("b")
        XCTAssertTrue(launched.isStorageLocked)
        try setReadable(true)
        store.setLocked(false)
        launched.applicationDidBecomeActive()
        await opened(launched)
        let recovered = try await fingerprint(launched)
        XCTAssertEqual(recovered, member)
        XCTAssertTrue(launched.isPaired)
    }
}

@MainActor
final class LockedTaskReplicaTests: XCTestCase {
    func testLockedLaunchLeavesStoredTasksAloneUntilUnlocked() async throws {
        let store = MemorySecretStore()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = SyncEngine(keychain: store, baseDirectory: directory)
        XCTAssertEqual(store.accessibility(account: InstallIdentity.account), .afterFirstUnlockThisDeviceOnly)
        XCTAssertTrue(first.addTask(title: "Kept"))
        await first.stop()
        let identity = try XCTUnwrap(store.read(account: InstallIdentity.account))
        try store.write(identity, account: InstallIdentity.account)
        store.setLocked(true)

        let launched = SyncEngine(keychain: store, baseDirectory: directory)
        XCTAssertTrue(launched.isStorageLocked)
        XCTAssertFalse(launched.addTask(title: "Must not become volatile"))
        XCTAssertFalse(launched.canJoinExistingSync)

        store.setLocked(false)
        launched.applicationDidBecomeActive()
        XCTAssertEqual(launched.tasks.map(\.titleValue), ["Kept"])
        XCTAssertEqual(launched.localDeviceID, identity)
        XCTAssertEqual(launched.phase, .unpaired)
        XCTAssertTrue(launched.addTask(title: "Saved"))
        await launched.stop()
    }
}

/// Holds every caller until it is opened, or one caller until it is released.
@MainActor
private final class ReceiveGate {
    private(set) var isPaused = false
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pause() async {
        guard !isOpen else { return }
        isPaused = true
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        for waiter in waiting { waiter.resume() }
        waiting = []
    }

    func open() {
        isOpen = true
        release()
    }
}
