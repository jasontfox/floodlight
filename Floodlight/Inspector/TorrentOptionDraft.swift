import Foundation
import Observation

@MainActor
@Observable
final class TorrentOptionDraft {
    struct Editor: Identifiable {
        let option: TorrentOption
        let baseline: TorrentJSON
        let value: TorrentJSON

        var id: TorrentOption { option }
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
        hasEdits && conflicts.isEmpty && !requiresRefresh && canEdit
    }

    private var canEdit: Bool {
        !isSaving && !isRefreshing && !isInvalidated && capabilityMessage == nil
    }

    func beginEdit(_ option: TorrentOption, confirmed: TorrentJSON) -> Editor? {
        guard canEdit, !requiresRefresh, conflicts[option] == nil,
              let confirmed = option.value(from: confirmed) else { return nil }
        let edit = edits[option]
        return Editor(option: option, baseline: edit?.baseline ?? confirmed, value: edit?.desired ?? confirmed)
    }

    func stage(_ desired: TorrentJSON, from editor: Editor, confirmed: TorrentJSON?) {
        let option = editor.option
        guard canEdit, !requiresRefresh, conflicts[option] == nil,
              let desired = option.value(from: desired), desired != .integer(0) else { return }
        let current = confirmed.flatMap { option.value(from: $0) }
        if desired == current {
            edits[option] = nil
        } else {
            edits[option] = TorrentOptionEdit(baseline: editor.baseline, desired: desired)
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
        case .removed:
            invalidate()
        }
    }

    func keepEdit(_ option: TorrentOption) {
        guard let value = conflicts.removeValue(forKey: option), let edit = edits[option] else { return }
        edits[option] = TorrentOptionEdit(baseline: value, desired: edit.desired)
    }

    func useServerValue(_ option: TorrentOption) {
        guard conflicts.removeValue(forKey: option) != nil else { return }
        edits[option] = nil
    }

    func discard() {
        guard !isSaving else { return }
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
        return values[option.rawValue].flatMap { option.value(from: $0) }
    }
}
