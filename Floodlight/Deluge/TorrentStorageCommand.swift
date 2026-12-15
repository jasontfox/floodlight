import Foundation

enum TorrentStorageCommand: Equatable, Sendable {
    case move(destination: String)
    case recheck
}

struct TorrentStorageStatus: Equatable, Sendable {
    let hash: String
    let state: String
    let location: String?
    let progress: Double?
    let message: String?
    let hasMetadata: Bool

    var canSubmit: Bool {
        guard hasMetadata else { return false }
        switch state {
        case "Paused", "Queued", "Downloading", "Seeding", "Error": return true
        default: return false
        }
    }
}

extension TorrentStorageStatus {
    static let keys = [
        "hash", "state", "download_location", "save_path", "progress", "message",
        "num_pieces", "num_files", "piece_length", "total_size"
    ]

    init?(_ value: TorrentJSON) {
        guard case .object(let fields) = value,
              let hash = fields["hash"]?.storageString, !hash.isEmpty,
              let state = fields["state"]?.storageString, !state.isEmpty else { return nil }
        self.hash = hash
        self.state = state
        let location = fields["download_location"]?.storageString
        self.location = location.flatMap { $0.isEmpty ? nil : $0 } ?? fields["save_path"]?.storageString
        if let progress = fields["progress"]?.storageNumber, (0...100).contains(progress) {
            self.progress = progress
        } else {
            progress = nil
        }
        message = fields["message"]?.storageString
        hasMetadata = ["num_pieces", "num_files", "piece_length", "total_size"].contains { key in
            (fields[key]?.storageNumber ?? 0) > 0
        }
    }
}

extension TorrentJSON {
    fileprivate var storageNumber: Double? {
        switch self {
        case .integer(let value): Double(value)
        case .number(let value) where value.isFinite: value
        default: nil
        }
    }

    var storageString: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }
}

struct TorrentStorageSubmission: Equatable, Sendable {
    let outcome: TorrentTransferOutcome
    let baseline: TorrentStorageStatus?
}

enum TorrentStoragePath {
    static func canMove(from current: String, to destination: String) -> Bool {
        guard let source = Parsed(current), let target = Parsed(destination), source.style == target.style else {
            return false
        }
        return source != target
    }

    static func matches(_ first: String, _ second: String) -> Bool {
        guard let path = Parsed(first), let other = Parsed(second) else { return false }
        return path == other
    }

    private struct Parsed: Equatable {
        enum Style { case posix, windows }
        enum Root: Equatable { case posix, drive(String), unc }
        let root: Root
        let components: [Substring]

        var style: Style { root == .posix ? .posix : .windows }

        init?(_ path: String) {
            guard !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            if path.hasPrefix("\\\\") {
                root = .unc
                components = path.split(whereSeparator: Self.isWindowsSeparator)
                guard components.count >= 2, components.first != "?" else { return nil }
            } else if path.hasPrefix("/") {
                root = .posix
                components = path.split(separator: "/")
            } else {
                let bytes = path.utf8.prefix(3)
                guard bytes.count == 3,
                      let drive = bytes.first, (65...90).contains(drive) || (97...122).contains(drive),
                      bytes.dropFirst().first == 58,
                      let separator = bytes.last, separator == 47 || separator == 92 else { return nil }
                root = .drive(String(path.prefix(1)).uppercased())
                components = path.dropFirst(2).split(whereSeparator: Self.isWindowsSeparator)
            }
            guard !components.contains("."), !components.contains("..") else { return nil }
        }

        private static func isWindowsSeparator(_ character: Character) -> Bool {
            character == "/" || character == "\\"
        }
    }
}
