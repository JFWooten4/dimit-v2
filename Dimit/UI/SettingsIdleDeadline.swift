import Foundation

/// A monotonic deadline for the full Settings window, independent of AppKit.
struct SettingsIdleDeadline {
    static let timeout: TimeInterval = 120
    private var deadline: TimeInterval?

    mutating func recordActivity(at time: TimeInterval) {
        deadline = time + Self.timeout
    }

    mutating func cancel() {
        deadline = nil
    }

    func remaining(at time: TimeInterval) -> TimeInterval? {
        deadline.map { max(0, $0 - time) }
    }
}
