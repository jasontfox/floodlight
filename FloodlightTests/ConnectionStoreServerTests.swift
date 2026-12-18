import Foundation
import XCTest
@testable import Floodlight

@MainActor
final class ConnectionStoreServerTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var profile: SavedConnection?
        var failRead = false
        var failWrite = false
        var failDelete = false
        var writes = 0

        init(profile: SavedConnection? = nil) {
            self.profile = profile
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }

        func open() -> ConnectionStore {
            ConnectionStore(
                friendlyTitles: TorrentTitleStore(directory: directory),
                profileStorage: .init(
                    read: {
                        if self.failRead { throw ConnectionStore.StoreError.keychain }
                        return self.profile
                    },
                    write: {
                        self.writes += 1
                        if self.failWrite { throw ConnectionStore.StoreError.keychain }
                        self.profile = $0
                    },
                    delete: {
                        if self.failDelete { throw ConnectionStore.StoreError.keychain }
                        self.profile = nil
                    }
                )
            )
        }
    }

    func testLegacyProfileOpensWithHostFallbackAndBlankDraftPassword() throws {
        let payload = Data(#"{"endpoint":"https://Deluge.Example:443/web/","fingerprint":"pin","password":"saved"}"#.utf8)
        let profile = try JSONDecoder().decode(SavedConnection.self, from: payload)
        let fixture = Fixture(profile: profile)
        let connection = fixture.open()

        XCTAssertNil(profile.name)
        XCTAssertEqual(profile.password, "saved")
        XCTAssertEqual(profile.fingerprint, "pin")
        XCTAssertEqual(connection.savedServerName, "deluge.example")
        XCTAssertEqual(connection.draftURL, "https://deluge.example/web")
        XCTAssertTrue(connection.draftName.isEmpty)
        XCTAssertTrue(connection.draftPassword.isEmpty)
        XCTAssertTrue(connection.canReuseSavedPassword)
        XCTAssertFalse(connection.canSaveNameOnly)
    }

    func testFailedReadRequiresRetryAndResolvesToReadableOrMissingProfile() async throws {
        let empty = Fixture()
        XCTAssertEqual(empty.open().status, .unconfigured)

        let saved = Fixture(profile: try savedProfile())
        saved.failRead = true
        let connection = saved.open()
        XCTAssertEqual(connection.status, .storageUnavailable)
        XCTAssertNil(connection.savedServerName)
        XCTAssertNotNil(connection.result)
        connection.draftURL = "http://deluge.example/web"
        let savedWhileUnavailable = await connection.saveAndTest()
        let forgotWhileUnavailable = await connection.forget()
        XCTAssertFalse(savedWhileUnavailable)
        XCTAssertFalse(forgotWhileUnavailable)
        XCTAssertNil(connection.confirmation)
        XCTAssertEqual(saved.writes, 0)

        connection.retrySavedConnection()
        XCTAssertEqual(connection.status, .storageUnavailable)
        saved.failRead = false
        connection.retrySavedConnection()
        XCTAssertEqual(connection.status, .saved)
        XCTAssertEqual(connection.savedServerName, "Studio")
        XCTAssertEqual(connection.draftURL, "https://deluge.example/web")
        XCTAssertNil(connection.result)

        empty.failRead = true
        let missing = empty.open()
        XCTAssertEqual(missing.status, .storageUnavailable)
        empty.failRead = false
        missing.retrySavedConnection()
        XCTAssertEqual(missing.status, .unconfigured)
        XCTAssertNil(missing.savedEndpoint)
        XCTAssertNil(missing.result)
    }

    func testOfflineRenameAndClearingPreserveConnectionScope() async throws {
        let profile = try savedProfile()
        let fixture = Fixture(profile: profile)
        let connection = fixture.open()
        do {
            _ = try await connection.recordSnapshot { throw DelugeError.unreachable }
            XCTFail("Expected offline failure")
        } catch {
            XCTAssertEqual(error as? DelugeError, .unreachable)
        }
        let revision = connection.profileRevision
        let result = try XCTUnwrap(connection.result)

        connection.draftURL = "  DELUGE.example:443/web/ "
        connection.draftName = " \n Home server \t"
        XCTAssertTrue(connection.canReuseSavedPassword)
        XCTAssertTrue(connection.canSaveNameOnly)
        XCTAssertTrue(connection.saveName())
        XCTAssertEqual(fixture.writes, 1)
        XCTAssertEqual(fixture.profile?.endpoint, profile.endpoint)
        XCTAssertEqual(fixture.profile?.password, profile.password)
        XCTAssertEqual(fixture.profile?.fingerprint, profile.fingerprint)
        XCTAssertEqual(connection.savedServerName, "Home server")
        XCTAssertEqual(fixture.open().savedServerName, "Home server")
        XCTAssertEqual(connection.profileRevision, revision)
        XCTAssertEqual(connection.status, .failed)
        XCTAssertEqual(connection.result, result)

        connection.draftName = " \n "
        XCTAssertTrue(connection.saveName())
        XCTAssertNil(fixture.profile?.name)
        XCTAssertEqual(connection.savedServerName, "deluge.example")
        XCTAssertEqual(fixture.open().savedServerName, "deluge.example")
        XCTAssertEqual(connection.profileRevision, revision)
        XCTAssertEqual(connection.status, .failed)
        XCTAssertEqual(connection.result, result)
    }

    func testWriteFailureKeepsCommittedNameAndDraftForRetryOrCancel() throws {
        let fixture = Fixture(profile: try savedProfile())
        let connection = fixture.open()
        fixture.failWrite = true
        connection.draftName = "Pending"
        XCTAssertFalse(connection.saveName())
        XCTAssertEqual(connection.savedServerName, "Studio")
        XCTAssertEqual(fixture.profile?.name, "Studio")
        XCTAssertEqual(connection.draftName, "Pending")
        XCTAssertNotNil(connection.serverDraftResult)
        XCTAssertNil(connection.result)

        fixture.failWrite = false
        XCTAssertTrue(connection.saveName())
        XCTAssertEqual(connection.savedServerName, "Pending")
        XCTAssertNil(connection.serverDraftResult)

        connection.draftURL = "https://other.example"
        connection.draftPassword = "uncommitted"
        connection.draftName = "Discarded"
        XCTAssertFalse(connection.canReuseSavedPassword)
        XCTAssertFalse(connection.canSaveNameOnly)
        connection.prepareServerDraft()
        XCTAssertEqual(connection.draftURL, "https://deluge.example/web")
        XCTAssertTrue(connection.draftPassword.isEmpty)
        XCTAssertEqual(connection.draftName, "Pending")
    }

    func testDeleteFailureKeepsCommittedProfileAndDraftUntilRetry() async throws {
        let fixture = Fixture(profile: try savedProfile())
        let connection = fixture.open()
        let revision = connection.profileRevision
        connection.draftName = "Pending"
        connection.draftPassword = "typed"
        fixture.failDelete = true
        let didForget = await connection.forget()

        XCTAssertFalse(didForget)
        XCTAssertEqual(connection.savedServerName, "Studio")
        XCTAssertEqual(fixture.profile?.name, "Studio")
        XCTAssertEqual(connection.draftName, "Pending")
        XCTAssertEqual(connection.draftPassword, "typed")
        XCTAssertEqual(connection.status, .saved)
        XCTAssertEqual(connection.profileRevision, revision)
        XCTAssertNotNil(connection.serverDraftResult)

        fixture.failDelete = false
        let didRetry = await connection.forget()
        XCTAssertTrue(didRetry)
        XCTAssertNil(connection.savedEndpoint)
        XCTAssertNil(fixture.profile)
        XCTAssertEqual(connection.profileRevision, revision + 1)
        XCTAssertEqual(connection.status, .unconfigured)
        XCTAssertTrue(connection.draftURL.isEmpty)
        XCTAssertTrue(connection.draftName.isEmpty)
        XCTAssertTrue(connection.draftPassword.isEmpty)
        XCTAssertNil(connection.serverDraftResult)
    }

    func testHTTPConfirmationBlocksMutationsAndRejectsStaleApproval() async throws {
        let fixture = Fixture(profile: try savedProfile())
        let connection = fixture.open()
        connection.draftURL = "http://deluge.example/web"
        connection.draftPassword = "typed"
        connection.draftName = "Pending"
        let didSave = await connection.saveAndTest()
        XCTAssertFalse(didSave)
        guard case .unencrypted = connection.confirmation else {
            return XCTFail("Expected HTTP confirmation")
        }
        let didForget = await connection.forget()
        XCTAssertFalse(didForget)
        XCTAssertFalse(connection.saveName())
        connection.declineConfirmation()
        XCTAssertNil(connection.confirmation)
        XCTAssertEqual(connection.draftPassword, "typed")
        XCTAssertEqual(connection.draftName, "Pending")
        XCTAssertNotNil(connection.serverDraftResult)

        _ = await connection.saveAndTest()
        connection.draftURL = "http://other.example/web"
        let didAccept = await connection.acceptConfirmation()
        XCTAssertFalse(didAccept)
        XCTAssertNil(connection.confirmation)
        XCTAssertNotNil(connection.serverDraftResult)
        XCTAssertEqual(connection.savedServerName, "Studio")
        XCTAssertEqual(fixture.writes, 0)
    }

    private func savedProfile() throws -> SavedConnection {
        SavedConnection(
            endpoint: try DelugeEndpoint("https://deluge.example/web"),
            fingerprint: "pin", password: "saved", name: "Studio"
        )
    }
}
