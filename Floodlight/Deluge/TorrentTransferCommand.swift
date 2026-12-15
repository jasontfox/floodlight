enum TorrentTransferCommand: Equatable, Sendable {
    case pause
    case resume

    static func available(for state: String) -> Self? {
        switch state {
        case "Paused": .resume
        case "Downloading", "Seeding", "Queued": .pause
        default: nil
        }
    }

    var method: String {
        switch self {
        case .pause: "core.pause_torrent"
        case .resume: "core.resume_torrent"
        }
    }
}

enum TorrentTransferOutcome: Equatable, Sendable {
    case acknowledged
    case unsent(String)
    case rejected(String)
    case unconfirmed
}
