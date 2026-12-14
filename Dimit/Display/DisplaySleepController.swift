import AppKit
import IOKit.pwr_mgt

/// Requests macOS display sleep and can hold off idle system sleep until the screens wake.
@MainActor
final class DisplaySleepController: NSObject {
    private var assertion = IOPMAssertionID(0)
    private var sleepTimeout: DispatchWorkItem?

    override init() {
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(cancelSleepTimeout(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.willSleepNotification] {
            center.addObserver(self, selector: #selector(endSessionAfterNotification(_:)), name: name, object: nil)
        }
    }

    func sleepDisplays(keepMacAwake: Bool) {
        guard assertion == 0 else { return }
        if keepMacAwake {
            let result = IOPMAssertionCreateWithName(
                "PreventUserIdleSystemSleep" as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Dimit display sleep" as CFString,
                &assertion
            )
            guard result == kIOReturnSuccess else {
                assertion = 0
                Log.display.error("Couldn't prevent idle system sleep: \(result)")
                return
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        do {
            try process.run()
        } catch {
            Log.display.error("Couldn't request display sleep: \(error.localizedDescription, privacy: .public)")
            endSession()
            return
        }

        // macOS may decline the request, or user activity may interrupt it.
        guard assertion != 0 else { return }
        let timeout = DispatchWorkItem { [weak self] in self?.endSession() }
        sleepTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
    }

    @objc private func cancelSleepTimeout(_ notification: Notification) {
        sleepTimeout?.cancel()
        sleepTimeout = nil
    }

    @objc private func endSessionAfterNotification(_ notification: Notification) {
        endSession()
    }

    private func endSession() {
        sleepTimeout?.cancel()
        sleepTimeout = nil
        guard assertion != 0 else { return }
        IOPMAssertionRelease(assertion)
        assertion = 0
    }

    deinit {
        sleepTimeout?.cancel()
        if assertion != 0 {
            IOPMAssertionRelease(assertion)
        }
    }
}
