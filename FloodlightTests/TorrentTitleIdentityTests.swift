import Foundation
import XCTest
@testable import Floodlight

@MainActor
final class TorrentTitleIdentityTests: XCTestCase {
    private let endpoint = URL(string: "http://example.local")!
    private let hash = "abcd"

    func testApprovalRequiresAnExactOriginalName() async throws {
        let original = " Café.Release "
        let renamed = " Cafe\u{301}.Release "
        XCTAssertEqual(original, renamed)
        let store = makeStore()
        let model = TorrentInspectorModel(row: row(named: original), endpoint: endpoint, friendlyTitles: store) {
            _, _, _ in
            .object(["hash": .string("ABCD"), "name": .string(renamed)])
        }
        let key = try XCTUnwrap(model.titleKey)

        let approved = try await model.approveTitle("Café Release", for: key)
        XCTAssertFalse(approved)
        XCTAssertNil(store.title(for: key))
        XCTAssertEqual(Array(model.originalName.utf8), Array(renamed.utf8))
        XCTAssertNotEqual(model.titleKey, key)
    }

    func testMissingStatusConsultsMembershipBeforeDiscardingIdentity() async throws {
        for stillPresent in [true, false] {
            let store = makeStore()
            var requests: [TorrentDetailRead] = []
            let model = TorrentInspectorModel(row: row(), endpoint: endpoint, friendlyTitles: store) { _, _, request in
                requests.append(request)
                switch request {
                case .status: return .object([:])
                case .membership: return .array(stillPresent ? [.string("ABCD")] : [])
                default: throw DelugeError.unexpectedResponse
                }
            }
            let key = try XCTUnwrap(model.titleKey)
            do {
                let approved = try await model.approveTitle("Café Release", for: key)
                XCTAssertFalse(stillPresent)
                XCTAssertFalse(approved)
            } catch {
                XCTAssertTrue(stillPresent)
            }
            XCTAssertEqual(requests, [.status(keys: ["hash", "name"]), .membership])
            XCTAssertEqual(model.isRemoved, !stillPresent)
            XCTAssertNil(store.title(for: key))
        }
    }

    func testUnavailableOrMalformedVerificationNeverWritesAndRetryReadsAgain() async throws {
        let store = makeStore()
        var count = 0
        let original = " Café.Release "
        let model = TorrentInspectorModel(row: row(named: original), endpoint: endpoint, friendlyTitles: store) {
            id, url, request in
            XCTAssertEqual(request, .status(keys: ["hash", "name"]))
            XCTAssertEqual(id, self.hash)
            XCTAssertEqual(url, self.endpoint)
            count += 1
            switch count {
            case 1: throw DelugeError.unreachable
            case 2: return .object(["name": .string(original)])
            case 3: return .object(["hash": .string("other"), "name": .string(original)])
            case 4: return .object(["hash": .string("ABCD")])
            default: return .object(["hash": .string("ABCD"), "name": .string(original)])
            }
        }
        let key = try XCTUnwrap(model.titleKey)
        for _ in 1...4 {
            do {
                _ = try await model.approveTitle("Café Release", for: key)
                XCTFail("Expected failed identity verification")
            } catch is CancellationError {
                XCTFail("Approval should be available for retry")
            } catch {
                XCTAssertNil(store.title(for: key))
                XCTAssertFalse(model.isRemoved)
            }
        }
        let approved = try await model.approveTitle("Café Release", for: key)
        XCTAssertTrue(approved)
        XCTAssertEqual(count, 5)
        XCTAssertEqual(model.friendlyTitle, "Café Release")

        try model.clearTitle(for: key)
        XCTAssertNil(model.friendlyTitle)
        XCTAssertEqual(count, 5)
        XCTAssertEqual(Array(model.originalName.utf8), Array(original.utf8))
    }

    func testRevisionChangeOrSheetClosureDuringVerificationCancelsSaving() async throws {
        for changesRevision in [true, false] {
            let store = makeStore()
            var matchesConnection = true
            var isPresented = true
            let model = TorrentInspectorModel(
                row: row(), endpoint: endpoint, friendlyTitles: store,
                read: { _, _, _ in
                    if changesRevision {
                        matchesConnection = false
                    } else {
                        isPresented = false
                    }
                    return .object(["hash": .string("ABCD"), "name": .string("Café.Release")])
                },
                matchesConnection: { matchesConnection }
            )
            let key = try XCTUnwrap(model.titleKey)
            do {
                _ = try await model.approveTitle("Café Release", for: key, isPresented: { isPresented })
                XCTFail("Expected canceled approval")
            } catch is CancellationError {
                XCTAssertNil(store.title(for: key))
            }
        }
    }

    private func makeStore() -> TorrentTitleStore {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return TorrentTitleStore(directory: directory)
    }

    private func row(named name: String = "Café.Release") -> TorrentStatus {
        TorrentStatus(id: hash, name: name, state: "Paused", progress: 0, downloadRate: nil, uploadRate: nil, eta: nil)
    }
}
