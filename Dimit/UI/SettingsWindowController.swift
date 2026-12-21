import AppKit
import SwiftUI

/// Hosts `SettingsView` in a real `NSWindow`.
///
/// Deliberately *not* SwiftUI's `Settings {}` scene: the standard way to
/// open that programmatically is `@Environment(\.openSettings)`, which is
/// macOS 14+, and CLAUDE.md §2 fixes the deployment target at macOS 13.
/// The pre-14 alternative is sending an undocumented
/// `showSettingsWindow:`/`showPreferencesWindow:` selector to `NSApp`,
/// whose name Apple actually changed between macOS versions — exactly the
/// kind of thing that silently stops working on an OS we can't test. A
/// window we own has none of that risk and behaves identically to the
/// user.
///
/// Reuses one window across opens rather than creating a new one each time,
/// so reopening Settings returns to the tab the user was last on.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var idleDeadline = SettingsIdleDeadline()
    private var idleTimer: Timer?
    private var hasPendingConfirmation = false

    private let appState: AppState
    private let updateController: UpdateController
    private let displayManager: DisplayManager
    private let pwmSafeCoordinator: PWMSafeCoordinator
    private let restoreColours: () -> Void
    private let backlightSession: BacklightSession?

    init(
        appState: AppState,
        updateController: UpdateController,
        displayManager: DisplayManager,
        pwmSafeCoordinator: PWMSafeCoordinator,
        restoreColours: @escaping () -> Void,
        backlightSession: BacklightSession? = nil
    ) {
        self.appState = appState
        self.updateController = updateController
        self.displayManager = displayManager
        self.pwmSafeCoordinator = pwmSafeCoordinator
        self.restoreColours = restoreColours
        self.backlightSession = backlightSession
        super.init()
    }

    func show() {
        if window == nil {
            window = makeWindow()
        }
        // An LSUIElement app isn't automatically brought forward when it
        // opens a window — without this the Settings window can appear
        // behind whatever the user was just using.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        recordActivity()
    }

    func windowWillClose(_ notification: Notification) {
        idleTimer?.invalidate()
        idleTimer = nil
        idleDeadline.cancel()
        hasPendingConfirmation = false
    }

    private func recordActivity() {
        guard let window, window.isVisible || window.isMiniaturized else { return }
        idleDeadline.recordActivity(at: ProcessInfo.processInfo.systemUptime)
        if idleTimer == nil {
            scheduleIdleCheck(after: SettingsIdleDeadline.timeout)
        }
    }

    private func scheduleIdleCheck(after delay: TimeInterval) {
        // Default run-loop mode deliberately avoids closing during AppKit
        // event tracking, such as a menu or an in-progress control drag.
        idleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] timer in
            MainActor.assumeIsolated {
                self?.checkIdle(timer)
            }
        }
    }

    private func checkIdle(_ timer: Timer) {
        guard idleTimer === timer else { return }
        idleTimer = nil
        guard let window, window.isVisible || window.isMiniaturized,
              let remaining = idleDeadline.remaining(at: ProcessInfo.processInfo.systemUptime) else { return }

        if remaining > 0 {
            scheduleIdleCheck(after: remaining)
        } else if hasPendingConfirmation || window.attachedSheet != nil
                    || NSApp.modalWindow != nil || window.isDocumentEdited
                    || (window.firstResponder as? NSTextView)?.hasMarkedText() == true {
            // Leave a dialog or pending edit in place; never confirm or discard
            // it on timeout. Normal window interaction renews the deadline.
            recordActivity()
        } else {
            window.close()
        }
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(
            rootView: SettingsView(
                appState: appState,
                updateController: updateController,
                displayManager: displayManager,
                pwmSafeCoordinator: pwmSafeCoordinator,
                restoreColours: restoreColours,
                backlightSession: backlightSession,
                onConfirmationChanged: { [weak self] isPresenting in
                    self?.hasPendingConfirmation = isPresenting
                    self?.recordActivity()
                }
            )
        )
        let window = SettingsActivityWindow(contentViewController: hosting)
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        window.onActivity = { [weak self] in self?.recordActivity() }
        window.title = appState.localized("settings.title")
        window.styleMask = [.titled, .closable, .miniaturizable]
        // `.isReleasedWhenClosed` defaults to true for NSWindow created
        // this way; leaving it on would free the window on close while
        // this controller still holds a reference to it — a use-after-free
        // the second time the user opens Settings.
        window.isReleasedWhenClosed = false
        // Size before centering — see OnboardingWindowController for why
        // centering an unsized window lands it at the top of the screen.
        // Only on creation: reopening keeps wherever the user dragged it.
        window.setContentSize(hosting.view.fittingSize)
        window.center()
        return window
    }
}

/// Only input AppKit sends to this window counts as Settings activity.
private final class SettingsActivityWindow: NSWindow {
    var onActivity: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
             .otherMouseDragged, .mouseMoved, .keyDown, .keyUp, .scrollWheel,
             .magnify, .rotate, .swipe, .pressure:
            onActivity?()
        default:
            break
        }
        super.sendEvent(event)
    }
}
