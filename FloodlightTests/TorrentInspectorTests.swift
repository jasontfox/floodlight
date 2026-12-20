import Foundation
import SwiftUI
import XCTest
@testable import Floodlight

final class TorrentInspectorTests: XCTestCase {
    func testBackSwipeCompletesAtInwardThreshold() {
        XCTAssertTrue(TorrentInspectorBackSwipe.shouldClose(
            translation: CGSize(width: 64, height: 16), layoutDirection: .leftToRight
        ))
    }

    func testBackSwipeCancelsShortAndOutwardDrags() {
        XCTAssertFalse(TorrentInspectorBackSwipe.shouldClose(
            translation: CGSize(width: 63, height: 0), layoutDirection: .leftToRight
        ))
        XCTAssertFalse(TorrentInspectorBackSwipe.shouldClose(
            translation: CGSize(width: -80, height: 0), layoutDirection: .leftToRight
        ))
    }

    func testBackSwipeCancelsVerticalAndDiagonalDrags() {
        XCTAssertFalse(TorrentInspectorBackSwipe.shouldClose(
            translation: CGSize(width: 80, height: -100), layoutDirection: .leftToRight
        ))
        XCTAssertFalse(TorrentInspectorBackSwipe.shouldClose(
            translation: CGSize(width: 80, height: 80), layoutDirection: .leftToRight
        ))
    }

    func testBackSwipeMirrorsInRightToLeftLayout() {
        XCTAssertTrue(TorrentInspectorBackSwipe.shouldClose(
            translation: CGSize(width: -64, height: 16), layoutDirection: .rightToLeft
        ))
        XCTAssertFalse(TorrentInspectorBackSwipe.shouldClose(
            translation: CGSize(width: 80, height: 0), layoutDirection: .rightToLeft
        ))
    }

    func testSummaryCombinesDownloadedAmountAndLocalizedPercentage() throws {
        let amount = InspectorFormat.bytes(6_871_947_674)
        let progress = 65.3
        let completion = InspectorCompletion(amount: amount, progress: progress)

        XCTAssertEqual(completion.text, "\(amount) (\(InspectorFormat.percent(progress)))")
        XCTAssertEqual(try XCTUnwrap(completion.fraction), 0.653, accuracy: 0.000_001)
        XCTAssertTrue(completion.accessibilityValue.contains("gibibytes"))
    }

    func testSummaryDistinguishesMissingValuesAndZero() {
        let zero = InspectorFormat.bytes(0)
        let zeroPercent = InspectorFormat.percent(0)
        XCTAssertEqual(InspectorCompletion(amount: zero, progress: 0).text, "\(zero) (\(zeroPercent))")
        XCTAssertEqual(InspectorCompletion(amount: nil, progress: 0).text, "— (\(zeroPercent))")
        XCTAssertEqual(InspectorCompletion(amount: zero, progress: nil).text, "\(zero) (—)")
        XCTAssertEqual(InspectorCompletion(amount: nil, progress: nil).text, "— (—)")
        XCTAssertEqual(InspectorCompletion(amount: nil, progress: nil).accessibilityValue, "Unavailable, Unavailable")
        XCTAssertEqual(InspectorFormat.progressFraction(0), 0)
        XCTAssertEqual(InspectorFormat.progressFraction(100), 1)

        for value in [-1.0, 101, .infinity, -.infinity, .nan] {
            let completion = InspectorCompletion(amount: zero, progress: value)
            XCTAssertNil(completion.fraction)
            XCTAssertEqual(completion.text, "\(zero) (—)")
        }
    }

    func testSummarySuppressesOnlyBenignOrEmptyMessages() {
        XCTAssertNil(InspectorFormat.summaryMessage(nil))
        XCTAssertNil(InspectorFormat.summaryMessage(" \n "))
        XCTAssertNil(InspectorFormat.summaryMessage(" \tOk\n"))
        XCTAssertEqual(InspectorFormat.summaryMessage(" OK to retry "), " OK to retry ")
        XCTAssertEqual(InspectorFormat.summaryMessage("Unavailable"), "Unavailable")
    }

    func testSummaryReadingsKeepZeroRatesAndSpeakTheirUnits() throws {
        let scalar = try XCTUnwrap(TorrentInspectorContent.summary.first { $0.key == "download_payload_rate" })
        let rate = scalar.row(in: [scalar.key: .integer(0)], metadata: .unknown)
        XCTAssertEqual(rate.value, "\(InspectorFormat.bytes(0))/s")
        XCTAssertEqual(rate.spokenValue, "\(InspectorFormat.decimal(0)) bytes per second")
        let missing = scalar.row(in: [:], metadata: .unknown)
        XCTAssertEqual(missing.spokenValue, InspectorFormat.unavailable)
    }

    func testOptionGroupsPreserveOrderKeysAliasesAndValues() {
        let groups = TorrentInspectorContent.optionGroups
        XCTAssertEqual(groups.map { $0.title }, [
            String(localized: "Speed limits"), String(localized: "Connections"),
            String(localized: "Download behavior"), String(localized: "Queue"), String(localized: "Seeding")
        ])
        XCTAssertEqual(groups.map { $0.fields.map(\.key) }, [
            ["max_download_speed", "max_upload_speed"],
            ["max_connections", "max_upload_slots"],
            ["sequential_download", "prioritize_first_last_pieces"],
            ["auto_managed"],
            ["stop_at_ratio", "stop_ratio", "remove_at_ratio", "super_seeding", "seed_mode"]
        ])
        let fields = groups.flatMap { $0.fields }
        let keys = fields.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(TorrentInspectorContent.fields(for: .options).map(\.key), keys)
        XCTAssertEqual(fields.compactMap(\.alias), ["prioritize_first_last", "is_auto_managed"])

        let raw: [String: TorrentJSON] = [
            "max_download_speed": .number(12.5), "max_upload_speed": .integer(-1),
            "max_connections": .integer(-1),
            "prioritize_first_last_pieces": .null, "prioritize_first_last": .bool(true),
            "is_auto_managed": .bool(false),
            "stop_at_ratio": .bool(false), "stop_ratio": .number(2.5), "remove_at_ratio": .bool(true)
        ]
        XCTAssertEqual(fields.map { $0.row(in: raw, metadata: .unknown).value }, [
            "\(InspectorFormat.decimal(12.5)) KiB/s", "Unlimited",
            "Unlimited", "Unavailable",
            "Unavailable", "Yes",
            "No",
            "No", InspectorFormat.decimal(2.5), "Yes", "Unavailable", "Unavailable"
        ])
    }

    func testPendingMetadataAndAdditionalFieldsPreserveRawValues() {
        let plugin: TorrentJSON = .array([.null, .bool(false), .number(1.25), .object(["note": .string("raw")])])
        var raw = Dictionary(uniqueKeysWithValues: InspectorMetadata.keys.map { ($0, TorrentJSON.integer(0)) })
        raw.merge([
            "private": .bool(false), "shared": .bool(false), "eta": .integer(0), "ratio": .integer(-1),
            "download_location": .string("/new"), "save_path": .string("/old"), "plugin_data": plugin
        ]) { _, new in new }
        XCTAssertEqual(InspectorMetadata(raw), .waiting)
        let fields = TorrentInspectorContent.metadata.map { $0.row(in: raw, metadata: .waiting) }
        XCTAssertEqual(fields.first { $0.id == "private" }?.value, "Waiting for metadata")
        XCTAssertEqual(fields.first { $0.id == "shared" }?.value, "No")
        XCTAssertEqual(InspectorScalar.Format.eta.render(.integer(0)), "No estimate")
        XCTAssertEqual(InspectorScalar.Format.ratio.render(.integer(-1)), "∞")
        let extra = TorrentInspectorContent.additionalFields(in: raw)
        XCTAssertEqual(extra["plugin_data"], plugin)
        XCTAssertEqual(extra["save_path"], .string("/old"))
        XCTAssertNil(extra["download_location"])
        raw["piece_length"] = nil
        XCTAssertEqual(InspectorMetadata(raw), .unknown)
        raw["num_files"] = .integer(1)
        XCTAssertEqual(InspectorMetadata(raw), .available)
    }

    @MainActor
    func testFileFallbackUsesIndexesAndRetainsStaleFilesAfterRefreshFailure() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://example.local"))
        var requests: [TorrentDetailRead] = []
        let fileStatus: TorrentJSON = .object([
            "hash": .string("selected"),
            "files": .array([
                .object(["index": .integer(1), "path": .string("root/sub/large"), "size": .integer(2048)]),
                .object(["index": .integer(0), "path": .string("root/sub/zero"), "size": .integer(0)])
            ]),
            "file_progress": .array([.integer(1), .number(0.25)]),
            "file_priorities": .array([.integer(0), .integer(7)]),
            "orig_files": .array([.object(["index": .integer(1), "path": .string("root/sub/old")])])
        ])
        let row = TorrentStatus(id: "selected", name: "Queue name", state: "Paused", progress: 0,
                                downloadRate: nil, uploadRate: nil, eta: nil)
        let model = TorrentInspectorModel(row: row, endpoint: endpoint, read: { id, url, request in
            XCTAssertEqual(id, "selected")
            XCTAssertEqual(url, endpoint)
            requests.append(request)
            switch request {
            case .fileTree where requests.count == 1:
                throw DelugeError.methodUnavailable
            case .fileTree:
                throw DelugeError.invalidPassword
            case .status(let keys):
                XCTAssertEqual(Set(keys), Set(["hash", "files", "file_progress", "file_priorities", "orig_files"] +
                                              InspectorMetadata.keys))
                return fileStatus
            default:
                XCTFail("Unexpected inspector request")
                return .null
            }
        })
        XCTAssertEqual(model.name, "Queue name")
        XCTAssertEqual(model.state, "Paused")
        XCTAssertEqual(model.loadState(.peers), .idle)
        model.discover(.files)
        model.discover(.files)
        try await waitForFiles(in: model)
        XCTAssertEqual(model.loadState(.files), .loaded)
        XCTAssertEqual(requests.count, 2)
        let directory = try XCTUnwrap(model.files.first?.children?.first)
        XCTAssertEqual(directory.progress, 25)
        XCTAssertEqual(InspectorFormat.priority(directory.priority), "Mixed")
        let file = try XCTUnwrap(directory.children?.first { $0.index == 1 })
        XCTAssertEqual(file.originalPath, "root/sub/old")
        XCTAssertEqual(InspectorFormat.bytes(file.size), "2 KiB")
        XCTAssertEqual(InspectorFormat.priority(file.priority), "High")
        XCTAssertEqual(file.progress, 25)

        let retained = model.files
        model.refresh(.files)
        try await waitForFiles(in: model)
        guard case .failed = model.loadState(.files) else { return XCTFail("Expected refresh failure") }
        XCTAssertTrue(model.hasLoaded(.files))
        XCTAssertEqual(model.files, retained)
        XCTAssertEqual(requests.count, 3)
    }

    @MainActor
    private func waitForFiles(in model: TorrentInspectorModel) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while model.loadState(.files) == .loading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
