//
//  SourceCredentialStoreTests.swift
//  ZhishengWeatherTests
//
//  设置页彩云 Token / 国内首选源持久化与 revision 语义（App 本地 UserDefaults）。
//

import XCTest
@testable import ZhishengWeather

@MainActor
final class SourceCredentialStoreTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults?

    override func setUpWithError() throws {
        let name = "zs.test.credential.\(UUID().uuidString)"
        suiteName = name
        defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    }

    override func tearDown() {
        if let defaults, !suiteName.isEmpty {
            defaults.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = ""
        super.tearDown()
    }

    func testCaiyunTokenIsTrimmedPersistedAndClearable() throws {
        let defaults = try XCTUnwrap(defaults)
        let store = SourceCredentialStore(defaults: defaults)
        XCTAssertFalse(store.hasCaiyunToken)
        XCTAssertEqual(store.revision, 0)

        store.saveCaiyunToken("  token-abc  ")
        XCTAssertEqual(store.caiyunToken, "token-abc")
        XCTAssertTrue(store.hasCaiyunToken)
        XCTAssertEqual(store.caiyunCredentials()?.token, "token-abc")
        XCTAssertEqual(store.revision, 1)

        let reloaded = SourceCredentialStore(defaults: defaults)
        XCTAssertEqual(reloaded.caiyunToken, "token-abc")
        XCTAssertTrue(reloaded.hasCaiyunToken)

        store.clearCaiyunToken()
        XCTAssertEqual(store.caiyunToken, "")
        XCTAssertFalse(store.hasCaiyunToken)
        XCTAssertNil(store.caiyunCredentials())
        XCTAssertEqual(store.revision, 2)
    }

    func testPreferredDomesticSourcePersistsAndInvalidRawFallsBack() throws {
        let defaults = try XCTUnwrap(defaults)
        let store = SourceCredentialStore(defaults: defaults)
        XCTAssertEqual(store.preferredDomesticSource, .automatic)

        store.setPreferredDomesticSource(.qWeather)
        XCTAssertEqual(store.preferredDomesticSource, .qWeather)
        XCTAssertEqual(store.revision, 1)
        XCTAssertEqual(SourceCredentialStore(defaults: defaults).preferredDomesticSource, .qWeather)

        defaults.set("not-a-preference", forKey: "zs.weather.preferredDomesticSource")
        XCTAssertEqual(SourceCredentialStore(defaults: defaults).preferredDomesticSource, .automatic)
    }

    func testCredentialSaveAndClearAdvanceRevisionAndPersist() throws {
        let defaults = try XCTUnwrap(defaults)
        let store = SourceCredentialStore(defaults: defaults)
        store.save(SourceCredentialFields(apiHost: "https://example.re.qweatherapi.com/",
                                          projectID: " project ",
                                          credentialID: " credential ",
                                          privateKeyPEM: "key"))
        XCTAssertEqual(store.fields.apiHost, "example.re.qweatherapi.com")
        XCTAssertEqual(store.fields.projectID, "project")
        XCTAssertEqual(store.fields.credentialID, "credential")
        XCTAssertEqual(store.revision, 1)

        store.clear()
        XCTAssertTrue(store.fields.isBlank)
        XCTAssertEqual(store.revision, 2)
        XCTAssertTrue(SourceCredentialStore(defaults: defaults).fields.isBlank)
    }
}
