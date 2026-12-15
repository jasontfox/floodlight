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

    struct TransferObservation: Equatable {
        let revision = UUID()
        let torrent: TorrentStatus?
    }

    private struct Operation: Equatable {
        let token = UUID()
        let scope: Scope
        let id: String
    }

    private let queue: TorrentQueueModel
    private let currentConnection: () -> Scope?
    private let submit: (TorrentTransferCommand, String, URL, Int) async throws -> TorrentTransferOutcome
    private let snapshot: () async throws -> TorrentSnapshot

    private var scope: Scope?
    private var operation: Operation?
    private var task: Task<Void, Never>?
    private var feedbackByID: [String: Feedback] = [:]
    private var observations: [String: TransferObservation] = [:]

    var pendingID: String? {
        guard let operation, operation.scope == currentConnection() else { return nil }
        return operation.id
    }

    var isRunning: Bool { pendingID != nil }

    init(
        queue: TorrentQueueModel,
        currentConnection: @escaping () -> Scope?,
        submit: @escaping (TorrentTransferCommand, String, URL, Int) async throws -> TorrentTransferOutcome,
        snapshot: @escaping () async throws -> TorrentSnapshot
    ) {
        self.queue = queue
        self.currentConnection = currentConnection
        self.submit = submit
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

    func connectionDidChange() {
        let current = currentConnection()
        guard current != scope else { return }
        task?.cancel()
        task = nil
        operation = nil
        scope = current
        feedbackByID.removeAll()
        observations.removeAll()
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
        guard feedback(for: id) == nil, let operation = begin(id: id, expectedScope: expectedScope) else { return }
        task = Task { [weak self] in
            guard let self else { return }
            defer { finish(operation) }
            do {
                let outcome = try await submitWhenReady(command, operation: operation)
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
        guard feedback(for: id) != nil, let operation = begin(id: id, expectedScope: expectedScope) else { return }
        task = Task { [weak self] in
            guard let self else { return }
            defer { finish(operation) }
            try? await refresh(operation, initialState: nil)
        }
    }

    private func begin(id: String, expectedScope: Scope?) -> Operation? {
        connectionDidChange()
        guard let scope, expectedScope == nil || scope == expectedScope,
              queue.matches(scope), operation == nil, !id.isEmpty else { return nil }
        let operation = Operation(scope: scope, id: id)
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
        _ command: TorrentTransferCommand,
        operation: Operation
    ) async throws -> TorrentTransferOutcome {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(13)
        while true {
            try checkCurrent(operation)
            guard clock.now < deadline else {
                return .unsent(String(localized: "Deluge remained busy."))
            }
            do {
                return try await submit(command, operation.id, operation.scope.endpoint, operation.scope.profileRevision)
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
