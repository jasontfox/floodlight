import Foundation

enum TorrentOption: String, CaseIterable, Sendable {
    case downloadSpeed = "max_download_speed"
    case uploadSpeed = "max_upload_speed"
    case connections = "max_connections"
    case uploadSlots = "max_upload_slots"
    case sequentialDownload = "sequential_download"
    case prioritizeFirstLast = "prioritize_first_last_pieces"
    case autoManaged = "auto_managed"
    case superSeeding = "super_seeding"
    case ratioRule = "stop_at_ratio"

    static let pieceCountKey = "num_pieces"

    private static let speedRange: ClosedRange<Float> = 0.0009765625...2097151.875
    private var countRange: ClosedRange<Int64> { (self == .connections ? 2 : 1)...16777214 }

    var isSpeed: Bool { self == .downloadSpeed || self == .uploadSpeed }
    var isCount: Bool { self == .connections || self == .uploadSlots }

    var isSwitch: Bool {
        switch self {
        case .sequentialDownload, .prioritizeFirstLast, .autoManaged, .superSeeding: true
        case .downloadSpeed, .uploadSpeed, .connections, .uploadSlots, .ratioRule: false
        }
    }

    var statusKeys: [String] { self == .ratioRule ? TorrentRatioRule.keys : [rawValue] }

    func reported(in values: [String: TorrentJSON]) -> TorrentJSON? {
        if self == .ratioRule { return TorrentRatioRule(values: values)?.value }
        return values[rawValue].flatMap { value(from: $0) }
    }

    func dependencySatisfied(in values: [String: TorrentJSON]) -> Bool {
        guard self == .prioritizeFirstLast else { return true }
        guard case .integer(let count)? = values[Self.pieceCountKey] else { return false }
        return count > 0
    }

    var title: String {
        switch self {
        case .downloadSpeed: String(localized: "Download speed limit")
        case .uploadSpeed: String(localized: "Upload speed limit")
        case .connections: String(localized: "Connection limit")
        case .uploadSlots: String(localized: "Upload slot limit")
        case .sequentialDownload: String(localized: "Sequential download")
        case .prioritizeFirstLast: String(localized: "Prioritize first and last pieces")
        case .autoManaged: String(localized: "Auto-managed")
        case .superSeeding: String(localized: "Super seeding")
        case .ratioRule: String(localized: "Stop at ratio")
        }
    }

    func rangeHint(locale: Locale) -> String {
        guard !isSwitch, self != .ratioRule else { return "" }
        if isSpeed {
            let minimum = display(.number(Double(Self.speedRange.lowerBound)), locale: locale)
            let maximum = display(.number(Double(Self.speedRange.upperBound)), locale: locale)
            return String(localized: "Enter a value from \(minimum) to \(maximum).")
        }
        let minimum = countRange.lowerBound.formatted(.number.locale(locale))
        let maximum = countRange.upperBound.formatted(.number.locale(locale))
        return String(localized: "Enter a whole number from \(minimum) to \(maximum).")
    }

    func value(from reported: TorrentJSON) -> TorrentJSON? {
        if self == .ratioRule { return TorrentRatioRule(value: reported)?.value }
        if isSwitch {
            guard case .bool = reported else { return nil }
            return reported
        }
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
        guard !isSwitch, self != .ratioRule else { return nil }
        let separator = isSpeed ? locale.decimalSeparator ?? "." : nil
        guard let decimal = Self.decimalDigits(in: text, separator: separator) else { return nil }
        if isSpeed {
            guard Self.isWithinSpeedBounds(decimal), let value = Float(decimal) else { return nil }
            return normalizedSpeed(value)
        }
        guard let value = Int64(decimal), countRange.contains(value) else { return nil }
        return .integer(value)
    }

    func steppedCount(_ text: String, by delta: Int64, locale: Locale) -> String? {
        guard isCount, delta == -1 || delta == 1 else { return nil }
        if text.isEmpty {
            return delta == 1 ? display(.integer(countRange.lowerBound), locale: locale) : nil
        }
        guard case .integer(let value)? = parse(text, locale: locale) else { return nil }
        let next = value + delta
        guard countRange.contains(next) else { return nil }
        return display(.integer(next), locale: locale)
    }

    static func decimalDigits(in text: String, separator: String?) -> String? {
        let parts = separator.map { text.components(separatedBy: $0) } ?? [text]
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
        return hasDigit ? decimal : nil
    }

    func display(_ value: TorrentJSON, locale: Locale) -> String {
        if isSwitch {
            guard case .bool(let enabled) = value else { return "" }
            return enabled ? String(localized: "On") : String(localized: "Off")
        }
        let number: NSNumber
        switch value {
        case .integer(let value): number = NSNumber(value: value)
        case .number(let value) where value.isFinite:
            let speed = Float(value)
            if isSpeed, Double(speed) == value,
               Self.speedRange.contains(speed), speed != Self.speedRange.upperBound {
                number = NSDecimalNumber(string: String(speed), locale: Locale(identifier: "en_US_POSIX"))
            } else {
                number = NSNumber(value: value)
            }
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

    private static func isWithinSpeedBounds(_ decimal: String) -> Bool {
        let parts = decimal.split(separator: ".", omittingEmptySubsequences: false)
        let significantWhole = parts[0].drop(while: { $0 == "0" })
        guard let whole = Int(significantWhole.isEmpty ? "0" : significantWhole), whole <= 2097151 else {
            return false
        }
        let fraction = parts.count == 2 ? parts[1] : ""
        // Removing trailing zeros makes lexical ordering on the fractional digits exact.
        let significantFraction = String(fraction.reversed().drop(while: { $0 == "0" }).reversed())
        if whole == 0 { return significantFraction >= "0009765625" }
        if whole == 2097151 { return significantFraction <= "875" }
        return true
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
    case removedAfterSubmission
}
