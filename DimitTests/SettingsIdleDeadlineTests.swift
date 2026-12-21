import XCTest
@testable import Dimit

final class SettingsIdleDeadlineTests: XCTestCase {
    func testExpiresAfterExactlyTwoMinutes() {
        var deadline = SettingsIdleDeadline()
        XCTAssertNil(deadline.remaining(at: 0))

        deadline.recordActivity(at: 100)
        XCTAssertEqual(deadline.remaining(at: 100), 120)
        XCTAssertEqual(deadline.remaining(at: 219.5), 0.5)
        XCTAssertEqual(deadline.remaining(at: 220), 0)
        XCTAssertEqual(deadline.remaining(at: 248), 0)
    }

    func testActivityRenewsDeadlineWhileThePriorTimerIsStillPending() {
        var deadline = SettingsIdleDeadline()
        deadline.recordActivity(at: 0)
        deadline.recordActivity(at: 100)

        XCTAssertEqual(deadline.remaining(at: 120), 100)
        XCTAssertEqual(deadline.remaining(at: 219), 1)
        XCTAssertEqual(deadline.remaining(at: 220), 0)
    }

    func testCloseCancelsDeadlineAndReopenStartsFresh() {
        var deadline = SettingsIdleDeadline()
        deadline.recordActivity(at: 10)
        deadline.cancel()
        XCTAssertNil(deadline.remaining(at: 130))

        deadline.recordActivity(at: 141)
        XCTAssertEqual(deadline.remaining(at: 141), 120)
        XCTAssertEqual(deadline.remaining(at: 261), 0)
    }
}
