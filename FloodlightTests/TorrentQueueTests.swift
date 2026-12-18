import XCTest
@testable import Floodlight

final class TorrentQueueTests: XCTestCase {
    @MainActor
    func testFiltersSortDuplicateNamesAndKeepServerTotals() async throws {
        let model = TorrentQueueModel()
        model.setEndpoint(try DelugeEndpoint("http://example.local"))
        let snapshot = TorrentSnapshot(
            torrents: [
                torrent("z", "Item 10", "Paused"),
                torrent("b", "item 2", "Downloading", rate: 1024, eta: 7),
                torrent("c", "Item 1", "Future State"),
                torrent("a", "item 2", "Seeding")
            ],
            downloadRate: 2048,
            uploadRate: 128
        )

        await model.refresh { snapshot }

        XCTAssertEqual(model.filter, .all)
        XCTAssertEqual(model.visibleTorrents.map(\.id), ["c", "a", "b", "z"])
        for (filter, id) in [(TorrentFilter.downloading, "b"), (.seeding, "a"), (.paused, "z")] {
            model.filter = filter
            XCTAssertEqual(model.visibleTorrents.map(\.id), [id])
            XCTAssertEqual(model.snapshot, snapshot)
        }
        model.filter = .downloading
        XCTAssertEqual(model.visibleTorrents.first?.downloadRate, 1024)
        XCTAssertEqual(model.visibleTorrents.first?.eta, 7)
    }

    @MainActor
    func testRefreshPreservesLastSuccessAndRecovers() async throws {
        let model = TorrentQueueModel()
        let endpoint = try DelugeEndpoint("http://example.local")
        model.setEndpoint(endpoint)
        let first = TorrentSnapshot(torrents: [torrent("a", "Item", "Seeding")], downloadRate: 9, uploadRate: 0)
        await model.refresh { first }
        let lastUpdated = try XCTUnwrap(model.lastUpdated)

        await model.refresh { throw ConnectionStore.StoreError.busy }
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.lastUpdated, lastUpdated)

        await model.refresh { throw DelugeError.unreachable }
        model.setEndpoint(endpoint)
        XCTAssertEqual(model.snapshot, first)
        XCTAssertEqual(model.lastUpdated, lastUpdated)
        XCTAssertEqual(model.problem?.requiresServer, false)

        await model.refresh { throw DelugeError.invalidPassword }
        XCTAssertEqual(model.problem?.requiresServer, true)
        XCTAssertEqual(model.snapshot, first)

        let empty = TorrentSnapshot(torrents: [], downloadRate: nil, uploadRate: nil)
        await model.refresh { empty }
        XCTAssertEqual(model.snapshot, empty)
        XCTAssertEqual(model.visibleTorrents, [])
        XCTAssertNil(model.problem)

        model.setEndpoint(try DelugeEndpoint("http://other.local"))
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.lastUpdated)
        XCTAssertNil(model.problem)
    }

    @MainActor
    func testCanceledReadDoesNotPublishAndConcurrentTickSkips() async throws {
        let model = TorrentQueueModel()
        model.setEndpoint(try DelugeEndpoint("http://example.local"))
        let first = TorrentSnapshot(torrents: [torrent("a", "Item", "Seeding")], downloadRate: 9, uploadRate: 0)
        let suspended = SuspendedRead()
        await model.refresh { first }
        let lastUpdated = try XCTUnwrap(model.lastUpdated)
        let task = Task { await model.refresh { await suspended.load() } }

        await suspended.waitUntilEntered()
        XCTAssertTrue(model.isRefreshing)
        await model.refresh {
            XCTFail("A second read started while another request was in flight")
            return first
        }
        task.cancel()
        suspended.resume(with: TorrentSnapshot(torrents: [], downloadRate: nil, uploadRate: nil))
        await task.value
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.snapshot, first)
        XCTAssertEqual(model.lastUpdated, lastUpdated)
        XCTAssertNil(model.problem)
    }

    @MainActor
    func testObsoleteEndpointResultDoesNotPublish() async throws {
        let model = TorrentQueueModel()
        model.setEndpoint(try DelugeEndpoint("http://example.local"))
        let suspended = SuspendedRead()
        let task = Task { await model.refresh { await suspended.load() } }
        await suspended.waitUntilEntered()

        model.setEndpoint(try DelugeEndpoint("http://other.local"))
        suspended.resume(with: TorrentSnapshot(torrents: [], downloadRate: nil, uploadRate: nil))
        await task.value
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.lastUpdated)
        XCTAssertNil(model.problem)
    }

    @MainActor
    func testPreCanceledStoreSnapshotPreservesStatusAndResult() async {
        let store = ConnectionStore(profileStorage: .init(read: { nil }, write: { _ in }, delete: {}))
        do {
            _ = try await store.recordSnapshot { throw DelugeError.unreachable }
        } catch {
            XCTAssertEqual(error as? DelugeError, .unreachable)
        }
        let status = store.status.title
        let result = store.result
        XCTAssertNotNil(result)

        let task = Task { try await store.snapshot() }
        task.cancel()
        await assertCanceled(task)

        XCTAssertEqual(store.status.title, status)
        XCTAssertEqual(store.result, result)
        XCTAssertFalse(store.isWorking)
    }

    @MainActor
    func testStoreDiscardsSuccessfulReadAfterCancellation() async {
        let store = ConnectionStore(profileStorage: .init(read: { nil }, write: { _ in }, delete: {}))
        do {
            _ = try await store.recordSnapshot { throw DelugeError.unreachable }
        } catch {
            XCTAssertEqual(error as? DelugeError, .unreachable)
        }
        let status = store.status.title
        let result = store.result
        XCTAssertNotNil(result)
        let suspended = SuspendedRead()
        let task = Task { try await store.recordSnapshot { await suspended.load() } }

        await suspended.waitUntilEntered()
        task.cancel()
        suspended.resume(with: TorrentSnapshot(torrents: [], downloadRate: nil, uploadRate: nil))
        await assertCanceled(task)

        XCTAssertEqual(store.status.title, status)
        XCTAssertEqual(store.result, result)
        XCTAssertFalse(store.isWorking)
    }

    private func torrent(_ id: String, _ name: String, _ state: String, rate: Int? = nil, eta: Int? = nil) -> TorrentStatus {
        TorrentStatus(id: id, name: name, state: state, progress: 42, downloadRate: rate, uploadRate: nil, eta: eta)
    }

    @MainActor
    private func assertCanceled(_ task: Task<TorrentSnapshot, Error>, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await task.value
            XCTFail("Expected cancellation", file: file, line: line)
        } catch {
            XCTAssertTrue(error is CancellationError, "Unexpected error: \(error)", file: file, line: line)
        }
    }
}

@MainActor
private final class SuspendedRead {
    private var result: CheckedContinuation<TorrentSnapshot, Never>?
    private var entered: CheckedContinuation<Void, Never>?

    func load() async -> TorrentSnapshot {
        await withCheckedContinuation { continuation in
            result = continuation
            entered?.resume()
            entered = nil
        }
    }

    func waitUntilEntered() async {
        if result == nil {
            await withCheckedContinuation { entered = $0 }
        }
    }

    func resume(with snapshot: TorrentSnapshot) {
        result?.resume(returning: snapshot)
        result = nil
    }
}
