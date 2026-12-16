import Foundation

enum TorrentAddSource: Equatable, Sendable {
    case file(name: String, data: Data)
    case url(String)
    case magnet(String)

    static let maximumFileSize = 8 * 1024 * 1024

    static func link(_ input: String) -> Self? {
        let link = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.utf8.count <= 8 * 1024,
              !link.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              })
        else { return nil }

        let magnetPrefix = "magnet:?"
        if link.hasPrefix(magnetPrefix) {
            let topicPrefix = "xt=urn:btih:"
            let topics = link.dropFirst(magnetPrefix.count).split(separator: "&").filter { $0.hasPrefix(topicPrefix) }
            guard !topics.isEmpty, topics.allSatisfy({
                Self.isBitTorrentHash(String($0.dropFirst(topicPrefix.count)))
            }) else { return nil }
            return .magnet(link)
        }

        guard let url = URL(string: link, encodingInvalidCharacters: false),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil
        else { return nil }
        return .url(link)
    }

    var previewName: String? {
        switch self {
        case .file(_, let data):
            return TorrentMetainfoName.read(from: data)
        case .magnet(let link):
            guard let name = URLComponents(string: link)?.queryItems?.first(where: { $0.name == "dn" })?.value
            else { return nil }
            return TorrentMetainfoName.validated(name)
        case .url:
            return nil
        }
    }

    var isValid: Bool { validated != nil }

    var validated: Self? {
        switch self {
        case .file(let name, let data):
            guard !data.isEmpty, data.count <= Self.maximumFileSize,
                  (name as NSString).pathExtension.lowercased() == "torrent",
                  !name.contains("/"), !name.contains("\\"),
                  !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return nil }
            return self
        case .url(let input):
            guard let link = Self.link(input), case .url = link else { return nil }
            return link
        case .magnet(let input):
            guard let link = Self.link(input), case .magnet = link else { return nil }
            return link
        }
    }

    static func isHexInfoHash(_ hash: String) -> Bool {
        hash.utf8.count == 40 && hash.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    private static func isBitTorrentHash(_ hash: String) -> Bool {
        return isHexInfoHash(hash) || (hash.utf8.count == 32 && hash.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (50...55).contains($0)
        })
    }
}

enum TorrentAddOutcome: Equatable, Sendable {
    case added(String)
    case duplicate
    case unsent(String)
    case rejected(String)
    case unconfirmed
}
