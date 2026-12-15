import Foundation
import Observation

enum TorrentFilter: String, CaseIterable {
    case all = "All"
    case downloading = "Downloading"
    case seeding = "Seeding"
    case paused = "Paused"
}

struct QueueProblem: Equatable {
    let message: String
    let requiresServer: Bool

    init(error: Error) {
        message = ConnectionStore.message(for: error)
        switch error {
        case ConnectionStore.StoreError.noConnection, ConnectionStore.StoreError.keychain,
             DelugeError.invalidEndpoint, DelugeError.invalidPassword, DelugeError.localNetworkDenied,
             DelugeError.daemonSetup, DelugeError.certificateApproval, DelugeError.certificateRejected:
            requiresServer = true
        default:
            requiresServer = false
        }
    }
}

@MainActor
@Observable
final class TorrentQueueModel {
    var filter: TorrentFilter = .all
    private(set) var snapshot: TorrentSnapshot?
    private(set) var lastUpdated: Date?
    private(set) var problem: QueueProblem?
    private(set) var isRefreshing = false

    private(set) var endpoint: DelugeEndpoint?
    private(set) var profileRevision = 0
    private var refreshRevision = 0

    var visibleTorrents: [TorrentStatus] {
        (snapshot?.torrents ?? [])
            .filter { filter == .all || $0.state.caseInsensitiveCompare(filter.rawValue) == .orderedSame }
            .sorted { first, second in
                let order = first.name.compare(
                    second.name, options: [.caseInsensitive, .numeric], locale: .current
                )
                return order == .orderedSame ? first.id < second.id : order == .orderedAscending
            }
    }

    func setEndpoint(_ endpoint: DelugeEndpoint?, profileRevision: Int = 0) {
        guard endpoint != self.endpoint || profileRevision != self.profileRevision else { return }
        self.endpoint = endpoint
        self.profileRevision = profileRevision
        invalidateRefresh()
        snapshot = nil
        lastUpdated = nil
        problem = nil
    }

    func invalidateRefresh() {
        refreshRevision += 1
    }

    func matches(_ scope: TorrentTransferActions.Scope) -> Bool {
        endpoint?.baseURL == scope.endpoint && profileRevision == scope.profileRevision
    }

    func applyTransferSnapshot(_ snapshot: TorrentSnapshot, scope: TorrentTransferActions.Scope) -> Bool {
        guard !Task.isCancelled, matches(scope) else { return false }
        invalidateRefresh()
        apply(snapshot)
        return true
    }

    private func apply(_ snapshot: TorrentSnapshot) {
        self.snapshot = snapshot
        lastUpdated = .now
        problem = nil
    }

    @discardableResult
    func refresh(load: () async throws -> TorrentSnapshot) async -> Bool {
        guard !Task.isCancelled, !isRefreshing else { return false }
        let revision = refreshRevision
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let loaded = try await load()
            guard !Task.isCancelled, revision == refreshRevision else { return false }
            apply(loaded)
        } catch is CancellationError {
            return false
        } catch ConnectionStore.StoreError.busy {
            return false
        } catch {
            guard !Task.isCancelled, revision == refreshRevision else { return false }
            problem = QueueProblem(error: error)
        }
        return true
    }
}
