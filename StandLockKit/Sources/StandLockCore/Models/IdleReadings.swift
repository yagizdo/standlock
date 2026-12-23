import Foundation

/// The three input idle counters as read at one moment. A value that is not finite or is below
/// zero is no reading: nil. That also keeps NaN away from `JSONEncoder`, which throws on it and
/// would lose the whole history record.
public struct IdleReadings: Codable, Equatable, Sendable {
    public let kernel: TimeInterval?
    public let combined: TimeInterval?
    public let hid: TimeInterval?

    public init(kernel: TimeInterval?, combined: TimeInterval?, hid: TimeInterval?) {
        func valid(_ value: TimeInterval?) -> TimeInterval? {
            value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
        self.kernel = valid(kernel)
        self.combined = valid(combined)
        self.hid = valid(hid)
    }

    /// The smallest valid reading of three counters. On some macOS 27.2 Macs `.hidSystemState`
    /// reads hours while the user types; a stuck counter only reads too high, so the smallest
    /// errs toward "the user is here". `.hidSystemState` and the kernel's count stay upstream of
    /// Strict's session event tap, which holds `.combinedSessionState` high. With no valid
    /// reading the user counts as here: 0.
    public var smallest: TimeInterval {
        [kernel, combined, hid].compactMap { $0 }.min() ?? 0
    }
}
