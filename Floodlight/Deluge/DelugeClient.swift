import CoreFoundation
import Foundation

struct TorrentSnapshot: Equatable, Sendable {
    let torrents: [TorrentStatus]
    let downloadRate: Int?
    let uploadRate: Int?
}

struct TorrentStatus: Equatable, Sendable {
    let id: String
    let name: String
    let state: String
    let progress: Double
    let downloadRate: Int?
    let uploadRate: Int?
    let eta: Int?
}

actor DelugeClient {
    private let endpoint: DelugeEndpoint
    private let session: URLSession
    private let delegate: DelugeSessionDelegate
    private var requestID = 0
    private var closed = false
    private var connecting = false
    private(set) var authenticated = false

    init(
        endpoint: DelugeEndpoint,
        approvedFingerprint: String? = nil,
        configuration: URLSessionConfiguration = .ephemeral
    ) {
        self.endpoint = endpoint
        delegate = DelugeSessionDelegate(endpoint: endpoint, approvedFingerprint: approvedFingerprint)
        // Keep the injectable protocol classes and time limits from the supplied configuration.
        let ephemeral = URLSessionConfiguration.ephemeral
        ephemeral.protocolClasses = configuration.protocolClasses
        ephemeral.timeoutIntervalForRequest = min(configuration.timeoutIntervalForRequest, 8)
        ephemeral.timeoutIntervalForResource = min(configuration.timeoutIntervalForResource, 12)
        ephemeral.urlCredentialStorage = nil
        ephemeral.urlCache = nil
        session = URLSession(configuration: ephemeral, delegate: delegate, delegateQueue: nil)
    }

    @discardableResult
    func connect(password: String) async throws -> TorrentSnapshot {
        try await open(password: password) { try await readSnapshot() }
    }

    func connectForInspection(password: String) async throws {
        try await open(password: password) {}
    }

    private func open<Result>(password: String, load: () async throws -> Result) async throws -> Result {
        guard !closed, !connecting else { throw DelugeError.unexpectedResponse }
        connecting = true
        authenticated = false
        defer { connecting = false }

        try await authenticate(password: password)
        let result = try await load()
        guard !closed else { throw CancellationError() }
        try Task.checkCancellation()
        authenticated = true
        return result
    }

    private func authenticate(password: String) async throws {
        if endpoint.isHTTPS {
            let _: Bool = try await rpc("auth.check_session")
        }
        let accepted: Bool = try await rpc("auth.login", params: [password])
        guard accepted else { throw DelugeError.invalidPassword }

        let hosts: [DaemonHost] = try await rpc("web.get_hosts")
        guard hosts.count == 1, let host = hosts.first else { throw DelugeError.daemonSetup }

        let connected: Bool = try await rpc("web.connected")
        if !connected {
            let _: [String]? = try await rpc("web.connect", params: [host.id], rpcFailure: .daemonUnavailable)
            let verified: Bool = try await rpc("web.connected")
            guard verified else { throw DelugeError.daemonUnavailable }
        }
    }

    func snapshot() async throws -> TorrentSnapshot {
        guard !closed, authenticated, !connecting else { throw DelugeError.sessionExpired }
        return try await readSnapshot()
    }

    func inspectTorrent(id: String, read: TorrentDetailRead) async throws -> TorrentJSON {
        guard !closed, authenticated, !connecting else { throw DelugeError.sessionExpired }
        do {
            return try await readTorrent(id: id, read: read)
        } catch InspectorRPCFailure.daemonStatusUnknown {
            let connected: Bool? = try? await rpc("web.connected")
            guard !closed else { throw CancellationError() }
            try Task.checkCancellation()
            if connected == false { throw DelugeError.daemonUnavailable }
            throw DelugeError.unexpectedResponse
        }
    }

    func submitTransfer(
        _ command: TorrentTransferCommand, id: String,
        checkScope: @MainActor @Sendable () throws -> Void = {}
    ) async throws -> TorrentTransferOutcome {
        try Task.checkCancellation()
        guard !id.isEmpty else { return .unsent("The torrent ID is missing.") }
        guard !closed, authenticated, !connecting else {
            return .unsent("The Deluge Web session expired.")
        }

        let status: TransferPreflight
        do {
            status = try await rpc("core.get_torrent_status", params: [id, ["hash", "state"]])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            invalidateCommandSession(for: error)
            return .unsent("Floodlight could not verify the torrent’s current state.")
        }
        guard status.hash.caseInsensitiveCompare(id) == .orderedSame else {
            return .unsent("Deluge returned a different torrent.")
        }
        guard TorrentTransferCommand.available(for: status.state) == command else {
            return .unsent("The torrent’s state changed.")
        }

        return try await submitCommand(
            command.method, params: [id], result: .null,
            preparationFailure: "Floodlight could not prepare the transfer request.",
            unavailable: "This transfer command is unavailable on the Deluge Web server.",
            checkScope: checkScope
        )
    }

    func removeTorrent(
        _ choice: TorrentRemovalChoice, id: String,
        checkScope: @MainActor @Sendable () throws -> Void = {}
    ) async throws -> TorrentTransferOutcome {
        try await checkScope()
        try Task.checkCancellation()
        guard !id.isEmpty else { return .unsent("The torrent ID is missing.") }
        guard !closed, authenticated, !connecting else {
            return .unsent("The Deluge Web session expired.")
        }

        let status: RemovalPreflight
        do {
            status = try await rpc("core.get_torrent_status", params: [id, ["hash"]])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            invalidateCommandSession(for: error)
            return .unsent("Floodlight could not verify the torrent’s identity.")
        }
        guard status.hash == id else {
            return .unsent("Deluge returned a different torrent.")
        }

        return try await submitCommand(
            "core.remove_torrent", params: [id, choice == .deleteData], result: .boolean,
            preparationFailure: "Floodlight could not prepare the removal request.",
            unavailable: "Torrent removal is unavailable on the Deluge Web server.",
            checkScope: checkScope
        )
    }

    func submitStorage(
        _ command: TorrentStorageCommand, id: String,
        checkScope: @MainActor @Sendable () throws -> Void = {}
    ) async throws -> TorrentStorageSubmission {
        try await checkScope()
        try Task.checkCancellation()
        guard !id.isEmpty else {
            return TorrentStorageSubmission(outcome: .unsent("The torrent ID is missing."), baseline: nil)
        }
        guard !closed, authenticated, !connecting else {
            return TorrentStorageSubmission(outcome: .unsent("The Deluge Web session expired."), baseline: nil)
        }

        let status: TorrentStorageStatus
        do {
            let value = try await readTorrent(id: id, read: .status(keys: TorrentStorageStatus.keys))
            try await checkScope()
            try Task.checkCancellation()
            guard let decoded = TorrentStorageStatus(value), decoded.hash == id else {
                throw DelugeError.unexpectedResponse
            }
            status = decoded
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            invalidateCommandSession(for: error)
            return TorrentStorageSubmission(
                outcome: .unsent("Floodlight could not verify the torrent’s current storage status."), baseline: nil
            )
        }
        guard status.canSubmit else {
            return TorrentStorageSubmission(
                outcome: .unsent("The torrent’s current state or metadata does not allow storage actions."),
                baseline: status
            )
        }

        let method: String
        let params: [Any]
        switch command {
        case .move(let destination):
            guard let location = status.location, TorrentStoragePath.canMove(from: location, to: destination) else {
                return TorrentStorageSubmission(
                    outcome: .unsent("Enter a different absolute path using the server’s path style."),
                    baseline: status
                )
            }
            method = "core.move_storage"
            params = [[id], destination]
        case .recheck:
            method = "core.force_recheck"
            params = [[id]]
        }

        let outcome = try await submitCommand(
            method, params: params, result: .null,
            preparationFailure: "Floodlight could not prepare the storage request.",
            unavailable: "This storage command is unavailable on the Deluge Web server.",
            checkScope: checkScope
        )
        return TorrentStorageSubmission(outcome: outcome, baseline: status)
    }

    func storageStatus(
        id: String, checkScope: @MainActor @Sendable () throws -> Void = {}
    ) async throws -> TorrentStorageStatus? {
        try await checkScope()
        try Task.checkCancellation()
        guard !id.isEmpty else { throw DelugeError.unexpectedResponse }
        guard !closed, authenticated, !connecting else { throw DelugeError.sessionExpired }

        let value: TorrentJSON
        do {
            value = try await readTorrent(id: id, read: .status(keys: TorrentStorageStatus.keys))
        } catch InspectorRPCFailure.daemonStatusUnknown {
            return try await storageStatusAfterMissingRead(id: id, checkScope: checkScope)
        }

        try await checkScope()
        try Task.checkCancellation()
        if value == .object([:]) {
            return try await storageStatusAfterMissingRead(id: id, checkScope: checkScope)
        }
        guard let status = TorrentStorageStatus(value), status.hash == id else {
            throw DelugeError.unexpectedResponse
        }
        return status
    }

    private func storageStatusAfterMissingRead(
        id: String, checkScope: @MainActor @Sendable () throws -> Void
    ) async throws -> TorrentStorageStatus? {
        try await checkScope()
        try Task.checkCancellation()
        let value = try await inspectTorrent(id: id, read: .membership)
        try await checkScope()
        try Task.checkCancellation()
        guard case .array(let entries) = value else { throw DelugeError.unexpectedResponse }
        let ids = entries.compactMap(\.storageString)
        guard ids.count == entries.count,
              !ids.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw DelugeError.unexpectedResponse
        }
        return nil
    }

    private func invalidateCommandSession(for error: Error) {
        switch error {
        case DelugeError.sessionExpired, DelugeError.daemonUnavailable,
             DelugeError.certificateApproval, DelugeError.certificateRejected:
            authenticated = false
        default:
            break
        }
    }

    private func submitCommand(
        _ method: String, params: [Any], result: CommandReply.ExpectedResult,
        preparationFailure: String, unavailable: String,
        checkScope: @MainActor @Sendable () throws -> Void
    ) async throws -> TorrentTransferOutcome {
        try await checkScope()
        try Task.checkCancellation()
        guard !closed, authenticated else { return .unsent("The Deluge Web session expired.") }
        guard let (request, requestID) = try? makeRequest(method, params: params) else {
            return .unsent(preparationFailure)
        }

        let response = try? await session.data(for: request)
        if delegate.certificateFailure != nil { authenticated = false }
        guard let (data, response) = response,
              !closed, !Task.isCancelled, authenticated, isExpectedResponse(response),
              let reply = CommandReply(data: data, expectedResult: result), reply.id == requestID
        else { return .unconfirmed }

        switch reply.outcome {
        case .success(true):
            return .acknowledged
        case .success(false):
            return .rejected("Deluge rejected the removal.")
        case .error(1):
            authenticated = false
            return .rejected("The Deluge Web session expired.")
        case .error(2):
            return .rejected(unavailable)
        case .error:
            return .unconfirmed
        }
    }

    private func readTorrent(id: String, read: TorrentDetailRead) async throws -> TorrentJSON {
        switch read {
        case .status(let keys):
            return try await rpc(
                "core.get_torrent_status", params: [id, keys],
                isInspectorRead: true, maximumResponseBytes: keys.isEmpty ? 32 * 1024 * 1024 : nil
            )
        case .fileTree:
            return try await rpc("web.get_torrent_files", params: [id], isInspectorRead: true)
        case .magnet:
            return try await rpc("core.get_magnet_uri", params: [id], isInspectorRead: true)
        case .membership:
            return try await rpc("core.get_session_state", isInspectorRead: true)
        }
    }

    func close() {
        closed = true
        authenticated = false
        session.invalidateAndCancel()
    }

    private func readSnapshot() async throws -> TorrentSnapshot {
        let fields = ["name", "state", "progress", "download_payload_rate", "upload_payload_rate", "eta"]
        let result: SnapshotResult = try await rpc("web.update_ui", params: [fields, [String: String]()])
        return try result.snapshot()
    }

    private func rpc<Result: Decodable>(
        _ method: String, params: [Any] = [], rpcFailure: DelugeError = .unexpectedResponse,
        isInspectorRead: Bool = false, maximumResponseBytes: Int? = nil
    ) async throws -> Result {
        let (request, id) = try makeRequest(method, params: params)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if closed || Task.isCancelled { throw CancellationError() }
            if let certificateFailure = delegate.certificateFailure { throw certificateFailure }
            throw await transportError(error)
        }

        guard !closed, !Task.isCancelled else { throw CancellationError() }
        if let certificateFailure = delegate.certificateFailure { throw certificateFailure }
        guard isExpectedResponse(response) else { throw DelugeError.unexpectedResponse }
        if let maximumResponseBytes, data.count > maximumResponseBytes {
            throw DelugeError.responseTooLarge
        }
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(RPCEnvelope.self, from: data), envelope.id == id else {
            throw DelugeError.unexpectedResponse
        }
        if let error = envelope.error {
            if error.code == 1 && method != "auth.check_session" && method != "auth.login" {
                throw DelugeError.sessionExpired
            }
            if isInspectorRead {
                switch error.code {
                case 2: throw DelugeError.methodUnavailable
                case 3, 4: throw InspectorRPCFailure.daemonStatusUnknown
                default: break
                }
            }
            throw rpcFailure
        }
        guard let result = try? decoder.decode(RPCResult<Result>.self, from: data) else {
            throw DelugeError.unexpectedResponse
        }
        return result.result
    }

    private func makeRequest(_ method: String, params: [Any]) throws -> (URLRequest, Int) {
        guard !closed else { throw CancellationError() }
        if let certificateFailure = delegate.certificateFailure { throw certificateFailure }
        requestID += 1
        let id = requestID
        var request = URLRequest(url: endpoint.rpcURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["method": method, "params": params, "id": id])
        return (request, id)
    }

    private func isExpectedResponse(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(response.statusCode) && response.url == endpoint.rpcURL
    }

    private func transportError(_ error: Error) async -> DelugeError {
        switch (error as? URLError)?.code {
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            .certificateRejected
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .networkConnectionLost, .notConnectedToInternet, .dataNotAllowed:
            await LocalNetworkProbe.isDenied(for: endpoint) ? .localNetworkDenied : .unreachable
        default:
            .unreachable
        }
    }
}

private enum InspectorRPCFailure: Error {
    case daemonStatusUnknown
}

private struct RPCEnvelope: Decodable {
    struct RPCError: Decodable {
        let code: Int
    }

    let id: Int
    let error: RPCError?
}

private struct TransferPreflight: Decodable {
    let hash: String
    let state: String
}

private struct RemovalPreflight: Decodable {
    let hash: String
}

private struct CommandReply {
    enum ExpectedResult {
        case null
        case boolean
    }

    enum Outcome {
        case success(Bool)
        case error(Int)
    }

    let id: Int
    let outcome: Outcome

    init?(data: Data, expectedResult: ExpectedResult) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = Self.integer(object["id"])
        else { return nil }

        self.id = id
        switch object["error"] {
        case nil, is NSNull:
            switch expectedResult {
            case .null:
                guard object["result"] is NSNull else { return nil }
                outcome = .success(true)
            case .boolean:
                guard let result = object["result"] as? NSNumber,
                      CFGetTypeID(result) == CFBooleanGetTypeID()
                else { return nil }
                outcome = .success(result.boolValue)
            }
        case let error as [String: Any]:
            guard object["result"] is NSNull, let code = Self.integer(error["code"]) else { return nil }
            outcome = .error(code)
        default:
            return nil
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        switch String(cString: number.objCType) {
        case "d", "f": return nil
        default: return Int(number.stringValue)
        }
    }
}

private struct RPCResult<Value: Decodable>: Decodable {
    let result: Value
}

private struct DaemonHost: Decodable {
    let id: String

    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        id = try row.decode(String.self)
        guard !id.isEmpty else { throw DelugeError.unexpectedResponse }
    }
}

private struct SnapshotResult: Decodable {
    private struct Torrent: Decodable {
        let name: String
        let state: String
        let progress: Double
        let downloadRate: Int?
        let uploadRate: Int?
        let eta: Int?

        enum CodingKeys: String, CodingKey {
            case name, state, progress, eta
            case downloadRate = "download_payload_rate"
            case uploadRate = "upload_payload_rate"
        }
    }

    private struct Stats: Decodable {
        let downloadRate: Int?
        let uploadRate: Int?

        enum CodingKeys: String, CodingKey {
            case downloadRate = "download_rate"
            case uploadRate = "upload_rate"
        }
    }

    private enum CodingKeys: CodingKey {
        case connected, torrents, stats
    }

    private let connected: Bool
    private let torrents: [String: Torrent]?
    private let stats: Stats?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        connected = try values.decode(Bool.self, forKey: .connected)
        torrents = connected ? try values.decode([String: Torrent].self, forKey: .torrents) : nil
        stats = connected ? try values.decodeIfPresent(Stats.self, forKey: .stats) : nil
    }

    func snapshot() throws -> TorrentSnapshot {
        guard connected, let torrents else { throw DelugeError.daemonUnavailable }
        let statuses = try torrents.sorted { $0.key < $1.key }.map { id, torrent in
            guard !id.isEmpty, (0...100).contains(torrent.progress) else {
                throw DelugeError.unexpectedResponse
            }
            return TorrentStatus(
                id: id, name: torrent.name, state: torrent.state, progress: torrent.progress,
                downloadRate: torrent.downloadRate, uploadRate: torrent.uploadRate,
                eta: torrent.eta.flatMap { $0 > 0 ? $0 : nil }
            )
        }
        return TorrentSnapshot(torrents: statuses, downloadRate: stats?.downloadRate, uploadRate: stats?.uploadRate)
    }
}
