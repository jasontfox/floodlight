import Foundation

struct TorrentStorageProgress: Equatable {
    enum Feedback: Equatable {
        case waiting
        case unconfirmed
        case completed
        case unsent(String)
        case rejected(String)
        case failed(String)
    }

    let command: TorrentStorageCommand
    let baseline: TorrentStorageStatus?
    private(set) var feedback: Feedback
    private(set) var status: TorrentStorageStatus?
    private(set) var seenChecking = false
    private var seenMoving = false
    private(set) var requiresRefresh: Bool

    init(command: TorrentStorageCommand, submission: TorrentStorageSubmission) {
        self.command = command
        baseline = submission.baseline
        status = submission.baseline
        switch submission.outcome {
        case .acknowledged:
            feedback = .waiting
            requiresRefresh = true
        case .unconfirmed:
            feedback = .unconfirmed
            requiresRefresh = true
        case .unsent(let message):
            feedback = .unsent(message)
            requiresRefresh = false
        case .rejected(let message):
            feedback = .rejected(message)
            requiresRefresh = false
        }
    }

    mutating func interrupt() {
        if feedback == .waiting { feedback = .unconfirmed }
    }

    mutating func record(_ observed: TorrentStorageStatus, refreshing: Bool) {
        status = observed
        if refreshing {
            requiresRefresh = !observed.canSubmit
        }
        guard feedback == .waiting || feedback == .unconfirmed else { return }

        switch command {
        case .move(let destination):
            if observed.state == "Moving" {
                seenMoving = true
            } else if observed.state == "Error", let message = observed.message,
                      message.hasPrefix("Failed to move download folder:"),
                      seenMoving || baseline?.state != observed.state || baseline?.message != message {
                feedback = .failed(message)
            } else if let location = observed.location, TorrentStoragePath.matches(location, destination) {
                feedback = .completed
            }
        case .recheck:
            switch observed.state {
            case "Checking":
                seenChecking = true
            case "Paused", "Queued", "Downloading", "Seeding":
                if seenChecking { feedback = .completed }
            case "Error" where seenChecking:
                feedback = .failed(observed.message ?? String(localized: "Deluge reported an error."))
            default:
                break
            }
        }

        if feedback != .waiting && feedback != .unconfirmed {
            requiresRefresh = !observed.canSubmit
        }
    }
}
