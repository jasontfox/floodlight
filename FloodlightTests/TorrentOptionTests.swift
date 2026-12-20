import Foundation
import XCTest
@testable import Floodlight

final class TorrentOptionTests: XCTestCase {
    private let english = Locale(identifier: "en_US")
    private let french = Locale(identifier: "fr_FR")

    func testSwitchesRequireCanonicalBooleansAndDisplayOnOff() {
        let keys: [TorrentOption: String] = [
            .sequentialDownload: "sequential_download",
            .prioritizeFirstLast: "prioritize_first_last_pieces",
            .autoManaged: "auto_managed",
            .superSeeding: "super_seeding"
        ]
        for (option, key) in keys {
            XCTAssertEqual(option.rawValue, key)
            XCTAssertTrue(option.isSwitch)
            XCTAssertEqual(option.value(from: .bool(true)), .bool(true))
            XCTAssertEqual(option.value(from: .bool(false)), .bool(false))
            XCTAssertEqual(option.display(.bool(true), locale: english), "On")
            XCTAssertEqual(option.display(.bool(false), locale: english), "Off")
            for value: TorrentJSON in [.integer(0), .integer(1), .number(1), .string("true"), .null] {
                XCTAssertNil(option.value(from: value))
            }
        }
        XCTAssertFalse(TorrentOption.downloadSpeed.isSwitch)
    }

    func testOnlyFirstLastSwitchRequiresPositivePieceCount() {
        for count: TorrentJSON in [.integer(0), .integer(-1), .number(0.5), .bool(true), .string("4"), .null] {
            let values = ["num_pieces": count]
            XCTAssertFalse(TorrentOption.prioritizeFirstLast.dependencySatisfied(in: values))
            XCTAssertTrue(TorrentOption.sequentialDownload.dependencySatisfied(in: values))
            XCTAssertTrue(TorrentOption.autoManaged.dependencySatisfied(in: values))
            XCTAssertTrue(TorrentOption.downloadSpeed.dependencySatisfied(in: values))
        }
        XCTAssertFalse(TorrentOption.prioritizeFirstLast.dependencySatisfied(in: [:]))
        XCTAssertTrue(TorrentOption.prioritizeFirstLast.dependencySatisfied(in: ["num_pieces": .integer(4)]))
    }

    func testRatioRuleRequiresCompleteCanonicalTupleAndNormalizesFloat32() throws {
        let fields: [String: TorrentJSON] = [
            "stop_at_ratio": .bool(false), "stop_ratio": .number(3.14), "remove_at_ratio": .bool(true)
        ]
        let rule = try XCTUnwrap(TorrentRatioRule(values: fields))
        XCTAssertEqual(rule, TorrentRatioRule(enabled: false, target: Double(Float(3.14)), remove: true))
        XCTAssertEqual(TorrentRatioRule(value: rule.value), rule)
        XCTAssertEqual(TorrentOption.ratioRule.reported(in: fields), rule.value)

        for key in fields.keys {
            var missing = fields
            missing[key] = nil
            XCTAssertNil(TorrentOption.ratioRule.reported(in: missing), key)
        }
        let malformedFields: [(String, TorrentJSON)] = [
            ("stop_at_ratio", .integer(0)),
            ("remove_at_ratio", .string("false")),
            ("stop_ratio", .bool(true)),
            ("stop_ratio", .number(.infinity)),
            ("stop_ratio", .number(999999.01))
        ]
        for (key, value) in malformedFields {
            var malformed = fields
            malformed[key] = value
            XCTAssertNil(TorrentOption.ratioRule.reported(in: malformed), key)
        }
    }

    func testRatioInputRoundTripsLocalizedDecimalBoundsAndSmallValues() throws {
        let samples: [(String, Locale, Float)] = [
            ("0", english, 0),
            ("0,0", french, 0),
            ("999999", english, 999999),
            ("12,34567", french, 12.34567),
            ("0,00000000012345678", french, 0.00000000012345678)
        ]
        for (input, locale, expected) in samples {
            let target = try XCTUnwrap(TorrentRatioRule.parse(input, locale: locale), input)
            XCTAssertEqual(target, Double(expected), input)
            let displayed = TorrentRatioRule.display(target, locale: locale)
            XCTAssertEqual(TorrentRatioRule.parse(displayed, locale: locale), target, displayed)
        }
    }

    func testRatioInputRejectsMalformedOutOfBoundsAndUnderflowingDecimals() {
        for input in ["", " ", "-1", "+1", "NaN", "infinity", "1e2", "1,234", "1.2.3", "4.5x",
                      "999999.01", "1000000", "0." + String(repeating: "0", count: 60) + "1"] {
            XCTAssertNil(TorrentRatioRule.parse(input, locale: english), input)
        }
        XCTAssertNil(TorrentRatioRule.parse("0.5", locale: french))
    }

    func testSpeedInputRoundTripsFloat32AndLocalizedBounds() {
        for option in [TorrentOption.downloadSpeed, .uploadSpeed] {
            let samples: [(String, Locale, Double)] = [
                ("0.0009765625", english, 0.0009765625),
                ("2097151.875", english, 2097151.875),
                ("0,0009765625", french, 0.0009765625),
                ("2097151,875", french, 2097151.875),
                ("3,14", french, Double(Float(3.14))),
                ("128.125", english, 128.125),
                ("12,34567", french, Double(Float(12.34567)))
            ]
            for (input, locale, speed) in samples {
                let value = TorrentJSON.number(speed)
                XCTAssertEqual(option.parse(input, locale: locale), value)
                let displayed = option.display(value, locale: locale)
                XCTAssertEqual(displayed, input)
                XCTAssertEqual(option.parse(displayed, locale: locale), value)
            }
        }
    }

    func testSpeedInputRejectsInvalidUnsupportedAndPartiallyParsedValues() {
        for input in ["", " ", "0", "-1", "-0.5", "0.000976", "0.00097656249", "2097151.88", "2097152", "nan",
                      "infinity", "3.5abc", "12.34.56", "3,5"] {
            XCTAssertNil(TorrentOption.downloadSpeed.parse(input, locale: english), input)
        }
        XCTAssertNil(TorrentOption.uploadSpeed.parse("3.5", locale: french))
        XCTAssertNil(TorrentOption.uploadSpeed.parse("2097151,88", locale: french))
    }

    func testCountInputEnforcesWholeNumbersAndFieldSpecificBounds() {
        for option in [TorrentOption.connections, .uploadSlots] {
            let minimum: Int64 = option == .connections ? 2 : 1
            XCTAssertEqual(option.parse(String(minimum), locale: english), .integer(minimum))
            XCTAssertEqual(option.parse("16777214", locale: english), .integer(16777214))
            for input in [String(minimum - 1), "16777215", "16777216", "2.5", "2,5",
                          "99999999999999999999999999", "-1", "2x"] {
                XCTAssertNil(option.parse(input, locale: english), input)
            }
        }
    }

    func testCountSteppingStartsAtMinimumAndStopsAtBounds() {
        for (option, minimum) in [(TorrentOption.connections, "2"), (.uploadSlots, "1")] {
            XCTAssertEqual(option.steppedCount("", by: 1, locale: english), minimum)
            XCTAssertNil(option.steppedCount("", by: -1, locale: english))
            XCTAssertNil(option.steppedCount(minimum, by: -1, locale: english))
            XCTAssertEqual(option.steppedCount("16777213", by: 1, locale: english), "16777214")
            XCTAssertNil(option.steppedCount("16777214", by: 1, locale: english))
            XCTAssertEqual(option.steppedCount("16777214", by: -1, locale: english), "16777213")
        }
    }

    func testCountSteppingParsesAndDisplaysLocalizedDigits() {
        let arabic = Locale(identifier: "ar_EG@numbers=arab")
        for option in [TorrentOption.connections, .uploadSlots] {
            XCTAssertEqual(option.steppedCount("١٠", by: 1, locale: arabic), "١١")
            XCTAssertEqual(option.steppedCount("١٠", by: -1, locale: arabic), "٩")
        }
    }

    func testCountSteppingRejectsInvalidInputAndUnsupportedDeltas() {
        for option in [TorrentOption.connections, .uploadSlots] {
            for input in [" ", "0", "-1", "2,5", "2.5", "2x", "16777215", "99999999999999999999999999"] {
                XCTAssertNil(option.steppedCount(input, by: 1, locale: french), input)
                XCTAssertNil(option.steppedCount(input, by: -1, locale: french), input)
            }
            for delta in [Int64.min, -2, 0, 2, Int64.max] {
                XCTAssertNil(option.steppedCount("10", by: delta, locale: english))
            }
        }
    }

    func testCountSteppingIsUnavailableForOtherOptions() {
        for option in TorrentOption.allCases where option != .connections && option != .uploadSlots {
            XCTAssertNil(option.steppedCount("", by: 1, locale: english), option.rawValue)
            XCTAssertNil(option.steppedCount("10", by: -1, locale: english), option.rawValue)
        }
        for option in [TorrentOption.downloadSpeed, .uploadSpeed] {
            XCTAssertEqual(option.parse("2,5", locale: french), .number(2.5))
        }
        XCTAssertEqual(TorrentRatioRule.parse("2,5", locale: french), 2.5)
    }

    func testReadbackNormalizesSpeedAndPreservesDistinctUnlimitedBaselines() {
        let speed = TorrentOption.downloadSpeed
        XCTAssertEqual(speed.value(from: .number(3.14)), .number(Double(Float(3.14))))
        XCTAssertEqual(speed.value(from: .number(-1)), .integer(-1))
        XCTAssertEqual(speed.value(from: .number(0)), .integer(0))
        XCTAssertEqual(TorrentOption.uploadSlots.value(from: .integer(0)), .integer(0))

        for value: TorrentJSON in [.number(.infinity), .number(.nan), .number(0.0001),
                                   .number(-2), .number(2097152), .string("2"), .bool(true)] {
            XCTAssertNil(speed.value(from: value))
        }
        for value: TorrentJSON in [.integer(0), .integer(1), .number(2.5), .integer(16777215)] {
            XCTAssertNil(TorrentOption.connections.value(from: value))
        }
    }
}
