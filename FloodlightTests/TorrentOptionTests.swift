import Foundation
import XCTest
@testable import Floodlight

final class TorrentOptionTests: XCTestCase {
    private let english = Locale(identifier: "en_US")
    private let french = Locale(identifier: "fr_FR")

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
