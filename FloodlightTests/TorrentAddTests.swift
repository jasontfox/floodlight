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

    func testMetainfoPreviewReadsOnlyRootInfoName() {
        let name = "Café.Title"
        let encoded = "d4:info" + "d4:name\(name.utf8.count):\(name)5:filesld4:name5:wrong6:lengthi42eeee"
            + "7:comment15:4:name7:ignored4:name5:wronge"
        let bytes = Data(encoded.utf8)
        let source = TorrentAddSource.file(name: "Fixture.torrent", data: bytes)
        XCTAssertEqual(source.previewName, name)
        XCTAssertEqual(source.validated, .file(name: "Fixture.torrent", data: bytes))
    }

    func testCorruptOrOversizedMetainfoStillUsesExistingAddValidation() {
        let nested = String(repeating: "l", count: 32) + "1:x" + String(repeating: "e", count: 32)
        let malformed = [
            "d4:infod4:name999999999999999999999:aee",
            "d4:infod4:name01:aee",
            "d4:infod4:name1:a4:name1:bee",
            "d4:infod4:name1:ae4:test\(nested)e",
            "d4:infod4:name1:ae4:testi-0ee",
            "d4:infod4:name1:ae",
            "d4:infod4:name1:aeeextra"
        ].map { Data($0.utf8) }
        let invalidUTF8 = Data("d4:infod4:name1:".utf8) + Data([0xff]) + Data("ee".utf8)
        for data in malformed + [invalidUTF8] {
            let source = TorrentAddSource.file(name: "Fixture.torrent", data: data)
            XCTAssertNil(source.previewName, String(decoding: data, as: UTF8.self))
            XCTAssertTrue(source.isValid)
        }
        let overLimit = Data(repeating: 0, count: TorrentAddSource.maximumFileSize + 1)
        XCTAssertNil(TorrentAddSource.file(name: "Fixture.torrent", data: overLimit).previewName)
    }

    func testPreviewNamesEnforceCharacterAndByteBounds() throws {
        let magnet = "magnet:?xt=urn:btih:\(id)"
        let named = try XCTUnwrap(TorrentAddSource.link(magnet + "&dn=Caf%C3%A9%20Title"))
        XCTAssertEqual(named.previewName, "Café Title")
        XCTAssertNil(TorrentAddSource.link(magnet)?.previewName)
        XCTAssertNil(TorrentAddSource.link(magnet + "&dn=%0AName")?.previewName)
        XCTAssertNil(TorrentAddSource.link(url + "?dn=Name")?.previewName)

        for name in [" ", "Name\n", String(repeating: "a", count: 513),
                     String(repeating: "👩‍👩‍👧‍👦", count: 100)] {
            let data = Data("d4:infod4:name\(name.utf8.count):\(name)ee".utf8)
            XCTAssertNil(TorrentAddSource.file(name: "Fixture.torrent", data: data).previewName)
        }
    }

    @MainActor
    func testFilePreviewUsesOriginalWithoutImprovementAndPreservesSelectionWhenReopeningPicker() async throws {
        let (scope, queue) = try makeQueue()
        var suggested: [String] = []
        let model = makeModel(scope, queue, submit: { _, _ in .duplicate }, snapshot: {
            throw FixtureError.failed
        }, suggestTitle: {
            suggested.append($0)
            return nil
        })
        model.selectFile()
        model.setFile(name: "Fixture.torrent", data: Data("d4:infod4:name4:Nameee".utf8))
        let request = model.titlePreviewRequest
        XCTAssertTrue(model.canSubmit)
        XCTAssertEqual(model.titlePreview, .preparing(original: "Name"))
        XCTAssertFalse(model.usesOriginalTitle)
        await model.prepareTitlePreview(for: request)
        XCTAssertEqual(model.titlePreview, .ready(original: "Name", converted: nil))
        XCTAssertTrue(model.usesOriginalTitle)
        model.selectFile()
        XCTAssertEqual(model.titlePreviewRequest, request)
        XCTAssertTrue(model.usesOriginalTitle)
        await model.prepareTitlePreview(for: request)
        XCTAssertEqual(suggested, ["Name"])
    }

    @MainActor
    func testMagnetEditsInvalidateOnlyDifferentValidatedSources() async throws {
        let (scope, queue) = try makeQueue()
        var suggested: [String] = []
        let model = makeModel(scope, queue, submit: { _, _ in .duplicate }, snapshot: {
            throw FixtureError.failed
        }, suggestTitle: {
            suggested.append($0)
            return "Converted"
        })
        model.link = "broken"
        let invalid = model.titlePreviewRequest
        model.link = "still broken"
        XCTAssertEqual(model.titlePreviewRequest, invalid)
        XCTAssertFalse(model.hasTitleSource)

        let magnet = "magnet:?xt=urn:btih:\(id)&dn="
        model.link = magnet + "First"
        let first = model.titlePreviewRequest
        model.chooseOriginalTitle(true)
        model.link = " \(magnet)First\n"
        XCTAssertEqual(model.titlePreviewRequest, first)
        XCTAssertTrue(model.usesOriginalTitle)
        model.link = magnet + "Second"
        let second = model.titlePreviewRequest
        XCTAssertNotEqual(second, first)
        XCTAssertFalse(model.usesOriginalTitle)
        await model.prepareTitlePreview(for: first)
        await model.prepareTitlePreview(for: second)
        XCTAssertEqual(suggested, ["Second"])
        XCTAssertEqual(model.titlePreview, .ready(original: "Second", converted: "Converted"))
    }

    @MainActor
    func testLateSuggestionCannotPublishAfterSourceChangeOrDismissal() async throws {
        let (scope, queue) = try makeQueue()
        var duringSuggestion: () -> Void = {}
        let model = makeModel(scope, queue, submit: { _, _ in .duplicate }, snapshot: {
            throw FixtureError.failed
        }, suggestTitle: { _ in
            duringSuggestion()
            return "Stale"
        })
        model.selectFile()
        model.setFile(name: "First.torrent", data: Data("d4:infod4:name5:Firstee".utf8))
        duringSuggestion = {
            model.setFile(name: "Second.torrent", data: Data("d4:infod4:name6:Secondee".utf8))
        }
        await model.prepareTitlePreview(for: model.titlePreviewRequest)
        XCTAssertEqual(model.titlePreview, .preparing(original: "Second"))

        duringSuggestion = { model.cancelTitlePreview() }
        let second = model.titlePreviewRequest
        await model.prepareTitlePreview(for: second)
        XCTAssertNotEqual(model.titlePreviewRequest, second)
        XCTAssertEqual(model.titlePreview, .preparing(original: "Second"))
    }

    @MainActor
    func testEditedTitleWaitsForMetadataAndUsesConfirmedNameWithoutReconversion() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let titles = TorrentTitleStore(directory: directory)
        let (scope, queue) = try makeQueue(friendlyTitles: titles, suggestTitle: { _ in
            XCTFail("An edited title should not be converted again")
            return nil
        })
        let key = TorrentTitleStore.key(endpoint: scope.endpoint, id: id, original: "Fixture")
        let previewKey = TorrentTitleStore.key(endpoint: scope.endpoint, id: id, original: "Preview")
        let data = Data("d4:infod4:name7:Previewee".utf8)
        let pendingSnapshot = makeSnapshot(state: "Downloading", fileCount: 0)
        let model = makeModel(scope, queue, submit: { source, location in
            XCTAssertEqual(source, .file(name: "Preview.torrent", data: data))
            XCTAssertNil(location)
            return .added(self.id)
        }, snapshot: { pendingSnapshot }, suggestTitle: { name in
            XCTAssertEqual(name, "Preview")
            return "Suggestion"
        })
        model.selectFile()
        model.setFile(name: "Preview.torrent", data: data)
        await model.prepareTitlePreview(for: model.titlePreviewRequest)
        XCTAssertEqual(model.convertedTitle, "Suggestion")
        model.editConvertedTitle("  My display title\n")

        let notice = await model.submit()
        XCTAssertEqual(notice, .added)
        XCTAssertNil(titles.title(for: key))
        XCTAssertTrue(queue.applyTransferSnapshot(makeSnapshot(state: "Seeding", fileCount: 1), scope: scope))
        XCTAssertEqual(titles.title(for: key), "My display title")
        XCTAssertNil(titles.title(for: previewKey))
    }

    @MainActor
    func testExplicitOriginalAndBlankEditedTitleUseOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let titles = TorrentTitleStore(directory: directory)
        let (scope, queue) = try makeQueue(friendlyTitles: titles)
        let key = TorrentTitleStore.key(endpoint: scope.endpoint, id: id, original: "Fixture")
        let snapshot = makeSnapshot(state: "Seeding", fileCount: 1)

        for chooseOriginal in [true, false] {
            try titles.set("Saved title", for: key)
            let model = makeModel(scope, queue, submit: { _, _ in .added(self.id) },
                                  snapshot: { snapshot }, suggestTitle: { _ in "Suggestion" })
            model.selectFile()
            model.setFile(name: "Fixture.torrent", data: Data("d4:infod4:name7:Fixtureee".utf8))
            await model.prepareTitlePreview(for: model.titlePreviewRequest)
            model.editConvertedTitle(chooseOriginal ? "Edited" : " \n ")
            if chooseOriginal {
                model.chooseOriginalTitle(true)
                XCTAssertEqual(model.convertedTitle, "Edited")
            }

            let notice = await model.submit()
            XCTAssertEqual(notice, .added)
            XCTAssertNil(titles.title(for: key))
        }
    }

    @MainActor
    func testChangingSourcesClearsEditedTitle() async throws {
        let (scope, queue) = try makeQueue()
        let model = makeModel(scope, queue, submit: { _, _ in .duplicate }, snapshot: {
            throw FixtureError.failed
        }, suggestTitle: { "Suggested \($0)" })
        model.selectFile()
        model.setFile(name: "First.torrent", data: Data("d4:infod4:name5:Firstee".utf8))
        await model.prepareTitlePreview(for: model.titlePreviewRequest)
        model.editConvertedTitle("Edited")
        model.selectLink()
        XCTAssertNil(model.convertedTitle)
        model.selectFile()
        model.setFile(name: "Second.torrent", data: Data("d4:infod4:name6:Secondee".utf8))
        await model.prepareTitlePreview(for: model.titlePreviewRequest)
        XCTAssertEqual(model.convertedTitle, "Suggested Second")
    }

    @MainActor
    func testOriginalChoiceClearsTitleOnlyForConfirmedAddAndBeforeRefresh() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let titles = TorrentTitleStore(directory: directory)
        let (scope, queue) = try makeQueue(friendlyTitles: titles)
        let key = TorrentTitleStore.key(endpoint: scope.endpoint, id: id, original: "Fixture")
        let snapshot = makeSnapshot(state: "Seeding", fileCount: 1)
        for outcome: TorrentAddOutcome in [.duplicate, .rejected("Fixture rejected"), .unconfirmed, .added(id)] {
            try titles.set("Saved title", for: key)
            let model = makeModel(scope, queue, submit: { _, _ in outcome }, snapshot: { snapshot })
            model.chooseOriginalTitle(true)
            let notice = await model.submit()
            if outcome == .added(id) {
                XCTAssertEqual(notice, .added)
                XCTAssertNil(titles.title(for: key))
            } else {
                XCTAssertNil(notice)
                XCTAssertTrue(queue.applyTransferSnapshot(snapshot, scope: scope))
                XCTAssertEqual(titles.title(for: key), "Saved title")
            }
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
    private func makeQueue(
        friendlyTitles: TorrentTitleStore? = nil,
        suggestTitle: @escaping (String) async throws -> String? = { _ in nil }
    ) throws -> (TorrentTransferActions.Scope, TorrentQueueModel) {
        let endpoint = try DelugeEndpoint("http://example.test")
        let scope = TorrentTransferActions.Scope(endpoint: endpoint.baseURL, profileRevision: 1)
        let queue = TorrentQueueModel(friendlyTitles: friendlyTitles, suggestTitle: suggestTitle)
        queue.setEndpoint(endpoint, profileRevision: scope.profileRevision)
        return (scope, queue)
    }

    private func makeSnapshot(state: String, fileCount: Int? = nil) -> TorrentSnapshot {
        TorrentSnapshot(torrents: [
            TorrentStatus(id: id, name: "Fixture", state: state, progress: 0,
                          downloadRate: nil, uploadRate: nil, eta: nil, fileCount: fileCount)
        ], downloadRate: nil, uploadRate: nil)
    }

    @MainActor
    private func makeModel(
        _ scope: TorrentTransferActions.Scope,
        _ queue: TorrentQueueModel,
        submit: @escaping (TorrentAddSource, String?) async throws -> TorrentAddOutcome,
        snapshot: @escaping () async throws -> TorrentSnapshot,
        suggestTitle: @escaping (String) async throws -> String? = { _ in nil }
    ) -> TorrentAddModel {
        let model = TorrentAddModel(
            scope: scope, queue: queue, matchesScope: { queue.matches(scope) },
            submit: submit, snapshot: snapshot, readDefault: { "/downloads" }, readFolders: { _ in [] },
            suggestTitle: suggestTitle
        )
        model.selectLink()
        model.link = url
        return model
    }
}
