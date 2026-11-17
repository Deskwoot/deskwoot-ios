import XCTest
@testable import Deskwoot

/// The privacy manifest ships in the SDK's resource bundle and declares
/// every required reason API the SDK calls and what it collects.
final class PrivacyManifestTests: XCTestCase {
    func testTheManifestIsInTheResourceBundle() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"), "in \(Bundle.module.bundlePath)")
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        let apis = try XCTUnwrap(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var reasons: [String: [String]] = [:]
        for api in apis {
            reasons[api["NSPrivacyAccessedAPIType"] as? String ?? ""] = api["NSPrivacyAccessedAPITypeReasons"] as? [String]
        }
        // The media cache trims its oldest files by their modification date.
        XCTAssertEqual(reasons["NSPrivacyAccessedAPICategoryFileTimestamp"], ["C617.1"])
        // Durations and timers run on CLOCK_MONOTONIC, time since boot.
        XCTAssertEqual(reasons["NSPrivacyAccessedAPICategorySystemBootTime"], ["35F9.1"])
        let collected = try XCTUnwrap(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]]).compactMap { $0["NSPrivacyCollectedDataType"] as? String }
        for type in ["CustomerSupport", "PhotosorVideos", "UserID", "EmailAddress", "Name", "PhoneNumber", "DeviceID"] {
            XCTAssertTrue(collected.contains("NSPrivacyCollectedDataType" + type), type)
        }
    }
}
