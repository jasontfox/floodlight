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
              }),
              let url = URL(string: link, encodingInvalidCharacters: false),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        switch components.scheme?.lowercased() {
        case "http", "https":
            guard let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil else { return nil }
            return .url(link)
        case "magnet":
            guard link.lowercased().hasPrefix("magnet:?"),
                  components.queryItems?.contains(where: { item in
                      item.name == "xt" && item.value.map(isBitTorrentTopic) == true
                  }) == true
            else { return nil }
            return .magnet(link)
        default:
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

    private static func isBitTorrentTopic(_ topic: String) -> Bool {
        let prefix = "urn:btih:"
        guard topic.hasPrefix(prefix) else { return false }
        let hash = String(topic.dropFirst(prefix.count))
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
