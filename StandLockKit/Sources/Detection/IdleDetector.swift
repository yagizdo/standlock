import CoreGraphics
import Foundation
import IOKit

public struct IdleDetector: Sendable {
    private let kernel: @Sendable () -> TimeInterval?
    private let combined: @Sendable () -> TimeInterval?
    private let hid: @Sendable () -> TimeInterval?

    public init(
        kernel: @escaping @Sendable () -> TimeInterval? = { IdleDetector.kernelIdleDuration() },
        combined: @escaping @Sendable () -> TimeInterval? = { IdleDetector.secondsSinceLastEvent(.combinedSessionState) },
        hid: @escaping @Sendable () -> TimeInterval? = { IdleDetector.secondsSinceLastEvent(.hidSystemState) }
    ) {
        self.kernel = kernel
        self.combined = combined
        self.hid = hid
    }

    public func idleDuration() -> TimeInterval {
        Self.secondsSinceLastEvent(.combinedSessionState)
    }

    /// The smallest valid reading of three counters. On some macOS 27.2 Macs `.hidSystemState`
    /// reads hours while the user types; a stuck counter only reads too high, so the smallest
    /// errs toward "the user is here". `.hidSystemState` and the kernel's count stay upstream of
    /// Strict's session event tap, which holds `.combinedSessionState` high. With no valid
    /// reading the user counts as here: 0.
    public func inputIdleDuration() -> TimeInterval {
        [kernel(), combined(), hid()]
            .compactMap { $0 }
            .filter { $0.isFinite && $0 >= 0 }
            .min() ?? 0
    }

    public static func secondsSinceLastEvent(_ state: CGEventSourceStateID) -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(state, eventType: CGEventType(rawValue: ~0)!)
    }

    /// `HIDIdleTime` of IOHIDSystem, in nanoseconds. Needs no permission. About 12 us a read.
    public static func kernelIdleDuration() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else { return nil }
        return TimeInterval(value.uint64Value) / 1_000_000_000
    }
}
