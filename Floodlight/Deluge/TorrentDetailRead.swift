import Foundation

enum TorrentDetailRead: Equatable, Sendable {
    case status(keys: [String])
    case fileTree
    case magnet
    case membership
}

enum TorrentJSON: Decodable, Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case array([TorrentJSON])
    case object([String: TorrentJSON])
    case null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let integer = try? value.decode(Int64.self) {
            self = .integer(integer)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let array = try? value.decode([TorrentJSON].self) {
            self = .array(array)
        } else {
            self = .object(try value.decode([String: TorrentJSON].self))
        }
    }
}
