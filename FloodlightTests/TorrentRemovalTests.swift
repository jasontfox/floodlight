import XCTest
@testable import Floodlight

@MainActor
final class TorrentRemovalTests: XCTestCase {
    func testAcknowledgedRemovalSharesPendingActionAndPublishesAbsence() async throws {
        for choice in [TorrentRemovalChoice.keepData, .deleteData] {
            let harness = try await Harness()
            let read = SuspendedSnapshot()
            harness.queue.filter = .paused
            harness.submitRemoval = { submittedChoice, id in
                XCTAssertEqual(submittedChoice, choice)
                XCTAssertEqual(id, "selected")
                return .acknowledged
            }
            harness.snapshot = { await read.read() }

            harness.actions.remove(choice, id: "selected", expectedScope: harness.scope)
            XCTAssertEqual(harness.actions.pendingID, "selected")
            try await wait { read.isWaiting }
            harness.actions.perform(.pause, id: "other")
            harness.actions.remove(choice, id: "selected", expectedScope: harness.scope)
            let loaded = harness.result(state: nil)
            read.finish(with: loaded)
            try await idle(harness)

            XCTAssertEqual(harness.attempts, 0)
            XCTAssertEqual(harness.removalAttempts, 1)
            XCTAssertEqual(harness.reads, 1)
            XCTAssertEqual(harness.queue.filter, .paused)
            XCTAssertEqual(harness.queue.snapshot, loaded)
            XCTAssertEqual(harness.actions.removalObservation?.id, "selected")
            XCTAssertEqual(harness.actions.removalObservation?.scope, harness.scope)
            XCTAssertNil(harness.actions.removalFeedback(for: "selected"))
            if choice == .deleteData {
                XCTAssertEqual(harness.actions.removalNotice, .deleteRequested)
                harness.actions.dismissRemovalNotice()
            }
            XCTAssertNil(harness.actions.removalNotice)
        }
    }

    func testAcknowledgementTrustsReaddedRowAndAcceptsNewConfirmation() async throws {
        let harness = try await Harness()
        harness.queue.filter = .paused
        harness.snapshot = { [unowned harness] in harness.result(state: "Downloading") }

        harness.actions.remove(.keepData, id: "selected", expectedScope: harness.scope)
        try await idle(harness)
        XCTAssertEqual(harness.reads, 1)
        XCTAssertEqual(harness.actions.removalFeedback(for: "selected"), .stillListed)
        XCTAssertEqual(harness.actions.observation(for: "selected")?.torrent?.state, "Downloading")
        XCTAssertTrue(harness.queue.visibleTorrents.isEmpty)
        XCTAssertNil(harness.actions.removalObservation)
        XCTAssertFalse(harness.actions.requiresRemovalRefresh(for: "selected"))

        harness.snapshot = { [unowned harness] in harness.result(state: nil) }
        harness.actions.remove(.keepData, id: "selected", expectedScope: harness.scope)
        try await idle(harness)
        XCTAssertEqual(harness.removalAttempts, 2)
        XCTAssertEqual(harness.reads, 2)
        XCTAssertEqual(harness.actions.removalObservation?.id, "selected")
    }

    func testLostReplyRequiresSuccessfulReadBeforeAnotherAction() async throws {
        for selectedState in [nil, "Downloading"] as [String?] {
            let harness = try await Harness()
            harness.submitRemoval = { _, _ in .unconfirmed }

            harness.actions.remove(.deleteData, id: "selected", expectedScope: harness.scope)
            try await idle(harness)
            XCTAssertEqual(harness.reads, 0)
            XCTAssertEqual(harness.actions.removalFeedback(for: "selected"), .unconfirmed)
            XCTAssertTrue(harness.actions.requiresRemovalRefresh(for: "selected"))
            harness.actions.remove(.deleteData, id: "selected", expectedScope: harness.scope)
            harness.actions.perform(.pause, id: "selected")
            XCTAssertFalse(harness.actions.isRunning)

            harness.actions.refreshRemoval(id: "selected", expectedScope: harness.scope)
            try await idle(harness)
            XCTAssertEqual(harness.actions.removalFeedback(for: "selected"), .unconfirmed)
            XCTAssertEqual(harness.queue.snapshot, harness.result(state: "Seeding"))
            XCTAssertNil(harness.actions.removalNotice)

            harness.snapshot = { [unowned harness] in harness.result(state: selectedState) }
            harness.actions.refreshRemoval(id: "selected", expectedScope: harness.scope)
            try await idle(harness)
            XCTAssertEqual(harness.reads, 2)
            XCTAssertEqual(harness.attempts, 0)
            XCTAssertEqual(harness.removalAttempts, 1)
            XCTAssertNil(harness.actions.removalFeedback(for: "selected"))
            XCTAssertEqual(harness.queue.snapshot, harness.result(state: selectedState))
            if selectedState == nil {
                XCTAssertEqual(harness.actions.removalNotice, .deletionUnconfirmed)
                XCTAssertEqual(harness.actions.removalObservation?.id, "selected")
            } else {
                XCTAssertNil(harness.actions.removalNotice)
                XCTAssertNil(harness.actions.removalObservation)
                XCTAssertEqual(harness.actions.observation(for: "selected")?.torrent?.state, selectedState)
            }
        }
    }

    func testQueuePollKeepsUnconfirmedRemovalReachableUntilExplicitRefresh() async throws {
        let harness = try await Harness()
        harness.submitRemoval = { _, _ in .unconfirmed }

        harness.actions.remove(.deleteData, id: "selected", expectedScope: harness.scope)
        try await idle(harness)
        let absent = harness.result(state: nil)
        await harness.queue.refresh { absent }

        XCTAssertEqual(harness.queue.snapshot, absent)
        XCTAssertEqual(Set(harness.queue.visibleTorrents.map(\.id)), ["other", "selected"])
        XCTAssertEqual(harness.actions.removalFeedback(for: "selected"), .unconfirmed)
        XCTAssertNil(harness.actions.removalNotice)

        harness.snapshot = { absent }
        harness.actions.refreshRemoval(id: "selected", expectedScope: harness.scope)
        try await idle(harness)
        XCTAssertEqual(harness.queue.visibleTorrents.map(\.id), ["other"])
        XCTAssertEqual(harness.actions.removalNotice, .deletionUnconfirmed)
        XCTAssertEqual(harness.removalAttempts, 1)
    }

    func testUnsentAndRejectedDeletionNeverClaimDeletionWasRequested() async throws {
        for (outcome, feedback) in [
            (TorrentTransferOutcome.unsent("Busy"), TorrentTransferActions.RemovalFeedback.unsent("Busy")),
            (.rejected("Refused"), .rejected("Refused"))
        ] {
            let harness = try await Harness()
            harness.submitRemoval = { _, _ in outcome }
            harness.snapshot = { [unowned harness] in harness.result(state: nil) }

            harness.actions.remove(.deleteData, id: "selected", expectedScope: harness.scope)
            try await idle(harness)
            XCTAssertEqual(harness.actions.removalFeedback(for: "selected"), feedback)
            XCTAssertEqual(harness.reads, 0)

            harness.actions.refreshRemoval(id: "selected", expectedScope: harness.scope)
            try await idle(harness)
            XCTAssertNil(harness.actions.removalNotice)
            XCTAssertEqual(harness.actions.removalObservation?.id, "selected")
            XCTAssertEqual(harness.removalAttempts, 1)
        }
    }

    func testAcknowledgedFollowUpFailureCanBeRecoveredWithReadOnlyRefresh() async throws {
        let harness = try await Harness()
        harness.actions.remove(.deleteData, id: "selected", expectedScope: harness.scope)
        try await idle(harness)
        XCTAssertEqual(harness.reads, 1)
        XCTAssertEqual(harness.actions.removalFeedback(for: "selected"), .refreshRequired)
        XCTAssertEqual(harness.queue.snapshot, harness.result(state: "Seeding"))

        harness.snapshot = { [unowned harness] in harness.result(state: nil) }
        harness.actions.refreshRemoval(id: "selected", expectedScope: harness.scope)
        try await idle(harness)
        XCTAssertEqual(harness.reads, 2)
        XCTAssertEqual(harness.removalAttempts, 1)
        XCTAssertEqual(harness.actions.removalNotice, .deleteRequested)

        harness.changeRevision()
        harness.actions.connectionDidChange()
        XCTAssertNil(harness.actions.removalNotice)
        XCTAssertNil(harness.actions.removalObservation)
    }

    func testStaleConfirmationAndLateRefreshCannotPublishAcrossProfiles() async throws {
        let harness = try await Harness()
        let stale = harness.scope
        harness.changeRevision()
        harness.actions.remove(.deleteData, id: "selected", expectedScope: stale)
        XCTAssertFalse(harness.actions.isRunning)
        XCTAssertEqual(harness.removalAttempts, 0)

        harness.submitRemoval = { _, _ in .unconfirmed }
        harness.actions.remove(.deleteData, id: "selected", expectedScope: harness.scope)
        try await idle(harness)
        let late = SuspendedSnapshot()
        harness.snapshot = { await late.read() }
        harness.actions.refreshRemoval(id: "selected", expectedScope: harness.scope)
        try await wait { late.isWaiting }

        harness.changeRevision()
        harness.actions.connectionDidChange()
        let current = SuspendedSnapshot()
        harness.snapshot = { await current.read() }
        harness.submitRemoval = { _, _ in .acknowledged }
        harness.actions.remove(.keepData, id: "other", expectedScope: harness.scope)
        do {
            try await wait { current.isWaiting }
        } catch {
            late.finish(with: harness.result(state: nil))
            throw error
        }
        late.finish(with: harness.result(state: nil))
        await Task.yield()

        XCTAssertEqual(harness.actions.pendingID, "other")
        XCTAssertNil(harness.queue.snapshot)
        XCTAssertNil(harness.actions.removalNotice)
        XCTAssertNil(harness.actions.removalObservation)
        XCTAssertNil(harness.actions.removalFeedback(for: "selected"))
        current.finish(with: harness.result(state: "Downloading"))
        try await idle(harness)
        XCTAssertEqual(harness.actions.removalFeedback(for: "other"), .stillListed)
        XCTAssertEqual(harness.removalAttempts, 2)
    }

    private func idle(_ harness: Harness) async throws {
        try await wait { !harness.actions.isRunning }
    }

    private func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WaitTimeout() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private struct WaitTimeout: Error {}
}
