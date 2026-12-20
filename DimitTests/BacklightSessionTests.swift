import AppKit
import Combine
import IOKit.pwr_mgt
import XCTest
@testable import Dimit

@MainActor
final class BacklightSessionTests: XCTestCase {
    private let internalPanel = DisplayInfo(id: 1, uuid: "internal", name: "Internal", isBuiltin: true)
    private let external = DisplayInfo(id: 2, uuid: "external", name: "External")

    private func fakeAssertions(onRelease: @escaping (IOPMAssertionID) -> Void = { _ in }) -> BacklightIdleAssertions? {
        BacklightIdleAssertions(acquire: { type in
            type == kIOPMAssertionTypePreventUserIdleDisplaySleep ? 1 : 2
        }, release: onRelease)
    }

    func test_idleAssertionsAcquireBothTypesAndRollBackPartialAcquisition() {
        let types = [kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionTypePreventUserIdleSystemSleep]
        for failedIndex in types.indices {
            var requested: [String] = []
            var released: [IOPMAssertionID] = []
            XCTAssertNil(BacklightIdleAssertions(acquire: { type in
                requested.append(type)
                return type == types[failedIndex] ? nil : 1
            }, release: { released.append($0) }))
            XCTAssertEqual(requested, Array(types.prefix(failedIndex + 1)))
            XCTAssertEqual(released, failedIndex == 0 ? [] : [1])
        }

        var requested: [String] = []
        var released: [IOPMAssertionID] = []
        var assertions = BacklightIdleAssertions(acquire: { type in
            requested.append(type)
            return IOPMAssertionID(requested.count)
        }, release: { released.append($0) })
        XCTAssertNotNil(assertions)
        XCTAssertEqual(requested, types)
        XCTAssertTrue(released.isEmpty)
        assertions = nil
        XCTAssertEqual(released, [2, 1])
    }

    func test_pointerWakeUsesOnlyFreshMovement() {
        for type: NSEvent.EventType in [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .scrollWheel, .gesture] {
            XCTAssertFalse(BacklightSession.isWakeMotion(type, deltaX: 1, deltaY: 1, timestamp: 11, armedAt: 10))
        }
        XCTAssertFalse(BacklightSession.isWakeMotion(.mouseMoved, deltaX: 0, deltaY: 0, timestamp: 11, armedAt: 10))
        XCTAssertFalse(BacklightSession.isWakeMotion(.mouseMoved, deltaX: 1, deltaY: 0, timestamp: 9, armedAt: 10))
        XCTAssertTrue(BacklightSession.isWakeMotion(.mouseMoved, deltaX: 0, deltaY: -1, timestamp: 11, armedAt: 10))
        XCTAssertTrue(BacklightSession.isWakeMotion(.leftMouseDragged, deltaX: 1, deltaY: 0, timestamp: 11, armedAt: 10))
    }

    func test_zeroEndpointArmsOnlyOnceAfterReleaseAndRejectsSupersededRequests() throws {
        var gesture = DisplayOffGesture()
        XCTAssertEqual(DisplayOffGesture.settleNanoseconds, 1_000_000_000)
        gesture.setEditing(true)
        gesture.setAtZero(true)
        XCTAssertNil(gesture.pendingRequest, "Dragging through zero must not start a timer")

        gesture.setEditing(false)
        let first = try XCTUnwrap(gesture.pendingRequest)
        gesture.setAtZero(false)
        XCTAssertFalse(gesture.consume(first), "Leaving zero cancels the delayed request")
        gesture.setAtZero(true)
        let second = try XCTUnwrap(gesture.pendingRequest)
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(gesture.consume(first), "A stale timer cannot consume a new zero gesture")
        gesture.setEditing(true)
        XCTAssertFalse(gesture.consume(second), "Starting another drag resets the settling interval")
        gesture.setEditing(false)
        let final = try XCTUnwrap(gesture.pendingRequest)
        XCTAssertTrue(gesture.consume(final))
        XCTAssertFalse(gesture.consume(final), "One release cannot send a second off request")
        XCTAssertFalse(gesture.isAtZero, "The slider can return to its readable wake value")
        gesture.setAtZero(true)
        let dismissed = try XCTUnwrap(gesture.pendingRequest)
        gesture.cancel()
        XCTAssertNil(gesture.pendingRequest, "Closing the popover clears the unsettled request")
        XCTAssertFalse(gesture.consume(dismissed))
    }

    func test_pointerWakeIgnoresJitterAndAccumulatesFreshDeliberateTravel() {
        var gate = BacklightPointerWakeGate(armedAt: 10)
        XCTAssertFalse(gate.moved(.keyDown, deltaX: 20, deltaY: 20, timestamp: 10.01))
        XCTAssertFalse(gate.moved(.leftMouseDown, deltaX: 20, deltaY: 20, timestamp: 10.01))
        XCTAssertFalse(gate.moved(.mouseMoved, deltaX: 20, deltaY: 20, timestamp: 9.99))
        XCTAssertFalse(gate.moved(.mouseMoved, deltaX: 1, deltaY: 0, timestamp: 10.02))
        XCTAssertFalse(gate.moved(.mouseMoved, deltaX: -1, deltaY: 0, timestamp: 10.03))
        XCTAssertFalse(gate.moved(.mouseMoved, deltaX: 4, deltaY: 0, timestamp: 10.10))
        XCTAssertFalse(gate.moved(.mouseMoved, deltaX: 7, deltaY: 0, timestamp: 10.09),
                       "Out-of-order movement cannot contribute")
        XCTAssertFalse(gate.moved(.mouseMoved, deltaX: 4, deltaY: 0, timestamp: 10.40),
                       "Old travel cannot accumulate across idle time")
        XCTAssertFalse(gate.moved(.mouseMoved, deltaX: 3, deltaY: 0, timestamp: 10.43))
        XCTAssertTrue(gate.moved(.leftMouseDragged, deltaX: 1, deltaY: 0, timestamp: 10.45))
        XCTAssertFalse(gate.moved(.mouseMoved, deltaX: 1, deltaY: 0, timestamp: 10.46),
                       "A recovery retry requires new travel")
    }

    func test_mixedDisplaysOnlyRestoreThePanelThatWasTurnedOff() async {
        let turnedOff = expectation(description: "supported panel goes off")
        let restored = expectation(description: "owned panel is restored")
        let unsupported = expectation(description: "unsupported panel is reported")
        let finished = expectation(description: "session releases its assertion")
        var pointer: (() -> Void)?
        var suspensions: [Set<String>] = []
        let alreadyOff = DisplayInfo(id: 3, uuid: "alreadyOff", name: "Already off")
        let session = BacklightSession(prepare: { display, _ in
            switch display.id {
            case 1:
                return .ready(BacklightTarget(turnOff: { turnedOff.fulfill(); return .off },
                                              restore: { restored.fulfill(); return true }))
            case 3:
                return .alreadyOff
            default:
                return .unsupported
            }
        }, observePointer: { pointer = $0; return { pointer = nil } },
           holdAwake: { self.fakeAssertions { if $0 == 1 { finished.fulfill() } } },
           suspendBrightness: { suspensions.append($0) })
        let report = session.$unsupportedNames.dropFirst().sink { names in
            if names == ["External"] { unsupported.fulfill() }
        }
        session.start(displays: [internalPanel, external, alreadyOff])
        await fulfillment(of: [turnedOff, unsupported], timeout: 3)
        XCTAssertTrue(session.isBusy)
        session.topologyChanged(displays: [])
        XCTAssertNotNil(pointer)
        pointer?()
        await fulfillment(of: [restored, finished], timeout: 3)
        XCTAssertFalse(session.isBusy)
        XCTAssertNil(pointer)
        XCTAssertEqual(suspensions.first, ["internal"])
        XCTAssertEqual(suspensions.last, [])
        report.cancel()
    }

    func test_movementDuringWriteRestoresLateCompletionAndSkipsRemainingPanels() async {
        let enteredWrite = expectation(description: "write in progress")
        let releaseWrite = DispatchSemaphore(value: 0)
        let restored = expectation(description: "late write restored")
        let finished = expectation(description: "session ended")
        var pointer: (() -> Void)?
        let session = BacklightSession(prepare: { display, _ in
            guard display.id == 1 else {
                XCTFail("movement should cancel remaining off attempts")
                return .unsupported
            }
            return .ready(BacklightTarget(turnOff: {
                enteredWrite.fulfill()
                _ = releaseWrite.wait(timeout: .now() + 3)
                return .off
            }, restore: { restored.fulfill(); return true }))
        }, observePointer: { pointer = $0; return { pointer = nil } },
           holdAwake: { self.fakeAssertions { if $0 == 1 { finished.fulfill() } } },
           suspendBrightness: { _ in })
        session.start(displays: [internalPanel, external])
        await fulfillment(of: [enteredWrite], timeout: 3)
        pointer?()
        releaseWrite.signal()
        await fulfillment(of: [restored, finished], timeout: 3)
    }

    func test_reconnectRetriesOwedRestoreAfterPointerMotion() async {
        let turnedOff = expectation(description: "panel was turned off")
        let pending = expectation(description: "restore pending after disconnect")
        let internalRestored = expectation(description: "the other panel restored successfully")
        let restored = expectation(description: "original panel restored on reconnect")
        let ended = expectation(description: "session resolves the restore")
        var acquired = 0
        var released: [IOPMAssertionID] = []
        let retries = DispatchSemaphore(value: 0)
        let identity = BacklightDisplayIdentity(vendor: 0x1234, product: 0x5678, serial: 7)
        var original = external
        original.hardwareIdentity = identity
        let reconnected = DisplayInfo(id: 3, uuid: "new-uuid", name: original.name, hardwareIdentity: identity)
        let replacement = DisplayInfo(id: original.id, uuid: "replacement", name: "Replacement",
                                      hardwareIdentity: BacklightDisplayIdentity(vendor: 0x1234, product: 0x5678, serial: 8))
        var pointer: (() -> Void)?
        var suspensions: [Set<String>] = []
        let session = BacklightSession(prepare: { display, _ in
            if display.isBuiltin {
                return .ready(BacklightTarget(turnOff: { .off },
                                              restore: { internalRestored.fulfill(); return true }))
            }
            return .ready(BacklightTarget(turnOff: { turnedOff.fulfill(); return .off }, restore: {
                guard retries.wait(timeout: .now()) == .success else { return false }
                restored.fulfill()
                return true
            }))
        }, observePointer: { pointer = $0; return { pointer = nil } },
           holdAwake: {
               acquired += 1
               return self.fakeAssertions { released.append($0) }
           },
           suspendBrightness: { suspensions.append($0) })
        let report = session.$pendingNames.dropFirst().sink { names in
            if !names.isEmpty { pending.fulfill() }
        }
        let activity = session.$isBusy.dropFirst().sink { busy in
            if !busy { ended.fulfill() }
        }
        session.start(displays: [internalPanel, original])
        await fulfillment(of: [turnedOff], timeout: 3)
        session.topologyChanged(displays: [internalPanel, replacement])
        XCTAssertEqual(suspensions.last, [internalPanel.uuid, original.uuid])
        pointer?()
        await fulfillment(of: [internalRestored, pending], timeout: 3)
        XCTAssertEqual(session.pendingNames, ["External"])
        XCTAssertEqual(acquired, 1)
        XCTAssertTrue(released.isEmpty)
        retries.signal()
        session.topologyChanged(displays: [internalPanel, replacement, reconnected])
        XCTAssertEqual(suspensions.last, [original.uuid, reconnected.uuid])
        await fulfillment(of: [restored, ended], timeout: 3)
        XCTAssertEqual(acquired, 1, "the original assertions cover the reconnect")
        XCTAssertEqual(released, [2, 1])
        XCTAssertEqual(suspensions.last, [])
        report.cancel()
        activity.cancel()
    }

    func test_quitReleasesBothAssertionsAfterAnUnsuccessfulRestore() async {
        let turnedOff = expectation(description: "panel changed state")
        let restoreAttempted = expectation(description: "quit attempts to restore the panel")
        let quit = expectation(description: "quit can continue")
        var released: [IOPMAssertionID] = []
        var observing = false
        let session = BacklightSession(prepare: { _, _ in
            .ready(BacklightTarget(turnOff: { turnedOff.fulfill(); return .unverified },
                                   restore: { restoreAttempted.fulfill(); return false }))
        }, observePointer: { _ in observing = true; return { observing = false } },
           holdAwake: { self.fakeAssertions { released.append($0) } },
           suspendBrightness: { _ in })
        session.start(displays: [external])
        await fulfillment(of: [turnedOff], timeout: 3)
        XCTAssertTrue(released.isEmpty)
        session.prepareToQuit {
            XCTAssertEqual(released, [2, 1])
            XCTAssertFalse(observing)
            quit.fulfill()
        }
        await fulfillment(of: [restoreAttempted, quit], timeout: 3)
    }

    func test_optOutReleasesAssertionsAndStillAllowsAReconnectRestore() async {
        let turnedOff = expectation(description: "panel changed state")
        let released = expectation(description: "both assertions released after opt-out")
        let restored = expectation(description: "restore retried after reconnect")
        let reconnected = DispatchSemaphore(value: 0)
        var releasedIDs: [IOPMAssertionID] = []
        let session = BacklightSession(prepare: { _, _ in
            .ready(BacklightTarget(turnOff: { turnedOff.fulfill(); return .off }, restore: {
                guard reconnected.wait(timeout: .now()) == .success else { return false }
                restored.fulfill()
                return true
            }))
        }, observePointer: { _ in {} },
           holdAwake: { self.fakeAssertions {
               releasedIDs.append($0)
               if releasedIDs.count == 2 { released.fulfill() }
           } },
           suspendBrightness: { _ in })
        session.start(displays: [external])
        await fulfillment(of: [turnedOff], timeout: 3)
        session.disableMode()
        await fulfillment(of: [released], timeout: 3)
        XCTAssertEqual(releasedIDs, [2, 1])
        XCTAssertEqual(session.pendingNames, ["External"])
        reconnected.signal()
        session.topologyChanged(displays: [external])
        await fulfillment(of: [restored], timeout: 3)
        XCTAssertEqual(releasedIDs, [2, 1])
    }

    func test_partialAssertionAcquisitionStopsMonitoringAndAbortsArming() {
        var observing = false
        var released: [IOPMAssertionID] = []
        let session = BacklightSession(prepare: { _, _ in
            XCTFail("hardware cannot be prepared without both assertions")
            return .unsupported
        }, observePointer: { _ in observing = true; return { observing = false } },
           holdAwake: {
               BacklightIdleAssertions(acquire: { $0 == kIOPMAssertionTypePreventUserIdleDisplaySleep ? 1 : nil },
                                       release: { released.append($0) })
           },
           suspendBrightness: { _ in XCTFail("unexpected hardware ownership") })
        session.start(displays: [external])
        XCTAssertEqual(released, [1])
        XCTAssertFalse(observing)
        XCTAssertFalse(session.isBusy)
        XCTAssertTrue(session.couldNotArm)
    }

    func test_unchangedPanelNeverReceivesARestore() async {
        let finished = expectation(description: "no changed panel remains")
        let session = BacklightSession(prepare: { _, _ in
            .ready(BacklightTarget(turnOff: { .unchanged }, restore: {
                XCTFail("a skipped write must not cause a restore")
                return true
            }))
        }, observePointer: { _ in {} },
           holdAwake: { self.fakeAssertions { if $0 == 1 { finished.fulfill() } } },
           suspendBrightness: { _ in })
        session.start(displays: [external])
        await fulfillment(of: [finished], timeout: 3)
        session.requestRestore()
        XCTAssertEqual(session.unsupportedNames, ["External"])
        XCTAssertFalse(session.isBusy)
    }

    func test_staleConfirmationCannotApproveAReplacementConnection() {
        var generation: UInt64 = 1
        let session = BacklightSession(prepare: { _, _ in .unsupported }, qualify: { display, method in
            BacklightHardware.Qualification(method: method, displayID: display.id, uuid: display.uuid,
                                            topology: generation, registryID: 10)
        }, observePointer: { _ in nil },
           holdAwake: { nil },
           suspendBrightness: { _ in })
        let qualification = session.availableQualifications(for: external).first
        generation += 1
        session.setConfirmed(external, approval: qualification)
        XCTAssertFalse(session.isConfirmed(external))
        session.setConfirmed(external, approval: session.availableQualifications(for: external).first)
        XCTAssertTrue(session.isConfirmed(external))
        generation += 1
        XCTAssertFalse(session.isConfirmed(external))
    }

    func test_missingPointerObserverPreventsAnyHardwareWork() {
        let session = BacklightSession(prepare: { _, _ in
            XCTFail("hardware should stay untouched")
            return .unsupported
        }, observePointer: { _ in nil },
           holdAwake: { XCTFail("unexpected assertion"); return nil },
           suspendBrightness: { _ in XCTFail("unexpected suspension") })
        session.start(displays: [internalPanel, external])
        XCTAssertTrue(session.couldNotArm)
        XCTAssertFalse(session.isBusy)
    }

    func test_identityRequiresUniqueNonzeroSerialAndValidEDID() {
        var bytes = [UInt8](repeating: 0, count: 128)
        bytes.replaceSubrange(0..<8, with: [0, 255, 255, 255, 255, 255, 255, 0])
        bytes.replaceSubrange(8..<16, with: [0x12, 0x34, 0x78, 0x56, 1, 2, 3, 4])
        bytes[127] = 0 &- bytes.dropLast().reduce(0, &+)
        let identity = BacklightDisplayIdentity(vendor: 0x1234, product: 0x5678, serial: 0x04030201)
        let different = BacklightDisplayIdentity(vendor: 0x1234, product: 0x5678, serial: 10)
        let anonymous = BacklightDisplayIdentity(vendor: 0x1234, product: 0x5678, serial: 0)
        XCTAssertEqual(BacklightDisplayIdentity(edid: Data(bytes)), identity)
        let edidUUID = UUID(uuidString: "12347856-0102-0304-0000-000000000000")!
        XCTAssertEqual(BacklightDisplayIdentity(edidUUID: edidUUID), identity)
        XCTAssertTrue(BacklightHardware.uniqueMatch(identity, in: [identity, different]))
        XCTAssertFalse(BacklightHardware.uniqueMatch(identity, in: [identity, identity]))
        XCTAssertFalse(BacklightHardware.uniqueMatch(identity, in: [different]))
        XCTAssertFalse(BacklightHardware.uniqueMatch(anonymous, in: [anonymous]))
        bytes[127] &+= 1
        XCTAssertNil(BacklightDisplayIdentity(edid: Data(bytes)))
    }

    func test_nativeConnectionStaysValidAfterAnotherDisplayChanges() {
        let topology = BacklightTopology()
        let original = topology.connectionRevision(for: 2)
        XCTAssertNotNil(original)
        topology.update(displayID: 2, flags: .beginConfigurationFlag)
        topology.update(displayID: 3, flags: .beginConfigurationFlag)
        topology.update(displayID: 3, flags: .addFlag)
        XCTAssertNil(topology.connectionRevision(for: 2), "wait for the target's completion callback")
        topology.update(displayID: 2, flags: [])
        XCTAssertEqual(topology.connectionRevision(for: 2), original)
    }

    func test_nativeConnectionCannotBeReusedAfterDisconnectOrDisable() {
        let topology = BacklightTopology()
        let original = topology.connectionRevision(for: 2)
        topology.update(displayID: 2, flags: .removeFlag)
        topology.update(displayID: 2, flags: .addFlag)
        XCTAssertNotEqual(topology.connectionRevision(for: 2), original)
        let reconnected = topology.connectionRevision(for: 2)
        topology.update(displayID: 2, flags: .disabledFlag)
        XCTAssertNotEqual(topology.connectionRevision(for: 2), reconnected)
        topology.disable()
        XCTAssertNil(topology.connectionRevision(for: 2))
    }

    func test_topologyInvalidatesPriorApprovalsDuringReconfiguration() {
        let topology = BacklightTopology()
        let prior = topology.snapshot()
        topology.update(displayID: 2, flags: .beginConfigurationFlag)
        XCTAssertNil(topology.snapshot())
        topology.update(displayID: 2, flags: .removeFlag)
        XCTAssertNotNil(topology.snapshot())
        XCTAssertNotEqual(topology.snapshot(), prior)
    }
}
