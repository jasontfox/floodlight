import Foundation
import Synchronization
import XCTest
@testable import Floodlight

final class DelugeClientTests: XCTestCase {
    func testEndpointNormalizationAndInvalidComponents() throws {
        let endpoint = try DelugeEndpoint("HTTPS://Example.LOCAL:443/deluge///")
        XCTAssertEqual(endpoint.baseURL.absoluteString, "https://example.local/deluge")
        XCTAssertEqual(endpoint.rpcURL.absoluteString, "https://example.local/deluge/json")
        XCTAssertEqual(endpoint.host, "example.local")
        XCTAssertEqual(endpoint.port, 443)
        XCTAssertTrue(endpoint.isHTTPS)
        XCTAssertEqual(try DelugeEndpoint("https://example.local:8443").port, 8443)
        XCTAssertEqual(try DelugeEndpoint("http://example.local:80").baseURL.absoluteString, "http://example.local")

        for address in ["ftp://example.local", "https://user:password@example.local",
                        "https://example.local/?query", "https://example.local/#fragment"] {
            XCTAssertThrowsError(try DelugeEndpoint(address))
        }
    }

    func testConnectsSoleDaemonAndDecodesSnapshot() async throws {
        let (client, script) = try mock([
            .init("auth.login", params: ["test-password"], result: true),
            .init("web.get_hosts", result: [["daemon-id", "daemon", 58846, "Offline"]]),
            .init("web.connected", result: false),
            .init("web.connect", params: ["daemon-id"], result: []),
            .init("web.connected", result: true),
            .init("web.update_ui", result: [
                "connected": true,
                "stats": ["download_rate": 2048, "upload_rate": 128],
                "torrents": ["torrent-id": [
                    "name": "example", "state": "Future State", "progress": 75.5,
                    "download_payload_rate": 1024, "upload_payload_rate": 64, "eta": 7
                ]]
            ])
        ])
        let snapshot = try await client.connect(password: "test-password")
        XCTAssertEqual(snapshot.downloadRate, 2048)
        XCTAssertEqual(snapshot.uploadRate, 128)
        let torrent = try XCTUnwrap(snapshot.torrents.first)
        XCTAssertEqual(torrent.id, "torrent-id")
        XCTAssertEqual(torrent.name, "example")
        XCTAssertEqual(torrent.state, "Future State")
        XCTAssertEqual(torrent.progress, 75.5)
        XCTAssertEqual(torrent.downloadRate, 1024)
        XCTAssertEqual(torrent.uploadRate, 64)
        XCTAssertEqual(torrent.eta, 7)
        await client.close()
        script.assertFinished()
    }

    func testRejectsZeroOrMultipleConfiguredDaemons() async throws {
        let daemon: [Any] = ["daemon-id", "daemon", 58846, "Online"]
        for hosts in [[], [daemon, daemon]] {
            let (client, script) = try mock([
                .init("auth.login", result: true),
                .init("web.get_hosts", result: hosts)
            ])
            await expect(.daemonSetup) { try await client.connect(password: "test-password") }
            script.assertFinished()
        }
    }

    func testEmptyQueueAndSubsequentDaemonDisconnect() async throws {
        let (client, script) = try mock(connected + [
            .init("web.update_ui", result: ["connected": true, "stats": [:], "torrents": [:]]),
            .init("web.update_ui", result: ["connected": false])
        ])
        let snapshot = try await client.connect(password: "test-password")
        XCTAssertTrue(snapshot.torrents.isEmpty)
        await expect(.daemonUnavailable) { try await client.snapshot() }
        script.assertFinished()
    }

    func testMapsPasswordFailureAndSessionExpiry() async throws {
        let (rejected, rejectedScript) = try mock([.init("auth.login", result: false)])
        await expect(.invalidPassword) { try await rejected.connect(password: "bad-password") }
        rejectedScript.assertFinished()

        let (expired, expiredScript) = try mock(connected + [
            .init("web.update_ui", result: ["connected": true, "stats": [:], "torrents": [:]]),
            .init("web.update_ui", errorCode: 1)
        ])
        _ = try await expired.connect(password: "test-password")
        await expect(.sessionExpired) { try await expired.snapshot() }
        expiredScript.assertFinished()
    }

    func testMalformedSnapshotFails() async throws {
        let (client, script) = try mock(connected + [
            .init("web.update_ui", result: ["connected": true, "stats": [:], "torrents": []])
        ])
        await expect(.unexpectedResponse) { try await client.connect(password: "test-password") }
        script.assertFinished()
    }

    func testInspectorReadsUseSelectedIDAndKeepQueueKeysCompact() async throws {
        let queueKeys = ["name", "state", "progress", "download_payload_rate", "upload_payload_rate", "eta"]
        let keys = ["hash", "name"]
        let (client, script) = try mock(connected + [
            .init("web.update_ui", params: [queueKeys, [:]],
                  result: ["connected": true, "stats": [:], "torrents": [:]]),
            .init("core.get_torrent_status", params: ["selected", keys],
                  result: ["hash": "selected", "name": "Duplicate"]),
            .init("web.get_torrent_files", params: ["selected"], result: ["contents": [:]]),
            .init("core.get_magnet_uri", params: ["selected"], errorCode: 2),
            .init("core.get_session_state", params: [], result: ["other", "selected"])
        ])
        _ = try await client.connect(password: "test-password")
        let status = try await client.inspectTorrent(id: "selected", read: .status(keys: keys))
        XCTAssertEqual(status, .object(["hash": .string("selected"), "name": .string("Duplicate")]))
        let files = try await client.inspectTorrent(id: "selected", read: .fileTree)
        XCTAssertEqual(files, .object(["contents": .object([:])]))
        await expect(.methodUnavailable) { try await client.inspectTorrent(id: "selected", read: .magnet) }
        let membership = try await client.inspectTorrent(id: "selected", read: .membership)
        XCTAssertEqual(membership, .array([.string("other"), .string("selected")]))
        script.assertFinished()
    }

    func testInspectorRejectsOversizedAllFieldsAndStillReadsTargetedStatus() async throws {
        let (client, script) = try mock(connected + [
            .init("web.update_ui", result: ["connected": true, "stats": [:], "torrents": [:]]),
            .init("core.get_torrent_status", params: ["selected", []],
                  result: ["padding": String(repeating: "x", count: 32 * 1024 * 1024)]),
            .init("core.get_torrent_status", params: ["selected", ["hash"]], result: ["hash": "selected"])
        ])
        _ = try await client.connect(password: "test-password")
        await expect(.responseTooLarge) { try await client.inspectTorrent(id: "selected", read: .status(keys: [])) }
        let status = try await client.inspectTorrent(id: "selected", read: .status(keys: ["hash"]))
        XCTAssertEqual(status, .object(["hash": .string("selected")]))
        script.assertFinished()
    }

    private var connected: [RPCStep] {
        [
            .init("auth.login", result: true),
            .init("web.get_hosts", result: [["daemon-id", "daemon", 58846, "Online"]]),
            .init("web.connected", result: true)
        ]
    }

    private func mock(_ steps: [RPCStep]) throws -> (DelugeClient, RPCScript) {
        let host = UUID().uuidString.lowercased() + ".test"
        let endpoint = try DelugeEndpoint("http://\(host)/deluge")
        let script = RPCScript(steps)
        MockRPCProtocol.scripts.withLock { $0[host] = script }
        addTeardownBlock {
            MockRPCProtocol.scripts.withLock { $0[host] = nil }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockRPCProtocol.self]
        return (DelugeClient(endpoint: endpoint, configuration: configuration), script)
    }

    private func expect<Result>(_ expected: DelugeError, file: StaticString = #filePath, line: UInt = #line,
                        _ call: () async throws -> Result) async {
        do {
            _ = try await call()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? DelugeError, expected, file: file, line: line)
        }
    }
}

// These immutable fixtures contain only Foundation JSON values.
private struct RPCStep: @unchecked Sendable {
    let method: String
    let params: [Any]?
    let result: Any
    let error: Any

    init(_ method: String, params: [Any]? = nil, result: Any) {
        self.method = method
        self.params = params
        self.result = result
        error = NSNull()
    }

    init(_ method: String, params: [Any]? = nil, errorCode: Int) {
        self.method = method
        self.params = params
        result = NSNull()
        error = ["code": errorCode, "message": "fixture error"]
    }
}


private final class RPCScript: Sendable {
    private let steps: Mutex<[RPCStep]>

    init(_ steps: [RPCStep]) {
        self.steps = Mutex(steps)
    }

    func response(for request: URLRequest) throws -> Data {
        let body: Data
        if let data = request.httpBody {
            body = data
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            var bytes = Data()
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count < 0 { throw URLError(.cannotDecodeContentData) }
                if count == 0 { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            body = bytes
        } else {
            throw URLError(.cannotDecodeContentData)
        }
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let id = try XCTUnwrap(payload["id"])
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/deluge/json")
        XCTAssertNotNil(payload["params"] as? [Any])

        return try steps.withLock { steps in
            let step = try XCTUnwrap(steps.first)
            steps.removeFirst()
            XCTAssertEqual(payload["method"] as? String, step.method)
            if let params = step.params {
                XCTAssertEqual(payload["params"] as? NSArray, params as NSArray)
            }
            return try JSONSerialization.data(withJSONObject: ["id": id, "result": step.result, "error": step.error])
        }
    }

    func assertFinished(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(steps.withLock { $0.count }, 0, file: file, line: line)
    }
}

private final class MockRPCProtocol: URLProtocol, @unchecked Sendable {
    static let scripts = Mutex([String: RPCScript]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let host = try XCTUnwrap(url.host)
            let script = try XCTUnwrap(Self.scripts.withLock { $0[host] })
            let data = try script.response(for: request)
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            ))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
