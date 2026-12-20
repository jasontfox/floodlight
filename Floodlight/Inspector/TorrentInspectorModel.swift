import Foundation
import Observation

enum InspectorLoadState: Equatable {
    case idle, loading, loaded, failed(String), unsupported(String)
}

@MainActor
@Observable
final class TorrentInspectorModel {
    typealias Read = (String, URL, TorrentDetailRead) async throws -> TorrentJSON

    private enum ReadError: Error {
        case removed, malformed
    }

    struct TitleScope: Equatable {
        let key: TorrentTitleStore.Key
        fileprivate let revision: Int
    }

    enum TitleSaveError: Error {
        case storage
    }

    let hash: String
    let endpoint: URL
    private let row: TorrentStatus
    private let readTorrent: Read
    private let matchesConnection: () -> Bool
    private let friendlyTitles: TorrentTitleStore?
    private let optionDraft: TorrentOptionDraft?

    private var raw: [String: TorrentJSON] = [:]
    private var loadStates: [InspectorSection: InspectorLoadState] = [:]
    private var loadedSections: Set<InspectorSection> = []
    private var activeSection: InspectorSection?
    private var pending: [InspectorSection] = []
    private var task: Task<Void, Never>?
    private var suspended = false
    private var preserveTransferFields = false
    private var lastDownloadLocation: String?
    private var storageMetadata: Bool?
    private var titleRevision = 0
    private static let transferKeys = ["name", "state", "progress", "download_payload_rate", "upload_payload_rate", "eta"]

    private(set) var isRemoved = false {
        didSet {
            if isRemoved != oldValue { titleRevision += 1 }
            if isRemoved { optionDraft?.invalidate() }
        }
    }
    private(set) var files: [InspectorFile] = []
    private(set) var trackers: [InspectorTracker] = []
    private(set) var peers: [InspectorPeer] = []
    private(set) var pieces: [Int]?
    private(set) var additional: [String: TorrentJSON]?
    private(set) var magnet: String?

    convenience init(
        row: TorrentStatus, endpoint: URL, store: ConnectionStore, profileRevision: Int? = nil,
        optionDraft: TorrentOptionDraft? = nil
    ) {
        let revision = profileRevision ?? store.profileRevision
        self.init(row: row, endpoint: endpoint, friendlyTitles: store.friendlyTitles, optionDraft: optionDraft, read: { id, endpoint, read in
            try await store.inspectTorrent(id: id, endpoint: endpoint, read: read)
        }, matchesConnection: {
            store.savedEndpoint?.baseURL == endpoint && store.profileRevision == revision
        })
    }

    init(
        row: TorrentStatus,
        endpoint: URL,
        friendlyTitles: TorrentTitleStore? = nil,
        optionDraft: TorrentOptionDraft? = nil,
        read: @escaping Read,
        matchesConnection: @escaping () -> Bool = { true }
    ) {
        self.row = row
        hash = row.id
        self.endpoint = endpoint
        readTorrent = read
        self.matchesConnection = matchesConnection
        self.friendlyTitles = friendlyTitles
        self.optionDraft = optionDraft
    }

    var originalName: String { raw["name"]?.inspectorString ?? row.name }

    var titleScope: TitleScope? {
        guard !isRemoved, matchesConnection() else { return nil }
        let key = TorrentTitleStore.key(endpoint: endpoint, id: hash, original: originalName)
        return TitleScope(key: key, revision: titleRevision)
    }

    var friendlyTitle: String? {
        guard let titleScope else { return nil }
        return friendlyTitles?.title(for: titleScope.key)
    }

    var name: String {
        raw["name"]?.inspectorText ?? TorrentJSON.string(row.name).inspectorText ?? hash
    }

    var state: String {
        raw["state"]?.inspectorText ?? (hasLoaded(.overview) ? InspectorFormat.unavailable : row.state)
    }

    var progress: Double? {
        guard let value = raw["progress"]?.inspectorNumber, (0...100).contains(value) else { return nil }
        return value
    }

    var summary: [InspectorField] {
        TorrentInspectorContent.summary.compactMap { field in
            if field.key == "message", raw[field.key]?.inspectorText == nil { return nil }
            return field.row(in: raw, metadata: metadata)
        }
    }

    private var metadata: InspectorMetadata { InspectorMetadata(raw) }
    var hasStorageMetadata: Bool { storageMetadata ?? (metadata == .available) }

    var downloadLocation: String? {
        raw["download_location"]?.inspectorText ?? raw["save_path"]?.inspectorText ?? lastDownloadLocation
    }

    var isWaitingForMetadata: Bool { metadata == .waiting }

    var pieceMessage: String {
        if pieces == nil, raw["is_seed"]?.inspectorBool == true { return "Piece map unavailable while seeding" }
        if isWaitingForMetadata { return InspectorFormat.waitingForMetadata }
        return pieces == nil ? InspectorFormat.unavailable : "No piece states reported"
    }

    func rows(_ section: InspectorSection) -> [InspectorField] {
        let fields = TorrentInspectorContent.fields(for: section)
        guard section == .storage, let downloadLocation else { return rows(fields) }
        var values = raw
        values["download_location"] = .string(downloadLocation)
        return rows(fields, in: values)
    }

    func rows(_ fields: [InspectorScalar], in values: [String: TorrentJSON]? = nil) -> [InspectorField] {
        fields.map { $0.row(in: values ?? raw, metadata: metadata) }
    }

    func loadState(_ section: InspectorSection) -> InspectorLoadState { loadStates[section] ?? .idle }

    func hasLoaded(_ section: InspectorSection) -> Bool { loadedSections.contains(section) }

    func discover(_ section: InspectorSection) {
        guard loadState(section) == .idle else { return }
        refresh(section)
    }

    func refresh(_ section: InspectorSection) {
        guard !isRemoved, matchesConnection(), activeSection != section, !pending.contains(section) else { return }
        pending.append(section)
        loadStates[section] = .loading
        startReading()
    }

    func confirmedValue(for option: TorrentOption) -> TorrentJSON? { option.reported(in: raw) }

    func reportedValue(for key: String) -> TorrentJSON? { raw[key] }

    func reportedSwitchValue(for field: InspectorScalar) -> TorrentJSON? {
        field.value(in: raw)?.inspectorBool.map(TorrentJSON.bool)
    }

    func optionDependencySatisfied(_ option: TorrentOption) -> Bool { option.dependencySatisfied(in: raw) }

    private func protectedOptionKeys(in values: [String: TorrentJSON]) -> Set<String> {
        guard let optionDraft, optionDraft.mayHaveApplied else { return [] }
        return Set(TorrentOption.allCases.filter { option in
            optionDraft.keepsLastConfirmedValue(for: option)
                && (!option.dependencySatisfied(in: values) || option.reported(in: values) == nil)
        }.flatMap(\.statusKeys))
    }

    func refreshOptions() {
        guard !suspended, !isRemoved, matchesConnection(), optionDraft?.startRefreshing() == true else { return }
        suspend()
        pending.removeAll { $0 == .overview }
        pending.insert(.overview, at: 0)
        loadStates[.overview] = .loading
        resume()
    }

    func suspendForOptionSubmission() {
        let wasSuspended = suspended
        suspend()
        suspended = wasSuspended
    }

    func applyOptionResult(_ result: TorrentOptionResult, requested: Set<TorrentOption>) {
        guard matchesConnection(), !isRemoved else { return }
        defer { if !suspended, !isRemoved { resume() } }
        optionDraft?.finish(result)
        switch result {
        case .conflict(let values), .invalidPreflight(let values, _):
            for key in requested.flatMap(\.statusKeys) { raw[key] = values[key] }
            if requested.contains(.prioritizeFirstLast) {
                raw[TorrentOption.pieceCountKey] = values[TorrentOption.pieceCountKey]
            }
        case .verified(let values, _):
            if requested.contains(.prioritizeFirstLast) {
                raw[TorrentOption.pieceCountKey] = values[TorrentOption.pieceCountKey]
            }
            for option in requested {
                if option.reported(in: values) != nil,
                   option.dependencySatisfied(in: values) {
                    for key in option.statusKeys { raw[key] = values[key] }
                }
            }
        case .removed, .removedAfterSubmission:
            applyTransferObservation(nil)
        case .unsent, .unavailable, .uncertain:
            break
        }
    }

    func resume() {
        suspended = false
        refresh(.overview)
        startReading()
    }

    func applyTransferObservation(_ torrent: TorrentStatus?) {
        guard matchesConnection() else { return }

        if let torrent {
            guard torrent.id == hash else { return }
            let wasSuspended = suspended
            suspend()
            suspended = wasSuspended
            isRemoved = false
            replaceName(with: .string(torrent.name))
            raw["state"] = .string(torrent.state)
            raw["progress"] = .number(torrent.progress)
            raw["download_payload_rate"] = torrent.downloadRate.map { .integer(Int64($0)) }
            raw["upload_payload_rate"] = torrent.uploadRate.map { .integer(Int64($0)) }
            raw["eta"] = torrent.eta.map { .integer(Int64($0)) }
            preserveTransferFields = true
            pending.removeAll { $0 == .overview }
            pending.insert(.overview, at: 0)
            loadStates[.overview] = .loading
            startReading()
        } else {
            suspend()
            pending.removeAll()
            isRemoved = true
        }
    }

    func applyStorageObservation(_ status: TorrentStorageStatus?) {
        guard matchesConnection(), !isRemoved else { return }
        guard let status else {
            applyTransferObservation(nil)
            return
        }
        guard status.hash == hash else { return }

        raw["state"] = .string(status.state)
        raw["progress"] = status.progress.map(TorrentJSON.number)
        raw["message"] = status.message.map(TorrentJSON.string)
        if let location = status.location {
            raw["download_location"] = .string(location)
            lastDownloadLocation = location
        }
        storageMetadata = status.hasMetadata
    }

    func approveTitle(
        _ title: String, for scope: TitleScope, isPresented: () -> Bool = { true }
    ) async throws -> Bool {
        try checkTitleScope(scope)
        let original = originalName
        let values: [String: TorrentJSON]
        do {
            values = try await status(["hash", "name"])
        } catch ReadError.removed {
            try checkTitleScope(scope)
            guard isPresented() else { throw CancellationError() }
            applyTransferObservation(nil)
            return false
        }
        try checkTitleScope(scope)
        guard isPresented() else { throw CancellationError() }
        guard let returnedHash = values["hash"]?.inspectorString,
              returnedHash.caseInsensitiveCompare(hash) == .orderedSame,
              let returnedName = values["name"]?.inspectorString else {
            throw ReadError.malformed
        }
        guard returnedName.utf8.elementsEqual(original.utf8) else {
            replaceName(with: .string(returnedName))
            refresh(.overview)
            return false
        }
        try writeTitle(title, for: scope.key)
        return true
    }

    func clearTitle(for scope: TitleScope) throws {
        try checkTitleScope(scope)
        try writeTitle(nil, for: scope.key)
    }

    private func checkTitleScope(_ scope: TitleScope) throws {
        try checkCurrent()
        guard !suspended, titleScope == scope else { throw CancellationError() }
    }

    private func writeTitle(_ title: String?, for key: TorrentTitleStore.Key) throws {
        guard let friendlyTitles else { throw TitleSaveError.storage }
        do {
            try friendlyTitles.set(title, for: key)
        } catch {
            throw TitleSaveError.storage
        }
    }

    func suspend() {
        suspended = true
        task?.cancel()
        task = nil
        if let activeSection { pending.insert(activeSection, at: 0) }
        activeSection = nil
        // Additional Fields is a single opt-in read. An interrupted read can be started again explicitly.
        if let index = pending.firstIndex(of: .additional) {
            pending.remove(at: index)
            loadStates[.additional] = hasLoaded(.additional) ? .loaded : .idle
        }
    }

    private func startReading() {
        guard task == nil, !suspended, !isRemoved, optionDraft?.isSaving != true,
              !pending.isEmpty, matchesConnection() else { return }
        task = Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        defer {
            if !Task.isCancelled {
                activeSection = nil
                task = nil
            }
        }
        while !pending.isEmpty, !Task.isCancelled, matchesConnection() {
            let section = pending.removeFirst()
            activeSection = section
            do {
                try await load(section)
                try checkCurrent()
                loadedSections.insert(section)
                loadStates[section] = .loaded
            } catch is CancellationError {
                return
            } catch ReadError.removed {
                guard !Task.isCancelled, matchesConnection() else { return }
                isRemoved = true
                pending.removeAll()
                return
            } catch DelugeError.methodUnavailable {
                guard !Task.isCancelled, matchesConnection() else { return }
                if section == .overview { optionDraft?.refreshFailed() }
                let message = section == .metadata ? "Magnet link unavailable" : "This section is unsupported by the server."
                loadStates[section] = .unsupported(message)
            } catch DelugeError.responseTooLarge {
                guard !Task.isCancelled, matchesConnection() else { return }
                loadStates[section] = .failed("Additional Fields exceeded the 32 MiB response limit.")
            } catch {
                guard !Task.isCancelled, matchesConnection() else { return }
                if section == .overview { optionDraft?.refreshFailed() }
                loadStates[section] = .failed(ConnectionStore.message(for: error))
            }
            activeSection = nil
        }
    }

    private func load(_ section: InspectorSection) async throws {
        switch section {
        case .overview:
            let keys = TorrentInspectorContent.overviewKeys
            let values = try await status(keys, requiresHash: optionDraft != nil)
            try checkCurrent()
            let protected = protectedOptionKeys(in: values)
            let updated = keys.filter { key in
                (!preserveTransferFields || !Self.transferKeys.contains(key))
                    && !protected.contains(key)
            }
            replaceScalars(in: updated, with: values)
            preserveTransferFields = false
            lastDownloadLocation = downloadLocation
            storageMetadata = nil
            if optionDraft?.isRefreshing == true { optionDraft?.reconcileRefresh(values) }
        case .storage, .options:
            let keys = ["hash"] + TorrentInspectorContent.keys(for: TorrentInspectorContent.fields(for: section))
            let values = try await status(keys)
            let protected = protectedOptionKeys(in: values)
            replaceScalars(in: keys.filter { !protected.contains($0) }, with: values)
            if section == .storage { lastDownloadLocation = downloadLocation }
        case .files:
            try await loadFiles()
        case .trackers:
            let keys = ["hash"] + TorrentInspectorContent.keys(for: TorrentInspectorContent.trackers)
            let values = try await status(keys + ["trackers"])
            guard let trackers = InspectorTracker.list(values["trackers"], current: values["tracker"]?.inspectorText)
            else { throw ReadError.malformed }
            replaceScalars(in: keys, with: values)
            self.trackers = trackers
        case .peers:
            let keys = ["hash"] + TorrentInspectorContent.keys(for: TorrentInspectorContent.peers)
            let values = try await status(keys + ["peers"])
            guard let peers = InspectorPeer.list(values["peers"]) else { throw ReadError.malformed }
            replaceScalars(in: keys, with: values)
            self.peers = peers
        case .metadata:
            let value: TorrentJSON
            do {
                value = try await read(.magnet)
            } catch DelugeError.unexpectedResponse {
                try await verifyMembership()
                throw ReadError.malformed
            }
            switch value {
            case .string:
                guard let uri = value.inspectorText else {
                    magnet = nil
                    return
                }
                guard uri.lowercased().hasPrefix("magnet:") else { throw ReadError.malformed }
                magnet = uri
            case .null:
                magnet = nil
            default:
                throw ReadError.malformed
            }
        case .pieces:
            let keys = ["hash", "is_seed"] + InspectorMetadata.keys
            let values = try await status(keys + ["pieces"])
            switch values["pieces"] {
            case .array(let entries):
                let codes = entries.compactMap { $0.inspectorInteger.flatMap(Int.init(exactly:)) }
                guard codes.count == entries.count else { throw ReadError.malformed }
                pieces = codes
            case .null, nil:
                pieces = nil
            default:
                throw ReadError.malformed
            }
            replaceScalars(in: keys, with: values)
        case .additional:
            additional = TorrentInspectorContent.additionalFields(in: try await status([]))
        }
    }

    private func loadFiles() async throws {
        let webResult: TorrentJSON?
        do {
            webResult = try await read(.fileTree)
        } catch DelugeError.methodUnavailable {
            webResult = nil
        } catch DelugeError.unexpectedResponse {
            webResult = nil
        }
        let metadataKeys = ["hash"] + InspectorMetadata.keys
        if let webResult, let tree = InspectorFile.webTree(webResult) {
            let values = try await status(metadataKeys + ["orig_files"])
            if !tree.isEmpty || (values["num_files"]?.inspectorNonnegativeInteger ?? 0) == 0 {
                let originals = InspectorFile.originalPaths(values["orig_files"])
                files = tree.map { $0.addingOriginalPaths(originals) }
                replaceScalars(in: metadataKeys, with: values)
                return
            }
        }
        let values = try await status(metadataKeys + ["files", "file_progress", "file_priorities", "orig_files"])
        guard let fallback = InspectorFile.coreTree(values) else { throw ReadError.malformed }
        files = fallback
        replaceScalars(in: metadataKeys, with: values)
    }

    private func replaceScalars(in keys: [String], with values: [String: TorrentJSON]) {
        for key in keys {
            if key == "name" {
                replaceName(with: values[key])
            } else {
                raw[key] = values[key]
            }
        }
    }

    private func replaceName(with value: TorrentJSON?) {
        let previous = originalName
        raw["name"] = value
        if !previous.utf8.elementsEqual(originalName.utf8) { titleRevision += 1 }
    }

    private func status(_ keys: [String], requiresHash: Bool = false) async throws -> [String: TorrentJSON] {
        let value: TorrentJSON
        do {
            value = try await read(.status(keys: keys))
        } catch DelugeError.unexpectedResponse {
            try await verifyMembership()
            throw ReadError.malformed
        }
        guard let object = value.inspectorObject else { throw ReadError.malformed }
        if object.isEmpty {
            try await verifyMembership()
            throw ReadError.malformed
        }
        if let returnedHash = object["hash"]?.inspectorText {
            guard returnedHash.caseInsensitiveCompare(hash) == .orderedSame else { throw ReadError.malformed }
        } else if requiresHash {
            throw ReadError.malformed
        }
        return object
    }

    private func verifyMembership() async throws {
        let membership = try await read(.membership)
        guard let entries = membership.inspectorArray else { throw ReadError.malformed }
        let ids = entries.compactMap(\.inspectorText)
        guard ids.count == entries.count else { throw ReadError.malformed }
        guard ids.contains(where: { $0.caseInsensitiveCompare(hash) == .orderedSame }) else { throw ReadError.removed }
    }

    private func read(_ request: TorrentDetailRead) async throws -> TorrentJSON {
        // The canceled queue read can hold the store's gate until the request timeout and cleanup.
        let deadline = ContinuousClock().now + .seconds(13)
        while true {
            try checkCurrent()
            do {
                let result = try await readTorrent(hash, endpoint, request)
                try checkCurrent()
                return result
            } catch ConnectionStore.StoreError.busy where ContinuousClock().now < deadline {
                try await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private func checkCurrent() throws {
        try Task.checkCancellation()
        guard matchesConnection() else { throw CancellationError() }
    }
}
