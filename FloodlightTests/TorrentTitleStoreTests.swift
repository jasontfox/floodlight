import Foundation
import XCTest
@testable import Floodlight

final class TorrentTitleStoreTests: XCTestCase {
    @MainActor
    func testReopenIsolatesServerTorrentAndExactOriginalBytes() async throws {
        let directory = testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endpoint = try XCTUnwrap(URL(string: "https://Example.local:443/deluge/"))
        let equivalentEndpoint = try XCTUnwrap(URL(string: "https://example.local/deluge"))
        let otherEndpoint = try XCTUnwrap(URL(string: "https://example.local"))
        let composed = "Caf\u{00E9}.mkv"
        let decomposed = "Cafe\u{0301}.mkv"
        let original = TorrentTitleStore.key(endpoint: endpoint, id: "ABC", original: composed)
        let equivalent = TorrentTitleStore.key(endpoint: equivalentEndpoint, id: "abc", original: composed)
        let otherName = TorrentTitleStore.key(endpoint: endpoint, id: "abc", original: decomposed)
        let otherTorrent = TorrentTitleStore.key(endpoint: endpoint, id: "xyz", original: composed)
        let otherServer = TorrentTitleStore.key(endpoint: otherEndpoint, id: "abc", original: composed)

        let store = TorrentTitleStore(directory: directory)
        XCTAssertNil(store.title(for: original))
        try store.set("Café", for: original)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        try store.set("Another server", for: otherServer)

        let reopened = TorrentTitleStore(directory: directory)
        XCTAssertEqual(reopened.title(for: equivalent), "Café")
        XCTAssertNil(reopened.title(for: otherName))
        XCTAssertNil(reopened.title(for: otherTorrent))
        XCTAssertEqual(reopened.title(for: otherServer), "Another server")

        try reopened.set(nil, for: equivalent)
        let cleared = TorrentTitleStore(directory: directory)
        XCTAssertNil(cleared.title(for: original))
        XCTAssertEqual(cleared.title(for: otherServer), "Another server")
    }

    @MainActor
    func testFailedWriteAndRemovalPreservePriorTitle() async throws {
        let directory = testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endpoint = try XCTUnwrap(URL(string: "https://example.local"))
        let key = TorrentTitleStore.key(endpoint: endpoint, id: "abc", original: "Old.Name")
        let store = TorrentTitleStore(directory: directory)
        try store.set("Old Name", for: key)
        let file = try onlyDocument(in: directory)
        let backup = file.appendingPathExtension("saved")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        XCTAssertThrowsError(try store.set("New Name", for: key))
        XCTAssertEqual(store.title(for: key), "Old Name")
        XCTAssertThrowsError(try store.removeAll(for: endpoint))
        XCTAssertEqual(store.title(for: key), "Old Name")

        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        XCTAssertEqual(TorrentTitleStore(directory: directory).title(for: key), "Old Name")
    }

    @MainActor
    func testUnsupportedVersionBlocksWritesUntilForgetAndPreservesOtherServer() async throws {
        let directory = testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endpoint = try XCTUnwrap(URL(string: "https://example.local"))
        let otherEndpoint = try XCTUnwrap(URL(string: "https://another.local"))
        let key = TorrentTitleStore.key(endpoint: endpoint, id: "abc", original: "Original")
        let otherKey = TorrentTitleStore.key(endpoint: otherEndpoint, id: "abc", original: "Original")
        let store = TorrentTitleStore(directory: directory)
        try store.set("Saved", for: key)
        let file = try onlyDocument(in: directory)
        try store.set("Other saved title", for: otherKey)
        let unsupported = Data(#"{"version":2,"titles":{}}"#.utf8)
        try unsupported.write(to: file, options: .atomic)

        let reopened = TorrentTitleStore(directory: directory)
        XCTAssertNil(reopened.title(for: key))
        XCTAssertEqual(reopened.title(for: otherKey), "Other saved title")
        XCTAssertThrowsError(try reopened.set("Replacement", for: key))
        XCTAssertThrowsError(try reopened.set(nil, for: key))
        XCTAssertEqual(try Data(contentsOf: file), unsupported)

        try reopened.removeAll(for: endpoint)
        try reopened.removeAll(for: endpoint)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(reopened.title(for: otherKey), "Other saved title")
        try reopened.set("Replacement", for: key)
        XCTAssertEqual(TorrentTitleStore(directory: directory).title(for: key), "Replacement")

        try reopened.removeAll(for: otherEndpoint)
        XCTAssertNil(reopened.title(for: otherKey))
        XCTAssertNil(TorrentTitleStore(directory: directory).title(for: otherKey))
    }

    @MainActor
    func testDirectoryReadFailureBlocksWritesAfterPathIsRestored() async throws {
        let directory = testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endpoint = try XCTUnwrap(URL(string: "https://example.local"))
        let key = TorrentTitleStore.key(endpoint: endpoint, id: "abc", original: "Original")
        try Data().write(to: directory)
        let store = TorrentTitleStore(directory: directory)
        XCTAssertNil(store.title(for: key))

        try FileManager.default.removeItem(at: directory)
        XCTAssertThrowsError(try store.set("Replacement", for: key))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    private func testDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    private func onlyDocument(in directory: URL) throws -> URL {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        return try XCTUnwrap(files.first)
    }
}
