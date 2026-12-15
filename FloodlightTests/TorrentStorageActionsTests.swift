import XCTest
@testable import Floodlight

final class TorrentStorageActionsTests: XCTestCase {
    private let selected = "selected"
    private let move = TorrentStorageCommand.move(destination: "/downloads/new")

    func testServerPathsNormalizeSeparatorsAndPreserveStyleAndSpelling() {
        XCTAssertTrue(TorrentStoragePath.matches("/downloads//new/", "/downloads/new"))
        XCTAssertTrue(TorrentStoragePath.matches(#"C:\deluge\complete"#, "C:/deluge/complete/"))
        XCTAssertTrue(TorrentStoragePath.matches(#"\\host\share\done"#, #"\\host/share/done/"#))
        XCTAssertFalse(TorrentStoragePath.matches("/downloads/New", "/downloads/new"))
        XCTAssertTrue(TorrentStoragePath.canMove(from: #"D:\active"#, to: #"\\host\share\done"#))
        XCTAssertTrue(TorrentStoragePath.canMove(from: "/downloads", to: "/downloads/new folder"))
        for destination in ["", "relative", "C:/downloads", "/downloads/", "/downloads/../new", "/new\n"] {
            XCTAssertFalse(TorrentStoragePath.canMove(from: "/downloads", to: destination), destination)
        }
    }

    @MainActor
    func testBusyAndDuplicateTapThenMoveCompletion() async throws {
        let harness = try await Harness()
        harness.submitStorage = { [unowned harness] command, id in
            XCTAssertEqual(command, self.move)
            XCTAssertEqual(id, self.selected)
            if harness.storageAttempts == 1 { throw ConnectionStore.StoreError.busy }
            return .init(outcome: .acknowledged, baseline: self.status())
        }
        harness.readStorage = { [unowned harness] id in
            XCTAssertEqual(id, self.selected)
            return harness.storageReads == 1
                ? self.status(state: "Moving", location: "/downloads/new")
                : self.status(location: "/downloads//new/")
        }

        perform(move, on: harness)
        try await wait { harness.storageAttempts == 1 }
        perform(move, on: harness)
        harness.actions.remove(.keepData, id: selected, expectedScope: harness.scope)
        try await wait { harness.storageReads == 1 }
        XCTAssertEqual(harness.actions.storageProgress(for: selected)?.feedback, .waiting)
        try await idle(harness)

        XCTAssertEqual(harness.storageAttempts, 2)
        XCTAssertEqual(harness.storageReads, 2)
        XCTAssertEqual(harness.removalAttempts, 0)
        let progress = try XCTUnwrap(harness.actions.storageProgress(for: selected))
        XCTAssertEqual(progress.feedback, .completed)
        XCTAssertEqual(progress.status?.location, "/downloads//new/")
    }

    @MainActor
    func testLostReplyBlocksSelectedMutationsAndRefreshRetainsLocationWithoutReplay() async throws {
        let harness = try await Harness()
        harness.submitStorage = { _, _ in .init(outcome: .unconfirmed, baseline: self.status()) }
        perform(move, on: harness)
        try await idle(harness)
        XCTAssertEqual(harness.storageReads, 0)
        XCTAssertEqual(harness.actions.storageProgress(for: selected)?.feedback, .unconfirmed)
        XCTAssertTrue(harness.actions.requiresStorageRefresh(for: selected))

        perform(.recheck, on: harness)
        harness.actions.remove(.keepData, id: selected, expectedScope: harness.scope)
        harness.actions.perform(.pause, id: selected)
        XCTAssertFalse(harness.actions.isRunning)
        XCTAssertFalse(harness.actions.requiresStorageRefresh(for: "other"))
        refresh(harness)
        try await idle(harness)
        XCTAssertTrue(harness.actions.requiresStorageRefresh(for: selected))
        XCTAssertEqual(harness.actions.storageProgress(for: selected)?.status?.location, "/downloads")

        harness.readStorage = { _ in self.status(location: "/downloads/new") }
        refresh(harness)
        try await idle(harness)
        XCTAssertEqual(harness.actions.storageProgress(for: selected)?.feedback, .completed)
        XCTAssertFalse(harness.actions.requiresStorageRefresh(for: selected))
        XCTAssertEqual(harness.storageAttempts, 1)
        XCTAssertEqual(harness.storageReads, 2)
        XCTAssertEqual(harness.removalAttempts, 0)
        XCTAssertEqual(harness.attempts, 0)
    }

    @MainActor
    func testMoveDistinguishesNewErrorFromUnchangedPreflightError() async throws {
        let failure = "Failed to move download folder: Permission denied"
        for oldMessage in [failure, "Prior error"] {
            let harness = try await Harness()
            harness.submitStorage = { _, _ in
                .init(outcome: .unconfirmed, baseline: self.status(state: "Error", message: oldMessage))
            }
            harness.readStorage = { _ in self.status(state: "Error", message: failure) }

            perform(move, on: harness)
            try await idle(harness)
            refresh(harness)
            try await idle(harness)

            let progress = try XCTUnwrap(harness.actions.storageProgress(for: selected))
            if oldMessage == failure {
                XCTAssertEqual(progress.feedback, .unconfirmed)
                XCTAssertFalse(progress.requiresRefresh)
            } else {
                guard case .failed = progress.feedback else { return XCTFail("Expected the new move error") }
            }
        }
    }

    @MainActor
    func testCheckingAcrossRefreshRequiresLaterHealthyOrErrorStatus() async throws {
        for later in ["Seeding", "Error"] {
            let harness = try await Harness()
            harness.submitStorage = { _, _ in .init(outcome: .unconfirmed, baseline: self.status()) }
            perform(.recheck, on: harness)
            try await idle(harness)
            harness.readStorage = { _ in self.status(state: "Checking") }
            refresh(harness)
            try await idle(harness)
            XCTAssertEqual(harness.actions.storageProgress(for: selected)?.seenChecking, true)
            XCTAssertTrue(harness.actions.requiresStorageRefresh(for: selected))

            harness.readStorage = { _ in self.status(state: later, message: "Read failed") }
            refresh(harness)
            try await idle(harness)
            let progress = try XCTUnwrap(harness.actions.storageProgress(for: selected))
            if later == "Seeding" {
                XCTAssertEqual(progress.feedback, .completed)
            } else {
                guard case .failed = progress.feedback else { return XCTFail("Expected the recheck error") }
            }
            XCTAssertEqual(harness.storageAttempts, 1)
        }
    }

    @MainActor
    func testFastAcknowledgedRecheckTimesOutUnconfirmedAndRefreshUnlocks() async throws {
        let harness = try await Harness()
        harness.submitStorage = { _, _ in .init(outcome: .acknowledged, baseline: self.status()) }
        harness.readStorage = { _ in self.status() }
        perform(.recheck, on: harness)
        try await wait(timeout: .seconds(16)) { !harness.actions.isRunning }
        XCTAssertGreaterThan(harness.storageReads, 1)
        XCTAssertEqual(harness.actions.storageProgress(for: selected)?.feedback, .unconfirmed)
        XCTAssertTrue(harness.actions.requiresStorageRefresh(for: selected))
        refresh(harness)
        try await idle(harness)
        let progress = try XCTUnwrap(harness.actions.storageProgress(for: selected))
        XCTAssertEqual(progress.feedback, .unconfirmed)
        XCTAssertFalse(progress.seenChecking)
        XCTAssertFalse(progress.requiresRefresh)
        XCTAssertEqual(harness.storageAttempts, 1)
    }

    @MainActor
    func testAbsentStorageReadMarksInspectorRemoved() async throws {
        let harness = try await Harness()
        harness.submitStorage = { _, _ in .init(outcome: .acknowledged, baseline: self.status()) }
        harness.readStorage = { _ in nil }
        perform(move, on: harness)
        try await idle(harness)
        let observation = try XCTUnwrap(harness.actions.storageObservation(for: selected))
        XCTAssertNil(observation.status)
        XCTAssertNil(harness.actions.storageProgress(for: selected))
    }

    @MainActor
    func testStaleScopeCannotStartOrPublishLateStorageResult() async throws {
        let harness = try await Harness()
        var pending: CheckedContinuation<TorrentStorageStatus?, Never>?
        harness.submitStorage = { _, _ in .init(outcome: .acknowledged, baseline: self.status()) }
        harness.readStorage = { _ in await withCheckedContinuation { pending = $0 } }
        let stale = harness.scope
        perform(move, on: harness)
        try await wait { pending != nil }

        harness.changeRevision()
        harness.actions.connectionDidChange()
        harness.actions.performStorage(.recheck, id: selected, expectedScope: stale)
        XCTAssertFalse(harness.actions.isRunning)
        pending?.resume(returning: status(location: "/downloads/new"))
        await Task.yield()
        XCTAssertNil(harness.actions.storageProgress(for: selected))
        XCTAssertEqual(harness.storageAttempts, 1)
    }

    private func status(state: String = "Seeding", location: String = "/downloads",
                        message: String? = nil) -> TorrentStorageStatus {
        .init(hash: selected, state: state, location: location, progress: 100, message: message, hasMetadata: true)
    }

    @MainActor
    private func perform(_ command: TorrentStorageCommand, on harness: Harness) {
        harness.actions.performStorage(command, id: selected, expectedScope: harness.scope)
    }

    @MainActor
    private func refresh(_ harness: Harness) {
        harness.actions.refreshStorage(id: selected, expectedScope: harness.scope)
    }

    @MainActor
    private func idle(_ harness: Harness) async throws {
        try await wait { !harness.actions.isRunning }
    }

    @MainActor
    private func wait(timeout: Duration = .seconds(4), until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WaitTimeout() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private struct WaitTimeout: Error {}
}
