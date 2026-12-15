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
    private var endpointRevision = 0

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
        endpointRevision += 1
        snapshot = nil
        lastUpdated = nil
        problem = nil
    }

    @discardableResult
    func refresh(load: () async throws -> TorrentSnapshot) async -> Bool {
        guard !Task.isCancelled, !isRefreshing else { return false }
        let revision = endpointRevision
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let loaded = try await load()
            guard !Task.isCancelled, revision == endpointRevision else { return false }
            snapshot = loaded
            lastUpdated = .now
            problem = nil
        } catch is CancellationError {
            return false
        } catch ConnectionStore.StoreError.busy {
            return false
        } catch {
            guard !Task.isCancelled, revision == endpointRevision else { return false }
            problem = QueueProblem(error: error)
        }
        return true
    }
}
