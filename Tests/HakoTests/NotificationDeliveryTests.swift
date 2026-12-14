import XCTest
@testable import Hako

final class NotificationDeliveryTests: XCTestCase {
    func testUnbundledAlwaysUsesOsascript() {
        for auth: NotificationAuthorization in [.notDetermined, .authorized, .denied, .unavailable] {
            XCTAssertEqual(NotificationDelivery.choose(isBundled: false, authorization: auth), .osascript)
        }
    }

    func testBundledFollowsAuthorization() {
        XCTAssertEqual(NotificationDelivery.choose(isBundled: true, authorization: .authorized), .userNotifications)
        XCTAssertEqual(NotificationDelivery.choose(isBundled: true, authorization: .denied), .none)
        XCTAssertEqual(NotificationDelivery.choose(isBundled: true, authorization: .notDetermined), .none)
        XCTAssertEqual(NotificationDelivery.choose(isBundled: true, authorization: .unavailable), .osascript)
    }
}
