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

    var draftURL = ""
    var draftPassword = ""
    private(set) var status: Status = .unconfigured
    private(set) var result: String?
    private(set) var confirmation: Confirmation?
    private(set) var isWorking = false
    private(set) var profileRevision = 0

    private var saved: SavedConnection?
    private var client: DelugeClient?
    private var needsKeychainRead = true

    let friendlyTitles: TorrentTitleStore

    var savedEndpoint: DelugeEndpoint? { saved?.endpoint }

    init(friendlyTitles: TorrentTitleStore = TorrentTitleStore()) {
        self.friendlyTitles = friendlyTitles
        do {
            try loadSavedConnection()
            draftURL = saved?.endpoint.baseURL.absoluteString ?? ""
        } catch {
            status = .storageUnavailable
            result = "Floodlight could not read the saved connection from the Keychain."
        }
    }

    func saveAndTest() async {
        guard !isWorking, confirmation == nil else { return }

        do {
            if needsKeychainRead {
                try loadSavedConnection()
            }
            let address = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let endpoint = try DelugeEndpoint(address.contains("://") ? address : "https://" + address)
            if !endpoint.isHTTPS, endpoint != savedEndpoint {
                confirmation = .unencrypted(endpoint)
                result = nil
                return
            }

            let fingerprint = endpoint == savedEndpoint ? saved?.fingerprint : nil
            await test(endpoint, fingerprint: fingerprint)
        } catch {
            result = Self.message(for: error)
        }
    }

    func acceptConfirmation() async {
        guard !isWorking, let confirmation else { return }
        self.confirmation = nil

        switch confirmation {
        case .unencrypted(let endpoint):
            await test(endpoint, fingerprint: nil)
        case .certificate(let endpoint, let fingerprint):
            await test(endpoint, fingerprint: fingerprint)
        }
    }

    func declineConfirmation() {
        guard let confirmation else { return }
        self.confirmation = nil

        switch confirmation {
        case .unencrypted:
            result = "Unencrypted connection canceled."
        case .certificate:
            result = "Certificate approval declined."
        }
    }

    func forget() async {
        guard !isWorking, confirmation == nil else { return }
        isWorking = true
        defer { isWorking = false }

        do {
            if needsKeychainRead {
                try loadSavedConnection(publishStatus: false)
            }
        } catch {
            result = "Floodlight could not read the saved connection from the Keychain."
            return
        }

        if let endpoint = savedEndpoint {
            do {
                try friendlyTitles.removeAll(for: endpoint.baseURL)
            } catch {
                result = "Floodlight could not clear the saved titles for this server."
                return
            }
        }

        do {
            try SavedConnection.delete()
        } catch {
            result = "Floodlight could not remove the connection from the Keychain."
            return
        }

        let previous = client
        needsKeychainRead = false
        if saved != nil { profileRevision += 1 }
        saved = nil
        client = nil
        draftURL = ""
        draftPassword = ""
        result = nil
        status = .unconfigured
        await previous?.close()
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
        let reopened = DelugeClient(endpoint: saved.endpoint, approvedFingerprint: saved.fingerprint)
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

    private func test(_ endpoint: DelugeEndpoint, fingerprint: String?) async {
        isWorking = true
        result = nil
        defer { isWorking = false }

        let password = draftPassword.isEmpty && endpoint == savedEndpoint
            ? saved?.password ?? "" : draftPassword
        let candidate = DelugeClient(endpoint: endpoint, approvedFingerprint: fingerprint)
        let profile = SavedConnection(endpoint: endpoint, fingerprint: fingerprint, password: password)

        do {
            _ = try await candidate.connect(password: password)
            try Task.checkCancellation()
            try profile.write()
        } catch {
            await candidate.close()
            if case DelugeError.certificateApproval(let fingerprint) = error {
                confirmation = .certificate(endpoint, fingerprint: fingerprint)
            } else {
                result = Self.message(for: error, pinned: fingerprint != nil)
            }
            return
        }

        let previous = client
        if saved != profile { profileRevision += 1 }
        saved = profile
        client = candidate
        draftURL = endpoint.baseURL.absoluteString
        draftPassword = ""
        status = .connected
        await previous?.close()
    }

    private func loadSavedConnection(publishStatus: Bool = true) throws {
        let profile = try SavedConnection.read()
        if saved != profile { profileRevision += 1 }
        saved = profile
        needsKeychainRead = false
        if publishStatus || saved == nil {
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

private struct SavedConnection: Codable, Equatable {
    let endpoint: DelugeEndpoint
    let fingerprint: String?
    let password: String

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
