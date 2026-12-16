import Foundation

enum TorrentMetainfoName {
    private static let maximumDepth = 32

    static func read(from data: Data) -> String? {
        guard data.count <= TorrentAddSource.maximumFileSize else { return nil }
        return data.withUnsafeBytes { bytes in
            var scanner = Scanner(bytes: bytes)
            return scanner.readName()
        }
    }

    static func validated(_ name: String) -> String? {
        guard name.utf8.count <= 2 * 1024, name.count <= 512,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return name
    }

    private struct Scanner {
        let bytes: UnsafeRawBufferPointer
        var offset = 0

        var next: UInt8? { offset < bytes.count ? bytes[offset] : nil }

        mutating func consume(_ byte: UInt8) -> Bool {
            guard next == byte else { return false }
            offset += 1
            return true
        }

        mutating func readName() -> String? {
            guard consume(100) else { return nil } // d
            var foundInfo = false
            var name: String?
            while !consume(101) { // e
                guard let key = readString() else { return nil }
                if matches(key, "info") {
                    guard !foundInfo, consume(100) else { return nil }
                    foundInfo = true
                    var foundName = false
                    while !consume(101) {
                        guard let infoKey = readString() else { return nil }
                        if matches(infoKey, "name") {
                            guard !foundName, let value = readString(), value.count <= 2 * 1024,
                                  let decoded = String(bytes: bytes[value], encoding: .utf8)
                            else { return nil }
                            foundName = true
                            name = TorrentMetainfoName.validated(decoded)
                        } else if !skipValue(atDepth: 2) {
                            return nil
                        }
                    }
                } else if !skipValue(atDepth: 1) {
                    return nil
                }
            }
            return offset == bytes.count ? name : nil
        }

        func matches(_ range: Range<Int>, _ key: String) -> Bool {
            bytes[range].elementsEqual(key.utf8)
        }

        mutating func readString() -> Range<Int>? {
            let start = offset
            var length = 0
            while let byte = next, (48...57).contains(byte) {
                guard offset == start || bytes[start] != 48 else { return nil }
                let digit = Int(byte - 48)
                let (shifted, shiftOverflow) = length.multipliedReportingOverflow(by: 10)
                let (sum, sumOverflow) = shifted.addingReportingOverflow(digit)
                guard !shiftOverflow, !sumOverflow, sum <= bytes.count else { return nil }
                length = sum
                offset += 1
            }
            guard offset > start, consume(58), length <= bytes.count - offset else { return nil } // :
            let content = offset..<(offset + length)
            offset += length
            return content
        }

        mutating func skipValue(atDepth depth: Int) -> Bool {
            switch next {
            case 100, 108: // d, l
                guard depth < TorrentMetainfoName.maximumDepth else { return false }
                let isDictionary = next == 100
                offset += 1
                while !consume(101) {
                    if isDictionary, readString() == nil { return false }
                    guard skipValue(atDepth: depth + 1) else { return false }
                }
                return true
            case 105: // i
                offset += 1
                let negative = consume(45)
                if consume(48) { return !negative && consume(101) }
                let start = offset
                while let byte = next, (48...57).contains(byte) {
                    offset += 1
                }
                return offset > start && consume(101)
            default:
                return readString() != nil
            }
        }
    }
}
