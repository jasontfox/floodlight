import XCTest
@testable import Floodlight

final class TorrentTransferActionsTests: XCTestCase {
    func testCommandAvailabilityMatchesDelugeState() {
        XCTAssertEqual(TorrentTransferCommand.available(for: "Paused"), .resume)
        for state in ["Downloading", "Seeding", "Queued"] {
            XCTAssertEqual(TorrentTransferCommand.available(for: state), .pause)
        }
        for state in ["Checking", "Moving", "Error", "Unknown", "paused", ""] {
            XCTAssertNil(TorrentTransferCommand.available(for: state))
        }
    }

    @MainActor
    func testBusyHandoffAndDuplicateTapSubmitOnce() async throws {
        let harness = try await Harness()
        harness.submit = { [unowned harness] command, id in
            XCTAssertEqual(command, .pause)
            XCTAssertEqual(id, "selected")
            if harness.attempts == 1 { throw ConnectionStore.StoreError.busy }
            return .acknowledged
        }
        harness.snapshot = { [unowned harness] in harness.result(state: "Paused") }

        harness.actions.perform(.pause, id: "selected")
        XCTAssertTrue(harness.actions.isRunning)
        XCTAssertEqual(harness.actions.pendingID, "selected")
        try await wait { harness.attempts == 1 }
        harness.actions.perform(.pause, id: "other")
        try await idle(harness)

        XCTAssertEqual(harness.attempts, 2)
        XCTAssertEqual(harness.reads, 1)
        XCTAssertNil(harness.actions.pendingID)
        XCTAssertEqual(harness.actions.observation(for: "selected")?.torrent?.state, "Paused")
        XCTAssertEqual(harness.queue.snapshot?.torrents.map(\.state), ["Paused", "Seeding"])
    }

    @MainActor
    func testBusyExpiryRequiresRefreshWithoutReadingOrReplaying() async throws {
        let harness = try await Harness()
        harness.submit = { _, _ in throw ConnectionStore.StoreError.busy }
        harness.snapshot = { [unowned harness] in harness.result(state: "Seeding") }

        harness.actions.perform(.pause, id: "selected")
        try await idle(harness, timeout: .seconds(16))
        XCTAssertGreaterThan(harness.attempts, 1)
        XCTAssertEqual(harness.reads, 0)
        guard case .unsent = harness.actions.feedback(for: "selected") else {
            return XCTFail("Expected unsent after the busy deadline")
        }
        let attempts = harness.attempts
        harness.actions.perform(.pause, id: "selected")
        XCTAssertFalse(harness.actions.isRunning)
        harness.actions.refresh(id: "selected")
        try await idle(harness)

        XCTAssertEqual(harness.attempts, attempts)
        XCTAssertEqual(harness.reads, 1)
        XCTAssertNil(harness.actions.feedback(for: "selected"))
    }

    @MainActor
    func testRejectedUnconfirmedAndUnsentStayHeldUntilSuccessfulRefresh() async throws {
        for outcome in [TorrentTransferOutcome.rejected("Rejected"), .unconfirmed, .unsent("Unsent")] {
            let harness = try await Harness()
            harness.submit = { _, _ in outcome }
            harness.snapshot = { throw DelugeError.unreachable }

            harness.actions.perform(.pause, id: "selected")
            try await idle(harness)
            XCTAssertEqual(harness.reads, 0)
            let feedback = try XCTUnwrap(harness.actions.feedback(for: "selected"))
            harness.actions.perform(.pause, id: "selected")
            XCTAssertFalse(harness.actions.isRunning)
            harness.actions.refresh(id: "selected")
            try await idle(harness)
            XCTAssertEqual(harness.actions.feedback(for: "selected"), feedback)
            XCTAssertEqual(harness.queue.snapshot, harness.result(state: "Seeding"))

            harness.snapshot = { [unowned harness] in harness.result(state: "Seeding") }
            harness.actions.refresh(id: "selected")
            try await idle(harness)
            XCTAssertEqual(harness.attempts, 1)
            XCTAssertEqual(harness.reads, 2)
            XCTAssertNil(harness.actions.feedback(for: "selected"))
            let state = try XCTUnwrap(harness.actions.observation(for: "selected")?.torrent?.state)
            XCTAssertEqual(TorrentTransferCommand.available(for: state), .pause)
        }
    }

    @MainActor
    func testAcknowledgedResumeRechecksUnchangedAndUsesQueuedResult() async throws {
        for eventual in ["Queued", "Paused"] {
            let harness = try await Harness(state: "Paused")
            harness.snapshot = { [unowned harness] in harness.result(state: harness.reads == 1 ? "Paused" : eventual) }

            harness.actions.perform(.resume, id: "selected")
            try await idle(harness)

            XCTAssertEqual(harness.attempts, 1)
            XCTAssertEqual(harness.reads, 2)
            let state = try XCTUnwrap(harness.actions.observation(for: "selected")?.torrent?.state)
            XCTAssertEqual(state, eventual)
            XCTAssertEqual(TorrentTransferCommand.available(for: state), eventual == "Queued" ? .pause : .resume)
        }
    }

    @MainActor
    func testAcknowledgedFollowUpFailureKeepsStateAndRefreshCanRemoveRow() async throws {
        let harness = try await Harness()
        harness.snapshot = { throw DelugeError.unreachable }

        harness.actions.perform(.pause, id: "selected")
        try await idle(harness)
        XCTAssertEqual(harness.actions.feedback(for: "selected"), .refreshRequired)
        XCTAssertEqual(harness.queue.snapshot, harness.result(state: "Seeding"))

        harness.snapshot = { [unowned harness] in harness.result(state: nil) }
        harness.actions.refresh(id: "selected")
        try await idle(harness)

        let observation = try XCTUnwrap(harness.actions.observation(for: "selected"))
        XCTAssertNil(observation.torrent)
        XCTAssertEqual(harness.queue.snapshot?.torrents.map(\.id), ["other"])
        XCTAssertNil(harness.actions.feedback(for: "selected"))
    }

    @MainActor
    func testLateSnapshotForPriorRevisionCannotPublish() async throws {
        let harness = try await Harness()
        let snapshot = SuspendedSnapshot()
        harness.snapshot = { await snapshot.read() }
        harness.actions.perform(.pause, id: "selected")
        try await wait { snapshot.isWaiting }

        harness.changeRevision()
        let currentSnapshot = SuspendedSnapshot()
        harness.snapshot = { await currentSnapshot.read() }
        harness.actions.perform(.pause, id: "other", initialState: "Queued")
        try await wait { currentSnapshot.isWaiting }
        snapshot.finish(with: harness.result(state: "Paused"))
        await Task.yield()

        XCTAssertNil(harness.queue.snapshot)
        XCTAssertNil(harness.actions.observation(for: "selected"))
        XCTAssertNil(harness.actions.feedback(for: "selected"))
        XCTAssertEqual(harness.actions.pendingID, "other")

        currentSnapshot.finish(with: harness.result(state: "Seeding"))
        try await idle(harness)
        XCTAssertEqual(harness.actions.observation(for: "other")?.torrent?.state, "Seeding")
        XCTAssertNil(harness.actions.observation(for: "selected"))
    }

    @MainActor
    func testAcknowledgedRetryKeepsFirstSuccessfulSnapshot() async throws {
        let harness = try await Harness(state: "Paused")
        harness.snapshot = { [unowned harness] in
            if harness.reads == 2 { throw DelugeError.unreachable }
            return harness.result(state: "Paused")
        }

        harness.actions.perform(.resume, id: "selected")
        try await idle(harness)

        XCTAssertEqual(harness.reads, 2)
        XCTAssertEqual(harness.actions.observation(for: "selected")?.torrent?.state, "Paused")
        XCTAssertNil(harness.actions.feedback(for: "selected"))
    }

    @MainActor
    private func idle(_ harness: Harness, timeout: Duration = .seconds(4)) async throws {
        try await wait(timeout: timeout) { !harness.actions.isRunning }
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

@MainActor
final class Harness {
    let queue = TorrentQueueModel()
    private let endpoint: DelugeEndpoint
    private var revision = 1
    private(set) var attempts = 0
    private(set) var reads = 0
    private(set) var removalAttempts = 0
    private(set) var storageAttempts = 0
    private(set) var storageReads = 0
    var submitStorage: @MainActor (TorrentStorageCommand, String) async throws -> TorrentStorageSubmission = {
        _, _ in .init(outcome: .unconfirmed, baseline: nil)
    }
    var readStorage: @MainActor (String) async throws -> TorrentStorageStatus? = { _ in
        throw DelugeError.unreachable
    }
    var scope: TorrentTransferActions.Scope { .init(endpoint: endpoint.baseURL, profileRevision: revision) }
    var submitRemoval: @MainActor (TorrentRemovalChoice, String) async throws -> TorrentTransferOutcome = {
        _, _ in .acknowledged
    }
    var submit: @MainActor (TorrentTransferCommand, String) async throws -> TorrentTransferOutcome = { _, _ in .acknowledged }
    var snapshot: @MainActor () async throws -> TorrentSnapshot = { throw DelugeError.unreachable }

    lazy var actions = TorrentTransferActions(
        queue: queue,
        currentConnection: { [unowned self] in scope },
        submit: { [unowned self] command, id, url, profileRevision in
            XCTAssertEqual(url, endpoint.baseURL)
            XCTAssertEqual(profileRevision, revision)
            attempts += 1
            return try await submit(command, id)
        },
        submitRemoval: { [unowned self] choice, id, url, profileRevision in
            XCTAssertEqual(url, endpoint.baseURL)
            XCTAssertEqual(profileRevision, revision)
            removalAttempts += 1
            return try await submitRemoval(choice, id)
        },
        submitStorage: { [unowned self] command, id, url, profileRevision in
            XCTAssertEqual(url, endpoint.baseURL)
            XCTAssertEqual(profileRevision, revision)
            storageAttempts += 1
            return try await submitStorage(command, id)
        },
        readStorage: { [unowned self] id, url, profileRevision in
            XCTAssertEqual(url, endpoint.baseURL)
            XCTAssertEqual(profileRevision, revision)
            storageReads += 1
            return try await readStorage(id)
        },
        snapshot: { [unowned self] in
            reads += 1
            return try await snapshot()
        }
    )

    init(state: String = "Seeding") async throws {
        endpoint = try DelugeEndpoint("http://example.test:8112")
        queue.setEndpoint(endpoint, profileRevision: revision)
        await queue.refresh { result(state: state) }
    }

    func changeRevision() {
        revision += 1
        queue.setEndpoint(endpoint, profileRevision: revision)
    }

    func result(state: String?) -> TorrentSnapshot {
        var torrents = [torrent("other", state: "Seeding")]
        if let state { torrents.insert(torrent("selected", state: state), at: 0) }
        return TorrentSnapshot(torrents: torrents, downloadRate: nil, uploadRate: nil)
    }

    private func torrent(_ id: String, state: String) -> TorrentStatus {
        TorrentStatus(id: id, name: id, state: state, progress: 42, downloadRate: nil, uploadRate: nil, eta: nil)
    }
}

@MainActor
final class SuspendedSnapshot {
    private var continuation: CheckedContinuation<TorrentSnapshot, Never>?
    var isWaiting: Bool { continuation != nil }

    func read() async -> TorrentSnapshot {
        await withCheckedContinuation { continuation = $0 }
    }

    func finish(with snapshot: TorrentSnapshot) {
        continuation?.resume(returning: snapshot)
        continuation = nil
    }
}
