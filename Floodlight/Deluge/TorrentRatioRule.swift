import Foundation

struct TorrentRatioRule: Equatable, Sendable {
    static let enabledKey = "stop_at_ratio"
    static let targetKey = "stop_ratio"
    static let removeKey = "remove_at_ratio"
    static let keys = [removeKey, enabledKey, targetKey]
    private static let maximum = 999999

    let enabled: Bool
    let target: Double
    let remove: Bool

    init(enabled: Bool, target: Double, remove: Bool) {
        self.enabled = enabled
        self.target = Double(Float(target))
        self.remove = remove
    }

    init?(values: [String: TorrentJSON]) {
        guard case .bool(let enabled)? = values[Self.enabledKey],
              case .bool(let remove)? = values[Self.removeKey] else { return nil }
        let target: Double
        switch values[Self.targetKey] {
        case .integer(let value)?: target = Double(value)
        case .number(let value)?: target = value
        default: return nil
        }
        guard (0...Double(Self.maximum)).contains(target),
              target == 0 || Float(target) > 0 else { return nil }
        self.init(enabled: enabled, target: target, remove: remove)
    }

    init?(value: TorrentJSON) {
        guard case .object(let values) = value else { return nil }
        self.init(values: values)
    }

    var value: TorrentJSON {
        .object([Self.enabledKey: .bool(enabled), Self.targetKey: .number(target), Self.removeKey: .bool(remove)])
    }

    static func parse(_ text: String, locale: Locale) -> Double? {
        guard let decimal = TorrentOption.decimalDigits(in: text, separator: locale.decimalSeparator ?? ".")
        else { return nil }
        let parts = decimal.split(separator: ".", omittingEmptySubsequences: false)
        let significantWhole = parts[0].drop(while: { $0 == "0" })
        let fraction = parts.count == 2 ? parts[1] : ""
        let hasNonzeroFraction = fraction.contains(where: { $0 != "0" })
        guard let whole = Int(significantWhole.isEmpty ? "0" : significantWhole), whole <= maximum,
              whole < maximum || !hasNonzeroFraction,
              let target = Float(decimal), target > 0 || (whole == 0 && !hasNonzeroFraction)
        else { return nil }
        return Double(target)
    }

    static func display(_ target: Double, locale: Locale) -> String {
        guard (0...Double(maximum)).contains(target) else { return "" }
        if target == 0 { return "0" }
        let parts = String(Float(target)).split(separator: "e")
        let separator = locale.decimalSeparator ?? "."
        if parts.count == 2, let exponent = Int(parts[1]) {
            // Values in range use scientific notation only for negative exponents.
            let digits = parts[0].filter { $0 != "." }
            return "0" + separator + String(repeating: "0", count: -exponent - 1) + digits
        }
        let decimal = String(parts[0])
        if decimal.hasSuffix(".0") { return String(decimal.dropLast(2)) }
        return decimal.replacingOccurrences(of: ".", with: separator)
    }
}
