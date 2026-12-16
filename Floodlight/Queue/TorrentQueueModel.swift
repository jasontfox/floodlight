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

enum NewTorrentTitle: Equatable {
    case original
    case edited(String)
    case converted(original: String?, suggestion: String?)
}

@MainActor
@Observable
final class TorrentQueueModel {
    var filter: TorrentFilter = .all
    private(set) var snapshot: TorrentSnapshot?
    private(set) var lastUpdated: Date?
    private(set) var problem: QueueProblem?
    private(set) var isRefreshing = false
    private(set) var titleSaveFailed = false

    private(set) var endpoint: DelugeEndpoint?
    private(set) var profileRevision = 0
    private var refreshRevision = 0
    private var removalRows: [String: TorrentStatus] = [:]
    private let friendlyTitles: TorrentTitleStore?
    private let matchesLiveScope: (TorrentTransferActions.Scope) -> Bool
    private let suggestTitle: (String) async throws -> String?
    @ObservationIgnored private var newTitles: [String: PendingTitle] = [:]

    private struct PendingTitle {
        let token = UUID()
        let scope: TorrentTransferActions.Scope
        let choice: NewTorrentTitle
        let writeRevision: Int
        var hasAppeared = false
        var confirmedName: String?
        var conversion: Task<Void, Never>?
    }

    init(
        friendlyTitles: TorrentTitleStore? = nil,
        matchesLiveScope: @escaping (TorrentTransferActions.Scope) -> Bool = { _ in true },
        suggestTitle: @escaping (String) async throws -> String? = { try await TorrentTitleSuggestion.suggest(for: $0) }
    ) {
        self.friendlyTitles = friendlyTitles
        self.matchesLiveScope = matchesLiveScope
        self.suggestTitle = suggestTitle
    }

    // Keep a route back to Details for an unresolved removal when another read loses the row.
    var torrents: [TorrentStatus] {
        let loaded = snapshot?.torrents ?? []
        guard !removalRows.isEmpty else { return loaded }
        let loadedIDs = Set(loaded.map(\.id))
        return loaded + removalRows.values.filter { !loadedIDs.contains($0.id) }
    }

    var visibleTorrents: [TorrentStatus] {
        torrents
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
        removalRows.removeAll()
        for pending in newTitles.values {
            pending.conversion?.cancel()
        }
        newTitles.removeAll()
        titleSaveFailed = false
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

    func registerNewTitle(_ choice: NewTorrentTitle, id: String, scope: TorrentTransferActions.Scope) {
        guard let friendlyTitles, matches(scope), matchesLiveScope(scope) else { return }
        let id = id.lowercased()
        newTitles[id]?.conversion?.cancel()
        newTitles[id] = PendingTitle(scope: scope, choice: choice, writeRevision: friendlyTitles.writeRevision)
    }

    func dismissTitleSaveFailure() {
        titleSaveFailed = false
    }

    func retainRemovalRow(id: String) {
        removalRows[id] = snapshot?.torrents.first { $0.id == id }
    }

    func applyTransferSnapshot(
        _ snapshot: TorrentSnapshot,
        scope: TorrentTransferActions.Scope,
        resolvingRemovalID: String? = nil
    ) -> Bool {
        guard !Task.isCancelled, matches(scope) else { return false }
        if let resolvingRemovalID {
            removalRows[resolvingRemovalID] = nil
        }
        invalidateRefresh()
        apply(snapshot)
        return true
    }

    private func apply(_ snapshot: TorrentSnapshot) {
        self.snapshot = snapshot
        lastUpdated = .now
        problem = nil
        advanceNewTitles(using: snapshot)
    }

    private func advanceNewTitles(using snapshot: TorrentSnapshot) {
        guard let friendlyTitles, !newTitles.isEmpty else { return }

        for id in Array(newTitles.keys) {
            guard var pending = newTitles[id] else { continue }
            guard matchesLiveScope(pending.scope) else {
                cancelNewTitle(id: id)
                continue
            }
            guard let torrent = snapshot.torrents.first(where: { $0.id.lowercased() == id }) else {
                if pending.hasAppeared { cancelNewTitle(id: id) }
                continue
            }
            if let confirmedName = pending.confirmedName {
                if !confirmedName.utf8.elementsEqual(torrent.name.utf8) { cancelNewTitle(id: id) }
                continue
            }

            pending.hasAppeared = true
            newTitles[id] = pending
            let name = torrent.name
            guard let count = torrent.fileCount, count > 0,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let key = TorrentTitleStore.key(endpoint: pending.scope.endpoint, id: id, original: name)
            guard !friendlyTitles.wasChanged(key, after: pending.writeRevision) else {
                cancelNewTitle(id: id)
                continue
            }

            switch pending.choice {
            case .original:
                saveNewTitle(nil, for: key, id: id)
            case .edited(let title):
                saveNewTitle(title, for: key, id: id)
            case .converted(let original, let suggestion):
                if friendlyTitles.title(for: key) != nil {
                    cancelNewTitle(id: id)
                } else if let original, original.utf8.elementsEqual(name.utf8) {
                    if let suggestion {
                        saveNewTitle(suggestion, for: key, id: id)
                    } else {
                        cancelNewTitle(id: id)
                    }
                } else {
                    startConversion(name: name, for: key, id: id, pending: pending)
                }
            }
        }
    }

    private func startConversion(name: String, for key: TorrentTitleStore.Key, id: String, pending: PendingTitle) {
        var pending = pending
        let token = pending.token
        pending.confirmedName = name
        pending.conversion = Task { [weak self, suggestTitle] in
            guard !Task.isCancelled else { return }
            let suggestion = try? await suggestTitle(name)
            guard !Task.isCancelled else { return }
            self?.finishConversion(suggestion, for: key, id: id, token: token)
        }
        newTitles[id] = pending
    }

    private func finishConversion(_ suggestion: String?, for key: TorrentTitleStore.Key, id: String, token: UUID) {
        guard let pending = newTitles[id], pending.token == token else { return }
        guard let friendlyTitles, let suggestion, matches(pending.scope), matchesLiveScope(pending.scope),
              !friendlyTitles.wasChanged(key, after: pending.writeRevision),
              friendlyTitles.title(for: key) == nil else {
            cancelNewTitle(id: id)
            return
        }
        saveNewTitle(suggestion, for: key, id: id)
    }

    private func saveNewTitle(_ title: String?, for key: TorrentTitleStore.Key, id: String) {
        newTitles[id] = nil
        do {
            try friendlyTitles?.set(title, for: key)
        } catch {
            titleSaveFailed = true
        }
    }

    private func cancelNewTitle(id: String) {
        newTitles.removeValue(forKey: id)?.conversion?.cancel()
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
