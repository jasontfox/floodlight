import Foundation

enum TorrentOption: String, Sendable {
    case downloadSpeed = "max_download_speed"
    case uploadSpeed = "max_upload_speed"
    case connections = "max_connections"
    case uploadSlots = "max_upload_slots"

    private static let speedRange: ClosedRange<Float> = 0.0009765625...2097151.875
    private var countRange: ClosedRange<Int64> { (self == .connections ? 2 : 1)...16777214 }

    var isSpeed: Bool { self == .downloadSpeed || self == .uploadSpeed }

    var title: String {
        switch self {
        case .downloadSpeed: String(localized: "Download speed limit")
        case .uploadSpeed: String(localized: "Upload speed limit")
        case .connections: String(localized: "Connection limit")
        case .uploadSlots: String(localized: "Upload slot limit")
        }
    }

    var rangeHint: String {
        let locale = Locale.current
        if isSpeed {
            let minimum = display(.number(Double(Self.speedRange.lowerBound)), locale: locale)
            let maximum = display(.number(Double(Self.speedRange.upperBound)), locale: locale)
            return String(localized: "Enter a value from \(minimum) to \(maximum).")
        }
        let minimum = display(.integer(countRange.lowerBound), locale: locale)
        let maximum = display(.integer(countRange.upperBound), locale: locale)
        return String(localized: "Enter a whole number from \(minimum) to \(maximum).")
    }

    func value(from reported: TorrentJSON) -> TorrentJSON? {
        if isSpeed {
            let number: Double
            switch reported {
            case .integer(let value): number = Double(value)
            case .number(let value): number = value
            default: return nil
            }
            if number == -1 || number == 0 { return .integer(Int64(number)) }
            return normalizedSpeed(Float(number))
        }
        guard case .integer(let value) = reported else { return nil }
        if value == -1 || (self == .uploadSlots && value == 0) || countRange.contains(value) {
            return .integer(value)
        }
        return nil
    }

    func parse(_ text: String, locale: Locale) -> TorrentJSON? {
        let separator = locale.decimalSeparator ?? "."
        let parts = isSpeed ? text.components(separatedBy: separator) : [text]
        guard parts.count <= 2 else { return nil }
        var decimal = ""
        var hasDigit = false
        for (index, part) in parts.enumerated() {
            if index > 0 { decimal.append(".") }
            for character in part {
                guard character.unicodeScalars.count == 1,
                      let scalar = character.unicodeScalars.first,
                      CharacterSet.decimalDigits.contains(scalar),
                      let digit = character.wholeNumberValue else { return nil }
                decimal.append(String(digit))
                hasDigit = true
            }
        }
        guard hasDigit else { return nil }
        if isSpeed {
            guard let value = Float(decimal) else { return nil }
            return normalizedSpeed(value)
        }
        guard let value = Int64(decimal), countRange.contains(value) else { return nil }
        return .integer(value)
    }

    func display(_ value: TorrentJSON, locale: Locale) -> String {
        let number: NSNumber
        switch value {
        case .integer(let value): number = NSNumber(value: value)
        case .number(let value) where value.isFinite: number = NSNumber(value: value)
        default: return ""
        }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        // Float32 values in the supported range round trip with this precision.
        formatter.maximumFractionDigits = 13
        return formatter.string(from: number) ?? number.stringValue
    }

    private func normalizedSpeed(_ value: Float) -> TorrentJSON? {
        guard Self.speedRange.contains(value) else { return nil }
        return .number(Double(value))
    }
}

struct TorrentOptionEdit: Equatable, Sendable {
    let baseline: TorrentJSON
    let desired: TorrentJSON
}

enum TorrentOptionResult: Equatable, Sendable {
    case conflict([String: TorrentJSON])
    case invalidPreflight([String: TorrentJSON], reason: String)
    case verified([String: TorrentJSON], rejection: String?)
    case unsent(String)
    case unavailable(String)
    case uncertain(String)
    case removed
}
