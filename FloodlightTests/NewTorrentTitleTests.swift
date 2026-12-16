import Foundation
import XCTest
@testable import Floodlight

@MainActor
final class NewTorrentTitleTests: XCTestCase {
    func testWaitsForMetadataAndReusesMatchingPreview() throws {
        let fixture = try Fixture { _ in
            XCTFail("A matching preview should be reused")
            return nil
        }
        fixture.register(.converted(original: "Verified", suggestion: "Display"))
        fixture.apply(nil)
        fixture.apply("Placeholder", count: 0)
        fixture.apply("Verified", count: nil)
        fixture.apply("  ", count: 1)
        XCTAssertNil(fixture.title("Verified"))

        fixture.apply("Verified", count: 1)
        XCTAssertEqual(fixture.title("Verified"), "Display")
        XCTAssertNil(fixture.title("Placeholder"))
    }

    func testMatchingPreviewWithNoSuggestionIsConsumed() throws {
        let fixture = try Fixture { _ in
            XCTFail("A matching preview without a suggestion should be consumed")
            return nil
        }
        fixture.register(.converted(original: "Ready", suggestion: nil))
        fixture.apply("Ready", count: 1)
        fixture.apply("Renamed", count: 1)
        XCTAssertNil(fixture.title("Ready"))
        XCTAssertNil(fixture.title("Renamed"))
    }

    func testOriginalClearsOnlyTheConfirmedName() throws {
        let fixture = try Fixture()
        try fixture.store.set("Saved", for: fixture.key("Ready"))
        try fixture.store.set("Other", for: fixture.key("Other"))
        fixture.register(.original)
        fixture.apply("Ready", count: 0)
        XCTAssertEqual(fixture.title("Ready"), "Saved")

        fixture.apply("Ready", count: 1)
        XCTAssertNil(fixture.title("Ready"))
        XCTAssertEqual(fixture.title("Other"), "Other")
    }

    func testConvertsConfirmedNameOnceWhenPreviewBytesDiffer() async throws {
        let conversion = Conversion()
        let fixture = try Fixture(suggest: conversion.suggest)
        let serverName = "Cafe\u{301}"
        fixture.register(.converted(original: "Café", suggestion: "Old"))
        fixture.apply(serverName, count: 1)
        await conversion.waitUntilStarted()
        fixture.apply(serverName, count: 1)
        await conversion.finish(with: "Verified title")
        fixture.apply(serverName, count: 1)

        XCTAssertEqual(conversion.names.map { Array($0.utf8) }, [Array(serverName.utf8)])
        XCTAssertEqual(fixture.title(serverName), "Verified title")
    }

    func testManualClearOfAbsentKeyWinsDuringConversion() async throws {
        let conversion = Conversion()
        let fixture = try Fixture(suggest: conversion.suggest)
        fixture.register(.converted(original: nil, suggestion: nil))
        fixture.apply("Ready", count: 1)
        await conversion.waitUntilStarted()
        let revision = fixture.store.writeRevision
        try fixture.store.set(nil, for: fixture.key("Ready"))
        XCTAssertTrue(fixture.store.wasChanged(fixture.key("Ready"), after: revision))

        await conversion.finish(with: "Automatic title")
        XCTAssertNil(fixture.title("Ready"))
    }

    func testManualSetAfterRegistrationWinsOverOriginalChoice() throws {
        let fixture = try Fixture()
        fixture.register(.original)
        try fixture.store.set("Manual title", for: fixture.key("Ready"))
        fixture.apply("Ready", count: 1)
        XCTAssertEqual(fixture.title("Ready"), "Manual title")
    }

    func testManualSetAfterRegistrationWinsOverEditedChoice() throws {
        let fixture = try Fixture()
        fixture.register(.edited("Edited preview"))
        fixture.apply("Ready", count: 0)
        try fixture.store.set("Manual title", for: fixture.key("Ready"))
        fixture.apply("Ready", count: 1)
        XCTAssertEqual(fixture.title("Ready"), "Manual title")
    }

    func testConvertedChoicePreservesSavedTitle() throws {
        let fixture = try Fixture()
        try fixture.store.set("Saved title", for: fixture.key("Ready"))
        fixture.register(.converted(original: "Ready", suggestion: "Preview"))
        fixture.apply("Ready", count: 1)
        XCTAssertEqual(fixture.title("Ready"), "Saved title")
    }

    func testRenameRemovalAndScopeChangeCancelOngoingConversion() async throws {
        for change in ["rename", "removal", "scope"] {
            let conversion = Conversion()
            let fixture = try Fixture(suggest: conversion.suggest)
            fixture.register(.converted(original: nil, suggestion: nil))
            fixture.apply("Café", count: 1)
            await conversion.waitUntilStarted()
            switch change {
            case "rename": fixture.apply("Cafe\u{301}", count: 1)
            case "removal": fixture.apply(nil)
            default:
                fixture.liveScope = false
                fixture.queue.setEndpoint(fixture.endpoint, profileRevision: 2)
            }

            await conversion.finish(with: "Stale title")
            XCTAssertTrue(conversion.wasCancelled, change)
            XCTAssertNil(fixture.title("Café"), change)
        }
    }

    func testLiveScopeIsCheckedBeforeWriting() async throws {
        let conversion = Conversion()
        let fixture = try Fixture(suggest: conversion.suggest)
        fixture.register(.converted(original: nil, suggestion: nil))
        fixture.apply("Ready", count: 1)
        await conversion.waitUntilStarted()
        fixture.liveScope = false

        await conversion.finish(with: "Stale title")
        XCTAssertNil(fixture.title("Ready"))
    }

    func testObservedProvisionalTorrentDisappearanceConsumesIntent() throws {
        let fixture = try Fixture()
        fixture.register(.converted(original: "Ready", suggestion: "Display"))
        fixture.apply("Placeholder", count: 0)
        fixture.apply(nil)
        fixture.apply("Ready", count: 1)
        XCTAssertNil(fixture.title("Ready"))
    }

    func testFailedWriteReportsAndConsumesIntent() throws {
        let fixture = try Fixture()
        try Data().write(to: fixture.directory)
        fixture.register(.converted(original: "Ready", suggestion: "Display"))
        fixture.apply("Ready", count: 1)
        XCTAssertTrue(fixture.queue.titleSaveFailed)
        XCTAssertNil(fixture.title("Ready"))

        fixture.queue.dismissTitleSaveFailure()
        try FileManager.default.removeItem(at: fixture.directory)
        fixture.apply("Ready", count: 1)
        XCTAssertFalse(fixture.queue.titleSaveFailed)
        XCTAssertNil(fixture.title("Ready"))
    }

    @MainActor
    private final class Fixture {
        let endpoint = try! DelugeEndpoint("https://example.local")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store: TorrentTitleStore
        private(set) var queue: TorrentQueueModel!
        var liveScope = true

        var scope: TorrentTransferActions.Scope {
            .init(endpoint: endpoint.baseURL, profileRevision: 1)
        }

        init(suggest: @escaping (String) async throws -> String? = { _ in nil }) throws {
            store = TorrentTitleStore(directory: directory)
            queue = TorrentQueueModel(
                friendlyTitles: store,
                matchesLiveScope: { [weak self] in self?.liveScope == true && self?.scope == $0 },
                suggestTitle: suggest
            )
            queue.setEndpoint(endpoint, profileRevision: scope.profileRevision)
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }

        func register(_ choice: NewTorrentTitle) {
            queue.registerNewTitle(choice, id: "torrent", scope: scope)
        }

        func apply(_ name: String?, count: Int? = nil) {
            let torrents = name.map {
                [TorrentStatus(id: "torrent", name: $0, state: "Downloading", progress: 0,
                               downloadRate: nil, uploadRate: nil, eta: nil, fileCount: count)]
            } ?? []
            XCTAssertTrue(queue.applyTransferSnapshot(
                .init(torrents: torrents, downloadRate: nil, uploadRate: nil), scope: scope
            ))
        }

        func key(_ name: String) -> TorrentTitleStore.Key {
            TorrentTitleStore.key(endpoint: endpoint.baseURL, id: "torrent", original: name)
        }

        func title(_ name: String) -> String? {
            store.title(for: key(name))
        }
    }

    @MainActor
    private final class Conversion {
        private(set) var names: [String] = []
        private(set) var wasCancelled = false
        private var started: CheckedContinuation<Void, Never>?
        private var result: CheckedContinuation<String?, Never>?
        private var finished: CheckedContinuation<Void, Never>?

        func suggest(_ name: String) async -> String? {
            names.append(name)
            let title = await withCheckedContinuation { continuation in
                result = continuation
                started?.resume()
                started = nil
            }
            wasCancelled = Task.isCancelled
            finished?.resume()
            finished = nil
            return title
        }

        func waitUntilStarted() async {
            if result == nil {
                await withCheckedContinuation { started = $0 }
            }
        }

        func finish(with title: String) async {
            await withCheckedContinuation { continuation in
                finished = continuation
                result?.resume(returning: title)
                result = nil
            }
        }
    }
}
