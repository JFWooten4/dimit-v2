import AppKit
import IOKit.pwr_mgt

/// A prepared transition has a known lit baseline. A failed write may still
/// have reached the panel, so its specific restore stays owed until verified.
enum BacklightOffResult: Sendable {
    case off
    case unchanged
    case unverified
}

struct BacklightTarget: Sendable {
    let turnOff: @Sendable () -> BacklightOffResult
    let restore: @Sendable () -> Bool
}

enum BacklightPreparation: Sendable {
    case ready(BacklightTarget)
    case alreadyOff
    case unsupported
}

/// Owns both idle assertions for one session. If either acquisition fails,
/// release any assertion already acquired before allowing the caller to proceed.
final class BacklightIdleAssertions {
    private let display: IOPMAssertionID
    private let system: IOPMAssertionID
    private let release: (IOPMAssertionID) -> Void

    init?(acquire: (String) -> IOPMAssertionID? = BacklightIdleAssertions.acquire,
          release: @escaping (IOPMAssertionID) -> Void = BacklightIdleAssertions.release) {
        guard let display = acquire(kIOPMAssertionTypePreventUserIdleDisplaySleep) else { return nil }
        guard let system = acquire(kIOPMAssertionTypePreventUserIdleSystemSleep) else {
            release(display)
            return nil
        }
        self.display = display
        self.system = system
        self.release = release
    }

    deinit {
        release(system)
        release(display)
    }

    private static func acquire(_ type: String) -> IOPMAssertionID? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "Dimit backlight off" as CFString, &id)
        guard result == kIOReturnSuccess else {
            Log.display.error("Backlight idle assertion failed (\(type, privacy: .public)): \(result)")
            return nil
        }
        return id
    }

    private static func release(_ id: IOPMAssertionID) {
        let result = IOPMAssertionRelease(id)
        if result != kIOReturnSuccess { Log.display.error("Backlight idle assertion release failed: \(result)") }
    }
}

/// Use net travel in a short window. A deliberate slow move can arrive
/// as several small deltas, but opposite jitter does not add up to a wake.
struct BacklightPointerWakeGate {
    static let threshold: CGFloat = 8
    static let motionWindow: TimeInterval = 0.25

    let armedAt: TimeInterval
    private var windowStart: TimeInterval?
    private var lastTimestamp: TimeInterval?
    private var x: CGFloat = 0
    private var y: CGFloat = 0

    init(armedAt: TimeInterval) {
        self.armedAt = armedAt
    }

    mutating func moved(_ type: NSEvent.EventType, deltaX: CGFloat, deltaY: CGFloat,
                        timestamp: TimeInterval) -> Bool {
        guard BacklightSession.isWakeMotion(type, deltaX: deltaX, deltaY: deltaY,
                                           timestamp: timestamp, armedAt: armedAt),
              lastTimestamp.map({ timestamp >= $0 }) ?? true else { return false }
        if let start = windowStart, timestamp - start <= Self.motionWindow {
            x += deltaX
            y += deltaY
        } else {
            windowStart = timestamp
            x = deltaX
            y = deltaY
        }
        lastTimestamp = timestamp
        guard hypot(x, y) >= Self.threshold else { return false }
        // Pending restores need fresh motion, not the same travel counted twice.
        windowStart = nil
        x = 0
        y = 0
        return true
    }
}

@MainActor
final class BacklightSession: ObservableObject {
    private enum Phase { case idle, arming, off, restoring, pending }

    private let prepare: @Sendable (DisplayInfo, BacklightHardware.Qualification?) -> BacklightPreparation
    private let qualify: (DisplayInfo, BacklightHardware.Method) -> BacklightHardware.Qualification?
    private let observePointer: (@escaping () -> Void) -> (() -> Void)?
    private let holdAwake: () -> BacklightIdleAssertions?
    private let suspendBrightness: (Set<String>) -> Void
    private let worker = DispatchQueue(label: "app.dimit.backlight")
    private var phase: Phase = .idle
    private var wakeRequested = false
    private var modeDisabled = false
    private var retryRequested = false
    private var nextPointerRetry = TimeInterval.zero
    private var owed: [String: (DisplayInfo, BacklightTarget)] = [:]
    private var currentDisplays: [DisplayInfo] = []
    private var stopPointer: (() -> Void)?
    private var idleAssertions: BacklightIdleAssertions?
    private var quitCompletion: (() -> Void)?

    @Published private(set) var approvals: [String: BacklightHardware.Qualification] = [:]
    @Published private(set) var unsupportedNames: [String] = []
    @Published private(set) var pendingNames: [String] = []
    @Published private(set) var couldNotArm = false
    @Published private(set) var isBusy = false

    init(
        prepare: @escaping @Sendable (DisplayInfo, BacklightHardware.Qualification?) -> BacklightPreparation,
        qualify: @escaping (DisplayInfo, BacklightHardware.Method) -> BacklightHardware.Qualification? = { _, _ in nil },
        observePointer: @escaping (@escaping () -> Void) -> (() -> Void)? = BacklightSession.monitorPointer,
        holdAwake: @escaping () -> BacklightIdleAssertions? = { BacklightIdleAssertions() },
        suspendBrightness: @escaping (Set<String>) -> Void
    ) {
        self.prepare = prepare
        self.qualify = qualify
        self.observePointer = observePointer
        self.holdAwake = holdAwake
        self.suspendBrightness = suspendBrightness
    }

    func availableQualifications(for display: DisplayInfo) -> [BacklightHardware.Qualification] {
        ([.native, .ddcStandby] as [BacklightHardware.Method]).compactMap { qualify(display, $0) }
    }

    func isConfirmed(_ display: DisplayInfo) -> Bool {
        guard let approval = approvals[display.uuid] else { return false }
        return approval == qualify(display, approval.method)
    }

    func setConfirmed(_ display: DisplayInfo, approval: BacklightHardware.Qualification?) {
        guard !isBusy else { return }
        if let approval, qualify(display, approval.method) != approval { return }
        approvals[display.uuid] = approval
    }

    func start(displays: [DisplayInfo]) {
        guard phase == .idle else { return }
        currentDisplays = displays
        couldNotArm = false
        unsupportedNames = []
        pendingNames = []
        let byUUID = Dictionary(grouping: displays, by: \.uuid)
        let unique = displays.filter { byUUID[$0.uuid]?.count == 1 }
        unsupportedNames = displays.filter { byUUID[$0.uuid]?.count != 1 }.map(\.name).sorted()
        guard !unique.isEmpty else {
            couldNotArm = displays.isEmpty
            return
        }
        guard let stop = observePointer({ [weak self] in self?.pointerMoved() }) else {
            couldNotArm = true
            return
        }
        guard let assertions = holdAwake() else {
            stop()
            couldNotArm = true
            return
        }

        stopPointer = stop
        idleAssertions = assertions
        isBusy = true
        wakeRequested = false
        modeDisabled = false
        phase = .arming
        arm(ArraySlice(unique.sorted { $0.id < $1.id }))
    }

    private func arm(_ remaining: ArraySlice<DisplayInfo>) {
        guard !wakeRequested, let display = remaining.first else {
            updateSuspendedBrightness()
            phase = .off
            if wakeRequested { requestRestore() }
            else if owed.isEmpty { finish() }
            return
        }
        let approval = approvals[display.uuid]
        worker.async { [self, prepare] in
            let result = prepare(display, approval)
            DispatchQueue.main.async { [self] in
                guard !wakeRequested else {
                    arm([])
                    return
                }
                switch result {
                case .unsupported:
                    unsupportedNames.append(display.name)
                    arm(remaining.dropFirst())
                case .alreadyOff:
                    arm(remaining.dropFirst())
                case .ready(let target):
                    owed[display.uuid] = (display, target)
                    updateSuspendedBrightness()
                    worker.async { [self] in
                        let verified = target.turnOff()
                        DispatchQueue.main.async { [self] in
                            switch verified {
                            case .off:
                                break
                            case .unchanged:
                                owed.removeValue(forKey: display.uuid)
                                updateSuspendedBrightness()
                                unsupportedNames.append(display.name)
                            case .unverified:
                                unsupportedNames.append(display.name)
                                // Stop arming additional panels. The uncertain panel
                                // remains owned for pointer-triggered recovery.
                                arm([])
                                return
                            }
                            arm(remaining.dropFirst())
                        }
                    }
                }
            }
        }
    }

    private func pointerMoved() {
        if phase == .pending && ProcessInfo.processInfo.systemUptime < nextPointerRetry { return }
        requestRestore()
    }

    func disableMode() {
        modeDisabled = true
        requestRestore()
    }

    func prepareToQuit(completion: @escaping () -> Void) {
        guard quitCompletion == nil else { return }
        quitCompletion = completion
        requestRestore()
    }

    func requestRestore() {
        switch phase {
        case .idle:
            finish()
        case .arming:
            wakeRequested = true
        case .restoring:
            break
        case .off, .pending:
            phase = .restoring
            retryRequested = false
            let targets = owed
            worker.async { [self] in
                let restored = targets.filter { $0.value.1.restore() }.keys
                DispatchQueue.main.async { [self] in
                    for uuid in restored { owed.removeValue(forKey: uuid) }
                    updateSuspendedBrightness()
                    pendingNames = owed.values.map { $0.0.name }.sorted()
                    if owed.isEmpty || quitCompletion != nil {
                        finish()
                    } else {
                        // Keep both assertions through reconnect while the mode
                        // is active. When disabled, retain only the owed restore.
                        phase = .pending
                        nextPointerRetry = ProcessInfo.processInfo.systemUptime + 1
                        if modeDisabled { idleAssertions = nil }
                        if retryRequested { requestRestore() }
                    }
                }
            }
        }
    }

    /// Topology changes after a wake request may make an owed display reachable
    /// again. Reconnect alone never restores a panel during the off session.
    func topologyChanged(displays: [DisplayInfo]) {
        currentDisplays = displays
        if !owed.isEmpty { updateSuspendedBrightness() }
        if phase == .pending { requestRestore() }
        if phase == .restoring { retryRequested = true }
    }

    private func updateSuspendedBrightness() {
        // A reconnect can change the Quartz UUID. Keep PWM away from the
        // original panel under its new UUID while its restore is pending.
        let ownedIdentities = owed.values.compactMap { display, _ -> BacklightDisplayIdentity? in
            guard !display.isBuiltin, let identity = display.hardwareIdentity,
                  identity.serial != 0, identity.serial != UInt32.max
            else { return nil }
            return identity
        }
        let reconnected = currentDisplays.filter { display in
            guard !display.isBuiltin, let identity = display.hardwareIdentity else { return false }
            return ownedIdentities.contains(identity)
        }
        suspendBrightness(Set(owed.keys).union(reconnected.map(\.uuid)))
    }

    private func finish() {
        phase = .idle
        stopPointer?()
        stopPointer = nil
        idleAssertions = nil
        isBusy = false
        let completion = quitCompletion
        quitCompletion = nil
        completion?()
    }

    nonisolated static func isWakeMotion(_ type: NSEvent.EventType, deltaX: CGFloat, deltaY: CGFloat,
                                        timestamp: TimeInterval, armedAt: TimeInterval) -> Bool {
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return timestamp.isFinite && timestamp > armedAt && deltaX.isFinite && deltaY.isFinite
                && (deltaX != 0 || deltaY != 0)
        default:
            return false
        }
    }

    nonisolated private static func monitorPointer(_ wake: @escaping () -> Void) -> (() -> Void)? {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        // Event timestamps and systemUptime both refer to time since boot.
        var movement = BacklightPointerWakeGate(armedAt: ProcessInfo.processInfo.systemUptime)
        // AppKit dispatches both monitor handlers on the main thread.
        let moved: (NSEvent) -> Void = { event in
            if movement.moved(event.type, deltaX: event.deltaX, deltaY: event.deltaY,
                              timestamp: event.timestamp) { wake() }
        }
        guard let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: moved) else { return nil }
        guard let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            moved(event)
            return event
        }) else {
            NSEvent.removeMonitor(global)
            return nil
        }
        return {
            NSEvent.removeMonitor(local)
            NSEvent.removeMonitor(global)
        }
    }
}
