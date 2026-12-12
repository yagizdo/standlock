import Foundation
import Testing
@testable import StandLockCore

private let istanbul: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
    return calendar
}()

/// A time in December 2026; the 12th is a Saturday.
private func december(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
    istanbul.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

@Suite("Next Break State Tests")
struct NextBreakStateTests {

    private let until = Date(timeIntervalSince1970: 1_000)
    private let next = Date(timeIntervalSince1970: 2_000)

    private func state(
        isBreakActive: Bool = false,
        isPaused: Bool = false,
        pausedUntil: Date? = nil,
        deferralReason: DeferralReason? = nil,
        nextBreakTime: Date? = nil,
        hasSchedules: Bool = true
    ) -> NextBreakState {
        NextBreakState(
            isBreakActive: isBreakActive,
            isPaused: isPaused,
            pausedUntil: pausedUntil,
            deferralReason: deferralReason,
            nextBreakTime: nextBreakTime,
            hasSchedules: hasSchedules
        )
    }

    @Test func aRunningBreakWinsOverEverything() {
        let result = state(
            isBreakActive: true, isPaused: true, pausedUntil: until,
            deferralReason: .calendarEvent, nextBreakTime: next
        )
        #expect(result == .breakActive)
    }

    @Test func aPauseWinsOverADeferralAndTheNextBreak() {
        let result = state(
            isPaused: true, pausedUntil: until, deferralReason: .cameraActive, nextBreakTime: next
        )
        #expect(result == .paused(until: until))
    }

    @Test func anEndTimeWithoutAPauseIsIgnored() {
        #expect(state(pausedUntil: until, nextBreakTime: next) == .countingDown(to: next))
    }

    // The coordinator always sets the two together. These record that the menu bar's chain has
    // no paused state of its own without a time.
    @Test func aPauseWithNoTimeFallsThroughToADeferral() {
        #expect(state(isPaused: true, deferralReason: .postponed) == .deferred(.postponed))
    }

    @Test func aPauseWithNoTimeFallsThroughToNoSchedules() {
        #expect(state(isPaused: true, hasSchedules: false) == .noSchedules)
    }

    @Test func aDeferralWinsOverTheNextBreak() {
        let result = state(deferralReason: .screenSharing, nextBreakTime: next)
        #expect(result == .deferred(.screenSharing))
    }

    @Test func aNextBreakWinsOverAnEmptyScheduleList() {
        #expect(state(nextBreakTime: next, hasSchedules: false) == .countingDown(to: next))
    }

    @Test func noSchedulesAndNoNextBreak() {
        #expect(state(hasSchedules: false) == .noSchedules)
    }

    @Test func schedulesWithNoNextBreakAreNotActive() {
        #expect(state() == .noActiveSchedules)
    }

    /// The day is the calendar's, not a number of hours: a break 40 minutes away can be
    /// tomorrow's and one two hours away today's. A session's phase end always counts down.
    @Test(arguments: [
        (december(12, 23, 50), december(13, 0, 30), false, true),
        (december(12, 10, 0), december(14, 9, 45), false, true),
        (december(14, 7, 50), december(14, 9, 45), false, false),
        (december(12, 23, 50), december(13, 0, 15), true, false),
    ])
    func theNextBreakIsTodayOrALaterDay(now: Date, next: Date, isSessionRunning: Bool, isLaterDay: Bool) {
        let result = NextBreakState(
            isBreakActive: false, isPaused: false, pausedUntil: nil, deferralReason: nil,
            nextBreakTime: next, hasSchedules: true,
            isSessionRunning: isSessionRunning, now: now, calendar: istanbul
        )
        #expect(result == (isLaterDay ? .laterDay(next: next) : .countingDown(to: next)))
    }
}
