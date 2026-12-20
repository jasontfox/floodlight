import CoreFoundation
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
                    "download_payload_rate": 1024, "upload_payload_rate": 64, "eta": 7, "num_files": 2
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
        XCTAssertEqual(torrent.fileCount, 2)
        await client.close()
        script.assertFinished()
    }

    func testToleratesUnavailableFileCountsInIndividualSnapshotRows() async throws {
        let counts: [(String, Any?)] = [
            ("missing", nil), ("null", NSNull()), ("string", "1"), ("negative", -1),
            ("boolean", true), ("fraction", 1.5), ("zero", 0), ("positive", 1)
        ]
        let rows: [String: [String: Any]] = Dictionary(uniqueKeysWithValues: counts.map { id, count in
            var row: [String: Any] = ["name": id, "state": "Downloading", "progress": 0]
            row["num_files"] = count
            return (id, row)
        })
        let (client, script) = try mock(connected + [
            .init("web.update_ui", result: ["connected": true, "torrents": rows])
        ])

        let snapshot = try await client.connect(password: "test-password")
        XCTAssertEqual(snapshot.torrents.count, counts.count)
        for row in snapshot.torrents {
            let expected: Int? = switch row.id {
            case "zero": 0
            case "positive": 1
            default: nil
            }
            XCTAssertEqual(row.fileCount, expected, row.id)
        }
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
        let queueKeys = ["name", "state", "progress", "download_payload_rate", "upload_payload_rate", "eta", "num_files"]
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

    func testTransferUsesSelectedIDAndRequiresNullAcknowledgement() async throws {
        for (command, state, method) in [
            (TorrentTransferCommand.pause, "Seeding", "core.pause_torrent"),
            (.resume, "Paused", "core.resume_torrent")
        ] {
            let (client, script) = try mock(connected + [
                emptyQueue,
                .init("core.get_torrent_status", params: ["selected", ["hash", "state"]],
                      result: ["hash": "SELECTED", "state": state]),
                .init(method, params: ["selected"], reply: .fields(["result": NSNull()]))
            ])
            _ = try await client.connect(password: "test-password")
            let outcome = try await client.submitTransfer(command, id: "selected")
            XCTAssertEqual(outcome, .acknowledged)
            script.assertFinished()
        }
    }

    func testTransferDoesNotSendCommandAfterInvalidPreflight() async throws {
        let invalid: [Any] = [
            [:], ["hash": "wrong", "state": "Seeding"], ["hash": 123, "state": "Seeding"],
            ["hash": "selected"], ["hash": "selected", "state": true],
            ["hash": "selected", "state": "Paused"], ["hash": "selected", "state": "Checking"],
            ["hash": "selected", "state": "Unknown"], [NSNull()]
        ]
        for result in invalid {
            let (client, script) = try mock(connected + [
                emptyQueue, .init("core.get_torrent_status", params: ["selected", ["hash", "state"]], result: result)
            ])
            _ = try await client.connect(password: "test-password")
            let outcome = try await client.submitTransfer(.pause, id: "selected")
            guard case .unsent = outcome else {
                XCTFail("Expected unsent for \(result), got \(outcome)")
                continue
            }
            script.assertFinished()
        }

        let (client, script) = try mock(connected + [emptyQueue])
        _ = try await client.connect(password: "test-password")
        let outcome = try await client.submitTransfer(.pause, id: "")
        guard case .unsent = outcome else { return XCTFail("Expected unsent for empty ID") }
        script.assertFinished()
    }

    func testTransferRejectionsAndAuthenticationRecoveryNeverReplayCommand() async throws {
        for code in [1, 2] {
            let preflight = RPCStep("core.get_torrent_status", params: ["selected", ["hash", "state"]],
                                    result: ["hash": "selected", "state": "Queued"])
            let retrySteps = code == 1 ? connected + [emptyQueue] : [emptyQueue]
            let (client, script) = try mock(connected + [
                emptyQueue, preflight, .init("core.pause_torrent", params: ["selected"], errorCode: code)
            ] + retrySteps)
            _ = try await client.connect(password: "test-password")
            let outcome = try await client.submitTransfer(.pause, id: "selected")
            guard case .rejected = outcome else {
                XCTFail("Expected rejection for code \(code), got \(outcome)")
                continue
            }
            if code == 1 {
                await expect(.sessionExpired) { try await client.snapshot() }
                _ = try await client.connect(password: "test-password")
            } else {
                _ = try await client.snapshot()
            }
            script.assertFinished()
        }
    }

    func testTransferDoesNotRetryUnconfirmedResponses() async throws {
        let null = NSNull()
        let replies: [RPCStep.Reply] = [
            .fields(["result": null, "error": ["code": 3]]),
            .fields(["result": null, "error": ["code": 4]]),
            .fields(["result": null, "error": ["code": 42]]),
            .fields(["result": null, "error": ["code": "2"]]),
            .fields(["result": null, "error": ["code": true]]),
            .fields(["result": null, "error": "unexpected"]),
            .fields(["result": true, "error": ["code": 2]]),
            .fields(["id": -1, "result": null]),
            .fields(["error": null]),
            .fields(["result": true]),
            .malformed,
            .httpFailure,
            .lostReply
        ]
        for reply in replies {
            let (client, script) = try mock(connected + [
                emptyQueue,
                .init("core.get_torrent_status", params: ["selected", ["hash", "state"]],
                      result: ["hash": "selected", "state": "Downloading"]),
                .init("core.pause_torrent", params: ["selected"], reply: reply)
            ])
            _ = try await client.connect(password: "test-password")
            let outcome = try await client.submitTransfer(.pause, id: "selected")
            XCTAssertEqual(outcome, .unconfirmed, "Reply: \(reply)")
            script.assertFinished()
        }
    }

    func testRemovalSendsExactIDAndBoolean() async throws {
        for (choice, deleteData) in [(TorrentRemovalChoice.keepData, false), (.deleteData, true)] {
            let (client, script) = try mock(connected + [
                emptyQueue, removalPreflight,
                .init("core.remove_torrent", params: ["selected", deleteData], result: true)
            ])
            _ = try await client.connect(password: "test-password")
            let outcome = try await client.removeTorrent(choice, id: "selected")
            XCTAssertEqual(outcome, .acknowledged)
            script.assertFinished()
        }
    }

    func testRemovalDoesNotSendAfterInvalidIdentity() async throws {
        let invalid: [Any] = [[:], ["hash": "other"], ["hash": "SELECTED"], ["hash": 42], NSNull()]
        for result in invalid {
            let (client, script) = try mock(connected + [
                emptyQueue,
                .init("core.get_torrent_status", params: ["selected", ["hash"]], result: result)
            ])
            _ = try await client.connect(password: "test-password")
            let outcome = try await client.removeTorrent(.keepData, id: "selected")
            guard case .unsent = outcome else {
                XCTFail("Expected unsent for \(result), got \(outcome)")
                continue
            }
            script.assertFinished()
        }

        let (client, script) = try mock(connected + [emptyQueue])
        _ = try await client.connect(password: "test-password")
        let outcome = try await client.removeTorrent(.deleteData, id: "")
        guard case .unsent = outcome else { return XCTFail("Expected unsent for empty ID") }
        script.assertFinished()
    }

    @MainActor
    func testRemovalChecksScopeAgainBeforeDispatch() async throws {
        struct ChangedScope: Error {}
        let (client, script) = try mock(connected + [emptyQueue, removalPreflight])
        _ = try await client.connect(password: "test-password")
        var checks = 0
        do {
            _ = try await client.removeTorrent(.deleteData, id: "selected") {
                checks += 1
                if checks == 2 { throw ChangedScope() }
            }
            XCTFail("Expected the changed scope to prevent dispatch")
        } catch is ChangedScope {
            XCTAssertEqual(checks, 2)
        }
        script.assertFinished()
    }

    func testRemovalRejectionsAndAuthenticationRecoveryNeverReplay() async throws {
        for code in [nil, 1, 2] as [Int?] {
            let attempt: RPCStep
            if let code {
                attempt = .init("core.remove_torrent", params: ["selected", true], errorCode: code)
            } else {
                attempt = .init("core.remove_torrent", params: ["selected", true], result: false)
            }
            let readSteps = code == 1 ? connected + [emptyQueue] : [emptyQueue]
            let (client, script) = try mock(connected + [emptyQueue, removalPreflight, attempt] + readSteps)
            _ = try await client.connect(password: "test-password")
            let outcome = try await client.removeTorrent(.deleteData, id: "selected")
            guard case .rejected = outcome else {
                XCTFail("Expected rejection for code \(String(describing: code)), got \(outcome)")
                continue
            }
            if code == 1 {
                await expect(.sessionExpired) { try await client.snapshot() }
                _ = try await client.connect(password: "test-password")
            } else {
                _ = try await client.snapshot()
            }
            script.assertFinished()
        }
    }

    func testRemovalLeavesAmbiguousRepliesUnconfirmedWithoutReplay() async throws {
        let null = NSNull()
        let replies: [RPCStep.Reply] = [
            .fields(["result": null, "error": ["code": 3]]),
            .fields(["result": null, "error": ["code": "2"]]),
            .fields(["result": true, "error": ["code": 2]]),
            .fields(["id": -1, "result": true, "error": null]),
            .fields(["error": null]),
            .fields(["result": null, "error": null]),
            .fields(["result": 1, "error": null]),
            .fields(["result": "true", "error": null]),
            .malformed, .httpFailure, .lostReply
        ]
        for reply in replies {
            let (client, script) = try mock(connected + [
                emptyQueue, removalPreflight,
                .init("core.remove_torrent", params: ["selected", false], reply: reply),
                emptyQueue
            ])
            _ = try await client.connect(password: "test-password")
            let outcome = try await client.removeTorrent(.keepData, id: "selected")
            XCTAssertEqual(outcome, .unconfirmed, "Reply: \(reply)")
            _ = try await client.snapshot()
            script.assertFinished()
        }
    }

    func testStorageSendsExactIDListAndUnmodifiedDestination() async throws {
        let destination = "/new location//"
        let attempts: [(TorrentStorageCommand, String, [Any])] = [
            (.move(destination: destination), "core.move_storage", [["selected"], destination]),
            (.recheck, "core.force_recheck", [["selected"]])
        ]
        for (command, method, params) in attempts {
            let (client, script) = try mock(connected + [
                emptyQueue, storageRead(storagePreflight), .init(method, params: params, result: NSNull())
            ])
            _ = try await client.connect(password: "test-password")
            let submission = try await client.submitStorage(command, id: "selected")
            XCTAssertEqual(submission.outcome, .acknowledged)
            XCTAssertEqual(submission.baseline?.location, "/downloads")
            XCTAssertEqual(submission.baseline?.progress, 100)
            XCTAssertEqual(submission.baseline?.hasMetadata, true)
            script.assertFinished()
        }
    }

    func testStoragePreflightRejectsIneligiblePathsIdentityAndMetadata() async throws {
        var cases = ["", "relative", "/downloads//", "C:/new", "/downloads/../new"].map {
            (TorrentStorageCommand.move(destination: $0), storagePreflight)
        }
        for overrides in [["hash": "SELECTED"], ["hash": 42], ["state": "Moving"], ["num_pieces": 0]] as [[String: Any]] {
            cases.append((.recheck, storagePreflight.merging(overrides) { _, new in new }))
        }
        for (command, preflight) in cases {
            let (client, script) = try mock(connected + [emptyQueue, storageRead(preflight)])
            _ = try await client.connect(password: "test-password")
            let submission = try await client.submitStorage(command, id: "selected")
            guard case .unsent = submission.outcome else {
                XCTFail("Expected unsent for \(command), \(preflight)")
                continue
            }
            script.assertFinished()
        }
    }

    @MainActor
    func testStorageRechecksScopeImmediatelyBeforeDispatch() async throws {
        struct ChangedScope: Error {}
        let (client, script) = try mock(connected + [emptyQueue, storageRead(storagePreflight)])
        _ = try await client.connect(password: "test-password")
        var checks = 0
        do {
            _ = try await client.submitStorage(.recheck, id: "selected") {
                checks += 1
                if checks == 3 { throw ChangedScope() }
            }
            XCTFail("Expected the changed scope to prevent dispatch")
        } catch is ChangedScope {
            XCTAssertEqual(checks, 3)
        }
        script.assertFinished()
    }

    func testStorageLostAndMalformedRepliesNeverReplay() async throws {
        let replies: [RPCStep.Reply] = [
            .lostReply, .malformed, .httpFailure, .fields(["result": true]),
            .fields(["result": NSNull(), "id": -1]), .fields(["error": NSNull()])
        ]
        for reply in replies {
            let (client, script) = try mock(connected + [
                emptyQueue, storageRead(storagePreflight),
                .init("core.force_recheck", params: [["selected"]], reply: reply), emptyQueue
            ])
            _ = try await client.connect(password: "test-password")
            let submission = try await client.submitStorage(.recheck, id: "selected")
            XCTAssertEqual(submission.outcome, .unconfirmed)
            XCTAssertEqual(submission.baseline?.hash, "selected")
            _ = try await client.snapshot()
            script.assertFinished()
        }
    }

    func testStorageWebRejectionAndSessionExpiryNeverReplay() async throws {
        for code in [1, 2] {
            let afterRejection = code == 1 ? connected + [emptyQueue] : [emptyQueue]
            let (client, script) = try mock(connected + [
                emptyQueue, storageRead(storagePreflight),
                .init("core.force_recheck", params: [["selected"]], errorCode: code)
            ] + afterRejection)
            _ = try await client.connect(password: "test-password")
            let submission = try await client.submitStorage(.recheck, id: "selected")
            guard case .rejected = submission.outcome else { return XCTFail("Expected rejection for \(code)") }
            if code == 1 {
                await expect(.sessionExpired) { try await client.snapshot() }
                _ = try await client.connect(password: "test-password")
            } else {
                _ = try await client.snapshot()
            }
            script.assertFinished()
        }
    }

    func testStorageAbsenceRequiresMembershipAndExactStatusIdentity() async throws {
        for (result, present) in [([:], false), ([:], true), (["hash": "other", "state": "Seeding"], true)] {
            var steps = connected + [emptyQueue, storageRead(result)]
            if result.isEmpty {
                steps.append(.init("core.get_session_state", params: [], result: present ? ["selected"] : ["other"]))
            }
            let (client, script) = try mock(steps)
            _ = try await client.connect(password: "test-password")
            if present {
                await expect(.unexpectedResponse) { try await client.storageStatus(id: "selected") }
            } else {
                let status = try await client.storageStatus(id: "selected")
                XCTAssertNil(status)
            }
            script.assertFinished()
        }
    }

    func testStorageUsesLegacyLocationAndIgnoresInvalidProgress() async throws {
        let result: [String: Any] = ["hash": "selected", "state": "Paused", "save_path": "/legacy",
                                     "download_location": "", "progress": 101, "piece_length": 16384]
        let (client, script) = try mock(connected + [emptyQueue, storageRead(result)])
        _ = try await client.connect(password: "test-password")
        let status = try await client.storageStatus(id: "selected")
        XCTAssertEqual(status?.location, "/legacy")
        XCTAssertNil(status?.progress)
        XCTAssertEqual(status?.hasMetadata, true)
        script.assertFinished()
    }

    func testAddDispatchesExactSourceAndLocationOptions() async throws {
        let id = String(repeating: "a", count: 40)
        let file = Data([0, 1, 255, 32])
        let url = "https://example.test/source.torrent?key=%2F"
        let magnet = "magnet:?xt=urn:btih:\(id)&dn=fixture"
        let destination = "/downloads/a folder//"
        let (client, script) = try mock(connected + [
            emptyQueue,
            .init("core.add_torrent_file", params: ["Fixture.TORRENT", "AAH/IA==", [:]], result: id),
            .init("core.get_config_value", params: ["download_location"], result: "/downloads"),
            .init("core.add_torrent_url", params: [url, ["download_location": destination]], result: id),
            .init("core.add_torrent_magnet", params: [magnet, [:]], result: id)
        ])
        _ = try await client.connect(password: "test-password")
        let fileResult = try await client.submitAdd(.file(name: "Fixture.TORRENT", data: file), downloadLocation: nil)
        let urlResult = try await client.submitAdd(.url(url), downloadLocation: destination)
        let magnetResult = try await client.submitAdd(.magnet(magnet), downloadLocation: nil)
        XCTAssertEqual(fileResult, .added(id))
        XCTAssertEqual(urlResult, .added(id))
        XCTAssertEqual(magnetResult, .added(id))
        script.assertFinished()
    }

    func testAddFolderBrowseUsesTrailingSeparatorAndFiltersInvalidPaths() async throws {
        let (client, script) = try mock(connected + [
            emptyQueue,
            .init("core.get_config_value", params: ["download_location"], result: "/downloads"),
            .init("core.get_completion_paths", params: [[
                "completion_text": "/downloads/", "show_hidden_files": false
            ]], result: ["paths": ["/downloads/folder/", "relative", "C:/Downloads", "/downloads/../else"]])
        ])
        _ = try await client.connect(password: "test-password")
        let location = try await client.addDefaultLocation()
        let folders = try await client.addFolders(in: location)
        XCTAssertEqual(location, "/downloads")
        XCTAssertEqual(folders, ["/downloads/folder/"])
        script.assertFinished()
    }

    func testAddUnusableDefaultBlocksCustomButLeavesServerDefaultAvailable() async throws {
        let id = String(repeating: "a", count: 40)
        let url = "https://example.test/source.torrent"
        let config = "core.get_config_value"
        let params = ["download_location"]
        for defaultReply: RPCStep in [
            .init(config, params: params, result: ""),
            .init(config, params: params, result: "relative"),
            .init(config, params: params, result: "C:/Downloads"),
            .init(config, params: params, errorCode: 2)
        ] {
            let (client, script) = try mock(connected + [
                emptyQueue, defaultReply, .init("core.add_torrent_url", params: [url, [:]], result: id)
            ])
            _ = try await client.connect(password: "test-password")
            let custom = try await client.submitAdd(.url(url), downloadLocation: "/downloads/custom")
            guard case .unsent = custom else { return XCTFail("Custom add should remain unsent: \(custom)") }
            let serverDefault = try await client.submitAdd(.url(url), downloadLocation: nil)
            XCTAssertEqual(serverDefault, .added(id))
            script.assertFinished()
        }
    }

    @MainActor
    func testAddRechecksScopeAfterCustomPreflight() async throws {
        struct ChangedScope: Error {}
        let (client, script) = try mock(connected + [
            emptyQueue, .init("core.get_config_value", params: ["download_location"], result: "/downloads")
        ])
        _ = try await client.connect(password: "test-password")
        var scopeChecks = 0
        do {
            _ = try await client.submitAdd(.url("https://example.test/file"), downloadLocation: "/custom") {
                scopeChecks += 1
                if scopeChecks == 2 { throw ChangedScope() }
            }
            XCTFail("Expected scope change to prevent add dispatch")
        } catch is ChangedScope {
            XCTAssertEqual(scopeChecks, 2)
        }
        script.assertFinished()
    }

    func testAddRecognizesDuplicateAndKnownRejections() async throws {
        let url = "https://example.test/source.torrent"
        let failurePrefix = "Failure: [Failure instance: Traceback (failure with no frames): "
            + "<class 'deluge.error.AddTorrentError'>: "
        let outcomes: [(RPCStep.Reply, Bool)] = [
            (.fields(["result": NSNull(), "error": NSNull()]), false),
            (.fields(["result": NSNull(), "error": [
                "code": 3, "message": "AddTorrentError: Torrent already in session (fixture)"
            ]]), true),
            (.fields(["result": NSNull(), "error": [
                "code": 4, "message": failurePrefix + "Torrent already being added (fixture)\n]"
            ]]), true),
            (.fields(["result": NSNull(), "error": [
                "code": 4, "message": failurePrefix + "Unable to add torrent, decoding filedump failed: private filename"
            ]]), false)
        ]
        for (reply, duplicate) in outcomes {
            let (client, script) = try mock(connected + [
                emptyQueue, .init("core.add_torrent_url", params: [url, [:]], reply: reply)
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitAdd(.url(url), downloadLocation: nil)
            if duplicate {
                XCTAssertEqual(result, .duplicate)
            } else if case .rejected(let feedback) = result {
                XCTAssertFalse(feedback.contains("private filename"))
            } else {
                XCTFail("Expected a known rejection: \(result)")
            }
            script.assertFinished()
        }
    }

    func testAddLeavesMissingOrMismatchedRepliesUnconfirmedWithoutReplay() async throws {
        let id = String(repeating: "a", count: 40)
        let url = "https://example.test/source.torrent"
        let replies: [RPCStep.Reply] = [
            .lostReply, .httpFailure, .malformed, .fields(["id": -1, "result": id]),
            .fields(["result": "short"]), .fields(["error": NSNull()]),
            .fields(["result": id, "error": ["code": 2]]),
            .fields(["result": NSNull(), "error": [
                "code": 3, "message": "OtherError: AddTorrentError: Torrent already in session (fixture)"
            ]])
        ]
        for reply in replies {
            let (client, script) = try mock(connected + [
                emptyQueue, .init("core.add_torrent_url", params: [url, [:]], reply: reply), emptyQueue
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitAdd(.url(url), downloadLocation: nil)
            XCTAssertEqual(result, .unconfirmed)
            _ = try await client.snapshot()
            script.assertFinished()
        }
    }

    func testOptionsWritesOneMixedRatioPatchAndReadsAllCanonicalMembers() async throws {
        let keys = ["hash", "max_connections", "remove_at_ratio", "stop_at_ratio", "stop_ratio", "super_seeding"]
        let baseline: [String: Any] = ["hash": "selected", "max_connections": 10, "remove_at_ratio": true,
                                       "stop_at_ratio": false, "stop_ratio": 2, "super_seeding": false]
        let changed: [String: Any] = ["max_connections": 20, "stop_at_ratio": true,
                                      "stop_ratio": Double(Float(3.14)), "super_seeding": true]
        let (client, script) = try mock(connected + [
            emptyQueue,
            .init("core.get_torrent_status", params: ["selected", keys], result: baseline),
            optionWrite(changed),
            .init("core.get_torrent_status", params: ["selected", keys], result: baseline.merging(changed) { _, new in new })
        ])
        _ = try await client.connect(password: "test-password")
        let desired = TorrentRatioRule(enabled: true, target: Double(Float(3.14)), remove: true).value
        let result = try await client.submitOptions([
            .ratioRule: .init(baseline: TorrentRatioRule(enabled: false, target: 2, remove: true).value, desired: desired),
            .superSeeding: .init(baseline: .bool(false), desired: .bool(true)),
            .connections: .init(baseline: .integer(10), desired: .integer(20))
        ], id: "selected")
        guard case let .verified(values, rejection) = result else { return XCTFail("Expected readback") }
        XCTAssertNil(rejection)
        XCTAssertEqual(values["remove_at_ratio"], .bool(true))
        XCTAssertEqual(TorrentOption.ratioRule.reported(in: values), desired)
        XCTAssertEqual(values["max_connections"], .integer(20))
        XCTAssertEqual(values["super_seeding"], .bool(true))
        script.assertFinished()
    }

    func testOptionsBlocksMixedRatioPatchOnMissingOrChangedDormantMember() async throws {
        let keys = ["hash", "max_connections", "remove_at_ratio", "stop_at_ratio", "stop_ratio"]
        for action in [nil, true] as [Bool?] {
            var status: [String: Any] = ["hash": "selected", "max_connections": 10,
                                         "stop_at_ratio": false, "stop_ratio": 2]
            status["remove_at_ratio"] = action
            let (client, script) = try mock(connected + [
                emptyQueue, .init("core.get_torrent_status", params: ["selected", keys], result: status)
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions([
                .ratioRule: .init(baseline: TorrentRatioRule(enabled: false, target: 2, remove: false).value,
                                  desired: TorrentRatioRule(enabled: true, target: 2, remove: false).value),
                .connections: .init(baseline: .integer(10), desired: .integer(20))
            ], id: "selected")
            switch result {
            case .invalidPreflight(let values, _) where action == nil:
                XCTAssertNil(values["remove_at_ratio"])
            case .conflict(let values) where action == true:
                XCTAssertEqual(values["remove_at_ratio"], .bool(true))
            default:
                XCTFail("Unexpected outcome for dormant action \(String(describing: action))")
            }
            script.assertFinished()
        }
    }

    func testOptionsDistinguishesDisappearanceAfterRatioSubmissionFromLostVerification() async throws {
        let keys = ["hash", "remove_at_ratio", "stop_at_ratio", "stop_ratio"]
        let baseline: [String: Any] = ["hash": "selected", "remove_at_ratio": true,
                                       "stop_at_ratio": false, "stop_ratio": 0]
        for members in [["neighbor"], ["selected", "neighbor"], nil] as [[String]?] {
            let membership = members.map { RPCStep("core.get_session_state", params: [], result: $0) }
                ?? RPCStep("core.get_session_state", params: [], reply: .lostReply)
            let (client, script) = try mock(connected + [
                emptyQueue, .init("core.get_torrent_status", params: ["selected", keys], result: baseline),
                .init("core.set_torrent_options", params: [["selected"], ["stop_at_ratio": true]], reply: .lostReply),
                .init("core.get_torrent_status", params: ["selected", keys], result: [String: Any]()),
                membership
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions([
                .ratioRule: .init(baseline: TorrentRatioRule(enabled: false, target: 0, remove: true).value,
                                  desired: TorrentRatioRule(enabled: true, target: 0, remove: true).value)
            ], id: "selected")
            switch result {
            case .removedAfterSubmission where members == ["neighbor"],
                 .uncertain where members != ["neighbor"]:
                break
            default:
                XCTFail("Unexpected result for membership \(String(describing: members))")
            }
            script.assertFinished()
        }
    }

    func testOptionsSendsOnlyEditedKeysForSelectedTorrentAndVerifiesReadback() async throws {
        let (client, script) = try mock(connected + [
            emptyQueue,
            optionRead(["hash": "selected", "max_download_speed": 0, "max_upload_slots": 2]),
            optionWrite(["max_download_speed": Double(Float(3.14)), "max_upload_slots": -1]),
            optionRead(["hash": "selected", "max_download_speed": 3.14, "max_upload_slots": -1])
        ])
        _ = try await client.connect(password: "test-password")
        let result = try await client.submitOptions(optionEdits, id: "selected")
        guard case let .verified(raw, rejection) = result else { return XCTFail("Expected readback") }
        XCTAssertNil(rejection)
        XCTAssertEqual(TorrentOption.downloadSpeed.value(from: try XCTUnwrap(raw["max_download_speed"])),
                       .number(Double(Float(3.14))))
        XCTAssertEqual(raw["max_upload_slots"], .integer(-1))
        script.assertFinished()
    }

    func testOptionsSendsMixedPatchWithNativeBooleanAndReadsMetadata() async throws {
        let keys = ["hash", "auto_managed", "max_connections", "prioritize_first_last_pieces",
                    "sequential_download", "num_pieces"]
        let (client, script) = try mock(connected + [
            emptyQueue,
            .init("core.get_torrent_status", params: ["selected", keys], result: [
                "hash": "selected", "auto_managed": true, "max_connections": 10,
                "prioritize_first_last_pieces": false, "sequential_download": false, "num_pieces": 8
            ]),
            optionWrite(["auto_managed": false, "max_connections": 20, "prioritize_first_last_pieces": true,
                         "sequential_download": true]),
            .init("core.get_torrent_status", params: ["selected", keys], result: [
                "hash": "selected", "auto_managed": false, "max_connections": 20,
                "prioritize_first_last_pieces": true, "sequential_download": true, "num_pieces": 8
            ])
        ])
        _ = try await client.connect(password: "test-password")
        let result = try await client.submitOptions([
            .autoManaged: .init(baseline: .bool(true), desired: .bool(false)),
            .connections: .init(baseline: .integer(10), desired: .integer(20)),
            .prioritizeFirstLast: .init(baseline: .bool(false), desired: .bool(true)),
            .sequentialDownload: .init(baseline: .bool(false), desired: .bool(true))
        ], id: "selected")
        XCTAssertEqual(result, .verified(["auto_managed": .bool(false),
                                          "max_connections": .integer(20), "prioritize_first_last_pieces": .bool(true),
                                          "sequential_download": .bool(true), "num_pieces": .integer(8)], rejection: nil))
        script.assertFinished()
    }

    func testOptionsBlocksMixedPatchWhenFirstLastMetadataIsUnavailable() async throws {
        let keys = ["hash", "max_connections", "prioritize_first_last_pieces", "num_pieces"]
        let counts: [Any?] = [nil, 0, "8", true, 2.5]
        for count in counts {
            var status: [String: Any] = ["hash": "selected", "max_connections": 10,
                                         "prioritize_first_last_pieces": false]
            status["num_pieces"] = count
            let (client, script) = try mock(connected + [
                emptyQueue, .init("core.get_torrent_status", params: ["selected", keys], result: status)
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions([
                .connections: .init(baseline: .integer(10), desired: .integer(20)),
                .prioritizeFirstLast: .init(baseline: .bool(false), desired: .bool(true))
            ], id: "selected")
            guard case let .invalidPreflight(raw, reason) = result else {
                return XCTFail("Expected unavailable metadata")
            }
            XCTAssertEqual(raw["prioritize_first_last_pieces"], .bool(false))
            XCTAssertEqual(reason, "Refresh after Deluge has received the torrent metadata.")
            script.assertFinished()
        }
    }

    func testOptionsRejectsMalformedOrAliasOnlyBooleanWithoutRequestingMetadata() async throws {
        let keys = ["hash", "auto_managed", "max_connections"]
        let malformed: [Any?] = [nil, 0, 1, "false", NSNull()]
        for value in malformed {
            var status: [String: Any] = ["hash": "selected", "is_auto_managed": true, "max_connections": 10]
            status["auto_managed"] = value
            let (client, script) = try mock(connected + [
                emptyQueue, .init("core.get_torrent_status", params: ["selected", keys], result: status)
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions([
                .autoManaged: .init(baseline: .bool(true), desired: .bool(false)),
                .connections: .init(baseline: .integer(10), desired: .integer(20))
            ], id: "selected")
            guard case let .invalidPreflight(raw, reason) = result else {
                return XCTFail("Expected invalid canonical Boolean")
            }
            XCTAssertNil(raw["is_auto_managed"])
            XCTAssertTrue(reason.contains("Auto-managed"))
            script.assertFinished()
        }
    }

    func testOptionsPreflightConflictIncludesExternallyMatchedValueAndSendsNothing() async throws {
        let (client, script) = try mock(connected + [
            emptyQueue, optionRead(["hash": "selected", "max_download_speed": -1, "max_upload_slots": -1])
        ])
        _ = try await client.connect(password: "test-password")
        let result = try await client.submitOptions(optionEdits, id: "selected")
        guard case let .conflict(raw) = result else { return XCTFail("Expected conflict") }
        XCTAssertEqual(raw, ["max_download_speed": .integer(-1), "max_upload_slots": .integer(-1)])
        script.assertFinished()
    }

    func testOptionsPreflightRejectsMissingUnsupportedAndWrongHashWithoutWriting() async throws {
        let fixtures: [([String: Any], Bool)] = [
            (["hash": "selected", "max_download_speed": 0], true),
            (["hash": "selected", "max_download_speed": 0, "max_upload_slots": 16777215], true),
            (["hash": "other", "max_download_speed": 0, "max_upload_slots": 2], false)
        ]
        for (fixture, hasSelectedHash) in fixtures {
            let (client, script) = try mock(connected + [emptyQueue, optionRead(fixture)])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions(optionEdits, id: "selected")
            switch result {
            case .invalidPreflight(let raw, let reason) where hasSelectedHash:
                XCTAssertEqual(raw["max_download_speed"], .integer(0))
                XCTAssertFalse(reason.isEmpty)
            case .unsent where !hasSelectedHash:
                break
            default:
                XCTFail("Unexpected outcome for \(fixture)")
            }
            script.assertFinished()
        }
    }

    func testOptionsChecksMembershipBeforeReportingRemoval() async throws {
        for stillPresent in [true, false] {
            let (client, script) = try mock(connected + [
                emptyQueue, optionRead([:]),
                .init("core.get_session_state", params: [], result: stillPresent ? ["selected"] : ["other"])
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions(optionEdits, id: "selected")
            switch result {
            case .unsent where stillPresent, .removed where !stillPresent:
                break
            default:
                XCTFail("Unexpected outcome with membership \(stillPresent)")
            }
            script.assertFinished()
        }
    }

    func testOptionsReadbackCapturesPartialApplicationAndExplicitRejection() async throws {
        let params: [Any] = [["selected"], ["max_download_speed": Double(Float(3.14)), "max_upload_slots": -1]]
        for rejected in [false, true] {
            let write = rejected
                ? RPCStep("core.set_torrent_options", params: params, errorCode: 3)
                : RPCStep("core.set_torrent_options", params: params, result: NSNull())
            let (client, script) = try mock(connected + [
                emptyQueue, optionRead(optionBaseline), write,
                optionRead(["hash": "selected", "max_download_speed": 3.14])
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions(optionEdits, id: "selected")
            guard case let .verified(raw, rejection) = result else { return XCTFail("Expected partial readback") }
            XCTAssertNotNil(raw["max_download_speed"])
            XCTAssertNil(raw["max_upload_slots"])
            XCTAssertEqual(rejection != nil, rejected)
            script.assertFinished()
        }
    }

    func testOptionsLostReplyAndUnsupportedMethodNeverReplay() async throws {
        let params: [Any] = [["selected"], ["max_download_speed": Double(Float(3.14)), "max_upload_slots": -1]]
        let writes = [
            RPCStep("core.set_torrent_options", params: params, reply: .lostReply),
            RPCStep("core.set_torrent_options", params: params, reply: .malformed),
            RPCStep("core.set_torrent_options", params: params, errorCode: 2)
        ]
        for (index, write) in writes.enumerated() {
            let (client, script) = try mock(connected + [emptyQueue, optionRead(optionBaseline), write, emptyQueue])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions(optionEdits, id: "selected")
            switch result {
            case .uncertain where index < 2, .unavailable where index == 2:
                break
            default:
                XCTFail("Unexpected outcome for \(write.reply)")
            }
            _ = try await client.snapshot()
            script.assertFinished()
        }
    }

    @MainActor
    func testOptionsRechecksScopeAfterPreflightBeforeWriting() async throws {
        let (client, script) = try mock(connected + [emptyQueue, optionRead(optionBaseline)])
        _ = try await client.connect(password: "test-password")
        var checks = 0
        do {
            _ = try await client.submitOptions(optionEdits, id: "selected") {
                checks += 1
                if checks == 4 { throw CancellationError() }
            }
            XCTFail("Expected the profile change to cancel submission")
        } catch is CancellationError {
            XCTAssertEqual(checks, 4)
        }
        script.assertFinished()
    }

    func testOptionsFailedReadbackPreservesAcknowledgementWithoutReplay() async throws {
        for reply in [RPCStep.Reply.lostReply, .malformed, .httpFailure] {
            let (client, script) = try mock(connected + [
                emptyQueue, optionRead(optionBaseline),
                optionWrite(["max_download_speed": Double(Float(3.14)), "max_upload_slots": -1]),
                .init("core.get_torrent_status",
                      params: ["selected", ["hash", "max_download_speed", "max_upload_slots"]], reply: reply)
            ])
            _ = try await client.connect(password: "test-password")
            let result = try await client.submitOptions(optionEdits, id: "selected")
            XCTAssertEqual(result, .verified([:], rejection: nil))
            script.assertFinished()
        }
    }

    @MainActor
    func testOptionsSharesCommandGateAndCancelledDispatchIsUncertain() async throws {
        let writeEvents = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let allowResponse = DispatchSemaphore(value: 0)
        let endpoint = try DelugeEndpoint("http://\(UUID().uuidString.lowercased()).test/deluge")
        let (client, script) = try mock(connected + [
            optionRead(optionBaseline),
            optionWrite(["max_download_speed": Double(Float(3.14)), "max_upload_slots": -1])
        ], endpoint: endpoint) { method in
            guard method == "core.set_torrent_options" else { return }
            writeEvents.continuation.yield(true)
            XCTAssertEqual(allowResponse.wait(timeout: .now() + 10), .success)
        }
        let store = ConnectionStore(profileStorage: .init(
            read: { SavedConnection(endpoint: endpoint, fingerprint: nil, password: "test-password") },
            write: { _ in XCTFail("Unexpected profile write") },
            delete: { XCTFail("Unexpected profile deletion") }
        ), inspectionClientFactory: { _ in client })
        let revision = store.profileRevision
        let edits = optionEdits

        do {
            _ = try await store.submitOptions(edits, id: "selected", endpoint: endpoint.baseURL,
                                              profileRevision: revision + 1)
            XCTFail("Expected stale profile revision to cancel the command")
        } catch is CancellationError {}

        let submission = Task {
            try await store.submitOptions(edits, id: "selected", endpoint: endpoint.baseURL,
                                          profileRevision: revision)
        }
        do {
            defer {
                submission.cancel()
                allowResponse.signal()
            }
            let timeout = Task {
                try? await Task.sleep(for: .seconds(5))
                writeEvents.continuation.finish()
            }
            defer { timeout.cancel() }
            var events = writeEvents.stream.makeAsyncIterator()
            guard await events.next() == true else { return XCTFail("Timed out waiting for the option write") }
            do {
                _ = try await store.submitTransfer(.pause, id: "selected", endpoint: endpoint.baseURL,
                                                   profileRevision: revision)
                XCTFail("Expected transfer command to observe the options command gate")
            } catch ConnectionStore.StoreError.busy {}
            do {
                _ = try await store.submitStorage(.recheck, id: "selected", endpoint: endpoint.baseURL,
                                                  profileRevision: revision)
                XCTFail("Expected storage command to observe the options command gate")
            } catch ConnectionStore.StoreError.busy {}
        }
        let result = try await submission.value
        guard case .uncertain = result else { return XCTFail("Expected an uncertain write") }
        XCTAssertFalse(store.isWorking)
        script.assertFinished()
    }

    private var optionEdits: [TorrentOption: TorrentOptionEdit] {
        [.downloadSpeed: .init(baseline: .integer(0), desired: .number(Double(Float(3.14)))),
         .uploadSlots: .init(baseline: .integer(2), desired: .integer(-1))]
    }

    private var optionBaseline: [String: Any] {
        ["hash": "selected", "max_download_speed": 0, "max_upload_slots": 2]
    }

    private func optionRead(_ result: [String: Any]) -> RPCStep {
        .init("core.get_torrent_status",
              params: ["selected", ["hash", "max_download_speed", "max_upload_slots"]], result: result)
    }

    private func optionWrite(_ values: [String: Any]) -> RPCStep {
        .init("core.set_torrent_options", params: [["selected"], values], result: NSNull())
    }

    private func storageRead(_ result: [String: Any]) -> RPCStep {
        .init("core.get_torrent_status", params: ["selected", [
            "hash", "state", "download_location", "save_path", "progress", "message",
            "num_pieces", "num_files", "piece_length", "total_size"
        ]], result: result)
    }

    private var storagePreflight: [String: Any] {
        ["hash": "selected", "state": "Seeding", "download_location": "/downloads",
         "progress": 100, "num_pieces": 2]
    }

    private var removalPreflight: RPCStep {
        .init("core.get_torrent_status", params: ["selected", ["hash"]], result: ["hash": "selected"])
    }

    private var emptyQueue: RPCStep {
        .init("web.update_ui", result: ["connected": true, "stats": [:], "torrents": [:]])
    }

    private var connected: [RPCStep] {
        [
            .init("auth.login", result: true),
            .init("web.get_hosts", result: [["daemon-id", "daemon", 58846, "Online"]]),
            .init("web.connected", result: true)
        ]
    }

    private func mock(
        _ steps: [RPCStep], endpoint: DelugeEndpoint? = nil,
        beforeReply: (@Sendable (String) -> Void)? = nil
    ) throws -> (DelugeClient, RPCScript) {
        let endpoint = try endpoint ?? DelugeEndpoint("http://\(UUID().uuidString.lowercased()).test/deluge")
        let host = endpoint.host
        let script = RPCScript(steps, beforeReply: beforeReply)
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
    let reply: Reply

    enum Reply {
        case fields([String: Any])
        case malformed
        case httpFailure
        case lostReply
    }

    init(_ method: String, params: [Any]? = nil, result: Any) {
        self.init(method, params: params, reply: .fields(["result": result, "error": NSNull()]))
    }

    init(_ method: String, params: [Any]? = nil, errorCode: Int) {
        self.init(method, params: params, reply: .fields([
            "result": NSNull(),
            "error": ["code": errorCode, "message": "fixture error"]
        ]))
    }

    init(_ method: String, params: [Any]? = nil, reply: Reply) {
        self.method = method
        self.params = params
        self.reply = reply
    }
}


private final class RPCScript: Sendable {
    private let steps: Mutex<[RPCStep]>

    private let beforeReply: (@Sendable (String) -> Void)?

    init(_ steps: [RPCStep], beforeReply: (@Sendable (String) -> Void)?) {
        self.steps = Mutex(steps)
        self.beforeReply = beforeReply
    }

    func response(for request: URLRequest) throws -> (status: Int, body: Data) {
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
                if step.method == "core.remove_torrent" {
                    let wireFlag = try XCTUnwrap((payload["params"] as? [Any])?.last as? NSNumber)
                    XCTAssertEqual(CFGetTypeID(wireFlag), CFBooleanGetTypeID())
                }
                if step.method == "core.set_torrent_options" {
                    let expected = try XCTUnwrap(params.last as? [String: Any])
                    let wire = try XCTUnwrap((payload["params"] as? [Any])?.last as? [String: Any])
                    for (key, value) in expected {
                        guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { continue }
                        let wireFlag = try XCTUnwrap(wire[key] as? NSNumber)
                        XCTAssertEqual(CFGetTypeID(wireFlag), CFBooleanGetTypeID(), key)
                    }
                }
            }
            beforeReply?(step.method)
            switch step.reply {
            case .fields(let fields):
                let envelope = ["id": id].merging(fields) { _, supplied in supplied }
                return (200, try JSONSerialization.data(withJSONObject: envelope))
            case .malformed:
                return (200, Data("{".utf8))
            case .httpFailure:
                return (503, try JSONSerialization.data(withJSONObject: ["id": id, "result": NSNull()]))
            case .lostReply:
                throw URLError(.networkConnectionLost)
            }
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
            let fixture = try script.response(for: request)
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: fixture.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            ))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: fixture.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
