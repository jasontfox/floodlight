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

    static func isCompatible(_ path: String, with reference: String) -> Bool {
        guard let path = Parsed(path), let reference = Parsed(reference) else { return false }
        return path.style == reference.style
    }

    static func directoryPrefix(_ path: String) -> String? {
        guard let directory = Parsed(path) else { return nil }
        if path.hasSuffix("/") || (directory.style == .windows && path.hasSuffix("\\")) {
            return path
        }
        return path + (directory.style == .windows ? "\\" : "/")
    }

    static func matches(_ first: String, _ second: String) -> Bool {
        guard let path = Parsed(first), let other = Parsed(second) else { return false }
        return path == other
    }

    private struct Parsed: Equatable {
        enum Style { case posix, windows }
        enum Root: Equatable { case posix, drive(UInt8), unc }
        let root: Root
        let components: [[UInt8]]

        var style: Style { root == .posix ? .posix : .windows }

        init?(_ path: String) {
            guard !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            let bytes = path.utf8
            let slash: UInt8 = 0x2F
            let backslash: UInt8 = 0x5C
            let windowsSeparator: (UInt8) -> Bool = { $0 == slash || $0 == backslash }
            let parts: [String.UTF8View.SubSequence]
            if bytes.starts(with: [backslash, backslash]) {
                root = .unc
                parts = bytes.split(whereSeparator: windowsSeparator)
                guard parts.count >= 2, parts.first?.elementsEqual("?".utf8) == false else { return nil }
            } else if bytes.first == slash {
                root = .posix
                parts = bytes.split(separator: slash)
            } else {
                let prefix = bytes.prefix(3)
                guard prefix.count == 3, let drive = prefix.first,
                      (65...90).contains(drive) || (97...122).contains(drive),
                      prefix.dropFirst().first == 0x3A,
                      let separator = prefix.last, windowsSeparator(separator) else { return nil }
                root = .drive(drive & 0xDF)
                parts = bytes.dropFirst(2).split(whereSeparator: windowsSeparator)
            }
            guard !parts.contains(where: { $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) }) else {
                return nil
            }
            components = parts.map(Array.init)
        }
    }
}
