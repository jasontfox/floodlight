import Foundation
import Network
import os

enum LocalNetworkProbe {
    static func isDenied(for endpoint: DelugeEndpoint) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: .tcp)
        let queue = DispatchQueue(label: "Floodlight.local-network-probe")

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let completed = OSAllocatedUnfairLock(initialState: false)
                let finish: @Sendable (Bool) -> Void = { denied in
                    let first = completed.withLock { completed in
                        let first = !completed
                        completed = true
                        return first
                    }
                    guard first else { return }
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(returning: denied)
                }

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .waiting where connection.currentPath?.unsatisfiedReason == .localNetworkDenied:
                        finish(true)
                    case .ready, .failed, .cancelled:
                        finish(false)
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + .seconds(1)) { finish(false) }
            }
        } onCancel: {
            connection.cancel()
        }
    }
}
