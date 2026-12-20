import Foundation
import XCTest
@testable import Floodlight

@MainActor
final class TorrentOptionDraftTests: XCTestCase {
    func testSwitchToggleBackRemovesOnlyThatEdit() throws {
        let draft = try makeDraft()
        try stage(.connections, baseline: .integer(10), desired: .integer(20), in: draft)
        try stage(.autoManaged, baseline: .bool(true), desired: .bool(false), in: draft)

        let editor = try XCTUnwrap(draft.beginEdit(.autoManaged, confirmed: .bool(true)))
        XCTAssertEqual(editor.value, .bool(false))
        draft.stage(.bool(true), from: editor, confirmed: .bool(true))
        XCTAssertNil(draft.edits[.autoManaged])
        XCTAssertEqual(draft.startSaving(), [.connections: .init(baseline: .integer(10), desired: .integer(20))])
    }

    func testFirstLastRecoveryRequiresMetadataEvenWhenServerValueMatches() throws {
        let draft = try makeDraft()
        try stage(.prioritizeFirstLast, baseline: .bool(false), desired: .bool(true), in: draft)
        try stage(.connections, baseline: .integer(10), desired: .integer(20), in: draft)
        XCTAssertNotNil(draft.startSaving())

        let values: [String: TorrentJSON] = ["prioritize_first_last_pieces": .bool(true),
                                             "max_connections": .integer(10)]
        draft.finish(.invalidPreflight(values, reason: "Missing metadata"))
        XCTAssertEqual(draft.edits[.prioritizeFirstLast]?.desired, .bool(true))
        XCTAssertTrue(draft.requiresRefresh)
        XCTAssertFalse(draft.canSave)
        XCTAssertNil(draft.capabilityMessage)

        XCTAssertTrue(draft.startRefreshing())
        draft.reconcileRefresh(values.merging(["num_pieces": .integer(0)]) { _, new in new })
        XCTAssertEqual(draft.edits[.prioritizeFirstLast]?.desired, .bool(true))
        XCTAssertTrue(draft.requiresRefresh)

        XCTAssertTrue(draft.startRefreshing())
        draft.reconcileRefresh(values.merging(["num_pieces": .integer(8)]) { _, new in new })
        XCTAssertNil(draft.edits[.prioritizeFirstLast])
        XCTAssertFalse(draft.requiresRefresh)
        XCTAssertTrue(draft.canSave)
    }

    func testMixedConflictClearsSwitchAlreadySetAndBlocksLimitUntilReviewed() throws {
        let draft = try makeDraft()
        try stage(.sequentialDownload, baseline: .bool(true), desired: .bool(false), in: draft)
        try stage(.connections, baseline: .integer(10), desired: .integer(20), in: draft)
        XCTAssertNotNil(draft.startSaving())

        draft.finish(.conflict(["sequential_download": .bool(false), "max_connections": .integer(30)]))
        XCTAssertNil(draft.edits[.sequentialDownload])
        XCTAssertEqual(draft.conflicts, [.connections: .integer(30)])
        XCTAssertEqual(draft.feedback, "Deluge changed one or more options. Review the changes before saving.")
        XCTAssertFalse(draft.canSave)
        draft.keepEdit(.connections)
        XCTAssertTrue(draft.canSave)
    }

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
        XCTAssertEqual(draft.feedback, "Deluge rejected the request: Fixture rejection Refresh to verify the remaining options.")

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

    func testDormantRemoveNeedsConfirmationAndCancelPreservesPriorDraft() throws {
        let draft = try makeDraft()
        let dormant = TorrentRatioRule(enabled: false, target: 2, remove: true)
        let enabled = TorrentRatioRule(enabled: true, target: 2, remove: true)
        try stage(.superSeeding, baseline: .bool(false), desired: .bool(true), in: draft)
        let editor = try XCTUnwrap(draft.beginEdit(.ratioRule, confirmed: dormant.value))
        let proposal = try XCTUnwrap(draft.stage(enabled.value, from: editor, confirmed: dormant.value))
        XCTAssertEqual(proposal.rule, enabled)
        XCTAssertNil(draft.edits[.ratioRule])
        draft.cancelRatioRemoval(proposal)
        draft.confirmRatioRemoval(proposal, confirmed: dormant.value)
        XCTAssertEqual(draft.edits.keys.sorted { $0.rawValue < $1.rawValue }, [.superSeeding])

        let renewed = try XCTUnwrap(draft.stage(enabled.value, from: editor, confirmed: dormant.value))
        draft.confirmRatioRemoval(renewed, confirmed: dormant.value)
        XCTAssertEqual(draft.edits[.ratioRule], .init(baseline: dormant.value, desired: enabled.value))

        let changed = TorrentRatioRule(enabled: true, target: 3, remove: true)
        let reopened = try XCTUnwrap(draft.beginEdit(.ratioRule, confirmed: dormant.value))
        let changeProposal = try XCTUnwrap(draft.stage(changed.value, from: reopened, confirmed: dormant.value))
        draft.cancelRatioRemoval(changeProposal)
        XCTAssertEqual(draft.edits[.ratioRule]?.desired, enabled.value)
    }

    func testDisablingRatioRuleRestoresDormantTargetAndAction() throws {
        let draft = try makeDraft()
        let baseline = TorrentRatioRule(enabled: true, target: 2, remove: true)
        let edited = TorrentRatioRule(enabled: true, target: 3, remove: false)
        let expected = TorrentRatioRule(enabled: false, target: 2, remove: true)
        try stage(.ratioRule, baseline: baseline.value, desired: edited.value, in: draft)
        let editor = try XCTUnwrap(draft.beginEdit(.ratioRule, confirmed: baseline.value))
        let disabled = TorrentRatioRule(enabled: false, target: edited.target, remove: edited.remove)
        XCTAssertNil(draft.stage(disabled.value, from: editor, confirmed: baseline.value))
        XCTAssertEqual(draft.edits[.ratioRule], .init(baseline: baseline.value, desired: expected.value))
    }

    func testPartialRatioReadbackBlocksReplayAndConflictChoicesKeepWholeTuple() throws {
        let draft = try makeDraft()
        let baseline = TorrentRatioRule(enabled: false, target: 2, remove: true)
        let desired = TorrentRatioRule(enabled: true, target: 2, remove: true)
        let current = TorrentRatioRule(enabled: false, target: 3, remove: true)
        let editor = try XCTUnwrap(draft.beginEdit(.ratioRule, confirmed: baseline.value))
        let proposal = try XCTUnwrap(draft.stage(desired.value, from: editor, confirmed: baseline.value))
        draft.confirmRatioRemoval(proposal, confirmed: baseline.value)
        try stage(.connections, baseline: .integer(10), desired: .integer(20), in: draft)
        XCTAssertNotNil(draft.startSaving())

        draft.finish(.verified(["stop_at_ratio": .bool(true), "remove_at_ratio": .bool(true),
                                "max_connections": .integer(20)], rejection: nil))
        XCTAssertNil(draft.edits[.connections])
        XCTAssertEqual(draft.edits[.ratioRule]?.desired, desired.value)
        XCTAssertTrue(draft.requiresRefresh)
        XCTAssertNil(draft.startSaving())

        XCTAssertTrue(draft.startRefreshing())
        draft.reconcileRefresh(["stop_at_ratio": .bool(false), "stop_ratio": .number(3), "remove_at_ratio": .bool(true)])
        XCTAssertEqual(draft.conflicts[.ratioRule], current.value)
        let keep = try XCTUnwrap(draft.keepEdit(.ratioRule))
        draft.cancelRatioRemoval(keep)
        XCTAssertEqual(draft.conflicts[.ratioRule], current.value)
        XCTAssertFalse(draft.canSave)

        let renewed = try XCTUnwrap(draft.keepEdit(.ratioRule))
        draft.confirmRatioRemoval(renewed, confirmed: current.value)
        XCTAssertEqual(draft.edits[.ratioRule], .init(baseline: current.value, desired: desired.value))
        XCTAssertNotNil(draft.startSaving())

        draft.finish(.conflict(["stop_at_ratio": .bool(false), "stop_ratio": .number(4), "remove_at_ratio": .bool(true)]))
        draft.useServerValue(.ratioRule)
        XCTAssertNil(draft.edits[.ratioRule])
        XCTAssertNil(draft.conflicts[.ratioRule])
    }

    func testRatioRemovalApprovalCannotCrossSelectionOrSurviveInvalidation() throws {
        let first = try makeDraft()
        let next = try makeDraft(revision: 2)
        let baseline = TorrentRatioRule(enabled: false, target: 0, remove: true).value
        let desired = TorrentRatioRule(enabled: true, target: 0, remove: true).value
        let editor = try XCTUnwrap(first.beginEdit(.ratioRule, confirmed: baseline))
        let proposal = try XCTUnwrap(first.stage(desired, from: editor, confirmed: baseline))
        next.confirmRatioRemoval(proposal, confirmed: baseline)
        XCTAssertFalse(next.hasEdits)
        first.invalidate()
        first.confirmRatioRemoval(proposal, confirmed: baseline)
        XCTAssertFalse(first.hasEdits)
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
