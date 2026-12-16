import CryptoKit
import Foundation
import Observation

@MainActor
@Observable
final class TorrentTitleStore {
    struct Key: Hashable {
        fileprivate let endpoint: String
        fileprivate let id: String
        fileprivate let original: String
    }

    private enum StoreError: Error {
        case unreadableDirectory
        case unreadableDocument
        case unsupportedVersion
        case expectedFile
    }

    private struct Document: Codable {
        var version = 1
        var titles: [String: [String: String]] = [:]
    }

    private let directory: URL
    private var documents: [String: Document] = [:]
    private var directoryUnreadable = false
    private var unreadableEndpoints: Set<String> = []
    @ObservationIgnored private(set) var writeRevision = 0
    @ObservationIgnored private var keyRevisions: [Key: Int] = [:]

    init(directory: URL? = nil) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "FriendlyTitles")
        load()
    }

    static func key(endpoint: URL, id: String, original: String) -> Key {
        Key(endpoint: endpointDigest(endpoint), id: id.lowercased(), original: digest(original))
    }

    func title(for key: Key) -> String? {
        guard !directoryUnreadable, !unreadableEndpoints.contains(key.endpoint) else { return nil }
        return documents[key.endpoint]?.titles[key.id]?[key.original]
    }

    func wasChanged(_ key: Key, after revision: Int) -> Bool {
        (keyRevisions[key] ?? 0) > revision
    }

    func set(_ title: String?, for key: Key) throws {
        guard !directoryUnreadable else { throw StoreError.unreadableDirectory }
        guard !unreadableEndpoints.contains(key.endpoint) else { throw StoreError.unreadableDocument }
        if title != nil || documents[key.endpoint]?.titles[key.id]?[key.original] != nil {
            try write(title, for: key)
        }
        writeRevision += 1
        keyRevisions[key] = writeRevision
    }

    private func write(_ title: String?, for key: Key) throws {
        var updated = documents[key.endpoint] ?? Document()
        var titles = updated.titles[key.id] ?? [:]
        titles[key.original] = title
        updated.titles[key.id] = titles.isEmpty ? nil : titles

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)

        let data = try JSONEncoder().encode(updated)
        try data.write(to: file(for: key.endpoint), options: .atomic)
        documents[key.endpoint] = updated
    }

    func removeAll(for endpoint: URL) throws {
        let digest = Self.endpointDigest(endpoint)
        let file = file(for: digest)
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType != .typeDirectory else {
                throw StoreError.expectedFile
            }
            try FileManager.default.removeItem(at: file)
        } catch let error as CocoaError where Self.isMissing(error) {
            // The endpoint has no document to remove.
        }
        documents[digest] = nil
        unreadableEndpoints.remove(digest)
    }

    private func load() {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where Self.isMissing(error) {
            return
        } catch {
            directoryUnreadable = true
            return
        }

        for file in files where file.pathExtension.lowercased() == "json" {
            let digest = file.deletingPathExtension().lastPathComponent.lowercased()
            do {
                let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: file))
                guard document.version == 1 else { throw StoreError.unsupportedVersion }
                documents[digest] = document
            } catch {
                unreadableEndpoints.insert(digest)
            }
        }
    }

    private func file(for endpoint: String) -> URL {
        directory.appending(path: endpoint + ".json")
    }

    private static func endpointDigest(_ endpoint: URL) -> String {
        let canonical = (try? DelugeEndpoint(endpoint.absoluteString).baseURL) ?? endpoint
        return digest(canonical.absoluteString)
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func isMissing(_ error: CocoaError) -> Bool {
        error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    }
}
