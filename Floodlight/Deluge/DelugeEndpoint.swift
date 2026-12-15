import Foundation

enum DelugeError: Error, Equatable, Sendable {
    case invalidEndpoint
    case localNetworkDenied
    case unreachable
    case invalidPassword
    case sessionExpired
    case daemonSetup
    case daemonUnavailable
    case unexpectedResponse
    case methodUnavailable
    case responseTooLarge
    case certificateApproval(fingerprint: String)
    case certificateRejected
}

struct DelugeEndpoint: Codable, Equatable, Sendable {
    let baseURL: URL
    let rpcURL: URL
    let host: String
    let port: Int
    let isHTTPS: Bool

    init(_ address: String) throws {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              !address.contains("\\"), address.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            throw DelugeError.invalidEndpoint
        }

        let defaultPort = scheme == "https" ? 443 : 80
        let port = components.port ?? defaultPort
        guard (1...65535).contains(port) else { throw DelugeError.invalidEndpoint }

        components.scheme = scheme
        components.host = host
        components.port = port == defaultPort ? nil : port
        while components.percentEncodedPath.hasSuffix("/") {
            components.percentEncodedPath.removeLast()
        }
        guard let baseURL = components.url, let networkHost = baseURL.host() else {
            throw DelugeError.invalidEndpoint
        }
        components.percentEncodedPath += "/json"
        guard let rpcURL = components.url else { throw DelugeError.invalidEndpoint }

        self.baseURL = baseURL
        self.rpcURL = rpcURL
        self.host = networkHost
        self.port = port
        self.isHTTPS = scheme == "https"
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        try self.init(value.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(baseURL.absoluteString)
    }
}
