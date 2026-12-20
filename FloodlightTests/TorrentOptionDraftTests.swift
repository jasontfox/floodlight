import Foundation
import XCTest
@testable import Floodlight

@MainActor
final class TorrentOptionDraftTests: XCTestCase {
    func testStagingRetainsOpeningBaselineAndClearsWhenReturningToConfirmedValue() throws {
        let draft = try makeDraft()
        let first = try XCTUnwrap(draft.beginEdit(.connections, confirmed: .integer(10)))
        XCTAssertFalse(draft.hasEdits)
        draft.stage(.integer(30), from: first, confirmed: .integer(20))
        let reopened = try XCTUnwrap(draft.beginEdit(.connections, confirmed: .integer(20)))
        XCTAssertEqual(reopened.baseline, .integer(10))
        XCTAssertEqual(reopened.value, .integer(30))
        draft.stage(.integer(20), from: reopened, confirmed: .integer(20))
        XCTAssertFalse(draft.hasEdits)
        XCTAssertFalse(draft.canSave)
    }

    func testPreflightConflictReconcilesExternalMatchAndRequiresBothChoicesBeforeResaving() throws {
        let draft = try makeDraft()
        try stage(.connections, baseline: .integer(10), desired: .integer(20), in: draft)
        try stage(.uploadSlots, baseline: .integer(4), desired: .integer(8), in: draft)
        try stage(.downloadSpeed, baseline: .integer(0), desired: .integer(-1), in: draft)

        XCTAssertEqual(draft.startSaving()?.count, 3)
        XCTAssertNil(draft.startSaving())
        XCTAssertNil(draft.beginEdit(.connections, confirmed: .integer(10)))
        draft.discard()
        XCTAssertEqual(draft.edits.count, 3)
        draft.finish(.conflict(["max_connections": .integer(30), "max_upload_slots": .integer(5),
                                "max_download_speed": .integer(-1)]))
        XCTAssertNil(draft.edits[.downloadSpeed])
        XCTAssertEqual(draft.conflicts, [.connections: .integer(30), .uploadSlots: .integer(5)])
        XCTAssertFalse(draft.canSave)

        draft.keepEdit(.connections)
        XCTAssertEqual(draft.edits[.connections]?.baseline, .integer(30))
        XCTAssertEqual(draft.edits[.connections]?.desired, .integer(20))
        XCTAssertFalse(draft.canSave)

        draft.useServerValue(.uploadSlots)
        XCTAssertNil(draft.edits[.uploadSlots])
        XCTAssertTrue(draft.canSave)
        XCTAssertEqual(draft.startSaving()?.count, 1)
    }

    func testPartialRejectionKeepsPendingMismatchUntilSuccessfulRefresh() throws {
        let draft = try makeDraft()
        try stage(.connections, baseline: .integer(10), desired: .integer(20), in: draft)
        try stage(.uploadSlots, baseline: .integer(4), desired: .integer(8), in: draft)
        try stage(.downloadSpeed, baseline: .integer(0), desired: .integer(-1), in: draft)
        XCTAssertNotNil(draft.startSaving())

        draft.finish(.verified(["max_connections": .integer(20), "max_upload_slots": .integer(4)],
                               rejection: "Fixture rejection"))
        XCTAssertNil(draft.edits[.connections])
        XCTAssertEqual(draft.edits.count, 2)
        XCTAssertTrue(draft.requiresRefresh)
        XCTAssertTrue(draft.feedback?.contains("Fixture rejection") == true)

        XCTAssertTrue(draft.startRefreshing())
        draft.refreshFailed()
        XCTAssertTrue(draft.requiresRefresh)
        XCTAssertFalse(draft.canSave)

        XCTAssertTrue(draft.startRefreshing())
        draft.reconcileRefresh(["max_download_speed": .string("bad"), "max_upload_slots": .integer(6)])
        XCTAssertTrue(draft.requiresRefresh)
        XCTAssertEqual(draft.conflicts[.uploadSlots], .integer(6))
        XCTAssertTrue(draft.startRefreshing())
        draft.reconcileRefresh(["max_download_speed": .integer(-1), "max_upload_slots": .integer(6)])
        XCTAssertFalse(draft.requiresRefresh)
        XCTAssertNil(draft.edits[.downloadSpeed])
        XCTAssertFalse(draft.canSave)
        draft.keepEdit(.uploadSlots)
        XCTAssertTrue(draft.canSave)
    }

    func testDiscardRetainsUncertainRecoveryAndRemovalInvalidatesLateCompletion() throws {
        let draft = try makeDraft()
        try stage(.connections, baseline: .integer(10), desired: .integer(20), in: draft)
        XCTAssertNotNil(draft.startSaving())
        draft.finish(.uncertain("Fixture transport error"))
        draft.discard()
        XCTAssertFalse(draft.hasEdits)
        XCTAssertTrue(draft.requiresRefresh)
        XCTAssertNil(draft.beginEdit(.connections, confirmed: .integer(10)))

        XCTAssertTrue(draft.startRefreshing())
        draft.reconcileRefresh(["max_connections": .integer(20)])
        XCTAssertFalse(draft.requiresRefresh)

        try stage(.connections, baseline: .integer(20), desired: .integer(30), in: draft)
        XCTAssertNotNil(draft.startSaving())
        draft.invalidate()
        let removalFeedback = draft.feedback
        draft.finish(.verified(["max_connections": .integer(30)], rejection: nil))
        XCTAssertNotNil(removalFeedback)
        XCTAssertEqual(draft.feedback, removalFeedback)
        XCTAssertFalse(draft.hasEdits)
        XCTAssertNil(draft.beginEdit(.connections, confirmed: .integer(30)))
    }

    func testUnavailableMethodDisablesEditingForThatDraftAndRetainsStagedValues() throws {
        let draft = try makeDraft()
        try stage(.connections, baseline: .integer(10), desired: .integer(20), in: draft)
        XCTAssertNotNil(draft.startSaving())
        draft.finish(.unavailable("Fixture method unavailable"))
        XCTAssertTrue(draft.hasEdits)
        XCTAssertFalse(draft.canSave)
        XCTAssertNil(draft.beginEdit(.uploadSlots, confirmed: .integer(4)))
        XCTAssertEqual(draft.capabilityMessage, "Fixture method unavailable")
        draft.discard()
        XCTAssertFalse(draft.hasEdits)

        let replacement = try makeDraft(revision: 2)
        XCTAssertFalse(replacement.hasEdits)
        XCTAssertNotNil(replacement.beginEdit(.uploadSlots, confirmed: .integer(4)))
    }

    private func makeDraft(revision: Int = 1) throws -> TorrentOptionDraft {
        try TorrentOptionDraft(endpoint: XCTUnwrap(URL(string: "https://fixture.test")),
                               profileRevision: revision, hash: "selected")
    }

    private func stage(_ option: TorrentOption, baseline: TorrentJSON, desired: TorrentJSON,
                       in draft: TorrentOptionDraft) throws {
        let editor = try XCTUnwrap(draft.beginEdit(option, confirmed: baseline))
        draft.stage(desired, from: editor, confirmed: baseline)
    }
}
