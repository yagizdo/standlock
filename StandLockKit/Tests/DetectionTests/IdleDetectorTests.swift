import Testing
import Foundation
@testable import Detection

struct IdleDetectorTests {
    /// A counter stuck high (macOS 27.2 `.hidSystemState`) or an invalid value must not make an
    /// active user read as away: that locked the Mac at a break's end.
    @Test(arguments: [
        ([0.4, 0.4, 59_899], 0.4),
        ([.nan, 5, .infinity], 5),
        ([-1, nil, 12], 12),
        ([nil, .nan, -3], 0),
    ] as [([TimeInterval?], TimeInterval)])
    func inputIdleIsTheSmallestValidReading(readings: [TimeInterval?], expected: TimeInterval) {
        let detector = IdleDetector(kernel: { readings[0] }, combined: { readings[1] }, hid: { readings[2] })
        #expect(detector.inputIdleDuration() == expected)
    }
}
