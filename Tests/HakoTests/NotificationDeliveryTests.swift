import UserNotifications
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

    /// 通知を出すたびにシステム設定の状態を読み直す(後からオンにした場合も再起動なしで届くように)
    func testAuthorizationFollowsSystemSettings() {
        XCTAssertEqual(NotificationAuthorization(status: .authorized), .authorized)
        XCTAssertEqual(NotificationAuthorization(status: .provisional), .authorized)
        XCTAssertEqual(NotificationAuthorization(status: .denied), .denied)
        XCTAssertEqual(NotificationAuthorization(status: .notDetermined), .notDetermined)
    }
}
