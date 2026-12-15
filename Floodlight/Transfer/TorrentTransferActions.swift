import Foundation
import Observation

@MainActor
@Observable
final class TorrentTransferActions {
    struct Scope: Equatable {
        let endpoint: URL
        let profileRevision: Int
    }

    enum Feedback: Equatable {
        case unsent(String)
        case rejected(String)
        case unconfirmed
        case refreshRequired
    }

    enum RemovalFeedback: Equatable {
        case unsent(String)
        case rejected(String)
        case unconfirmed
        case refreshRequired
        case stillListed
    }

    enum RemovalNotice: Equatable {
        case deleteRequested
        case deletionUnconfirmed
    }

    struct RemovalObservation: Equatable {
        let revision = UUID()
        let id: String
        let scope: Scope
    }

    struct TransferObservation: Equatable {
        let revision = UUID()
        let torrent: TorrentStatus?
    }

    private struct Operation: Equatable {
        let token = UUID()
        let scope: Scope
        let id: String
        let isRemoval: Bool
    }

    private struct TrackedRemoval {
        let feedback: RemovalFeedback
        var absentNotice: RemovalNotice? = nil
    }

    private let queue: TorrentQueueModel
    private let currentConnection: () -> Scope?
    private let submit: (TorrentTransferCommand, String, URL, Int) async throws -> TorrentTransferOutcome
    private let submitRemoval: (TorrentRemovalChoice, String, URL, Int) async throws -> TorrentTransferOutcome
    private let snapshot: () async throws -> TorrentSnapshot

    private var scope: Scope?
    private var operation: Operation?
    private var task: Task<Void, Never>?
    private var feedbackByID: [String: Feedback] = [:]
    private var observations: [String: TransferObservation] = [:]

    private var removals: [String: TrackedRemoval] = [:]
    private var removalResult: RemovalObservation?
    private var notice: RemovalNotice?

    var removalObservation: RemovalObservation? {
        scope == currentConnection() ? removalResult : nil
    }

    var removalNotice: RemovalNotice? {
        scope == currentConnection() ? notice : nil
    }

    var pendingID: String? {
        guard let operation, operation.scope == currentConnection() else { return nil }
        return operation.id
    }

    var isRunning: Bool { pendingID != nil }

    init(
        queue: TorrentQueueModel,
        currentConnection: @escaping () -> Scope?,
        submit: @escaping (TorrentTransferCommand, String, URL, Int) async throws -> TorrentTransferOutcome,
        submitRemoval: @escaping (TorrentRemovalChoice, String, URL, Int) async throws -> TorrentTransferOutcome,
        snapshot: @escaping () async throws -> TorrentSnapshot
    ) {
        self.queue = queue
        self.currentConnection = currentConnection
        self.submit = submit
        self.submitRemoval = submitRemoval
        self.snapshot = snapshot
    }

    func feedback(for id: String) -> Feedback? {
        guard scope == currentConnection() else { return nil }
        return feedbackByID[id]
    }

    func observation(for id: String) -> TransferObservation? {
        guard scope == currentConnection() else { return nil }
        return observations[id]
    }

    func removalFeedback(for id: String) -> RemovalFeedback? {
        guard scope == currentConnection() else { return nil }
        return removals[id]?.feedback
    }

    func requiresRemovalRefresh(for id: String) -> Bool {
        guard let feedback = removalFeedback(for: id) else { return false }
        return feedback != .stillListed
    }

    func isRemoving(id: String) -> Bool {
        pendingID == id && operation?.isRemoval == true
    }

    func matchesCurrentScope(_ scope: Scope) -> Bool {
        scope == currentConnection()
    }

    func dismissRemovalNotice() {
        notice = nil
    }

    func connectionDidChange() {
        let current = currentConnection()
        guard current != scope else { return }
        task?.cancel()
        task = nil
        operation = nil
        scope = current
        feedbackByID.removeAll()
        observations.removeAll()
        removals.removeAll()
        removalResult = nil
        notice = nil
    }

    func perform(_ command: TorrentTransferCommand, id: String) {
        let state = queue.snapshot?.torrents.first { $0.id == id }?.state
        perform(command, id: id, initialState: state)
    }

    func perform(
        _ command: TorrentTransferCommand,
        id: String,
        initialState: String?,
        expectedScope: Scope? = nil
    ) {
        guard feedback(for: id) == nil, !requiresRemovalRefresh(for: id),
              let operation = begin(id: id, expectedScope: expectedScope) else { return }
        task = Task { [weak self] in
            guard let self else { return }
            defer { finish(operation) }
            do {
                let outcome = try await submitWhenReady(operation) { id, endpoint, revision in
                    try await self.submit(command, id, endpoint, revision)
                }
                try checkCurrent(operation)
                switch outcome {
                case .acknowledged:
                    feedbackByID[id] = .refreshRequired
                    try await refresh(operation, initialState: initialState)
                case .unsent(let message):
                    feedbackByID[id] = .unsent(message)
                case .rejected(let message):
                    feedbackByID[id] = .rejected(message)
                case .unconfirmed:
                    feedbackByID[id] = .unconfirmed
                }
            } catch {
                // Retain feedback when the acknowledged command's follow-up fails.
            }
        }
    }

    func refresh(id: String, expectedScope: Scope? = nil) {
        guard feedback(for: id) != nil, !requiresRemovalRefresh(for: id),
              let operation = begin(id: id, expectedScope: expectedScope) else { return }
        task = Task { [weak self] in
            guard let self else { return }
            defer { finish(operation) }
            try? await refresh(operation, initialState: nil)
        }
    }

    func remove(_ choice: TorrentRemovalChoice, id: String, expectedScope: Scope) {
        guard !requiresRemovalRefresh(for: id),
              let operation = begin(id: id, expectedScope: expectedScope, isRemoval: true) else { return }
        removals[id] = nil
        queue.retainRemovalRow(id: id)
        task = Task { [weak self] in
            guard let self else { return }
            defer { finish(operation) }
            do {
                let outcome = try await submitWhenReady(operation) { id, endpoint, revision in
                    try await self.submitRemoval(choice, id, endpoint, revision)
                }
                try checkCurrent(operation)
                switch outcome {
                case .acknowledged:
                    let removal = TrackedRemoval(
                        feedback: .refreshRequired,
                        absentNotice: choice == .deleteData ? .deleteRequested : nil
                    )
                    removals[id] = removal
                    try await readRemoval(operation, removal: removal)
                case .unsent(let message):
                    removals[id] = TrackedRemoval(feedback: .unsent(message))
                case .rejected(let message):
                    removals[id] = TrackedRemoval(feedback: .rejected(message))
                case .unconfirmed:
                    removals[id] = TrackedRemoval(
                        feedback: .unconfirmed,
                        absentNotice: choice == .deleteData ? .deletionUnconfirmed : nil
                    )
                }
            } catch {
                // Keep the recorded feedback if the follow-up read fails.
            }
        }
    }

    func refreshRemoval(id: String, expectedScope: Scope) {
        guard requiresRemovalRefresh(for: id), let removal = removals[id],
              let operation = begin(id: id, expectedScope: expectedScope, isRemoval: true) else { return }
        task = Task { [weak self] in
            guard let self else { return }
            defer { finish(operation) }
            try? await readRemoval(operation, removal: removal)
        }
    }

    private func begin(id: String, expectedScope: Scope?, isRemoval: Bool = false) -> Operation? {
        connectionDidChange()
        guard let scope, expectedScope == nil || scope == expectedScope,
              queue.matches(scope), operation == nil, !id.isEmpty else { return nil }
        let operation = Operation(scope: scope, id: id, isRemoval: isRemoval)
        self.operation = operation
        queue.invalidateRefresh()
        return operation
    }

    private func finish(_ operation: Operation) {
        guard operation == self.operation else { return }
        if currentConnection() != operation.scope {
            connectionDidChange()
        } else {
            self.operation = nil
            task = nil
        }
    }

    private func checkCurrent(_ operation: Operation) throws {
        try Task.checkCancellation()
        guard operation == self.operation, operation.scope == currentConnection() else {
            throw CancellationError()
        }
    }

    private func submitWhenReady(
        _ operation: Operation,
        submit: (String, URL, Int) async throws -> TorrentTransferOutcome
    ) async throws -> TorrentTransferOutcome {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(13)
        while true {
            try checkCurrent(operation)
            guard clock.now < deadline else {
                return .unsent(String(localized: "Deluge remained busy."))
            }
            do {
                return try await submit(operation.id, operation.scope.endpoint, operation.scope.profileRevision)
            } catch ConnectionStore.StoreError.busy {
                try checkCurrent(operation)
                try await clock.sleep(until: min(deadline, clock.now + .milliseconds(150)))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try checkCurrent(operation)
                return .unsent(ConnectionStore.message(for: error))
            }
        }
    }

    private func readRemoval(_ operation: Operation, removal: TrackedRemoval) async throws {
        try checkCurrent(operation)
        let loaded = try await snapshot()
        try checkCurrent(operation)
        let id = operation.id
        guard queue.applyTransferSnapshot(loaded, scope: operation.scope, resolvingRemovalID: id) else { return }
        let torrent = loaded.torrents.first { $0.id == id }
        observations[id] = TransferObservation(torrent: torrent)
        feedbackByID[id] = nil
        removals[id] = nil

        if torrent == nil {
            removalResult = RemovalObservation(id: id, scope: operation.scope)
            if let absentNotice = removal.absentNotice {
                notice = absentNotice
            }
        } else if removal.feedback == .refreshRequired {
            removals[id] = TrackedRemoval(feedback: .stillListed)
        }
    }

    private func refresh(_ operation: Operation, initialState: String?) async throws {
        try checkCurrent(operation)
        var loaded = try await snapshot()
        try checkCurrent(operation)

        if let initialState,
           loaded.torrents.first(where: { $0.id == operation.id })?
               .state.caseInsensitiveCompare(initialState) == .orderedSame {
            try await Task.sleep(for: .milliseconds(250))
            try checkCurrent(operation)
            do {
                loaded = try await snapshot()
            } catch {
                // The first successful read still confirms the reported state.
            }
        }

        try checkCurrent(operation)
        guard queue.applyTransferSnapshot(loaded, scope: operation.scope) else { return }
        observations[operation.id] = TransferObservation(torrent: loaded.torrents.first { $0.id == operation.id })
        feedbackByID[operation.id] = nil
    }
}
