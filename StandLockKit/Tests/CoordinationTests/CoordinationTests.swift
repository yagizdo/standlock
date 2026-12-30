import Testing
import Foundation
@testable import Coordination
@testable import StandLockCore
@testable import Scheduling

// MARK: - Mocks

final class MockScheduler: SchedulingEngine, @unchecked Sendable {
    var nextBreakTimeToReturn: Date?
    var nextBreakTimes: [UUID: Date] = [:]
    var breakDurationToReturn: TimeInterval = 300
    var receivedCycleIndices: [(scheduleID: UUID, index: Int)] = []
    var receivedAfterDates: [Date] = []
    /// Answers by the search date, for a test that needs two searches to land apart.
    var nextBreakAfter: ((Date) -> Date?)?
    var isWithinWindow = true

    func nextBreakTime(for schedule: Schedule, after date: Date, cycleIndex: Int) -> Date? {
        receivedCycleIndices.append((scheduleID: schedule.id, index: cycleIndex))
        receivedAfterDates.append(date)
        if let nextBreakAfter { return nextBreakAfter(date) }
        return nextBreakTimes[schedule.id] ?? nextBreakTimeToReturn
    }
    func breakDuration(for schedule: Schedule, breakIndex: Int) -> TimeInterval { breakDurationToReturn }
    func isWithinActiveWindow(_ schedule: Schedule, at date: Date) -> Bool { isWithinWindow }
}

final class MockDetector: ContextDetecting, @unchecked Sendable {
    var contextToReturn: DetectionContext = .clear
    func currentContext() async -> DetectionContext { contextToReturn }
}

@MainActor
final class MockLocker: LockPresenting, @unchecked Sendable {
    var showOverlayCalled = false
    var dismissOverlayCalled = false
    var screenLockRequests = 0
    var lastLevel: DisciplineLevel?
    var lastDuration: TimeInterval?
    var lastPreferences: AppPreferences?
    var lastEscalationTier: Int?
    var lastNextIntervalLabel: String?
    var lastCanPostpone: Bool?
    var lastPomodoroChip: PomodoroChip?
    var lastShownAt: Date?
    var showCount = 0
    var isShowing = false

    func showOverlay(level: DisciplineLevel, duration: TimeInterval,
                     exercise: Exercise?, preferences: AppPreferences,
                     statistics: BreakStatistics, escalationTier: Int,
                     nextIntervalLabel: String?, canPostpone: Bool,
                     pomodoroChip: PomodoroChip?) {
        showOverlayCalled = true
        showCount += 1
        lastShownAt = Date()
        lastPomodoroChip = pomodoroChip
        lastLevel = level
        lastDuration = duration
        lastPreferences = preferences
        lastEscalationTier = escalationTier
        lastNextIntervalLabel = nextIntervalLabel
        lastCanPostpone = canPostpone
        isShowing = true
    }

    func dismissOverlay() {
        dismissOverlayCalled = true
        isShowing = false
    }

    func completeOverlay(lockScreen: Bool) {
        if lockScreen { screenLockRequests += 1 }
        dismissOverlay()
    }
}

// MARK: - Helpers

func makeSchedule(
    level: DisciplineLevel = .gentle,
    breakInterval: TimeInterval = 60,
    breakDuration: TimeInterval = 10,
    intervalCycle: [IntervalStep]? = nil,
    repetitionRule: RepetitionRule? = nil,
    dailyBreakCap: Int? = nil,
    progressiveEnforcement: Bool = false
) -> Schedule {
    Schedule(
        name: "Test",
        days: .everyDay,
        windows: [TimeWindow(startHour: 0, startMinute: 0, endHour: 23, endMinute: 59)],
        breakInterval: breakInterval,
        breakDuration: breakDuration,
        intervalCycle: intervalCycle,
        repetitionRule: repetitionRule,
        disciplineLevel: level,
        dailyBreakCap: dailyBreakCap,
        progressiveEnforcement: progressiveEnforcement
    )
}

/// For a positive check: a fixed sleep before one fails when a loaded runner wakes late.
/// Counts polls, not seconds: a stalled main actor uses up a deadline without checking once.
@MainActor
func waitUntil(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

// MARK: - Tests

@Suite("BreakCoordinator Tests")
struct BreakCoordinatorTests {

    @Test(arguments: [
        (false, 60.0, 60.0, false),
        (true, 60.0, 30.0, true),
        (true, 60.0, 29.0, false),
        (true, 10.0, 10.0, true),
        (true, 10.0, 9.0, false),
    ]) @MainActor
    func timedBreakLockUsesTheFinalIdleWindow(
        enabled: Bool, duration: TimeInterval, idle: TimeInterval, shouldLock: Bool
    ) async {
        let locker = MockLocker()
        var uptime: TimeInterval = 1000
        let coordinator = BreakCoordinator(
            scheduler: MockScheduler(), detector: MockDetector(), locker: locker,
            idleReadings: { IdleReadings(kernel: idle, combined: nil, hid: nil) },
            uptime: { uptime }
        )
        defer { coordinator.stop() }
        coordinator.start(with: [], preferences: AppPreferences(lockScreenAfterUnattendedBreak: enabled))
        coordinator.startExternalBreak(ExternalBreak(duration: duration, level: .gentle))
        #expect(await waitUntil { locker.isShowing })

        uptime += duration
        coordinator.completeActiveBreak()
        coordinator.completeActiveBreak()

        #expect(locker.screenLockRequests == (shouldLock ? 1 : 0))
        #expect(!locker.isShowing)
    }

    /// A break that ends with nobody at the Mac arms nothing, a midnight in between included,
    /// until the first input; the next interval is measured from that input.
    @Test @MainActor
    func unattendedBreakWaitsForTheUser() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let locker = MockLocker()
        var idle: TimeInterval = 40
        var uptime: TimeInterval = 1000
        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: locker,
            deferralPollingInterval: 0.05,
            idleReadings: { IdleReadings(kernel: idle, combined: nil, hid: nil) }, uptime: { uptime }, returnPollingInterval: 0.02
        )
        defer { coordinator.stop() }
        coordinator.start(with: [makeSchedule()], preferences: AppPreferences(waitForUserAfterBreak: true))
        #expect(await waitUntil { locker.isShowing })
        // The search date itself, so the next break stays on today's date at any hour.
        scheduler.nextBreakAfter = { $0 }

        uptime += 60
        coordinator.completeActiveBreak()
        coordinator.refreshDailyRollover(now: Date().addingTimeInterval(24 * 60 * 60))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(coordinator.armedBreakDate == nil)

        uptime += 10
        idle = 1
        let backAt = Date()
        #expect(await waitUntil { coordinator.armedBreakDate != nil })
        // The input was 1 s old when a poll read it, some time between these two dates.
        let measuredFrom = (scheduler.receivedAfterDates.last ?? .distantPast).addingTimeInterval(1)
        #expect(measuredFrom >= backAt && measuredFrom <= Date())
    }

    @Test(arguments: [false, true]) @MainActor
    func unsafeStoredBreakIsBoundedAtPresentation(repeating: Bool) async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.01)
        let locker = MockLocker()
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: locker)
        defer { coordinator.stop() }
        let duration: TimeInterval = 366 * 86_400
        let rule = repeating ? RepetitionRule(
            shortBreakCount: 1, shortBreakDuration: duration, longBreakDuration: duration
        ) : nil
        let schedule = makeSchedule(level: .strict, breakDuration: duration, repetitionRule: rule)

        coordinator.start(with: [schedule], preferences: AppPreferences(idleDetectionEnabled: false))

        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastDuration == 3600)
        if repeating {
            locker.showOverlayCalled = false
            coordinator.completeActiveBreak()
            #expect(await waitUntil { locker.showOverlayCalled })
            #expect(locker.lastDuration == 3600)
        }
    }

    @Test @MainActor
    func emergencyEscapeLeavesTimeToRecoverFromTinyIntervals() async {
        let locker = MockLocker()
        let coordinator = BreakCoordinator(scheduler: ScheduleEvaluator(), detector: MockDetector(), locker: locker)
        defer { coordinator.stop() }
        var schedule = makeSchedule(level: .strict, breakInterval: 1e-300, breakDuration: 3600)
        schedule.windows = [
            TimeWindow(startHour: 0, startMinute: 0, endHour: 12, endMinute: 0),
            TimeWindow(startHour: 12, startMinute: 0, endHour: 0, endMinute: 0),
        ]
        // The interval floor keeps the first break a minute away too; a carried slot opens it now.
        let slot = EnforcementState(pendingBreakDates: [schedule.id: Date().addingTimeInterval(0.01)])
        coordinator.start(with: [schedule], preferences: AppPreferences(idleDetectionEnabled: false), restoring: slot)
        #expect(await waitUntil { locker.showOverlayCalled })

        locker.showOverlayCalled = false
        let escapedAt = Date()
        coordinator.escapeActiveBreak()

        let next = coordinator.captureEnforcementState().pendingBreakDates[schedule.id]
        #expect(next.map { $0.timeIntervalSince(escapedAt) >= 59 } == true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!locker.showOverlayCalled)
    }

    /// A skip or a finished break must not open the next one on the spot: with an interval
    /// from an old file or a hand-edited default, that loop has no way out but the skip limit.
    @Test(arguments: [false, true]) @MainActor
    func endingABreakLeavesTimeToRecoverFromTinyIntervals(skip: Bool) async {
        let locker = MockLocker()
        let coordinator = BreakCoordinator(scheduler: ScheduleEvaluator(), detector: MockDetector(), locker: locker)
        defer { coordinator.stop() }
        var schedule = makeSchedule(level: .firm, breakInterval: 1e-300, breakDuration: 3600)
        schedule.windows = [
            TimeWindow(startHour: 0, startMinute: 0, endHour: 12, endMinute: 0),
            TimeWindow(startHour: 12, startMinute: 0, endHour: 0, endMinute: 0),
        ]
        // The interval floor keeps the first break a minute away too; a carried slot opens it now.
        let slot = EnforcementState(pendingBreakDates: [schedule.id: Date().addingTimeInterval(0.01)])
        coordinator.start(with: [schedule], preferences: AppPreferences(idleDetectionEnabled: false), restoring: slot)
        #expect(await waitUntil { locker.showOverlayCalled })

        locker.showOverlayCalled = false
        let endedAt = Date()
        if skip { coordinator.skipActiveBreak() } else { coordinator.completeActiveBreak() }

        let next = coordinator.captureEnforcementState().pendingBreakDates[schedule.id]
        #expect(next.map { $0.timeIntervalSince(endedAt) >= 59 } == true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!locker.showOverlayCalled)
    }

    @Test @MainActor
    func freshBreakOffersPostpone() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = .clear
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()
        let prefs = AppPreferences(cameraDetection: .deferBreak)

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastCanPostpone == true)

        coordinator.stop()
    }

    @Test @MainActor
    func breakReducedToGentleWhenCameraActive() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(cameraActive: true)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(level: .firm)
        let prefs = AppPreferences(cameraDetection: .reduceToGentle)

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastLevel == .gentle)
        coordinator.stop()
    }

    @Test @MainActor
    func breakIgnoredDetectionWhenConfigured() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(cameraActive: true)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(level: .firm)
        let prefs = AppPreferences(cameraDetection: .ignore)

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastLevel == .firm)
        coordinator.stop()
    }

    @Test @MainActor
    func breakCompletedViaOverlay() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        var completedEvents: [CoordinatorEvent] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .breakCompleted = event { completedEvents.append(event) }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showOverlayCalled })

        coordinator.completeActiveBreak()
        #expect(await waitUntil { !completedEvents.isEmpty })
        #expect(locker.dismissOverlayCalled)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func skipNextBreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(5)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        var statsEvents: [BreakStatistics] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let stats) = event { statsEvents.append(stats) }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        coordinator.skipNextBreak()
        #expect(await waitUntil { !statsEvents.isEmpty })
        if let lastStats = statsEvents.last {
            #expect(lastStats.breaksSkipped == 1)
            #expect(lastStats.currentStreak == 0)
        }

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func pauseAndResume() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(5)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        var pauseEvent: CoordinatorEvent?
        var resumeEvent: CoordinatorEvent?
        let listener = Task {
            for await event in coordinator.events {
                if case .schedulePaused = event { pauseEvent = event }
                if case .scheduleResumed = event { resumeEvent = event }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        coordinator.pause(for: 60)
        #expect(await waitUntil { pauseEvent != nil })

        coordinator.resume()
        #expect(await waitUntil { resumeEvent != nil })

        coordinator.stop()
        listener.cancel()
    }

    /// Pause then Resume two minutes before a break used to arm a full new interval, a way out
    /// of the break that no skip counted. A slot the pause pushed past the schedule's hours is
    /// dropped instead of opening a break after hours.
    @Test(arguments: [true, false]) @MainActor
    func resumeKeepsTheTimeLeftBeforeThePause(stillInHours: Bool) async {
        let scheduler = MockScheduler()
        let slot = Date().addingTimeInterval(120)
        var searches = 0
        scheduler.nextBreakAfter = { date in
            searches += 1
            return searches == 1 ? slot : date.addingTimeInterval(2700)
        }
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: MockLocker())

        var scheduled: [Date] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .nextBreakScheduled(let date) = event { scheduled.append(date) }
            }
        }

        coordinator.start(with: [makeSchedule()], preferences: AppPreferences())
        coordinator.pause(for: 3600)
        scheduler.isWithinWindow = stillInHours
        coordinator.resume()
        #expect(await waitUntil { scheduled.count == 2 })
        #expect((abs((scheduled.last ?? .distantFuture).timeIntervalSince(slot)) < 1) == stillInHours)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func shortBreakIsNotSwallowedByShortIdle() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(idleDuration: 45)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 30)
        let prefs = AppPreferences(idleDetectionEnabled: true)

        var completedEvents: [CoordinatorEvent] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .breakCompleted = event { completedEvents.append(event) }
            }
        }

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(completedEvents.isEmpty)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func shortBreakStillCountsAfterMinuteIdle() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(idleDuration: 90)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 30)
        let prefs = AppPreferences(idleDetectionEnabled: true)

        var completedEvents: [CoordinatorEvent] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .breakCompleted = event { completedEvents.append(event) }
            }
        }

        coordinator.start(with: [schedule], preferences: prefs)
        // A past date would credit again and again in a tight loop.
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        #expect(await waitUntil { !completedEvents.isEmpty })
        #expect(!locker.showOverlayCalled)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func skipActiveBreakDismissesAndResetsStreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        var skippedEvents: [BreakEvent] = []
        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .breakSkipped(let e) = event { skippedEvents.append(e) }
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showOverlayCalled })

        coordinator.skipActiveBreak()
        #expect(await waitUntil { lastStats?.breaksSkipped == 1 })
        #expect(locker.dismissOverlayCalled)
        #expect(skippedEvents.count == 1)
        #expect(lastStats?.currentStreak == 0)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func staleStatisticsRollOverToNewDay() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        var yesterdayStats = BreakStatistics(date: yesterday)
        yesterdayStats.breaksSkipped = 2
        yesterdayStats.breaksCompleted = 3

        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences(), statistics: yesterdayStats)
        #expect(await waitUntil { locker.isShowing })
        coordinator.skipActiveBreak()
        #expect(await waitUntil { lastStats?.breaksSkipped == 1 })
        #expect(lastStats?.breaksCompleted == 0)

        coordinator.stop()
        listener.cancel()
    }

    // Issue #32: the app keeps running across days, so a rollover must report a clean day on
    // its own -- before any break is taken -- rather than carrying yesterday's counters.
    @Test @MainActor
    func rolloverEmitsZeroedStatisticsBeforeAnyBreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        var yesterdayStats = BreakStatistics(date: yesterday)
        yesterdayStats.breaksSkipped = 2
        yesterdayStats.breaksCompleted = 3
        yesterdayStats.breaksEscaped = 1
        yesterdayStats.currentStreak = 4

        var statsEvents: [BreakStatistics] = []
        var isArmed = false
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let s) = event { statsEvents.append(s) }
                if case .nextBreakScheduled = event { isArmed = true }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences(), statistics: yesterdayStats)
        // Sent after every statistics event of the rollover, a wrong second one included.
        #expect(await waitUntil { isArmed })

        // Exactly one event, emitted by the rollover itself rather than by a later mutation.
        #expect(statsEvents.count == 1)
        #expect(statsEvents.last?.breaksSkipped == 0)
        #expect(statsEvents.last?.breaksCompleted == 0)
        #expect(statsEvents.last?.breaksEscaped == 0)
        // The break streak spans days and must survive the rollover.
        #expect(statsEvents.last?.currentStreak == 4)

        coordinator.stop()
        listener.cancel()
    }

    // AppCoordinator starts the coordinator before it attaches its event listener, so the
    // rollover emitted from inside start() has no consumer yet. It survives only because
    // AsyncStream buffers unboundedly by default; a switch to a bounded policy or an early
    // finish() would silently drop the day's first event and leave stale counters on screen.
    @Test @MainActor
    func rolloverEmittedBeforeListenerAttachesIsStillDelivered() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        var yesterdayStats = BreakStatistics(date: yesterday)
        yesterdayStats.breaksSkipped = 2
        yesterdayStats.breaksCompleted = 3

        // Start first, subscribe second -- the production ordering.
        coordinator.start(with: [schedule], preferences: AppPreferences(), statistics: yesterdayStats)

        var statsEvents: [BreakStatistics] = []
        var isArmed = false
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let s) = event { statsEvents.append(s) }
                if case .nextBreakScheduled = event { isArmed = true }
            }
        }
        // Sent after every statistics event of the rollover, a wrong second one included.
        #expect(await waitUntil { isArmed })

        #expect(statsEvents.count == 1)
        #expect(statsEvents.last?.breaksSkipped == 0)
        #expect(statsEvents.last?.breaksCompleted == 0)

        coordinator.stop()
        listener.cancel()
    }

    // refreshDailyRollover(now:) must hand its date to everything it triggers. When the nested
    // scheduleNextBreak re-read the real clock instead, resetDailyIfNeeded fired a second time
    // in the reverse direction -- re-zeroing the counters, rewinding statistics.date, and
    // emitting a second event for one logical rollover.
    @Test @MainActor
    func injectedRolloverDateGovernsTheWholeOperation() async {
        let scheduler = MockScheduler()
        // No next break available, so start() leaves breakTimer nil -- the same shape as a
        // schedule that used up its daily cap, which is the only state that re-arms on rollover.
        scheduler.nextBreakTimeToReturn = nil
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        var statsEvents: [BreakStatistics] = []
        var isArmed = false
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let s) = event { statsEvents.append(s) }
                if case .nextBreakScheduled = event { isArmed = true }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences(),
                          statistics: BreakStatistics(date: Date()))

        // The new day frees the schedule, so the rollover re-arms -- exercising the nested call.
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        coordinator.refreshDailyRollover(now: tomorrow)
        // Sent after every statistics event of the rollover, a wrong second one included.
        #expect(await waitUntil { isArmed })

        // One logical rollover, one event -- not one forwards and one back.
        #expect(statsEvents.count == 1)
        // The injected day stuck rather than being rewound by the nested reschedule.
        #expect(Calendar.current.isDate(statsEvents.last?.date ?? Date(), inSameDayAs: tomorrow))

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func restoredStatisticsFromSameDayAreKept() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        var todayStats = BreakStatistics(date: Date())
        todayStats.breaksSkipped = 2
        todayStats.breaksCompleted = 3

        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences(), statistics: todayStats)
        #expect(await waitUntil { locker.isShowing })
        coordinator.skipActiveBreak()
        #expect(await waitUntil { lastStats?.breaksSkipped == 3 })
        #expect(lastStats?.breaksCompleted == 3)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func escalationTierAndDailyCapResetOnRollover() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(dailyBreakCap: 2, progressiveEnforcement: true)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showCount == 1 })
        #expect(locker.lastEscalationTier == 0)

        // Each reassignment has to precede the call that reschedules, or the coordinator reads
        // the previous, already-elapsed date instead.
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        coordinator.skipActiveBreak()
        #expect(await waitUntil { locker.showCount == 2 })
        #expect(locker.lastEscalationTier == 1)

        // The daily cap of 2 is now used up, so nothing more would fire today.
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        coordinator.skipActiveBreak()
        #expect(coordinator.armedBreakDate == nil)

        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        coordinator.refreshDailyRollover(now: tomorrow)
        #expect(await waitUntil { locker.showCount == 3 })

        // New day: the cap allows breaks again and enforcement starts from the base tier.
        #expect(locker.lastEscalationTier == 0)

        coordinator.stop()
    }

    // A rollover must never arm a break behind a locked screen: the overlay would sit on the
    // lock screen and auto-complete, chaining a whole day of phantom breaks into the stats.
    @Test @MainActor
    func rolloverDoesNotArmBreakWhileScreenLocked() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        // Locking before the first await cancels the armed timer without letting it fire, which
        // leaves the coordinator in the same shape as a schedule that used up its daily cap.
        coordinator.start(with: [schedule], preferences: AppPreferences())
        coordinator.handleScreenLock()

        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        coordinator.refreshDailyRollover(now: tomorrow)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!locker.showOverlayCalled)

        // Unlocking is what resumes the schedule.
        coordinator.handleScreenUnlock()
        #expect(await waitUntil { locker.showOverlayCalled })

        coordinator.stop()
    }

    @Test @MainActor
    func escapeActiveBreakDismissesAndIncrementsEscapeCount() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        var escapedEvents: [BreakEvent] = []
        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .breakEscaped(let e) = event { escapedEvents.append(e) }
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showOverlayCalled })

        coordinator.escapeActiveBreak()
        #expect(await waitUntil { lastStats?.breaksEscaped == 1 })
        #expect(locker.dismissOverlayCalled)
        #expect(escapedEvents.count == 1)
        #expect(lastStats?.weeklyEscapeCount == 1)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func completeActiveBreakDismissesAndIncrementsStreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        var completedEvents: [BreakEvent] = []
        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .breakCompleted(let e) = event { completedEvents.append(e) }
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showOverlayCalled })

        coordinator.completeActiveBreak()
        #expect(await waitUntil { lastStats?.breaksCompleted == 1 })
        #expect(locker.dismissOverlayCalled)
        #expect(completedEvents.count == 1)
        #expect(lastStats?.currentStreak == 1)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func updatePreferencesApplied() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()
        let initial = AppPreferences()
        coordinator.start(with: [schedule], preferences: initial)

        var updated = AppPreferences()
        updated.firmSkipDelay = 30
        updated.pauseMediaDuringBreak = false
        coordinator.updatePreferences(updated)

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        coordinator.stop()
        coordinator.start(with: [schedule], preferences: updated)
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastPreferences?.firmSkipDelay == 30)
        #expect(locker.lastPreferences?.pauseMediaDuringBreak == false)
        coordinator.stop()
    }

    // MARK: - Escalation Tier Tests

    @Test @MainActor
    func tierIncrementsWhenEnforcementEnabled() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(level: .gentle, progressiveEnforcement: true)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showCount == 1 })
        #expect(locker.lastEscalationTier == 0)

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 2 })
        #expect(locker.lastEscalationTier == 1)

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 3 })
        #expect(locker.lastEscalationTier == 2)

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 4 })
        #expect(locker.lastEscalationTier == 3)

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 5 })
        #expect(locker.lastEscalationTier == 4)

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 6 })
        #expect(locker.lastEscalationTier == 5)

        // Cap at 5 (gentle has 6 tiers, index 0-5)
        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 7 })
        #expect(locker.lastEscalationTier == 5)

        coordinator.stop()
    }

    @Test @MainActor
    func tierResetsOnCompletion() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(level: .gentle, breakDuration: 5, progressiveEnforcement: true)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showCount == 1 })

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 2 })

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 3 })
        #expect(locker.lastEscalationTier == 2)

        coordinator.completeActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 4 })
        #expect(locker.lastEscalationTier == 0)

        coordinator.stop()
    }

    @Test @MainActor
    func tierIsZeroWhenEnforcementDisabled() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(level: .gentle, progressiveEnforcement: false)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showCount == 1 })

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 2 })
        #expect(locker.lastEscalationTier == 0)

        coordinator.skipActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        #expect(await waitUntil { locker.showCount == 3 })
        #expect(locker.lastEscalationTier == 0)

        coordinator.stop()
    }

    @Test @MainActor
    func escapeIncrementsEscalationTier() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(level: .strict, breakDuration: 5, progressiveEnforcement: true)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showCount == 1 })
        #expect(locker.lastEscalationTier == 0)

        coordinator.escapeActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        // Escape holds the next break a minute away; re-arm so it opens now with the new tier.
        coordinator.resume()
        #expect(await waitUntil { locker.showCount == 2 })
        #expect(locker.lastEscalationTier == 1)

        coordinator.escapeActiveBreak()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        coordinator.resume()
        #expect(await waitUntil { locker.showCount == 3 })
        #expect(locker.lastEscalationTier == 2)

        coordinator.stop()
    }

    @Test @MainActor
    func tierPerSchedule() async {
        let scheduler = MockScheduler()
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let scheduleA = makeSchedule(level: .gentle, progressiveEnforcement: true)
        let scheduleB = makeSchedule(level: .gentle, progressiveEnforcement: true)

        scheduler.nextBreakTimes[scheduleA.id] = Date().addingTimeInterval(0.05)
        scheduler.nextBreakTimes[scheduleB.id] = Date().addingTimeInterval(100)
        coordinator.start(with: [scheduleA, scheduleB], preferences: AppPreferences())
        #expect(await waitUntil { locker.showCount == 1 })

        #expect(locker.lastEscalationTier == 0)

        scheduler.nextBreakTimes[scheduleA.id] = Date().addingTimeInterval(100)
        scheduler.nextBreakTimes[scheduleB.id] = Date().addingTimeInterval(0.05)
        coordinator.skipActiveBreak()
        #expect(await waitUntil { locker.showCount == 2 })

        #expect(locker.lastEscalationTier == 0)

        coordinator.stop()
    }

    // MARK: - Post-Deferral Polling Tests

    @Test @MainActor
    func breakSkippedAfterScreenSharingDeferral() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(screenSharingActive: true)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: detector, locker: locker,
            deferralPollingInterval: 0.1
        )
        let schedule = makeSchedule()
        let prefs = AppPreferences(
            screenSharingDetectionEnabled: true,
            screenSharingPostDeferral: .skipBreak
        )

        var deferredEvents: [CoordinatorEvent] = []
        var scheduledEvents: [CoordinatorEvent] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .breakDeferred = event { deferredEvents.append(event) }
                if case .nextBreakScheduled = event { scheduledEvents.append(event) }
            }
        }

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { !deferredEvents.isEmpty })
        #expect(!locker.showOverlayCalled)

        let scheduledBefore = scheduledEvents.count
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        detector.contextToReturn = .clear
        #expect(await waitUntil { scheduledEvents.count > scheduledBefore })
        #expect(!locker.showOverlayCalled)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func breakTriggersAfterScreenSharingDeferralClears() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(screenSharingActive: true)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: detector, locker: locker,
            deferralPollingInterval: 0.1
        )
        let schedule = makeSchedule()
        let prefs = AppPreferences(
            screenSharingDetectionEnabled: true,
            screenSharingPostDeferral: .triggerBreak
        )

        var deferredEvents: [CoordinatorEvent] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .breakDeferred = event { deferredEvents.append(event) }
            }
        }

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { !deferredEvents.isEmpty })
        #expect(!locker.showOverlayCalled)

        detector.contextToReturn = .clear
        #expect(await waitUntil { locker.showOverlayCalled })

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func deferralContinuesWhileScreenSharingActive() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(screenSharingActive: true)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: detector, locker: locker,
            deferralPollingInterval: 0.1
        )
        let schedule = makeSchedule()
        let prefs = AppPreferences(screenSharingDetectionEnabled: true)

        var deferredCount = 0
        let listener = Task {
            for await event in coordinator.events {
                if case .breakDeferred = event { deferredCount += 1 }
            }
        }

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { deferredCount >= 2 })
        #expect(!locker.showOverlayCalled)

        coordinator.stop()
        listener.cancel()
    }

    // MARK: - System Sleep/Wake & Screen Lock/Unlock Tests

    @Test @MainActor
    func systemSleepDismissesOverlayAndSkips() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        var skippedEvents: [BreakEvent] = []
        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .breakSkipped(let e) = event { skippedEvents.append(e) }
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.isShowing })

        coordinator.handleSystemSleep()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(locker.dismissOverlayCalled)
        #expect(!locker.isShowing)
        #expect(skippedEvents.isEmpty)
        #expect((lastStats?.breaksSkipped ?? 0) == 0)

        coordinator.stop()
        listener.cancel()
    }

    @Test @MainActor
    func systemSleepCancelsTimerWhenNoOverlay() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        coordinator.start(with: [schedule], preferences: AppPreferences())
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!locker.isShowing)

        coordinator.handleSystemSleep()

        #expect(!locker.dismissOverlayCalled)

        coordinator.stop()
    }

    @Test @MainActor
    func systemWakeReschedulesBreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        coordinator.start(with: [schedule], preferences: AppPreferences())
        coordinator.handleSystemSleep()
        #expect(coordinator.armedBreakDate == nil)
        coordinator.handleSystemWake()
        #expect(coordinator.armedBreakDate != nil)

        coordinator.stop()
    }

    @Test @MainActor
    func screenLockDismissesOverlayAndSkips() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        var skippedEvents: [BreakEvent] = []
        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .breakSkipped(let e) = event { skippedEvents.append(e) }
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.isShowing })

        coordinator.handleScreenLock()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(locker.dismissOverlayCalled)
        #expect(!locker.isShowing)
        #expect(skippedEvents.isEmpty)
        #expect((lastStats?.breaksSkipped ?? 0) == 0)

        coordinator.stop()
        listener.cancel()
    }

    /// The return settles a break a lock or sleep took off screen: taken when the time away
    /// reached its end, back on screen for what is left otherwise (never longer than the break,
    /// even with the clock set back), and never a skip. A wake behind a locked screen settles
    /// nothing, and one after the break is back arms nothing. One right behind the unlock, with the
    /// break still on its way back, must not log it as dropped: a lock then lost the break.
    @Test(arguments: [(6.0, false, 0.0), (1.0, true, 4.0), (-10.0, true, 5.0)]) @MainActor
    func returnSettlesABreakTakenOffScreen(away: TimeInterval, reopens: Bool, longest: TimeInterval) async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let locker = MockLocker()
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: locker)
        defer { coordinator.stop() }
        let log = EventLog(coordinator)
        var stats = BreakStatistics()
        stats.currentStreak = 7
        coordinator.start(with: [makeSchedule(breakDuration: 5)], preferences: AppPreferences(), statistics: stats)
        #expect(await waitUntil { locker.isShowing })
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)

        coordinator.handleScreenLock()
        coordinator.handleSystemSleep()
        let back = (locker.lastShownAt ?? Date()).addingTimeInterval(away)
        coordinator.handleSystemWake(now: back)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!locker.isShowing)
        #expect(log.completed == 0)

        coordinator.handleScreenUnlock(now: back)
        if reopens {
            coordinator.handleSystemWake(now: back)
            #expect(await waitUntil { locker.showCount == 2 })
            #expect((locker.lastDuration ?? 0) > longest - 0.5)
            #expect((locker.lastDuration ?? 9) <= longest)
            #expect(log.completed == 0)
            // Back under the id it first had, so the history log counts one break.
            _ = await waitUntil { log.events.filter { if case .breakStarted = $0 { true } else { false } }.count == 2 }
            let shown = log.events.compactMap { if case .breakStarted(let e) = $0 { e.id } else { nil } }
            #expect(shown.count == 2 && shown.first == shown.last)
            // The second of a wake and unlock pair arms nothing under the break that is back.
            let asked = scheduler.receivedCycleIndices.count
            coordinator.handleSystemWake(now: back)
            #expect(scheduler.receivedCycleIndices.count == asked)
        } else {
            #expect(await waitUntil { log.completed == 1 })
            #expect(log.stats?.currentStreak == 8)
            #expect(locker.showCount == 1)
        }
        #expect(log.skipped == 0)
        #expect(!log.events.contains { if case .breakSkipped = $0 { true } else { false } })
        #expect(!log.events.contains { if case .historyEntry(.break(let r)) = $0 { r.outcome == .dropped } else { false } })
    }

    @Test @MainActor
    func screenLockCancelsTimerWhenNoOverlay() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        coordinator.start(with: [schedule], preferences: AppPreferences())
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!locker.isShowing)

        coordinator.handleScreenLock()

        #expect(!locker.dismissOverlayCalled)

        coordinator.stop()
    }

    @Test @MainActor
    func screenUnlockReschedulesBreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        coordinator.start(with: [schedule], preferences: AppPreferences())
        coordinator.handleScreenLock()
        #expect(coordinator.armedBreakDate == nil)
        coordinator.handleScreenUnlock()
        #expect(coordinator.armedBreakDate != nil)

        coordinator.stop()
    }

    @Test @MainActor
    func systemSleepDuringPauseResumesOnWake() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        var resumeEvent: CoordinatorEvent?
        let listener = Task {
            for await event in coordinator.events {
                if case .scheduleResumed = event { resumeEvent = event }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        coordinator.pause(for: 2)
        coordinator.handleSystemSleep()
        coordinator.handleSystemWake()
        // Still paused: nothing is armed until the pause ends.
        #expect(coordinator.armedBreakDate == nil)
        #expect(await waitUntil { resumeEvent != nil })
        #expect(await waitUntil { coordinator.armedBreakDate != nil })

        coordinator.stop()
        listener.cancel()
    }

    @Test(arguments: ["beforePauseEnd", "afterPauseEnd", "wakeBeforeUnlock"]) @MainActor
    func screenLockDuringPauseResumesOnUnlock(returnAt: String) async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        var resumeEvent: CoordinatorEvent?
        let listener = Task {
            for await event in coordinator.events {
                if case .scheduleResumed = event { resumeEvent = event }
            }
        }

        coordinator.start(with: [schedule], preferences: AppPreferences())
        coordinator.pause(for: 2)
        coordinator.handleScreenLock()
        let later = Date().addingTimeInterval(7200)
        if returnAt == "wakeBeforeUnlock" {
            // A wake behind the lock screen, pause end passed: the unlock settles it.
            coordinator.handleSystemWake(now: later)
            #expect(coordinator.armedBreakDate == nil)
        }
        coordinator.handleScreenUnlock(now: returnAt == "beforePauseEnd" ? Date() : later)
        if returnAt == "beforePauseEnd" {
            #expect(coordinator.armedBreakDate == nil)
        }

        #expect(await waitUntil { resumeEvent != nil })
        #expect(await waitUntil { coordinator.armedBreakDate != nil })

        coordinator.stop()
        listener.cancel()
    }

    // MARK: - Cycle Index Tests

    private func lastCycleIndex(_ scheduler: MockScheduler, for schedule: Schedule) -> Int? {
        scheduler.receivedCycleIndices.last(where: { $0.scheduleID == schedule.id })?.index
    }

    @Test(arguments: ["complete", "skip", "escape"]) @MainActor
    func cycleAdvancesWhenTheBreakEnds(how: String) async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showOverlayCalled })

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        switch how {
        case "complete": coordinator.completeActiveBreak()
        case "skip": coordinator.skipActiveBreak()
        default: coordinator.escapeActiveBreak()
        }

        #expect(lastCycleIndex(scheduler, for: schedule) == 1)
        coordinator.stop()
    }

    @Test @MainActor
    func cycleAdvancesOnIdleCountedBreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(idleDuration: 600)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 300)
        let prefs = AppPreferences(idleDetectionEnabled: true)

        coordinator.start(with: [schedule], preferences: prefs)
        // The armed timer captured its target at start; pushing the mock far out keeps the
        // idle-counted break from re-firing in a tight loop during the wait below.
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        #expect(await waitUntil { lastCycleIndex(scheduler, for: schedule) == 1 })
        #expect(!locker.showOverlayCalled)
        coordinator.stop()
    }

    @Test @MainActor
    func cycleAdvancesOnMenuSkipNextBreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        coordinator.start(with: [schedule], preferences: AppPreferences())
        try? await Task.sleep(for: .milliseconds(50))

        coordinator.skipNextBreak()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(lastCycleIndex(scheduler, for: schedule) == 1)
        coordinator.stop()
    }

    /// Break now (#155) takes the armed slot: the old timer must not open the same break again,
    /// and the slot counts once.
    @Test @MainActor
    func breakNowTakesTheArmedSlotOnce() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.4)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(coordinator.takeNextBreakNow())
        #expect(await waitUntil { locker.isShowing })
        // Past the slot the old timer was armed for.
        try? await Task.sleep(for: .milliseconds(600))
        #expect(locker.showCount == 1)

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let searches = scheduler.receivedCycleIndices.count
        coordinator.completeActiveBreak()
        #expect(await waitUntil { scheduler.receivedCycleIndices.count > searches })
        #expect(lastCycleIndex(scheduler, for: schedule) == 1)
        coordinator.stop()
    }

    /// A schedule eye break (#163, S144) keeps the real slot where it was through Done, Skip and a
    /// lock, counts nothing, and a lock drops it instead of settling it as a taken break. The
    /// scheduler answers `after + 180 s` like the real one, so a slot re-armed from a fresh
    /// interval would move; the 180 s leaves the two minutes the eye break needs before the slot.
    @Test @MainActor
    func scheduleEyeBreakKeepsTheRealSlotAndCountsNothing() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakAfter = { $0.addingTimeInterval(180) }
        let locker = MockLocker()
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: locker,
                                           eyeBreakInterval: 0.1)
        let log = EventLog(coordinator)
        var schedule = makeSchedule()
        schedule.eyeBreaks = true
        coordinator.start(with: [schedule], preferences: AppPreferences())
        defer { coordinator.stop() }
        let slot = coordinator.armedBreakDate
        #expect(slot != nil)

        #expect(await waitUntil { locker.isShowing })
        #expect(locker.lastPomodoroChip?.isEyeBreak == true)
        #expect(locker.lastPomodoroChip?.fromSchedule == true)
        #expect(locker.lastLevel == .gentle)
        #expect(locker.lastDuration == TimeInterval(20))
        coordinator.completeActiveBreak()
        #expect(await waitUntil { locker.showCount == 2 })
        #expect(coordinator.armedBreakDate == slot)
        coordinator.skipActiveBreak()
        #expect(await waitUntil { locker.showCount == 3 })
        #expect(coordinator.armedBreakDate == slot)
        coordinator.handleScreenLock()
        #expect(!locker.isShowing)
        // Away past its 20 s: a kept break would be credited as a taken one here.
        coordinator.handleScreenUnlock(now: Date().addingTimeInterval(30))
        // The lock dropped it: the return arms a fresh wait, it does not bring the break back.
        #expect(await waitUntil { locker.showCount == 4 })
        coordinator.skipActiveBreak()

        // Start, Done, Skip, the unlock and this Skip each arm once; the statistics come before.
        #expect(await waitUntil { log.nextBreaks.count == 5 })
        #expect(log.completed == 0)
        #expect(log.skipped == 0)
        #expect((log.stats?.currentStreak ?? 0) == 0)
        #expect(locker.screenLockRequests == 0)
    }

    /// After an unclean exit no break opens before the guard's `notBefore`, a pressed one included.
    @Test @MainActor
    func breakNowWaitsForTheLaunchGuard() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: locker)
        coordinator.start(with: [makeSchedule(level: .strict)], preferences: AppPreferences(),
                          launchGuard: LaunchGuard(notBefore: Date().addingTimeInterval(600), level: .gentle))
        try? await Task.sleep(for: .milliseconds(50))

        #expect(coordinator.nextBreakNowLevel == nil)
        #expect(!coordinator.takeNextBreakNow())
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!locker.showOverlayCalled)
        coordinator.stop()
    }

    @Test @MainActor
    func cycleAdvancesOnPostDeferralSkip() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(screenSharingActive: true)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: detector, locker: locker,
            deferralPollingInterval: 0.1
        )
        let schedule = makeSchedule()
        let log = EventLog(coordinator)
        let prefs = AppPreferences(
            screenSharingDetectionEnabled: true,
            screenSharingPostDeferral: .skipBreak
        )

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { log.isDeferred })
        #expect(!locker.showOverlayCalled)

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        detector.contextToReturn = .clear
        #expect(await waitUntil { lastCycleIndex(scheduler, for: schedule) == 1 })
        #expect(!locker.showOverlayCalled)
        coordinator.stop()
    }

    @Test @MainActor
    func sleepWithoutOverlayDoesNotAdvanceCycle() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule()

        coordinator.start(with: [schedule], preferences: AppPreferences())
        try? await Task.sleep(for: .milliseconds(50))

        coordinator.handleSystemSleep()
        coordinator.handleSystemWake()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(lastCycleIndex(scheduler, for: schedule) == 0)
        coordinator.stop()
    }

    @Test @MainActor
    func sleepWithOverlayAdvancesExactlyOnce() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.isShowing })

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        coordinator.handleSystemSleep()
        // Sleep alone never reschedules; a wake after the break's end is what lets the mock
        // observe the index. An earlier wake would bring the break back instead.
        coordinator.handleSystemWake(now: Date().addingTimeInterval(60))

        #expect(lastCycleIndex(scheduler, for: schedule) == 1)
        coordinator.stop()
    }

    @Test @MainActor
    func menuSkipDuringOverlayDoesNotDoubleAdvance() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)
        let log = EventLog(coordinator)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.isShowing })

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        coordinator.skipNextBreak()
        // The ignored skip schedules nothing; the break's own end shows the index.
        coordinator.completeActiveBreak()
        #expect(await waitUntil { log.completed == 1 })

        // The pending id was consumed when the overlay triggered, so the menu skip
        // must not advance a second time.
        #expect(lastCycleIndex(scheduler, for: schedule) == 1)
        // Nor count: the break on screen is not the next one.
        #expect(log.skipped == 0)
        coordinator.stop()
    }

    @Test @MainActor
    func rolloverResetsCycleAndRearmsTimer() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showOverlayCalled })

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        coordinator.completeActiveBreak()
        #expect(lastCycleIndex(scheduler, for: schedule) == 1)

        // A timer armed for the 600 s target is still pending; the rollover must reset the
        // cycle and re-arm anyway so the new day's first break is computed from index 0.
        let callsBeforeRollover = scheduler.receivedCycleIndices.count
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        coordinator.refreshDailyRollover(now: tomorrow)

        #expect(scheduler.receivedCycleIndices.count > callsBeforeRollover)
        #expect(lastCycleIndex(scheduler, for: schedule) == 0)
        coordinator.stop()
    }

    /// A slot armed at midnight under a break longer than the interval opened a second break over it.
    @Test @MainActor
    func rolloverDuringABreakArmsNothingUnderIt() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let locker = MockLocker()
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: locker)
        defer { coordinator.stop() }
        let schedule = makeSchedule()
        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.isShowing })

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        coordinator.refreshDailyRollover(now: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        #expect(coordinator.armedBreakDate == nil)

        // The end of the break arms the new day, from the first step of its cycle.
        coordinator.completeActiveBreak()
        #expect(coordinator.armedBreakDate != nil)
        #expect(lastCycleIndex(scheduler, for: schedule) == 0)
    }

    @Test @MainActor
    func rolloverDuringDeferralKeepsThePendingBreak() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(screenSharingActive: true)
        let locker = MockLocker()

        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: detector, locker: locker,
            deferralPollingInterval: 0.1
        )
        let schedule = makeSchedule(breakDuration: 5)
        let log = EventLog(coordinator)
        let prefs = AppPreferences(screenSharingDetectionEnabled: true)

        coordinator.start(with: [schedule], preferences: prefs)
        #expect(await waitUntil { log.isDeferred })
        #expect(!locker.showOverlayCalled)

        // The day turns over while the poll is still waiting for the screen share to end.
        // Re-arming here would cancel the poll and drop the deferred break silently.
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        coordinator.refreshDailyRollover(now: tomorrow)

        detector.contextToReturn = .clear
        #expect(await waitUntil { locker.showOverlayCalled })
        coordinator.stop()
    }

    @Test @MainActor
    func cycleIndicesIndependentPerSchedule() async {
        let scheduler = MockScheduler()
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let scheduleA = makeSchedule(breakDuration: 5)
        let scheduleB = makeSchedule(breakDuration: 5)

        scheduler.nextBreakTimes[scheduleA.id] = Date().addingTimeInterval(0.05)
        scheduler.nextBreakTimes[scheduleB.id] = Date().addingTimeInterval(100)
        coordinator.start(with: [scheduleA, scheduleB], preferences: AppPreferences())
        #expect(await waitUntil { locker.showOverlayCalled })

        scheduler.nextBreakTimes[scheduleA.id] = Date().addingTimeInterval(600)
        coordinator.completeActiveBreak()

        #expect(lastCycleIndex(scheduler, for: scheduleA) == 1)
        #expect(lastCycleIndex(scheduler, for: scheduleB) == 0)
        coordinator.stop()
    }

    @Test @MainActor
    func overlayReceivesNextIntervalLabel() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5, intervalCycle: [
            IntervalStep(duration: 58 * 60, label: "Sitting"),
            IntervalStep(duration: 28 * 60, label: "Standing"),
        ])

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showCount == 1 })
        // During the first break the upcoming work block is the cycle's second entry.
        #expect(locker.lastNextIntervalLabel == "Standing")

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        coordinator.completeActiveBreak()
        #expect(await waitUntil { locker.showCount == 2 })
        #expect(locker.lastNextIntervalLabel == "Sitting")

        coordinator.stop()
    }

    @Test @MainActor
    func overlayLabelNilWithoutCycle() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(breakDuration: 5)

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastNextIntervalLabel == nil)

        coordinator.stop()
    }

    @Test @MainActor
    func repetitionRuleDurationFollowsTracker() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()

        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker)
        let schedule = makeSchedule(
            repetitionRule: RepetitionRule(shortBreakCount: 1, shortBreakDuration: 300, longBreakDuration: 900)
        )

        coordinator.start(with: [schedule], preferences: AppPreferences())
        #expect(await waitUntil { locker.showCount == 1 })
        #expect(locker.lastDuration == 300)

        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        coordinator.completeActiveBreak()
        #expect(await waitUntil { locker.showCount == 2 })
        #expect(locker.lastDuration == 900)

        coordinator.stop()
    }

    @Test @MainActor
    func skipKeepsTheSlotAnchorWhenResetIsOff() async {
        let scheduler = MockScheduler()
        let slot = Date().addingTimeInterval(300)
        scheduler.nextBreakTimeToReturn = slot
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: MockLocker())

        coordinator.start(with: [makeSchedule()], preferences: AppPreferences(resetIntervalOnSkip: false))
        try? await Task.sleep(for: .milliseconds(50))

        coordinator.skipNextBreak()
        try? await Task.sleep(for: .milliseconds(50))

        // The skipped slot, not the moment of the skip, measures the next interval.
        let anchor = scheduler.receivedAfterDates.last ?? .distantPast
        #expect(abs(anchor.timeIntervalSince(slot)) < 5)

        coordinator.stop()
    }

    @Test @MainActor
    func skipRestartsTheIntervalWhenResetIsOn() async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(300)
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: MockLocker())

        coordinator.start(with: [makeSchedule()], preferences: AppPreferences())
        try? await Task.sleep(for: .milliseconds(50))

        // Within the schedule's hours a search from now lands past the slot.
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let skippedAt = Date()
        coordinator.skipNextBreak()
        try? await Task.sleep(for: .milliseconds(50))

        let anchor = scheduler.receivedAfterDates.last ?? .distantPast
        #expect(abs(anchor.timeIntervalSince(skippedAt)) < 5)

        coordinator.stop()
    }

    /// Outside the schedule's hours, or too near their end, every search from now lands on the
    /// same slot. The skip counts, so the break has to go.
    @Test @MainActor
    func skipMovesPastASlotThatNowCannotGetBeyond() async {
        let scheduler = MockScheduler()
        let slot = Date().addingTimeInterval(3600)
        let following = slot.addingTimeInterval(600)
        scheduler.nextBreakAfter = { $0 < slot ? slot : following }
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: MockLocker())

        var scheduled: [Date] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .nextBreakScheduled(let date) = event { scheduled.append(date) }
            }
        }

        coordinator.start(with: [makeSchedule()], preferences: AppPreferences())
        coordinator.skipNextBreak()
        #expect(await waitUntil { scheduled.count >= 2 })
        #expect(scheduled == [slot, following])

        coordinator.stop()
        listener.cancel()
    }
}

@Suite("BreakCoordinator EnforcementState")
@MainActor
struct BreakCoordinatorEnforcementStateTests {

    /// Runs one break on a fresh coordinator and returns the counters it accumulated, which is
    /// what `AppCoordinator.restartCoordinator` captures before tearing the coordinator down.
    private func stateAfterOneBreak(_ schedule: Schedule) async -> EnforcementState {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let locker = MockLocker()
        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: locker
        )
        coordinator.start(with: [schedule], preferences: AppPreferences())
        _ = await waitUntil { locker.isShowing }
        coordinator.completeActiveBreak()
        let state = coordinator.captureEnforcementState()
        coordinator.stop()
        return state
    }

    @Test func dailyCapSurvivesRebuild() async {
        let schedule = makeSchedule(dailyBreakCap: 1)
        let state = await stateAfterOneBreak(schedule)
        #expect(state.dailyBreakCounts[schedule.id] == 1)

        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        rebuilt.start(with: [schedule], preferences: AppPreferences(), restoring: state)

        // The cap check short-circuits before the scheduler is consulted, so an untouched
        // scheduler is the signal that the exhausted cap was carried over.
        #expect(scheduler.receivedCycleIndices.isEmpty)
        rebuilt.stop()
    }

    @Test func repetitionProgressSurvivesEverySchedulePassingThrough() {
        // Every schedule switched off: the coordinator is built with none and must hand the
        // carried short-break position on untouched.
        let id = UUID()
        let coordinator = BreakCoordinator(scheduler: MockScheduler(), detector: MockDetector(), locker: MockLocker())
        coordinator.start(with: [], preferences: AppPreferences(), restoring: EnforcementState(repetitionIndices: [id: 2]))
        #expect(coordinator.captureEnforcementState().repetitionIndices[id] == 2)
        coordinator.stop()
    }

    @Test func dailyCapReArmsWithoutRestore() async {
        let schedule = makeSchedule(dailyBreakCap: 1)

        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        rebuilt.start(with: [schedule], preferences: AppPreferences())

        #expect(!scheduler.receivedCycleIndices.isEmpty)
        rebuilt.stop()
    }

    @Test func cycleIndexSurvivesRebuild() async {
        let schedule = makeSchedule(intervalCycle: [
            IntervalStep(duration: 60, label: "Focus"),
            IntervalStep(duration: 120, label: "Deep"),
        ])
        let state = await stateAfterOneBreak(schedule)
        #expect(state.cycleIndices[schedule.id] == 1)

        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(60)
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        rebuilt.start(with: [schedule], preferences: AppPreferences(), restoring: state)

        #expect(scheduler.receivedCycleIndices.first?.index == 1)
        rebuilt.stop()
    }

    @Test func repetitionIndexSurvivesRebuild() async {
        // `shortBreakCount: 1` is what makes the restore observable: at a restored index of 1 the
        // tracker owes the long break, so the duration handed to the locker differs from the one a
        // tracker starting at 0 would produce.
        let schedule = makeSchedule(repetitionRule: RepetitionRule(
            shortBreakCount: 1, shortBreakDuration: 10, longBreakDuration: 60
        ))
        let state = await stateAfterOneBreak(schedule)
        #expect(state.repetitionIndices[schedule.id] == 1)

        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let locker = MockLocker()
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: locker
        )
        rebuilt.start(with: [schedule], preferences: AppPreferences(), restoring: state)
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastDuration == 60)
        rebuilt.stop()
    }

    /// Arms a slot without letting it fire, which is the state a schedule edit or a Strict
    /// permission flap tears down mid-interval.
    private func stateWithPendingSlot(_ schedule: Schedule, at date: Date) -> EnforcementState {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = date
        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        coordinator.start(with: [schedule], preferences: AppPreferences())
        let state = coordinator.captureEnforcementState()
        coordinator.stop()
        return state
    }

    @Test func pendingSlotSurvivesRebuild() {
        let schedule = makeSchedule()
        let slot = Date().addingTimeInterval(300)
        let state = stateWithPendingSlot(schedule, at: slot)
        #expect(state.pendingBreakDates == [schedule.id: slot])

        let scheduler = MockScheduler()
        // A full interval away, which is what a rebuild would otherwise arm.
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        rebuilt.start(with: [schedule], preferences: AppPreferences(), restoring: state)

        #expect(rebuilt.captureEnforcementState().pendingBreakDates == [schedule.id: slot])
        rebuilt.stop()
    }

    @Test func pendingSlotReArmsFromNowWithoutRestore() {
        let schedule = makeSchedule()
        let fresh = Date().addingTimeInterval(600)

        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = fresh
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        rebuilt.start(with: [schedule], preferences: AppPreferences())

        #expect(rebuilt.captureEnforcementState().pendingBreakDates == [schedule.id: fresh])
        rebuilt.stop()
    }

    @Test func aShorterIntervalBeatsTheCarriedSlot() {
        let schedule = makeSchedule()
        let state = stateWithPendingSlot(schedule, at: Date().addingTimeInterval(300))

        let scheduler = MockScheduler()
        let shortened = Date().addingTimeInterval(60)
        scheduler.nextBreakTimeToReturn = shortened
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        rebuilt.start(with: [schedule], preferences: AppPreferences(), restoring: state)

        #expect(rebuilt.captureEnforcementState().pendingBreakDates == [schedule.id: shortened])
        rebuilt.stop()
    }

    @Test func aCarriedSlotThatHasGoneByIsDropped() {
        let schedule = makeSchedule()
        var state = stateWithPendingSlot(schedule, at: Date().addingTimeInterval(300))
        // Every schedule off over lunch, then back on: the slot the coordinator held is long gone.
        state.pendingBreakDates[schedule.id] = Date().addingTimeInterval(-3600)

        let scheduler = MockScheduler()
        let fresh = Date().addingTimeInterval(600)
        scheduler.nextBreakTimeToReturn = fresh
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        rebuilt.start(with: [schedule], preferences: AppPreferences(), restoring: state)

        #expect(rebuilt.captureEnforcementState().pendingBreakDates == [schedule.id: fresh])
        rebuilt.stop()
    }

    @Test func aDisabledSchedulesSlotSurvivesUntilItIsReEnabled() {
        let toggled = makeSchedule()
        let other = makeSchedule()
        let slot = Date().addingTimeInterval(300)
        let armed = stateWithPendingSlot(toggled, at: slot)

        // A full interval away, which is what any rebuild arms for a schedule with no carried slot.
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)

        // `toggled` switched off: the rebuild only sees `other`, and arms it.
        let withoutToggled = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        withoutToggled.start(with: [other], preferences: AppPreferences(), restoring: armed)
        let whileOff = withoutToggled.captureEnforcementState()
        withoutToggled.stop()

        // Switched back on: the break it was counting down to is still the next one.
        let reEnabled = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        reEnabled.start(with: [toggled, other], preferences: AppPreferences(), restoring: whileOff)

        #expect(reEnabled.captureEnforcementState().pendingBreakDates == [toggled.id: slot])
        reEnabled.stop()
    }

    /// What `AppCoordinator` writes on quit and reads back on launch.
    @Test func enforcementStateRoundTripsThroughJSON() throws {
        let id = UUID()
        let slot = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let state = EnforcementState(dailyBreakCounts: [id: 2], escalationTiers: [id: 1],
                                     cycleIndices: [id: 3], repetitionIndices: [id: 4],
                                     pendingBreakDates: [id: slot])

        let decoded = try JSONDecoder().decode(
            EnforcementState.self, from: JSONEncoder().encode(state)
        )

        #expect(decoded.dailyBreakCounts == [id: 2])
        #expect(decoded.escalationTiers == [id: 1])
        #expect(decoded.cycleIndices == [id: 3])
        #expect(decoded.repetitionIndices == [id: 4])
        #expect(decoded.pendingBreakDates == [id: slot])
    }

    /// The coordinator cannot tell a deleted schedule from a disabled one, so the slot is carried
    /// on as dormant; `AppCoordinator.carriedStateForToday` prunes ids that no longer exist.
    @Test func aCarriedSlotForADeletedScheduleIsNotArmed() {
        let deleted = makeSchedule()
        let state = stateWithPendingSlot(deleted, at: Date().addingTimeInterval(300))
        let remaining = makeSchedule()

        let scheduler = MockScheduler()
        let fresh = Date().addingTimeInterval(600)
        scheduler.nextBreakTimeToReturn = fresh
        let rebuilt = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: MockLocker()
        )
        rebuilt.start(with: [remaining], preferences: AppPreferences(), restoring: state)

        let armed = rebuilt.captureEnforcementState()
        // Only one slot is ever armed: had the deleted schedule's earlier slot won, `remaining`
        // would have no entry at all.
        #expect(armed.pendingBreakDates[remaining.id] == fresh)
        rebuilt.stop()
    }
}

@Suite("BreakCoordinator Postpone")
@MainActor
struct BreakCoordinatorPostponeTests {

    /// Starts a coordinator whose break is already on screen, opened on a clear context. The
    /// scheduler is pushed far out afterwards so nothing but the postponed break can show again.
    private func startWithActiveBreak(
        preferences: AppPreferences = AppPreferences(postponeReturnDelay: 0.2),
        statistics: BreakStatistics = BreakStatistics(),
        restoring state: (Schedule) -> EnforcementState = { _ in EnforcementState() }
    ) async -> (BreakCoordinator, MockScheduler, MockDetector, MockLocker, Schedule) {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(0.05)
        let detector = MockDetector()
        let locker = MockLocker()
        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: detector, locker: locker,
            deferralPollingInterval: 0.05
        )
        let schedule = makeSchedule()
        coordinator.start(with: [schedule], preferences: preferences,
                          statistics: statistics, restoring: state(schedule))
        _ = await waitUntil { locker.isShowing }
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        return (coordinator, scheduler, detector, locker, schedule)
    }

    @Test
    func postponeIsNotASkip() async {
        var stats = BreakStatistics()
        stats.currentStreak = 3
        let (coordinator, _, _, locker, schedule) = await startWithActiveBreak(
            preferences: AppPreferences(postponeReturnDelay: 0.2),
            statistics: stats,
            restoring: { EnforcementState(escalationTiers: [$0.id: 1]) }
        )
        #expect(locker.isShowing)

        var postponedEvents = 0
        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .breakDeferred(.postponed, _) = event { postponedEvents += 1 }
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        let tierBefore = coordinator.captureEnforcementState().escalationTiers[schedule.id]
        coordinator.postponeActiveBreak()
        _ = await waitUntil { postponedEvents >= 1 && lastStats?.breaksDeferred == 1 }

        #expect(locker.dismissOverlayCalled)
        #expect(postponedEvents >= 1)
        #expect(lastStats?.breaksSkipped == 0)
        #expect(lastStats?.currentStreak == 3)
        #expect(lastStats?.breaksDeferred == 1)
        #expect(coordinator.captureEnforcementState().escalationTiers[schedule.id] == tierBefore)

        coordinator.stop()
        listener.cancel()
    }

    @Test
    func postponedBreakWaitsWhileMicActive() async {
        let (coordinator, _, detector, locker, schedule) = await startWithActiveBreak()
        #expect(locker.isShowing)

        detector.contextToReturn = DetectionContext(microphoneActive: true)
        coordinator.postponeActiveBreak()
        locker.showOverlayCalled = false

        try? await Task.sleep(for: .milliseconds(500))
        #expect(!locker.showOverlayCalled)

        let clearedAt = Date()
        detector.contextToReturn = .clear
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect((locker.lastShownAt ?? .distantPast) >= clearedAt.addingTimeInterval(0.2))
        #expect(locker.lastCanPostpone == false)
        #expect(locker.lastDuration == schedule.breakDuration)

        coordinator.stop()
    }

    @Test
    func postponedBreakAnnouncesReturnTimeOnceCallEnds() async {
        let (coordinator, _, detector, _, _) = await startWithActiveBreak(
            preferences: AppPreferences(postponeReturnDelay: 60)
        )
        detector.contextToReturn = DetectionContext(microphoneActive: true)
        coordinator.postponeActiveBreak()

        // Earlier events are buffered; only a date near the return delay is the countdown.
        var returnDates: [Date] = []
        let listener = Task {
            for await event in coordinator.events {
                if case .nextBreakScheduled(let date) = event,
                   date.timeIntervalSinceNow > 30 { returnDates.append(date) }
            }
        }

        try? await Task.sleep(for: .milliseconds(300))
        #expect(returnDates.isEmpty)

        let clearedAt = Date()
        detector.contextToReturn = .clear
        #expect(await waitUntil { !returnDates.isEmpty })
        #expect((returnDates.first ?? .distantPast) >= clearedAt.addingTimeInterval(60))
        #expect((returnDates.first ?? .distantFuture) <= Date().addingTimeInterval(60))
        // Announced once, not on every poll.
        try? await Task.sleep(for: .milliseconds(300))
        #expect(returnDates.count == 1)

        coordinator.stop()
        listener.cancel()
    }

    @Test
    func postponeWaitsOnMicEvenWhenDetectionIgnored() async {
        let prefs = AppPreferences(cameraDetection: .ignore, microphoneDetection: .ignore,
                                   postponeReturnDelay: 0.2)
        let (coordinator, _, detector, locker, _) = await startWithActiveBreak(preferences: prefs)
        #expect(locker.isShowing)

        detector.contextToReturn = DetectionContext(cameraActive: true)
        coordinator.postponeActiveBreak()
        locker.showOverlayCalled = false

        try? await Task.sleep(for: .milliseconds(500))
        #expect(!locker.showOverlayCalled)

        detector.contextToReturn = .clear
        #expect(await waitUntil { locker.showOverlayCalled })

        coordinator.stop()
    }

    @Test
    func returnCountdownRestartsWhenCallResumes() async {
        let (coordinator, _, detector, locker, _) = await startWithActiveBreak(
            preferences: AppPreferences(postponeReturnDelay: 60)
        )
        #expect(locker.isShowing)

        // Earlier events are buffered; only a date near the return delay is the countdown.
        var countdowns: [Date] = []
        var waits = 0
        let listener = Task {
            for await event in coordinator.events {
                if case .nextBreakScheduled(let date) = event,
                   date.timeIntervalSinceNow > 30 { countdowns.append(date) }
                if case .breakDeferred(.postponed, _) = event { waits += 1 }
            }
        }

        coordinator.postponeActiveBreak()
        #expect(await waitUntil { countdowns.count == 1 })

        // The next wait comes from a poll that saw the call.
        let waitsBefore = waits
        detector.contextToReturn = DetectionContext(microphoneActive: true)
        #expect(await waitUntil { waits > waitsBefore })

        let clearedAt = Date()
        detector.contextToReturn = .clear
        #expect(await waitUntil { countdowns.count == 2 })
        #expect((countdowns.last ?? .distantPast) >= clearedAt.addingTimeInterval(60))

        coordinator.stop()
        listener.cancel()
    }

    @Test
    func returnedBreakIsNotCountedTwice() async {
        let (coordinator, _, _, locker, schedule) = await startWithActiveBreak()
        #expect(locker.isShowing)

        coordinator.postponeActiveBreak()
        locker.showOverlayCalled = false
        #expect(await waitUntil { locker.showOverlayCalled })

        let state = coordinator.captureEnforcementState()
        #expect(state.dailyBreakCounts[schedule.id] == 1)
        #expect(state.cycleIndices[schedule.id] == 1)

        coordinator.stop()
    }

    @Test
    func menuSkipDuringPostponeAdvancesCycleOnce() async {
        let (coordinator, _, detector, locker, schedule) = await startWithActiveBreak()
        #expect(locker.isShowing)

        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        detector.contextToReturn = DetectionContext(microphoneActive: true)
        coordinator.postponeActiveBreak()
        coordinator.skipNextBreak()
        _ = await waitUntil { lastStats?.breaksSkipped == 1 }

        #expect(coordinator.captureEnforcementState().cycleIndices[schedule.id] == 1)
        #expect(lastStats?.breaksSkipped == 1)

        locker.showOverlayCalled = false
        detector.contextToReturn = .clear
        try? await Task.sleep(for: .milliseconds(500))
        #expect(!locker.showOverlayCalled)

        coordinator.stop()
        listener.cancel()
    }

    @Test
    func postponeOnlyOncePerBreak() async {
        let (coordinator, _, _, locker, _) = await startWithActiveBreak()
        #expect(locker.isShowing)

        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.postponeActiveBreak()
        locker.showOverlayCalled = false
        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(await waitUntil { lastStats?.breaksDeferred == 1 })

        coordinator.postponeActiveBreak()
        #expect(locker.isShowing)

        coordinator.completeActiveBreak()
        #expect(await waitUntil { lastStats?.breaksCompleted == 1 })
        #expect(lastStats?.breaksDeferred == 1)

        coordinator.stop()
        listener.cancel()
    }

    @Test(arguments: ["screen lock", "sleep"])
    func postponedBreakSurvivesTimeAway(away: String) async {
        let (coordinator, _, _, locker, _) = await startWithActiveBreak()
        #expect(locker.isShowing)

        var lastStats: BreakStatistics?
        let listener = Task {
            for await event in coordinator.events {
                if case .statisticsUpdated(let s) = event { lastStats = s }
            }
        }

        coordinator.postponeActiveBreak()
        if away == "sleep" {
            coordinator.handleSystemSleep()
            coordinator.handleSystemWake()
        } else {
            coordinator.handleScreenLock()
            coordinator.handleScreenUnlock()
        }
        locker.showOverlayCalled = false

        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastCanPostpone == false)
        // The last statistics carry any skip counted on the way.
        coordinator.completeActiveBreak()
        #expect(await waitUntil { lastStats?.breaksCompleted == 1 })
        #expect(lastStats?.breaksSkipped == 0)

        coordinator.stop()
        listener.cancel()
    }

    @Test
    func postponedBreakSurvivesPause() async {
        let (coordinator, _, _, locker, _) = await startWithActiveBreak()
        #expect(locker.isShowing)

        coordinator.postponeActiveBreak()
        coordinator.pause(for: 0.1)
        locker.showOverlayCalled = false

        #expect(await waitUntil { locker.showOverlayCalled })
        #expect(locker.lastCanPostpone == false)

        coordinator.stop()
    }

    @Test
    func menuSkipEndsPostponedBreakForGood() async {
        let (coordinator, _, detector, locker, _) = await startWithActiveBreak()
        #expect(locker.isShowing)

        detector.contextToReturn = DetectionContext(microphoneActive: true)
        coordinator.postponeActiveBreak()
        coordinator.skipNextBreak()
        coordinator.handleScreenLock()
        coordinator.handleScreenUnlock()
        locker.showOverlayCalled = false
        detector.contextToReturn = .clear

        try? await Task.sleep(for: .milliseconds(600))
        #expect(!locker.showOverlayCalled)

        coordinator.stop()
    }

    /// Stands in for `AppCoordinator.restartCoordinator`: the old coordinator's state is
    /// captured, it is stopped, and a fresh one starts from that state with a clear context.
    private func rebuild(
        from old: BreakCoordinator, with schedules: [Schedule]
    ) -> (BreakCoordinator, MockLocker) {
        let state = old.captureEnforcementState()
        old.stop()
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let locker = MockLocker()
        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: MockDetector(), locker: locker,
            deferralPollingInterval: 0.05
        )
        coordinator.start(with: schedules, preferences: AppPreferences(postponeReturnDelay: 0.2),
                          restoring: state)
        return (coordinator, locker)
    }

    @Test
    func postponedBreakSurvivesCoordinatorRebuild() async {
        let (coordinator, _, detector, locker, schedule) = await startWithActiveBreak()
        #expect(locker.isShowing)

        detector.contextToReturn = DetectionContext(microphoneActive: true)
        coordinator.postponeActiveBreak()
        let (rebuilt, newLocker) = rebuild(from: coordinator, with: [schedule])

        #expect(await waitUntil { newLocker.showOverlayCalled })
        #expect(newLocker.lastCanPostpone == false)

        rebuilt.stop()
    }

    @Test
    func postponedBreakWaitsOutDisabledSchedule() async {
        let (coordinator, _, detector, locker, schedule) = await startWithActiveBreak()
        #expect(locker.isShowing)

        detector.contextToReturn = DetectionContext(microphoneActive: true)
        coordinator.postponeActiveBreak()
        let (withoutSchedule, idleLocker) = rebuild(from: coordinator, with: [])
        try? await Task.sleep(for: .milliseconds(400))
        #expect(!idleLocker.showOverlayCalled)

        let (rebuilt, newLocker) = rebuild(from: withoutSchedule, with: [schedule])
        #expect(await waitUntil { newLocker.showOverlayCalled })
        #expect(newLocker.lastCanPostpone == false)

        rebuilt.stop()
    }

    @Test
    func secondRebuildDuringPostponeKeepsDisabledScheduleSlot() async {
        let disabledID = UUID()
        let slot = Date().addingTimeInterval(600)
        let (coordinator, _, detector, locker, schedule) = await startWithActiveBreak(
            restoring: { _ in EnforcementState(pendingBreakDates: [disabledID: slot]) }
        )
        #expect(locker.isShowing)

        detector.contextToReturn = DetectionContext(microphoneActive: true)
        coordinator.postponeActiveBreak()
        let (once, _) = rebuild(from: coordinator, with: [schedule])
        let (twice, _) = rebuild(from: once, with: [schedule])

        #expect(twice.captureEnforcementState().pendingBreakDates[disabledID] == slot)

        twice.stop()
    }

    @Test
    func postponedBreakIsNotSavedAcrossRelaunch() throws {
        let state = EnforcementState(postponedScheduleID: UUID())
        let decoded = try JSONDecoder().decode(
            EnforcementState.self, from: JSONEncoder().encode(state)
        )
        #expect(decoded.postponedScheduleID == nil)
    }
}

@Suite("BreakCoordinator Cues")
@MainActor
struct BreakCoordinatorCueTests {

    private final class EventLog {
        var entries: [String] = []
    }

    /// Holds the context read until the test opens it, so a test can act while the lead stage waits.
    @MainActor
    private final class GatedDetector: ContextDetecting {
        private(set) var isWaiting = false
        private var gate: CheckedContinuation<Void, Never>?
        func currentContext() async -> DetectionContext {
            await withCheckedContinuation {
                gate = $0
                isWaiting = true
            }
            return .clear
        }
        func open() {
            gate?.resume()
            gate = nil
        }
    }

    @MainActor
    private struct Run {
        let coordinator: BreakCoordinator
        let scheduler: MockScheduler
        let locker: MockLocker
        let log: EventLog
        let listener: Task<Void, Never>

        func finish() {
            coordinator.stop()
            listener.cancel()
        }
    }

    /// The lead stage is skipped when its task first runs later than `firesIn - cueLead`, as it
    /// should be. A test about that stage passes `leadMargin`, room for a loaded runner.
    private static let leadMargin: TimeInterval = 3

    private func start(
        preferences: AppPreferences,
        firesIn delay: TimeInterval = 0.5,
        cueLead: TimeInterval = 0.1,
        detector: any ContextDetecting = MockDetector()
    ) -> Run {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(delay)
        let locker = MockLocker()
        let coordinator = BreakCoordinator(
            scheduler: scheduler, detector: detector, locker: locker,
            deferralPollingInterval: 0.05, cueLead: cueLead
        )
        let log = EventLog()
        let listener = Task {
            for await event in coordinator.events {
                switch event {
                case .breakCue(.approaching): log.entries.append("approaching")
                case .breakCue(.started): log.entries.append("startCue")
                case .breakCue(.ended): log.entries.append("ended")
                case .breakStarted: log.entries.append("started")
                case .breakCompleted: log.entries.append("completed")
                case .breakSkipped: log.entries.append("skipped")
                case .breakEscaped: log.entries.append("escaped")
                case .breakDeferred: log.entries.append("deferred")
                default: break
                }
            }
        }
        coordinator.start(with: [makeSchedule()], preferences: preferences)
        return Run(coordinator: coordinator, scheduler: scheduler, locker: locker, log: log, listener: listener)
    }

    /// Waits for the break screen, then pushes the scheduler out so nothing else fires.
    private func waitForBreak(_ run: Run) async {
        #expect(await waitUntil { run.log.entries.contains("started") })
        run.scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
    }

    private func clearContext(idle: TimeInterval = 0, camera: Bool = false) -> MockDetector {
        let detector = MockDetector()
        detector.contextToReturn = DetectionContext(cameraActive: camera, idleDuration: idle)
        return detector
    }

    @Test func endCuePlaysAfterCompletion() async {
        let run = start(preferences: AppPreferences(soundAfterBreak: true))
        await waitForBreak(run)

        run.coordinator.completeActiveBreak()

        #expect(await waitUntil { run.log.entries.contains("ended") })
        #expect(run.log.entries == ["started", "completed", "ended"])
        run.finish()
    }

    @Test func noEndCueForSkipEscapeOrIdleCredit() async {
        let skipped = start(preferences: AppPreferences(soundAfterBreak: true))
        await waitForBreak(skipped)
        skipped.coordinator.skipActiveBreak()
        #expect(await waitUntil { skipped.log.entries.contains("skipped") })
        try? await Task.sleep(for: .milliseconds(50))
        skipped.finish()
        #expect(!skipped.log.entries.contains("ended"))

        let escaped = start(preferences: AppPreferences(soundAfterBreak: true))
        await waitForBreak(escaped)
        escaped.coordinator.escapeActiveBreak()
        #expect(await waitUntil { escaped.log.entries.contains("escaped") })
        try? await Task.sleep(for: .milliseconds(50))
        escaped.finish()
        #expect(!escaped.log.entries.contains("ended"))

        let idle = start(
            preferences: AppPreferences(idleDetectionEnabled: true, soundAfterBreak: true),
            detector: clearContext(idle: 3600)
        )
        #expect(await waitUntil { idle.log.entries.contains("completed") })
        idle.scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        try? await Task.sleep(for: .milliseconds(50))
        idle.finish()
        #expect(!idle.log.entries.contains("ended"))
        #expect(!idle.locker.showOverlayCalled)
    }

    @Test func noCuesWhenPreferencesOff() async {
        let run = start(preferences: AppPreferences())
        await waitForBreak(run)
        run.coordinator.completeActiveBreak()
        #expect(await waitUntil { run.log.entries.contains("completed") })
        try? await Task.sleep(for: .milliseconds(50))
        run.finish()
        #expect(run.log.entries == ["started", "completed"])
    }

    @Test func startCuePlaysRightAfterTheBreakOpens() async {
        let run = start(preferences: AppPreferences(soundAtBreakStart: true))
        await waitForBreak(run)
        #expect(await waitUntil { run.log.entries.contains("startCue") })
        #expect(run.log.entries == ["started", "startCue"])
        run.finish()
    }

    @Test func approachingCueBeforeBreak() async {
        let run = start(preferences: AppPreferences(soundBeforeBreak: true), firesIn: Self.leadMargin)
        await waitForBreak(run)
        #expect(run.log.entries == ["approaching", "started"])
        run.finish()
    }

    @Test func noApproachingCueWhenBreakWillDefer() async {
        let run = start(
            preferences: AppPreferences(cameraDetection: .deferBreak, soundBeforeBreak: true),
            firesIn: Self.leadMargin,
            detector: clearContext(camera: true)
        )
        #expect(await waitUntil { run.log.entries.contains("deferred") })
        run.finish()
        #expect(!run.log.entries.contains("approaching"))
    }

    @Test func noApproachingCueWhenUserIsAway() async {
        let run = start(
            preferences: AppPreferences(soundBeforeBreak: true),
            firesIn: Self.leadMargin,
            detector: clearContext(idle: 0.1)
        )
        await waitForBreak(run)
        #expect(run.log.entries == ["started"])
        run.finish()
    }

    @Test func noApproachingCueWhenLeadIsLongerThanDelay() async {
        let run = start(preferences: AppPreferences(soundBeforeBreak: true), firesIn: 0.1, cueLead: 1)
        await waitForBreak(run)
        #expect(run.log.entries == ["started"])
        run.finish()
    }

    @Test func skipDuringLeadCancelsCue() async {
        let detector = GatedDetector()
        let run = start(preferences: AppPreferences(soundBeforeBreak: true), firesIn: Self.leadMargin, detector: detector)
        #expect(await waitUntil { detector.isWaiting })

        run.scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        run.coordinator.skipNextBreak()
        detector.open()

        try? await Task.sleep(for: .milliseconds(200))
        run.finish()
        #expect(run.log.entries.isEmpty)
    }

    /// `updatePreferences` does not re-arm the timer, so the armed value must not be the one read.
    @Test func soundPreferenceIsReadAtLeadPoint() async {
        let turnedOn = start(preferences: AppPreferences(), firesIn: Self.leadMargin)
        turnedOn.coordinator.updatePreferences(AppPreferences(soundBeforeBreak: true))
        let turnedOff = start(preferences: AppPreferences(soundBeforeBreak: true), firesIn: Self.leadMargin)
        turnedOff.coordinator.updatePreferences(AppPreferences())

        await waitForBreak(turnedOn)
        #expect(turnedOn.log.entries == ["approaching", "started"])
        turnedOn.finish()

        await waitForBreak(turnedOff)
        #expect(turnedOff.log.entries == ["started"])
        turnedOff.finish()
    }
}

@Suite("BreakCoordinator history log")
@MainActor
struct HistoryLogCoordinationTests {
    enum Path { case complete, overlaySkip, panelSkip, pomodoroSkipPhase }

    /// Each counted end sends exactly one break entry, saying how it ended: a path that sends
    /// none or two leaves the log out of step with the day's totals.
    @Test(arguments: [
        (Path.complete, BreakRecord.Outcome.completed, BreakRecord.Via.timer),
        (.overlaySkip, .skipped, .overlaySkip),
        (.panelSkip, .skipped, .panelSkip),
        (.pomodoroSkipPhase, .skipped, .pomodoroSkipPhase),
    ])
    func eachEndLogsOneEntry(path: Path, outcome: BreakRecord.Outcome, via: BreakRecord.Via) async {
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(path == .panelSkip ? 600 : 0.05)
        let detector = MockDetector()
        let locker = MockLocker()
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: detector, locker: locker,
                                           deferralPollingInterval: 0.05)
        defer { coordinator.stop() }
        let log = EventLog(coordinator)
        coordinator.start(with: path == .pomodoroSkipPhase ? [] : [makeSchedule()],
                          preferences: AppPreferences(cameraDetection: .deferBreak, idleDetectionEnabled: false))
        switch path {
        case .complete, .overlaySkip:
            #expect(await waitUntil { locker.isShowing })
            scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
            if path == .complete { coordinator.completeActiveBreak() } else { coordinator.skipActiveBreak() }
        case .panelSkip:
            #expect(await waitUntil { coordinator.armedBreakDate != nil })
            coordinator.skipNextBreak()
        case .pomodoroSkipPhase:
            // The camera holds the break back, so it waits off screen to be skipped.
            detector.contextToReturn = DetectionContext(cameraActive: true)
            coordinator.startPomodoro(PomodoroConfiguration(focus: 60, shortBreak: 60, longBreak: 120, rounds: 4),
                                      level: .gentle, now: Date())
            coordinator.skipPomodoroPhase()
            #expect(await waitUntil { coordinator.pomodoroSession?.phase.isBreak == true })
            coordinator.skipPomodoroPhase()
        }
        #expect(await waitUntil { log.completed + log.skipped == 1 })
        func records() -> [BreakRecord] {
            log.events.compactMap { if case .historyEntry(.break(let r)) = $0 { r } else { nil } }
        }
        #expect(await waitUntil { !records().isEmpty })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(records().count == 1)
        #expect(records().first?.outcome == outcome)
        #expect(records().first?.via == via)
    }

    enum Lifecycle { case pauseResume, pauseThenPomodoro, pomodoroStop }

    /// A pause or session that logs no start or no end makes the stretch analysis count paused
    /// time as work, or drop a session's time: each sends its start and its end, in order.
    @Test(arguments: [
        (Lifecycle.pauseResume, ["paused", "resumed"]),
        (.pauseThenPomodoro, ["paused", "resumed", "pomodoroStarted(breaks)"]),
        (.pomodoroStop, ["pomodoroStarted(breaks)", "pomodoroEnded"]),
    ])
    func lifecycleEntries(path: Lifecycle, expected: [String]) async {
        let begin = Date()
        let scheduler = MockScheduler()
        scheduler.nextBreakTimeToReturn = Date().addingTimeInterval(600)
        let coordinator = BreakCoordinator(scheduler: scheduler, detector: MockDetector(), locker: MockLocker())
        defer { coordinator.stop() }
        let log = EventLog(coordinator)
        coordinator.start(with: [makeSchedule()],
                          preferences: AppPreferences(cameraDetection: .deferBreak, idleDetectionEnabled: false))
        let pomodoro = PomodoroConfiguration(focus: 25 * 60, shortBreak: 5 * 60, longBreak: 15 * 60, rounds: 4)
        switch path {
        case .pauseResume:
            coordinator.pause(for: 600)
            coordinator.resume()
        case .pauseThenPomodoro:
            coordinator.pause(for: 600)
            coordinator.startPomodoro(pomodoro, level: .gentle, now: Date())
        case .pomodoroStop:
            coordinator.startPomodoro(pomodoro, level: .gentle, now: Date())
            coordinator.stopPomodoro()
        }
        func lifecycle() -> [(String, Date)] {
            log.events.compactMap {
                switch $0 {
                case .historyEntry(.paused(let at, _)): ("paused", at)
                case .historyEntry(.resumed(let at)): ("resumed", at)
                case .historyEntry(.pomodoroStarted(let at, let cover)): ("pomodoroStarted(\(cover.map(\.rawValue) ?? "nil"))", at)
                case .historyEntry(.pomodoroEnded(let at)): ("pomodoroEnded", at)
                default: nil
                }
            }
        }
        #expect(await waitUntil { lifecycle().count >= expected.count })
        try? await Task.sleep(for: .milliseconds(50))
        let end = Date()
        #expect(lifecycle().map(\.0) == expected)
        #expect(lifecycle().allSatisfy { $0.1 >= begin.addingTimeInterval(-1) && $0.1 <= end })
    }
}
