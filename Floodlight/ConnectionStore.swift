import Foundation
import Observation
import Security

@MainActor
@Observable
final class ConnectionStore {
    enum Confirmation {
        case unencrypted(DelugeEndpoint)
        case certificate(DelugeEndpoint, fingerprint: String)
    }

    enum Status {
        case unconfigured
        case saved
        case connected
        case failed
        case storageUnavailable

        var title: String {
            switch self {
            case .unconfigured: "No server configured"
            case .saved: "Connection saved"
            case .connected: "Connected"
            case .failed: "Connection needs attention"
            case .storageUnavailable: "Saved connection unavailable"
            }
        }
    }

    enum StoreError: Error {
        case noConnection
        case busy
        case keychain
    }

    struct ProfileStorage {
        let read: () throws -> SavedConnection?
        let write: (SavedConnection) throws -> Void
        let delete: () throws -> Void

        @MainActor static let keychain = Self(
            read: SavedConnection.read,
            write: { try $0.write() },
            delete: SavedConnection.delete
        )
    }

    private struct ServerDraft: Equatable {
        let endpoint: DelugeEndpoint
        let password: String
        let name: String?
    }

    var draftURL = ""
    var draftPassword = ""
    var draftName = ""
    private(set) var status: Status = .unconfigured
    private(set) var result: String?
    private(set) var serverDraftResult: String?
    private(set) var isWorking = false
    private(set) var profileRevision = 0

    private var saved: SavedConnection?
    private var client: DelugeClient?
    private var needsKeychainRead = true
    private var pendingConfirmation: (confirmation: Confirmation, draft: ServerDraft)?
    private let profileStorage: ProfileStorage
    private let inspectionClientFactory: (SavedConnection) -> DelugeClient

    let friendlyTitles: TorrentTitleStore

    var savedEndpoint: DelugeEndpoint? { saved?.endpoint }
    var savedServerName: String? { saved?.name ?? savedEndpoint?.host }
    var confirmation: Confirmation? { pendingConfirmation?.confirmation }

    var canReuseSavedPassword: Bool {
        guard let savedEndpoint else { return false }
        return (try? serverDraft().endpoint) == savedEndpoint
    }

    var canSaveNameOnly: Bool {
        canReuseSavedPassword && draftPassword.isEmpty
            && SavedConnection.normalizedName(draftName) != saved?.name
    }

    init(
        friendlyTitles: TorrentTitleStore = TorrentTitleStore(),
        profileStorage: ProfileStorage = .keychain,
        inspectionClientFactory: @escaping (SavedConnection) -> DelugeClient = {
            DelugeClient(endpoint: $0.endpoint, approvedFingerprint: $0.fingerprint)
        }
    ) {
        self.friendlyTitles = friendlyTitles
        self.profileStorage = profileStorage
        self.inspectionClientFactory = inspectionClientFactory
        retrySavedConnection()
    }

    func prepareServerDraft() {
        guard !isWorking else { return }
        resetServerDraft()
    }

    private func resetServerDraft() {
        draftURL = savedEndpoint?.baseURL.absoluteString ?? ""
        draftPassword = ""
        draftName = saved?.name ?? ""
        serverDraftResult = nil
        pendingConfirmation = nil
    }

    func retrySavedConnection() {
        guard needsKeychainRead, !isWorking, confirmation == nil else { return }
        do {
            try loadSavedConnection()
            prepareServerDraft()
        } catch {
            status = .storageUnavailable
            result = "Floodlight could not read the saved connection from the Keychain."
        }
    }

    @discardableResult
    func saveName() -> Bool {
        guard !isWorking, confirmation == nil, let saved, canSaveNameOnly else { return false }
        let profile = SavedConnection(
            endpoint: saved.endpoint, fingerprint: saved.fingerprint,
            password: saved.password, name: draftName
        )
        do {
            try profileStorage.write(profile)
        } catch {
            serverDraftResult = "Floodlight could not save the connection in the Keychain."
            return false
        }
        self.saved = profile
        resetServerDraft()
        return true
    }

    @discardableResult
    func saveAndTest() async -> Bool {
        guard !needsKeychainRead, !isWorking, confirmation == nil else { return false }

        do {
            let draft = try serverDraft()
            if !draft.endpoint.isHTTPS, draft.endpoint != savedEndpoint {
                pendingConfirmation = (.unencrypted(draft.endpoint), draft)
                serverDraftResult = nil
                return false
            }

            let fingerprint = draft.endpoint == savedEndpoint ? saved?.fingerprint : nil
            return await test(draft, fingerprint: fingerprint)
        } catch {
            serverDraftResult = Self.message(for: error)
            return false
        }
    }

    @discardableResult
    func acceptConfirmation() async -> Bool {
        guard !isWorking, let pendingConfirmation else { return false }
        self.pendingConfirmation = nil
        guard (try? serverDraft()) == pendingConfirmation.draft else {
            serverDraftResult = "The server settings changed. Review them and try again."
            return false
        }

        switch pendingConfirmation.confirmation {
        case .unencrypted:
            return await test(pendingConfirmation.draft, fingerprint: nil)
        case .certificate(_, let fingerprint):
            return await test(pendingConfirmation.draft, fingerprint: fingerprint)
        }
    }

    func declineConfirmation() {
        guard let confirmation else { return }
        pendingConfirmation = nil

        switch confirmation {
        case .unencrypted:
            serverDraftResult = "Unencrypted connection canceled."
        case .certificate:
            serverDraftResult = "Certificate approval declined."
        }
    }

    @discardableResult
    func forget() async -> Bool {
        guard !isWorking, confirmation == nil, let endpoint = savedEndpoint else { return false }
        isWorking = true
        defer { isWorking = false }

        do {
            try friendlyTitles.removeAll(for: endpoint.baseURL)
        } catch {
            serverDraftResult = "Floodlight could not clear the saved titles for this server."
            return false
        }

        do {
            try profileStorage.delete()
        } catch {
            serverDraftResult = "Floodlight could not remove the connection from the Keychain."
            return false
        }

        profileRevision += 1
        saved = nil
        result = nil
        status = .unconfigured
        resetServerDraft()
        await discardClient()
        return true
    }

    func snapshot() async throws -> TorrentSnapshot {
        try Task.checkCancellation()
        guard !isWorking, confirmation == nil else { throw StoreError.busy }
        if needsKeychainRead {
            try loadSavedConnection(publishStatus: false)
        }
        guard let saved else { throw StoreError.noConnection }

        return try await recordSnapshot {
            if let client {
                return try await client.snapshot()
            }

            let reopened = DelugeClient(
                endpoint: saved.endpoint,
                approvedFingerprint: saved.fingerprint
            )
            do {
                let snapshot = try await reopened.connect(password: saved.password)
                try Task.checkCancellation()
                client = reopened
                return snapshot
            } catch {
                await reopened.close()
                throw error
            }
        }
    }

    func recordSnapshot(load: () async throws -> TorrentSnapshot) async throws -> TorrentSnapshot {
        try await recordRead(load: load)
    }

    func inspectTorrent(id: String, endpoint: URL, read: TorrentDetailRead) async throws -> TorrentJSON {
        try Task.checkCancellation()
        guard !isWorking, confirmation == nil else { throw StoreError.busy }
        if needsKeychainRead {
            try loadSavedConnection(publishStatus: false)
        }
        guard let saved, saved.endpoint.baseURL == endpoint else { throw CancellationError() }
        let revision = profileRevision

        return try await recordRead(isInspector: true) {
            let client = try await clientForInspection(saved)
            let value = try await client.inspectTorrent(id: id, read: read)
            guard profileRevision == revision, savedEndpoint?.baseURL == endpoint else { throw CancellationError() }
            return value
        }
    }

    func submitTransfer(
        _ command: TorrentTransferCommand, id: String, endpoint: URL, profileRevision: Int
    ) async throws -> TorrentTransferOutcome {
        try await submitTorrentCommand(id: id, endpoint: endpoint, profileRevision: profileRevision, unsent: TorrentTransferOutcome.unsent) { client, checkScope in
            try await client.submitTransfer(command, id: id, checkScope: checkScope)
        }
    }

    func removeTorrent(
        _ choice: TorrentRemovalChoice, id: String, endpoint: URL, profileRevision: Int
    ) async throws -> TorrentTransferOutcome {
        try await submitTorrentCommand(id: id, endpoint: endpoint, profileRevision: profileRevision, unsent: TorrentTransferOutcome.unsent) { client, checkScope in
            try await client.removeTorrent(choice, id: id, checkScope: checkScope)
        }
    }

    func submitStorage(
        _ command: TorrentStorageCommand, id: String, endpoint: URL, profileRevision: Int
    ) async throws -> TorrentStorageSubmission {
        try await submitTorrentCommand(
            id: id, endpoint: endpoint, profileRevision: profileRevision,
            unsent: { TorrentStorageSubmission(outcome: .unsent($0), baseline: nil) }
        ) { client, checkScope in
            try await client.submitStorage(command, id: id, checkScope: checkScope)
        }
    }

    func submitOptions(
        _ edits: [TorrentOption: TorrentOptionEdit], id: String, endpoint: URL, profileRevision: Int
    ) async throws -> TorrentOptionResult {
        try await submitTorrentCommand(
            id: id, endpoint: endpoint, profileRevision: profileRevision, unsent: TorrentOptionResult.unsent
        ) { client, checkScope in
            try await client.submitOptions(edits, id: id, checkScope: checkScope)
        }
    }

    func submitAdd(
        _ source: TorrentAddSource, downloadLocation: String?, endpoint: URL, profileRevision: Int
    ) async throws -> TorrentAddOutcome {
        try await submitTorrentCommand(
            endpoint: endpoint, profileRevision: profileRevision, unsent: TorrentAddOutcome.unsent
        ) { client, checkScope in
            try await client.submitAdd(source, downloadLocation: downloadLocation, checkScope: checkScope)
        }
    }

    func addDefaultLocation(endpoint: URL, profileRevision: Int) async throws -> String {
        try await readAddSetting(endpoint: endpoint, profileRevision: profileRevision) { client in
            try await client.addDefaultLocation()
        }
    }

    func addFolders(in path: String, endpoint: URL, profileRevision: Int) async throws -> [String] {
        try await readAddSetting(endpoint: endpoint, profileRevision: profileRevision) { client in
            try await client.addFolders(in: path)
        }
    }

    private func readAddSetting<Value>(
        endpoint: URL, profileRevision: Int, read: (DelugeClient) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard !isWorking, confirmation == nil else { throw StoreError.busy }
        if needsKeychainRead {
            try loadSavedConnection(publishStatus: false)
        }
        guard let saved, saved.endpoint.baseURL == endpoint, self.profileRevision == profileRevision else {
            throw CancellationError()
        }

        return try await recordRead(isInspector: true) {
            let client = try await clientForInspection(saved)
            return try await read(client)
        }
    }

    func storageStatus(id: String, endpoint: URL, profileRevision: Int) async throws -> TorrentStorageStatus? {
        try Task.checkCancellation()
        guard !isWorking, confirmation == nil else { throw StoreError.busy }
        if needsKeychainRead {
            try loadSavedConnection(publishStatus: false)
        }
        let checkScope: @MainActor @Sendable () throws -> Void = {
            guard self.profileRevision == profileRevision, self.savedEndpoint?.baseURL == endpoint else {
                throw CancellationError()
            }
        }
        try checkScope()
        guard let saved else { throw CancellationError() }

        return try await recordRead(isInspector: true) {
            let client = try await clientForInspection(saved)
            let value = try await client.storageStatus(id: id, checkScope: checkScope)
            try checkScope()
            return value
        }
    }

    private func submitTorrentCommand<Value>(
        id: String? = nil, endpoint: URL, profileRevision: Int,
        unsent: (String) -> Value,
        submit: (DelugeClient, @MainActor @Sendable () throws -> Void) async throws -> Value
    ) async throws -> Value {
        guard !isWorking, confirmation == nil else { throw StoreError.busy }
        try Task.checkCancellation()
        if needsKeychainRead {
            do {
                try loadSavedConnection(publishStatus: false)
            } catch {
                return unsent(Self.message(for: error))
            }
        }
        guard let saved, saved.endpoint.baseURL == endpoint, self.profileRevision == profileRevision else {
            throw CancellationError()
        }

        isWorking = true
        defer { isWorking = false }
        if let id, id.isEmpty { return unsent("The torrent ID is missing.") }

        let client: DelugeClient
        do {
            client = try await clientForInspection(saved)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return unsent(Self.message(for: error, pinned: saved.fingerprint != nil))
        }

        let outcome = try await submit(client) {
            guard self.profileRevision == profileRevision, self.savedEndpoint?.baseURL == endpoint else {
                throw CancellationError()
            }
        }
        if !(await client.authenticated) {
            await discardClient()
        }
        return outcome
    }

    private func clientForInspection(_ saved: SavedConnection) async throws -> DelugeClient {
        if let client { return client }
        let reopened = inspectionClientFactory(saved)
        do {
            try await reopened.connectForInspection(password: saved.password)
            try Task.checkCancellation()
            client = reopened
            return reopened
        } catch {
            await reopened.close()
            throw error
        }
    }

    private func discardClient() async {
        let previous = client
        client = nil
        await previous?.close()
    }

    private func recordRead<Value>(isInspector: Bool = false, load: () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard !isWorking, confirmation == nil else { throw StoreError.busy }
        isWorking = true
        defer { isWorking = false }

        do {
            let value = try await load()
            try Task.checkCancellation()
            status = .connected
            result = nil
            return value
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            switch error {
            case DelugeError.methodUnavailable, DelugeError.responseTooLarge:
                throw error
            case DelugeError.unexpectedResponse where isInspector:
                throw error
            case DelugeError.sessionExpired, DelugeError.daemonUnavailable,
                 DelugeError.certificateApproval, DelugeError.certificateRejected:
                await discardClient()
            default:
                break
            }
            try Task.checkCancellation()
            status = .failed
            result = Self.message(for: error, pinned: saved?.fingerprint != nil)
            throw error
        }
    }

    private func serverDraft() throws -> ServerDraft {
        let address = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = try DelugeEndpoint(address.contains("://") ? address : "https://" + address)
        return ServerDraft(endpoint: endpoint, password: draftPassword, name: SavedConnection.normalizedName(draftName))
    }

    private func test(_ draft: ServerDraft, fingerprint: String?) async -> Bool {
        isWorking = true
        serverDraftResult = nil
        defer { isWorking = false }

        let endpoint = draft.endpoint
        let password = draft.password.isEmpty && endpoint == savedEndpoint
            ? saved?.password ?? "" : draft.password
        let candidate = DelugeClient(endpoint: endpoint, approvedFingerprint: fingerprint)
        let profile = SavedConnection(
            endpoint: endpoint, fingerprint: fingerprint, password: password, name: draft.name
        )

        do {
            _ = try await candidate.connect(password: password)
            try Task.checkCancellation()
        } catch {
            await candidate.close()
            if case DelugeError.certificateApproval(let fingerprint) = error,
               (try? serverDraft()) == draft, !Task.isCancelled {
                pendingConfirmation = (.certificate(endpoint, fingerprint: fingerprint), draft)
            } else {
                serverDraftResult = Self.message(for: error, pinned: fingerprint != nil)
            }
            return false
        }

        guard (try? serverDraft()) == draft else {
            await candidate.close()
            serverDraftResult = "The server settings changed. Review them and try again."
            return false
        }

        do {
            try profileStorage.write(profile)
        } catch {
            await candidate.close()
            serverDraftResult = "Floodlight could not save the connection in the Keychain."
            return false
        }

        let previous = client
        updateSavedProfile(profile)
        client = candidate
        resetServerDraft()
        status = .connected
        result = nil
        await previous?.close()
        return true
    }

    private func updateSavedProfile(_ profile: SavedConnection?) {
        if saved?.endpoint != profile?.endpoint
            || saved?.password != profile?.password
            || saved?.fingerprint != profile?.fingerprint {
            profileRevision += 1
        }
        saved = profile
    }

    private func loadSavedConnection(publishStatus: Bool = true) throws {
        updateSavedProfile(try profileStorage.read())
        needsKeychainRead = false
        if publishStatus || saved == nil || status == .storageUnavailable {
            status = saved == nil ? .unconfigured : .saved
            result = nil
        }
    }

    nonisolated static func message(for error: Error, pinned: Bool = false) -> String {
        switch error {
        case StoreError.noConnection:
            "Connect to Deluge Web in Server."
        case StoreError.keychain:
            "Floodlight could not access the connection in the Keychain."
        case DelugeError.invalidEndpoint:
            "Enter a Deluge Web URL without credentials, a query, or a fragment."
        case DelugeError.localNetworkDenied:
            "Local Network access is off. Allow access for Floodlight in Settings and try again."
        case DelugeError.unreachable:
            "Floodlight could not reach the Deluge Web server."
        case DelugeError.invalidPassword:
            "Deluge Web rejected the password."
        case DelugeError.sessionExpired:
            "The Deluge Web session expired."
        case DelugeError.daemonSetup:
            "Configure exactly one daemon in the Deluge Web connection manager."
        case DelugeError.daemonUnavailable:
            "Deluge Web is reachable, but its daemon is disconnected or unavailable."
        case DelugeError.methodUnavailable:
            "This read is unavailable on the Deluge Web server."
        case DelugeError.responseTooLarge:
            "Additional Fields exceeded the 32 MiB response limit."
        case DelugeError.certificateApproval:
            "Review the certificate in Server with Save & Test."
        case DelugeError.certificateRejected where pinned:
            "The server certificate failed verification. If you switched to a system-trusted certificate, forget the connection and add it again."
        case DelugeError.certificateRejected:
            "The server certificate failed verification."
        case is CancellationError:
            "Connection test canceled."
        default:
            "Deluge Web returned an unexpected response."
        }
    }
}

struct SavedConnection: Codable {
    let endpoint: DelugeEndpoint
    let fingerprint: String?
    let password: String

    let name: String?

    init(endpoint: DelugeEndpoint, fingerprint: String?, password: String, name: String? = nil) {
        self.endpoint = endpoint
        self.fingerprint = fingerprint
        self.password = password
        self.name = Self.normalizedName(name)
    }

    static func normalizedName(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Floodlight.Deluge",
            kSecAttrAccount as String: "Saved connection",
            kSecAttrSynchronizable as String: false
        ]
    }

    static func read() throws -> Self? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let data = item as? Data,
              let profile = try? JSONDecoder().decode(Self.self, from: data)
        else { throw ConnectionStore.StoreError.keychain }
        return profile
    }

    func write() throws {
        let data = try JSONEncoder().encode(self)
        let update: [String: Any] = [kSecValueData as String: data]
        let query = Self.query
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw ConnectionStore.StoreError.keychain }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw ConnectionStore.StoreError.keychain
        }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ConnectionStore.StoreError.keychain
        }
    }
}
