import XCTest
@testable import Dimit

@MainActor
final class UpdateControllerTests: XCTestCase {
    func test_manualCheckPromptsWithoutOptingIn() {
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(persistence: Persistence(suiteName: suite))
        var promptCount = 0
        let controller = UpdateController(appState: state, defaults: defaults) {
            promptCount += 1
            return nil
        }

        controller.checkForUpdates()

        XCTAssertEqual(promptCount, 1)
        XCTAssertFalse(state.updateChecksEnabled)
        XCTAssertNil(defaults.string(forKey: "DimitSourceRepository"))
        XCTAssertTrue(controller.canCheckForUpdates)
    }

    func test_freshControllerDoesNotStartAnUpdate() {
        let state = AppState(persistence: Persistence(suiteName: "test.\(UUID().uuidString)"))
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = UpdateController(appState: state, defaults: defaults)
        XCTAssertFalse(state.updateChecksEnabled)
        XCTAssertTrue(controller.canCheckForUpdates)
        state.updateChecksEnabled = true
        XCTAssertTrue(controller.canCheckForUpdates)
        state.updateChecksEnabled = false
        XCTAssertTrue(controller.canCheckForUpdates)
    }
}
