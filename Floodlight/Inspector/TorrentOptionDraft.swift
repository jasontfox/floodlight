import Foundation
import Observation

@MainActor
@Observable
final class TorrentOptionDraft {
    struct Editor: Identifiable {
        let option: TorrentOption
        let baseline: TorrentJSON
        let value: TorrentJSON
        fileprivate let confirmed: TorrentJSON
        fileprivate let draftID: UUID

        var id: TorrentOption { option }
    }

    struct RatioRemovalProposal: Identifiable {
        let id = UUID()
        let rule: TorrentRatioRule
        fileprivate let confirmed: TorrentJSON
        fileprivate let edit: TorrentOptionEdit
        fileprivate let resolvesConflict: Bool
    }

    let endpoint: URL
    let profileRevision: Int
    let hash: String

    private(set) var edits: [TorrentOption: TorrentOptionEdit] = [:]
    private(set) var conflicts: [TorrentOption: TorrentJSON] = [:]
    private(set) var feedback: String?
    private(set) var capabilityMessage: String?
    private(set) var isSaving = false
    private(set) var isRefreshing = false
    private(set) var isInvalidated = false
    private(set) var mayHaveApplied = false
    private(set) var ratioRemovalProposal: RatioRemovalProposal?
    private let id = UUID()
    private var recovery: [TorrentOption: TorrentOptionEdit] = [:]

    init(endpoint: URL, profileRevision: Int, hash: String) {
        self.endpoint = endpoint
        self.profileRevision = profileRevision
        self.hash = hash
    }

    var requiresRefresh: Bool { !recovery.isEmpty }
    var hasEdits: Bool { !edits.isEmpty }

    func keepsLastConfirmedValue(for option: TorrentOption) -> Bool {
        mayHaveApplied && recovery[option] != nil
    }
    var canSave: Bool {
        hasEdits && conflicts.isEmpty && canReviewConflicts
    }

    var canReviewConflicts: Bool {
        !isSaving && !isRefreshing && !isInvalidated && !requiresRefresh
            && capabilityMessage == nil && ratioRemovalProposal == nil
    }

    func beginEdit(_ option: TorrentOption, confirmed: TorrentJSON) -> Editor? {
        guard canReviewConflicts, conflicts[option] == nil,
              let confirmed = option.value(from: confirmed) else { return nil }
        let edit = edits[option]
        return Editor(option: option, baseline: edit?.baseline ?? confirmed, value: edit?.desired ?? confirmed,
                      confirmed: confirmed, draftID: id)
    }

    @discardableResult
    func stage(_ desired: TorrentJSON, from editor: Editor, confirmed: TorrentJSON?) -> RatioRemovalProposal? {
        let option = editor.option
        guard canReviewConflicts, conflicts[option] == nil, editor.draftID == id,
              let desired = option.value(from: desired), desired != .integer(0) else { return nil }
        let current = confirmed.flatMap { option.value(from: $0) }
        if option == .ratioRule {
            guard let current, current == editor.confirmed,
                  (edits[option]?.desired ?? current) == editor.value,
                  (edits[option]?.baseline ?? current) == editor.baseline,
                  let baseline = TorrentRatioRule(value: editor.baseline),
                  let proposed = TorrentRatioRule(value: desired) else { return nil }
            let rule = proposed.enabled
                ? proposed
                : TorrentRatioRule(enabled: false, target: baseline.target, remove: baseline.remove)
            if rule.value == editor.value { return nil }
            return proposeRatioRule(rule, baseline: editor.baseline, confirmed: current, resolvesConflict: false)
        }
        setEdit(option, desired: desired, baseline: editor.baseline, confirmed: current)
        return nil
    }

    private func setEdit(_ option: TorrentOption, desired: TorrentJSON, baseline: TorrentJSON, confirmed: TorrentJSON?) {
        if desired == confirmed {
            edits[option] = nil
        } else {
            edits[option] = TorrentOptionEdit(baseline: baseline, desired: desired)
        }
        feedback = nil
    }

    func startSaving() -> [TorrentOption: TorrentOptionEdit]? {
        guard canSave else { return nil }
        isSaving = true
        feedback = nil
        return edits
    }

    func finish(_ result: TorrentOptionResult) {
        guard isSaving, !isInvalidated else { return }
        if case .removedAfterSubmission = result {
            invalidate()
            return
        }
        isSaving = false
        switch result {
        case .conflict(let values):
            reconcile(values)
            if conflicts.isEmpty {
                feedback = hasEdits
                    ? String(localized: "Deluge already has some entered values. Save to apply the remaining changes.")
                    : String(localized: "Deluge already has the entered values.")
            } else {
                feedback = String(localized: "Deluge changed one or more options. Review the changes before saving.")
            }
        case .invalidPreflight(let values, let reason):
            reconcile(values)
            recovery = edits.filter { option, _ in
                confirmedValue(for: option, in: values) == nil
            }
            feedback = reason
        case .verified(let values, let rejection):
            let submitted = edits
            reconcile(values)
            recovery = submitted.filter { edits[$0.key] != nil }
            mayHaveApplied = requiresRefresh
            if let rejection {
                feedback = requiresRefresh
                    ? String(localized: "Deluge rejected the request: \(rejection) Refresh to verify the remaining options.")
                    : String(localized: "All requested options were verified. Deluge reported an error: \(rejection)")
            } else if requiresRefresh {
                feedback = String(localized: "Some options could not be verified. Refresh to check what Deluge applied.")
            } else {
                feedback = String(localized: "Options saved and verified.")
            }
        case .unsent(let reason):
            feedback = reason
        case .unavailable(let reason):
            capabilityMessage = reason
            feedback = nil
        case .uncertain(let reason):
            mayHaveApplied = true
            recovery = edits
            feedback = reason
        case .removed, .removedAfterSubmission:
            invalidate()
        }
    }

    @discardableResult
    func keepEdit(_ option: TorrentOption) -> RatioRemovalProposal? {
        guard canReviewConflicts, let value = conflicts[option], let edit = edits[option] else { return nil }
        if option == .ratioRule, let rule = TorrentRatioRule(value: edit.desired) {
            return proposeRatioRule(rule, baseline: value, confirmed: value, resolvesConflict: true)
        }
        conflicts[option] = nil
        edits[option] = TorrentOptionEdit(baseline: value, desired: edit.desired)
        return nil
    }

    private func proposeRatioRule(
        _ rule: TorrentRatioRule, baseline: TorrentJSON, confirmed: TorrentJSON, resolvesConflict: Bool
    ) -> RatioRemovalProposal? {
        if rule.enabled && rule.remove && rule.value != confirmed {
            let proposal = RatioRemovalProposal(
                rule: rule, confirmed: confirmed, edit: .init(baseline: baseline, desired: rule.value),
                resolvesConflict: resolvesConflict
            )
            ratioRemovalProposal = proposal
            return proposal
        }
        if resolvesConflict { conflicts[.ratioRule] = nil }
        setEdit(.ratioRule, desired: rule.value, baseline: baseline, confirmed: confirmed)
        return nil
    }

    func confirmRatioRemoval(_ proposal: RatioRemovalProposal, confirmed: TorrentJSON?) {
        guard ratioRemovalProposal?.id == proposal.id else { return }
        ratioRemovalProposal = nil
        guard canReviewConflicts, confirmed == proposal.confirmed else { return }
        if proposal.resolvesConflict {
            guard conflicts[.ratioRule] == proposal.confirmed else { return }
            conflicts[.ratioRule] = nil
        }
        setEdit(.ratioRule, desired: proposal.edit.desired, baseline: proposal.edit.baseline, confirmed: confirmed)
    }

    func cancelRatioRemoval(_ proposal: RatioRemovalProposal) {
        if ratioRemovalProposal?.id == proposal.id { ratioRemovalProposal = nil }
    }

    func useServerValue(_ option: TorrentOption) {
        guard canReviewConflicts, conflicts.removeValue(forKey: option) != nil else { return }
        edits[option] = nil
    }

    func discard() {
        guard !isSaving else { return }
        ratioRemovalProposal = nil
        edits.removeAll()
        conflicts.removeAll()
        if !mayHaveApplied { recovery.removeAll() }
        if !requiresRefresh { feedback = nil }
    }

    func startRefreshing() -> Bool {
        guard requiresRefresh, !isSaving, !isRefreshing, !isInvalidated else { return false }
        isRefreshing = true
        return true
    }

    func reconcileRefresh(_ values: [String: TorrentJSON]) {
        guard requiresRefresh, !isInvalidated else { return }
        isRefreshing = false
        reconcile(values)
        let verified = recovery.allSatisfy { option, edit in
            confirmedValue(for: option, in: values) == edit.desired
        }
        guard recovery.keys.allSatisfy({ option in
            confirmedValue(for: option, in: values) != nil
        }) else {
            feedback = String(localized: "Some options are still unavailable. Refresh to try again.")
            return
        }
        recovery.removeAll()
        mayHaveApplied = false
        if !conflicts.isEmpty {
            feedback = String(localized: "Review the changes Deluge reported before saving.")
        } else if verified && !hasEdits {
            feedback = String(localized: "Options verified.")
        } else {
            feedback = String(localized: "Options refreshed from Deluge.")
        }
    }

    func refreshFailed() {
        guard isRefreshing else { return }
        isRefreshing = false
        feedback = String(localized: "Could not refresh options.")
    }

    func invalidate() {
        guard !isInvalidated else { return }
        let shouldReport = isSaving || mayHaveApplied
        isInvalidated = true
        isSaving = false
        isRefreshing = false
        discard()
        recovery.removeAll()
        mayHaveApplied = false
        capabilityMessage = nil
        feedback = shouldReport ? String(localized: "Submitted changes could not be verified.") : nil
    }

    private func reconcile(_ values: [String: TorrentJSON]) {
        for (option, edit) in edits {
            guard let value = confirmedValue(for: option, in: values) else { continue }
            if value == edit.desired {
                edits[option] = nil
                conflicts[option] = nil
            } else {
                conflicts[option] = value == edit.baseline ? nil : value
            }
        }
    }

    private func confirmedValue(for option: TorrentOption, in values: [String: TorrentJSON]) -> TorrentJSON? {
        guard option.dependencySatisfied(in: values) else { return nil }
        return option.reported(in: values)
    }
}
