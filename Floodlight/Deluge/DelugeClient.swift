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
    let fileCount: Int?

    init(
        id: String, name: String, state: String, progress: Double,
        downloadRate: Int?, uploadRate: Int?, eta: Int?, fileCount: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.progress = progress
        self.downloadRate = downloadRate
        self.uploadRate = uploadRate
        self.eta = eta
        self.fileCount = fileCount
    }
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

    func submitOptions(
        _ edits: [TorrentOption: TorrentOptionEdit], id: String,
        checkScope: @MainActor @Sendable () throws -> Void = {}
    ) async throws -> TorrentOptionResult {
        try await checkScope()
        try Task.checkCancellation()
        guard !id.isEmpty else { return .unsent("The torrent ID is missing.") }
        guard !edits.isEmpty else { return .unsent("There are no changes to save.") }
        guard !closed, authenticated, !connecting else {
            return .unsent("The Deluge Web session expired.")
        }

        let options = edits.keys.sorted { $0.rawValue < $1.rawValue }
        let dependencyKeys = edits[.prioritizeFirstLast] == nil ? [] : [TorrentOption.pieceCountKey]
        let keys = options.flatMap(\.statusKeys).sorted() + dependencyKeys
        let status: [String: TorrentJSON]
        do {
            guard let current = try await scopedTorrentStatus(id: id, keys: keys, checkScope: checkScope) else {
                return .removed
            }
            status = current
        } catch {
            try await checkScope()
            try Task.checkCancellation()
            if error is CancellationError { throw CancellationError() }
            invalidateCommandSession(for: error)
            return .unsent("Floodlight could not read the torrent’s current options.")
        }
        if edits[.prioritizeFirstLast] != nil, !TorrentOption.prioritizeFirstLast.dependencySatisfied(in: status) {
            return .invalidPreflight(status, reason: "Refresh after Deluge has received the torrent metadata.")
        }

        var changes: [String: Any] = [:]
        var readbackKeys: [String] = []
        var hasConflict = false
        for option in options {
            guard let edit = edits[option], let current = option.reported(in: status),
                  let baseline = option.value(from: edit.baseline),
                  let desired = option.value(from: edit.desired), desired != .integer(0) else {
                return .invalidPreflight(status, reason: "Refresh to check the current value for \(option.title).")
            }
            hasConflict = hasConflict || current != baseline
            guard current != desired else { continue }
            readbackKeys.append(contentsOf: option.statusKeys)
            switch (current, desired) {
            case (.object(let currentFields), .object(let desiredFields)):
                for (key, value) in desiredFields where value != currentFields[key] {
                    changes[key] = value.optionParameter
                }
            default:
                changes[option.rawValue] = desired.optionParameter
            }
        }
        if hasConflict { return .conflict(status) }
        guard !changes.isEmpty else { return .verified(status, rejection: nil) }

        let dispatch = try await dispatchCommand(
            "core.set_torrent_options", params: [[id], changes], result: .null,
            preparationFailure: "Floodlight could not prepare the option changes.", checkScope: checkScope
        )
        try await checkScope()
        let rejection: String?
        let unconfirmed = "Floodlight could not confirm Deluge’s response to the option changes."
        let changedRatio = readbackKeys.contains(TorrentRatioRule.enabledKey)
        switch dispatch {
        case .unsent(let message):
            return .unsent(message)
        case .reply(.error(1, _)):
            authenticated = false
            return .verified([:], rejection: "The Deluge Web session expired.")
        case .reply(.error(2, _)):
            return .unavailable("Editing torrent options is unavailable on the Deluge Web server.")
        case .reply(.error(_, _)):
            rejection = "Deluge rejected the option changes."
        case .reply(.success(true)):
            rejection = nil
        default:
            guard changedRatio else { return .uncertain(unconfirmed) }
            rejection = nil
        }

        do {
            guard let readback = try await scopedTorrentStatus(
                id: id, keys: readbackKeys.sorted() + dependencyKeys, checkScope: checkScope
            ) else { return .removedAfterSubmission }
            if case .unconfirmed = dispatch { return .uncertain(unconfirmed) }
            return .verified(readback, rejection: rejection)
        } catch {
            try await checkScope()
            invalidateCommandSession(for: error)
            if changedRatio { return .uncertain("Floodlight could not verify the submitted option changes.") }
            return .verified([:], rejection: rejection)
        }
    }

    func submitAdd(
        _ source: TorrentAddSource, downloadLocation: String?,
        checkScope: @MainActor @Sendable () throws -> Void = {}
    ) async throws -> TorrentAddOutcome {
        try await checkScope()
        try Task.checkCancellation()
        guard let source = source.validated else { return .unsent("Choose a valid torrent file or link.") }
        guard !closed, authenticated, !connecting else {
            return .unsent("The Deluge Web session expired.")
        }

        var options: [String: String] = [:]
        if let downloadLocation {
            let defaultLocation: String
            do {
                defaultLocation = try await addDefaultLocation()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return .unsent("Floodlight could not verify the server’s default download location.")
            }
            guard TorrentStoragePath.isCompatible(downloadLocation, with: defaultLocation) else {
                return .unsent("Enter an absolute path using the server’s path style.")
            }
            options["download_location"] = downloadLocation
        }

        let method: String
        let params: [Any]
        switch source {
        case .file(let name, let data):
            method = "core.add_torrent_file"
            params = [name, data.base64EncodedString(), options]
        case .url(let link):
            method = "core.add_torrent_url"
            params = [link, options]
        case .magnet(let link):
            method = "core.add_torrent_magnet"
            params = [link, options]
        }

        switch try await dispatchCommand(
            method, params: params, result: .torrentID,
            preparationFailure: "Floodlight could not prepare the add request.",
            checkScope: checkScope
        ) {
        case .unsent(let message):
            return .unsent(message)
        case .reply(.added(let id)):
            return .added(id)
        case .reply(.success(false)):
            return .rejected("Deluge rejected the torrent.")
        case .reply(.error(1, _)):
            authenticated = false
            return .rejected("The Deluge Web session expired.")
        case .reply(.error(2, _)):
            return .rejected("Adding torrents is unavailable on the Deluge Web server.")
        case .reply(.error(let code, let message)):
            return Self.addError(code: code, message: message)
        default:
            return .unconfirmed
        }
    }

    func addDefaultLocation() async throws -> String {
        let location: String = try await readAddSetting("core.get_config_value", params: ["download_location"])
        guard TorrentStoragePath.directoryPrefix(location) != nil else { throw DelugeError.unexpectedResponse }
        return location
    }

    func addFolders(in path: String) async throws -> [String] {
        guard let prefix = TorrentStoragePath.directoryPrefix(path) else { throw DelugeError.unexpectedResponse }
        let options: [String: Any] = ["completion_text": prefix, "show_hidden_files": false]
        let result: FolderCompletions = try await readAddSetting("core.get_completion_paths", params: [options])
        return Array(result.paths.lazy.compactMap { entry -> String? in
            guard let candidate = entry.storageString,
                  TorrentStoragePath.isCompatible(candidate, with: path) else { return nil }
            return candidate
        }.prefix(100))
    }

    private func readAddSetting<Result: Decodable>(_ method: String, params: [Any]) async throws -> Result {
        try Task.checkCancellation()
        guard !closed, authenticated, !connecting else { throw DelugeError.sessionExpired }
        do {
            return try await rpc(method, params: params, isInspectorRead: true)
        } catch InspectorRPCFailure.daemonStatusUnknown {
            throw DelugeError.unexpectedResponse
        } catch {
            invalidateCommandSession(for: error)
            throw error
        }
    }

    private static func addError(code: Int, message: String?) -> TorrentAddOutcome {
        let prefix: String
        switch code {
        case 3:
            prefix = "AddTorrentError: "
        case 4:
            prefix = "Failure: [Failure instance: Traceback (failure with no frames): <class 'deluge.error.AddTorrentError'>: "
        default:
            return .unconfirmed
        }
        guard let message, message.hasPrefix(prefix) else { return .unconfirmed }
        let detail = message.dropFirst(prefix.count)
        if detail.hasPrefix("Torrent already in session (") || detail.hasPrefix("Torrent already being added (") {
            return .duplicate
        }
        if detail.hasPrefix("Unable to add torrent, decoding filedump failed:") {
            return .rejected("Deluge could not read the torrent file.")
        }
        if detail.hasPrefix("Unable to add magnet, invalid magnet info:") {
            return .rejected("Deluge could not read the magnet link.")
        }
        return .unconfirmed
    }

    func storageStatus(
        id: String, checkScope: @MainActor @Sendable () throws -> Void = {}
    ) async throws -> TorrentStorageStatus? {
        guard let fields = try await scopedTorrentStatus(
            id: id, keys: TorrentStorageStatus.keys, checkScope: checkScope
        ) else { return nil }
        guard let status = TorrentStorageStatus(.object(fields)) else { throw DelugeError.unexpectedResponse }
        return status
    }

    private func scopedTorrentStatus(
        id: String, keys: [String], checkScope: @MainActor @Sendable () throws -> Void
    ) async throws -> [String: TorrentJSON]? {
        try await checkScope()
        try Task.checkCancellation()
        guard !id.isEmpty else { throw DelugeError.unexpectedResponse }
        guard !closed, authenticated, !connecting else { throw DelugeError.sessionExpired }

        let value: TorrentJSON
        do {
            let statusKeys = keys.contains("hash") ? keys : ["hash"] + keys
            value = try await readTorrent(id: id, read: .status(keys: statusKeys))
        } catch InspectorRPCFailure.daemonStatusUnknown {
            try await confirmTorrentRemoval(id: id, checkScope: checkScope)
            return nil
        }

        try await checkScope()
        try Task.checkCancellation()
        if value == .object([:]) {
            try await confirmTorrentRemoval(id: id, checkScope: checkScope)
            return nil
        }
        guard case .object(let fields) = value, fields["hash"] == .string(id) else {
            throw DelugeError.unexpectedResponse
        }
        return fields.filter { keys.contains($0.key) }
    }

    private func confirmTorrentRemoval(
        id: String, checkScope: @MainActor @Sendable () throws -> Void
    ) async throws {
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
        switch try await dispatchCommand(
            method, params: params, result: result, preparationFailure: preparationFailure, checkScope: checkScope
        ) {
        case .unsent(let message):
            return .unsent(message)
        case .reply(.success(true)):
            return .acknowledged
        case .reply(.success(false)):
            return .rejected("Deluge rejected the removal.")
        case .reply(.error(1, _)):
            authenticated = false
            return .rejected("The Deluge Web session expired.")
        case .reply(.error(2, _)):
            return .rejected(unavailable)
        default:
            return .unconfirmed
        }
    }

    private func dispatchCommand(
        _ method: String, params: [Any], result: CommandReply.ExpectedResult,
        preparationFailure: String, checkScope: @MainActor @Sendable () throws -> Void
    ) async throws -> CommandDispatch {
        try await checkScope()
        try Task.checkCancellation()
        guard !closed, authenticated else { return .unsent("The Deluge Web session expired.") }
        let request: URLRequest
        let requestID: Int
        do {
            (request, requestID) = try makeRequest(method, params: params)
        } catch {
            invalidateCommandSession(for: error)
            return .unsent(preparationFailure)
        }

        try Task.checkCancellation()
        let response = try? await session.data(for: request)
        if delegate.certificateFailure != nil { authenticated = false }
        guard let (data, response) = response,
              !closed, !Task.isCancelled, authenticated, isExpectedResponse(response),
              let reply = CommandReply(data: data, expectedResult: result), reply.id == requestID
        else { return .unconfirmed }

        return .reply(reply.outcome)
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
        let fields = ["name", "state", "progress", "download_payload_rate", "upload_payload_rate", "eta", "num_files"]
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

private struct FolderCompletions: Decodable {
    let paths: [TorrentJSON]
}

private enum CommandDispatch {
    case unsent(String)
    case unconfirmed
    case reply(CommandReply.Outcome)
}

private extension TorrentJSON {
    var optionParameter: Any? {
        switch self {
        case .integer(let value): value
        case .number(let value): value
        case .bool(let value): value
        default: nil
        }
    }
}

private struct CommandReply {
    enum ExpectedResult {
        case null
        case boolean
        case torrentID
    }

    enum Outcome {
        case success(Bool)
        case added(String)
        case error(Int, String?)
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
            case .torrentID:
                if object["result"] is NSNull {
                    outcome = .success(false)
                } else {
                    guard let id = object["result"] as? String, TorrentAddSource.isHexInfoHash(id) else { return nil }
                    outcome = .added(id)
                }
            }
        case let error as [String: Any]:
            guard object["result"] is NSNull, let code = Self.integer(error["code"]) else { return nil }
            outcome = .error(code, error["message"] as? String)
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
        let fileCount: Int?

        enum CodingKeys: String, CodingKey {
            case name, state, progress, eta
            case downloadRate = "download_payload_rate"
            case uploadRate = "upload_payload_rate"
            case fileCount = "num_files"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decode(String.self, forKey: .name)
            state = try values.decode(String.self, forKey: .state)
            progress = try values.decode(Double.self, forKey: .progress)
            downloadRate = try values.decodeIfPresent(Int.self, forKey: .downloadRate)
            uploadRate = try values.decodeIfPresent(Int.self, forKey: .uploadRate)
            eta = try values.decodeIfPresent(Int.self, forKey: .eta)
            let count = try? values.decode(Int.self, forKey: .fileCount)
            fileCount = count.flatMap { $0 >= 0 ? $0 : nil }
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
                eta: torrent.eta.flatMap { $0 > 0 ? $0 : nil }, fileCount: torrent.fileCount
            )
        }
        return TorrentSnapshot(torrents: statuses, downloadRate: stats?.downloadRate, uploadRate: stats?.uploadRate)
    }
}
