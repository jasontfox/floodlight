import Foundation
import XCTest
@testable import Floodlight

final class TorrentAddTests: XCTestCase {
    func testFileSourceBasenameAndSizeLimits() {
        let max = TorrentAddSource.maximumFileSize
        XCTAssertEqual(max, 8 * 1024 * 1024)
        XCTAssertTrue(TorrentAddSource.file(name: "my folder.TORRENT", data: Data(count: max)).isValid)
        XCTAssertFalse(TorrentAddSource.file(name: "input.torrent", data: Data(count: max + 1)).isValid)
        XCTAssertFalse(TorrentAddSource.file(name: "input.torrent", data: Data()).isValid)
        for name in ["input.txt", "../input.torrent", "folder\\input.torrent", "in\nput.torrent"] {
            XCTAssertFalse(TorrentAddSource.file(name: name, data: Data([0])).isValid)
        }
    }

    func testLinkValidationPreservesValidWireValues() {
        let url = "HTTPS://Example.test:8443/a%20b.torrent?token=AbC%2f"
        XCTAssertEqual(TorrentAddSource.link(" \t\(url)\n"), .url(url))
        let validHashes = [String(repeating: "aB", count: 20), String(repeating: "A2", count: 16)]
        for hash in validHashes {
            let magnet = "magnet:?xt=urn:btih:\(hash)&dn=My%20Title"
            XCTAssertEqual(TorrentAddSource.link(" \(magnet)\n"), .magnet(magnet))
        }

        let prefix = "https://example.test/"
        let limit = 8 * 1024
        let boundary = prefix + String(repeating: "x", count: limit - prefix.utf8.count)
        XCTAssertEqual(TorrentAddSource.link(boundary), .url(boundary))
        let hash = validHashes[0]
        for input in [
            boundary + "x", "https:///file", "https://user@example.test/file",
            "https://:password@example.test/file", "https://example.test/a b", "https://example.test/a\tb",
            "ftp://example.test/file", "/relative", "magnet:?dn=missing", "magnet:?xt=urn:btih:abcd",
            "magnet:?xt=urn:btih:\(String(repeating: "0", count: 32))", "MAGNET:?xt=urn:btih:\(hash)",
            "magnet:?%78t=urn:btih:\(hash)", "magnet:?xt=urn%3Abtih%3A\(hash)"
        ] {
            XCTAssertNil(TorrentAddSource.link(input), input)
        }
    }

    @MainActor
    func testConfirmedAddRefreshesQueueAndSelectsVisibleFilter() async throws {
        let (scope, queue) = try makeQueue()
        for (state, expectedFilter) in [("Seeding", TorrentFilter.all), ("Paused", .paused)] {
            queue.filter = .paused
            let snapshot = makeSnapshot(state: state)
            let model = makeModel(scope, queue, submit: { source, location in
                XCTAssertEqual(source, .url(self.url))
                XCTAssertNil(location)
                return .added(self.id)
            }, snapshot: { snapshot })
            let notice = await model.submit()
            XCTAssertEqual(notice, .added)
            XCTAssertEqual(queue.snapshot, snapshot)
            XCTAssertEqual(queue.filter, expectedFilter)
            XCTAssertEqual(queue.visibleTorrents.map(\.id), [id])
        }
    }

    @MainActor
    func testConfirmedAddWithoutVisibleRowLetsPollingCatchUp() async throws {
        let (scope, queue) = try makeQueue()
        var reads = 0
        for failedRead in [false, true] {
            queue.filter = .paused
            let model = makeModel(scope, queue, submit: { _, _ in .added(self.id) }, snapshot: {
                reads += 1
                if failedRead { throw FixtureError.failed }
                return TorrentSnapshot(torrents: [], downloadRate: nil, uploadRate: nil)
            })
            let notice = await model.submit()
            XCTAssertEqual(notice, .refreshing)
            XCTAssertFalse(model.requiresQueueCheck)
            XCTAssertEqual(queue.filter, .all)
        }
        XCTAssertEqual(reads, 2)
    }

    @MainActor
    func testUnconfirmedAddOffersOnlyReadOnlyRecovery() async throws {
        let (scope, queue) = try makeQueue()
        queue.filter = .paused
        let snapshot = makeSnapshot(state: "Seeding")
        var submissions = 0
        var reads = 0
        let model = makeModel(scope, queue, submit: { _, _ in
            submissions += 1
            return .unconfirmed
        }, snapshot: {
            reads += 1
            if reads == 1 { throw FixtureError.failed }
            return snapshot
        })
        let unconfirmed = await model.submit()
        XCTAssertNil(unconfirmed)
        XCTAssertTrue(model.requiresQueueCheck)
        XCTAssertFalse(model.canSubmit)
        let blocked = await model.submit()
        XCTAssertNil(blocked)
        XCTAssertEqual(reads, 0)
        let failedCheck = await model.checkQueue()
        XCTAssertNil(failedCheck)
        XCTAssertTrue(model.requiresQueueCheck)
        XCTAssertNotNil(model.feedback)
        let successfulCheck = await model.checkQueue()
        XCTAssertEqual(successfulCheck, .unconfirmed)
        XCTAssertEqual(queue.filter, .all)
        XCTAssertEqual(queue.snapshot, snapshot)
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(reads, 2)
    }

    @MainActor
    func testLateSnapshotCannotChangeReplacementProfile() async throws {
        let (scope, queue) = try makeQueue()
        queue.filter = .paused
        let snapshot = makeSnapshot(state: "Seeding")
        let model = makeModel(scope, queue, submit: { _, _ in .added(self.id) }, snapshot: {
            queue.setEndpoint(queue.endpoint, profileRevision: scope.profileRevision + 1)
            return snapshot
        })
        let notice = await model.submit()
        XCTAssertNil(notice)
        XCTAssertNil(model.feedback)
        XCTAssertNil(queue.snapshot)
        XCTAssertEqual(queue.filter, .paused)
    }

    @MainActor
    func testKnownRejectionAndDuplicateKeepChosenFileEditable() async throws {
        let (scope, queue) = try makeQueue()
        for outcome: TorrentAddOutcome in [.duplicate, .rejected("Fixture rejected")] {
            let model = makeModel(scope, queue, submit: { source, _ in
                XCTAssertEqual(source, .file(name: "Chosen.torrent", data: Data([1])))
                return outcome
            }, snapshot: {
                XCTFail("A definitive failure should not refresh the queue")
                throw FixtureError.failed
            })
            model.selectFile()
            model.setFile(name: "Chosen.torrent", data: Data([1]))
            let notice = await model.submit()
            XCTAssertNil(notice)
            XCTAssertFalse(model.requiresQueueCheck)
            XCTAssertNotNil(model.feedback)
            XCTAssertEqual(model.fileName, "Chosen.torrent")
            XCTAssertTrue(model.canSubmit)
        }
    }

    @MainActor
    func testDefaultAndFolderReadFailuresAllowRecovery() async throws {
        let (scope, queue) = try makeQueue()
        var defaultReads = 0
        var folderReads = 0
        let model = TorrentAddModel(
            scope: scope, queue: queue, matchesScope: { queue.matches(scope) },
            submit: { _, _ in .duplicate }, snapshot: { throw FixtureError.failed },
            readDefault: {
                defaultReads += 1
                if defaultReads == 1 { throw FixtureError.failed }
                return "/downloads"
            }, readFolders: { path in
                XCTAssertEqual(path, "/custom")
                folderReads += 1
                if folderReads == 1 { throw FixtureError.failed }
                return ["/custom/folder"]
            }
        )
        model.selectLink()
        model.link = url
        await model.loadDefault()
        XCTAssertTrue(model.defaultLookupFailed)
        XCTAssertTrue(model.canSubmit)
        model.chooseCustomLocation(true)
        model.editPath("/custom")
        XCTAssertFalse(model.canSubmit)
        await model.loadDefault()
        XCTAssertFalse(model.defaultLookupFailed)
        XCTAssertTrue(model.canSubmit)
        XCTAssertEqual(model.path, "/custom")
        await model.browse()
        XCTAssertTrue(model.browseFailed)
        XCTAssertEqual(model.path, "/custom")
        await model.browse()
        XCTAssertEqual(model.folders, ["/custom/folder"])
        model.editPath("/elsewhere")
        XCTAssertTrue(model.folders.isEmpty)
    }

    private enum FixtureError: Error { case failed }
    private let id = String(repeating: "a", count: 40)
    private let url = "https://example.test/source.torrent"

    @MainActor
    private func makeQueue() throws -> (TorrentTransferActions.Scope, TorrentQueueModel) {
        let endpoint = try DelugeEndpoint("http://example.test")
        let scope = TorrentTransferActions.Scope(endpoint: endpoint.baseURL, profileRevision: 1)
        let queue = TorrentQueueModel()
        queue.setEndpoint(endpoint, profileRevision: scope.profileRevision)
        return (scope, queue)
    }

    private func makeSnapshot(state: String) -> TorrentSnapshot {
        TorrentSnapshot(torrents: [
            TorrentStatus(id: id, name: "Fixture", state: state, progress: 0,
                          downloadRate: nil, uploadRate: nil, eta: nil)
        ], downloadRate: nil, uploadRate: nil)
    }

    @MainActor
    private func makeModel(
        _ scope: TorrentTransferActions.Scope,
        _ queue: TorrentQueueModel,
        submit: @escaping (TorrentAddSource, String?) async throws -> TorrentAddOutcome,
        snapshot: @escaping () async throws -> TorrentSnapshot
    ) -> TorrentAddModel {
        let model = TorrentAddModel(
            scope: scope, queue: queue, matchesScope: { queue.matches(scope) },
            submit: submit, snapshot: snapshot, readDefault: { "/downloads" }, readFolders: { _ in [] }
        )
        model.selectLink()
        model.link = url
        return model
    }
}
