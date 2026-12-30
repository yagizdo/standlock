import Foundation
import StandLockCore
import Scheduling
import Detection
import Locking

/// Per-schedule counters that have to outlive a coordinator rebuild. Editing a schedule tears
/// the coordinator down and builds a new one, and every counter here lives on the instance: a
/// fresh one re-arms `dailyBreakCap` from zero, sends `intervalCycle` back to its first entry,
/// drops progressive enforcement to the base tier and forgets how far into the short-break run
/// the user was. A day change still clears all of it, in `rolloverIfNeeded`. Codable so it can
/// also outlive a quit: relaunching otherwise hands the user all of the above for free.
public struct EnforcementState: Codable, Sendable {
    public var dailyBreakCounts: [UUID: Int]
    public var escalationTiers: [UUID: Int]
    public var cycleIndices: [UUID: Int]
    public var repetitionIndices: [UUID: Int]
    /// Slots the outgoing coordinator was counting down to, by schedule. The interval is
    /// measured from whenever the rebuilt coordinator starts, so without this any restart -- a
    /// schedule edit, a Strict permission reading that flaps -- pushes the break out by however
    /// far into the interval the user already was. Keyed by schedule because the slot decides
    /// which break fires, and because a disabled schedule's slot has to wait out the rebuilds
    /// that exclude it: switching a schedule off and on again must not buy a fresh interval.
    public var pendingBreakDates: [UUID: Date]
    /// The schedule whose break was postponed and is still owed. Carried across a rebuild so a
    /// schedule edit during the wait cannot drop the break, but left out of `CodingKeys`: a
    /// postponed break does not survive a quit.
    public var postponedScheduleID: UUID?
    /// That break as it was postponed, so its return keeps its id in the history log. Not
    /// stored either.
    public var postponedBreak: BreakEvent?

    private enum CodingKeys: String, CodingKey {
        case dailyBreakCounts, escalationTiers, cycleIndices, repetitionIndices, pendingBreakDates
    }

    public init(dailyBreakCounts: [UUID: Int] = [:], escalationTiers: [UUID: Int] = [:],
                cycleIndices: [UUID: Int] = [:], repetitionIndices: [UUID: Int] = [:],
                pendingBreakDates: [UUID: Date] = [:], postponedScheduleID: UUID? = nil,
                postponedBreak: BreakEvent? = nil) {
        self.dailyBreakCounts = dailyBreakCounts
        self.escalationTiers = escalationTiers
        self.cycleIndices = cycleIndices
        self.repetitionIndices = repetitionIndices
        self.pendingBreakDates = pendingBreakDates
        self.postponedScheduleID = postponedScheduleID
        self.postponedBreak = postponedBreak
    }
}

/// A break no schedule owns: a Pomodoro break, later "take a break now". It runs the same idle
/// check, deferral, counting and overlay as a schedule break, at the base tier of `level`.
public struct ExternalBreak: Sendable, Equatable {
    public var duration: TimeInterval
    public var level: DisciplineLevel
    public var chip: PomodoroChip?

    public init(duration: TimeInterval, level: DisciplineLevel, chip: PomodoroChip? = nil) {
        self.duration = duration
        self.level = level
        self.chip = chip
    }
}

/// Who a break belongs to, so Done, Skip, Escape and Postpone work without a schedule.
private enum BreakSource {
    case schedule(Schedule)
    case external(ExternalBreak)

    var schedule: Schedule? {
        if case .schedule(let schedule) = self { return schedule }
        return nil
    }
}

/// A break taken off screen by a lock or sleep, with what it needs to come back as it was.
private struct InterruptedBreak {
    let event: BreakEvent
    let source: BreakSource
    let canPostpone: Bool
    let launchGuard: LaunchGuard?
}

@MainActor
public final class BreakCoordinator {
    private let scheduler: any SchedulingEngine
    private let detector: any ContextDetecting
    private let locker: any LockPresenting
    private let idleReadings: () -> IdleReadings
    private let uptime: () -> TimeInterval

    private var activeSchedules: [Schedule] = []
    private var preferences: AppPreferences = AppPreferences()
    private var repetitionTrackers: [UUID: RepetitionTracker] = [:]
    private var breakTimer: Task<Void, Never>?
    private var isPaused: Bool = false
    /// Set while the screen is locked or the machine is asleep. Distinct from `isPaused`, which
    /// is the user-facing pause; suspension only blocks work being started behind a dark screen.
    private var isSuspended: Bool = false
    /// When the first of sleep or lock arrived; a session's catch-up measures time away from it.
    private var suspendedAt: Date?
    private var breakStartedAtUptime: TimeInterval = 0
    /// Every break that comes on screen is set here (`presentBreak`) and every end clears it, so
    /// the marker below sees all of them, whatever the source.
    private var currentBreak: BreakEvent? {
        didSet {
            guard (oldValue == nil) != (currentBreak == nil) else { return }
            onBreakOnScreenChanged?(currentBreak?.scheduledAt)
        }
    }
    /// Told when a break comes on screen (its start) and when it leaves (nil). The app keeps the
    /// date on disk, so a launch can tell the last run died with a break up (`UncleanExit`).
    public var onBreakOnScreenChanged: ((Date?) -> Void)?
    /// The first break after an unclean exit waits for `notBefore` and opens at `level`. Nil once
    /// that break has opened; a rebuild reads it back and hands it on.
    public private(set) var launchGuard: LaunchGuard?
    private var currentSource: BreakSource?
    private var currentSchedule: Schedule? { currentSource?.schedule }
    /// A break may be postponed once; the one that comes back after the call cannot be again.
    private var activeBreakCanPostpone = false
    /// The launch guard the break on screen opened under, so a lock cannot cost it its softening.
    private var activeBreakGuard: LaunchGuard?
    /// A schedule break a lock or sleep took off screen. The return settles it
    /// (`settleInterruptedBreak`); until it is counted, dropped or back on screen it stays here,
    /// so a second return or a lock in between repeats the same decision.
    private var interruptedBreak: InterruptedBreak?
    /// Counts the returns that settled `interruptedBreak`. A wake right behind the unlock starts a
    /// second one, and the first, cancelled by it, must leave the break alone.
    private var returnAttempt = 0
    /// Between the lock and the unlock notification. Sleep does not set it: a Mac that sleeps
    /// without a password wakes to an open screen.
    private var isScreenLocked = false
    /// The break owed after a postpone, until it returns. The wait itself lives in `breakTimer`,
    /// which lock, sleep and pause cancel; this is what lets them start it again.
    private var postponedSchedule: Schedule?
    /// The external break owed after a postpone. Not carried across a rebuild: a session's
    /// restore reopens its break from the saved phase.
    private var postponedExternal: ExternalBreak?
    /// The break behind `postponedSchedule` or `postponedExternal`, read only while one of them is
    /// set: its return keeps its id, so the history log counts one due break.
    private var postponedEvent: BreakEvent?
    /// The first of a lock or sleep, until the unlock: a wake behind the lock screen is not a return.
    private var awayStart: Date?
    /// A running Pomodoro session. While it exists the schedules arm nothing: its phase timer
    /// holds `breakTimer`, so the two can never both fire.
    private var pomodoro: PomodoroSession?
    /// Picked by the app at session start (S87); a session break uses its base tier.
    private var pomodoroLevel: DisciplineLevel = .gentle
    /// The session's break has used its one postpone. Kept apart from `activeBreakCanPostpone`
    /// because a lock takes the break off screen and the return opens it afresh.
    private var pomodoroBreakPostponed = false
    /// What a rebuild or a quit carries on. A focus cover that is waiting (deferred, postponed)
    /// has not run: it is handed on owed in full from now, as `beginSuspension` does, because
    /// restore keeps a cover's end and a stale one would shorten or credit it.
    public var pomodoroSession: PomodoroSession? {
        guard var session = pomodoro, session.configuration.cover == .focus, session.isCovered,
              currentBreak == nil, !locker.isShowing else { return pomodoro }
        session.phaseEnd = Date().addingTimeInterval(postponedExternal?.duration ?? session.duration(of: session.phase))
        return session
    }
    /// The slot the next `.nextBreakScheduled` reports. The app reads it when a session ends:
    /// that event is handled a run loop turn later.
    public var armedBreakDate: Date? { pendingBreakDate }
    private var statistics: BreakStatistics = BreakStatistics()
    private var dailyBreakCounts: [UUID: Int] = [:]
    private var escalationTiers: [UUID: Int] = [:]
    private var cycleIndices: [UUID: Int] = [:]
    /// Which schedule the armed break timer targets. A menu skip of a not-yet-fired break has
    /// to advance that schedule's cycle; cleared whenever the timer is cancelled or the break
    /// becomes active, so a slot can never advance twice.
    private var pendingBreakScheduleID: UUID?
    /// When the pending slot is due. Kept so a skip that is not allowed to reset the interval
    /// can measure the next one from the slot it skipped instead of from the moment of the skip.
    private var pendingBreakDate: Date?
    /// True only while the deferral poll loop owns `breakTimer`. That loop is suspended between
    /// polls, so anything that re-arms the timer cancels it and drops the deferred break.
    private var isDeferringBreak = false
    /// Set while a break that ended with nobody at the Mac waits for their return (#154). The
    /// wait lives in `breakTimer`, so whatever cancels that timer and clears the slot ends it.
    private var isWaitingForUser = false {
        didSet {
            guard oldValue != isWaitingForUser else { return }
            eventContinuation.yield(.waitingForUser(isWaitingForUser))
        }
    }
    /// A slot carried in from the coordinator this one replaces, consumed by the first
    /// `scheduleNextBreak` after `start`. Kept apart from `pendingBreakDate` so it can re-arm
    /// once and only once: a slot left in play would pin every later break to the same date.
    private var restoredPendingBreaks: [UUID: Date] = [:]
    /// The slot a pause interrupted and the time it had left, given back on resume: a pause just
    /// before a break must not buy a whole new interval. Dropped by time away and by a session.
    private var pausedSlot: (id: UUID, remaining: TimeInterval)?
    /// When the pause ends. Kept across a lock or sleep, which cancel its timer: the return re-arms it.
    private var pauseEnd: Date?
    /// Carried slots of schedules this coordinator was not given, handed on untouched by
    /// `captureEnforcementState` so they are still there when the schedule is switched back on.
    private var dormantPendingBreaks: [UUID: Date] = [:]
    /// A carried postponed break whose schedule this coordinator was not given, handed on the
    /// same way as `dormantPendingBreaks`.
    private var dormantPostponedScheduleID: UUID?
    /// Carried short-break positions of schedules this coordinator was not given, handed on the
    /// same way: with every schedule off the coordinator still runs, for a Pomodoro session.
    private var dormantRepetitionIndices: [UUID: Int] = [:]
    public var exercises: [Exercise] = []

    /// Floor between a skip and the break it schedules, for the case where the anchored slot
    /// has already gone by.
    private static let minimumLeadTime: TimeInterval = 60

    private let deferralPollingInterval: TimeInterval
    /// How often a wait for the user reads the idle counters.
    private let returnPollingInterval: TimeInterval
    /// How long before a break `.breakCue(.approaching)` plays.
    private let cueLead: TimeInterval
    /// Time from arming an open focus to its eye break; shorter only in tests.
    private let eyeBreakInterval: TimeInterval
    private let eventContinuation: AsyncStream<CoordinatorEvent>.Continuation
    public nonisolated let events: AsyncStream<CoordinatorEvent>

    public init(scheduler: any SchedulingEngine, detector: any ContextDetecting,
                locker: any LockPresenting, deferralPollingInterval: TimeInterval = 10,
                cueLead: TimeInterval = 60,
                idleReadings: @escaping () -> IdleReadings = { IdleDetector().idleReadings() },
                uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                returnPollingInterval: TimeInterval = 2,
                eyeBreakInterval: TimeInterval = PomodoroSession.eyeBreakInterval) {
        var continuation: AsyncStream<CoordinatorEvent>.Continuation!
        self.events = AsyncStream { continuation = $0 }
        self.eventContinuation = continuation
        self.scheduler = scheduler
        self.detector = detector
        self.locker = locker
        self.deferralPollingInterval = deferralPollingInterval
        self.cueLead = cueLead
        self.idleReadings = idleReadings
        self.uptime = uptime
        self.returnPollingInterval = returnPollingInterval
        self.eyeBreakInterval = eyeBreakInterval
    }

    /// Pass previously persisted `statistics` so a relaunch during the day keeps today's
    /// counters instead of restarting them from zero.
    public func start(with schedules: [Schedule], preferences: AppPreferences,
                      statistics: BreakStatistics = BreakStatistics(),
                      restoring state: EnforcementState = EnforcementState(),
                      pomodoro carried: (session: PomodoroSession, level: DisciplineLevel)? = nil,
                      launchGuard: LaunchGuard? = nil) {
        // First: the carried session below reopens its covered phase through the guard.
        self.launchGuard = launchGuard
        self.activeSchedules = schedules
        self.preferences = preferences
        self.statistics = statistics
        dailyBreakCounts = state.dailyBreakCounts
        escalationTiers = state.escalationTiers
        cycleIndices = state.cycleIndices
        for schedule in schedules {
            if let rule = schedule.repetitionRule {
                repetitionTrackers[schedule.id] = RepetitionTracker(
                    rule: rule, currentBreakIndex: state.repetitionIndices[schedule.id] ?? 0
                )
            }
        }
        dormantRepetitionIndices = state.repetitionIndices.filter { repetitionTrackers[$0.key] == nil }
        restoredPendingBreaks = state.pendingBreakDates
        if let carried {
            // A rebuild during a session: the schedules start fresh after it (S88), so only the
            // slots of schedules not running now are kept. Arming them first would move the
            // progress anchor twice.
            let active = Set(schedules.map(\.id))
            dormantPendingBreaks.merge(restoredPendingBreaks.filter { !active.contains($0.key) && $0.value > Date() }) { kept, _ in kept }
            restoredPendingBreaks = [:]
            restorePomodoro(carried.session, level: carried.level)
            return
        }
        if let id = state.postponedScheduleID {
            if let schedule = schedules.first(where: { $0.id == id && $0.isEnabled }) {
                postponedSchedule = schedule
                postponedEvent = state.postponedBreak
                eventContinuation.yield(.breakDeferred(.postponed, nextAttempt: Date().addingTimeInterval(deferralPollingInterval)))
            } else {
                dormantPostponedScheduleID = id
            }
        }
        rearm()
    }

    /// Read this before `stop()`, which clears `escalationTiers` on its way out.
    public func captureEnforcementState() -> EnforcementState {
        // A restored postponed break skips `scheduleNextBreak`, so restored slots can still be unconsumed.
        var pendingBreakDates = dormantPendingBreaks.merging(restoredPendingBreaks) { current, _ in current }
        if let id = pendingBreakScheduleID, let date = pendingBreakDate {
            pendingBreakDates[id] = date
        }
        // A rebuild during a pause re-applies the pause, which takes this slot's time left again.
        if let slot = pausedSlot, let date = pausedSlotDate() {
            pendingBreakDates[slot.id] = date
        }
        return EnforcementState(
            dailyBreakCounts: dailyBreakCounts,
            escalationTiers: escalationTiers,
            cycleIndices: cycleIndices,
            repetitionIndices: dormantRepetitionIndices.merging(repetitionTrackers.mapValues(\.currentBreakIndex)) { _, live in live },
            pendingBreakDates: pendingBreakDates,
            postponedScheduleID: postponedSchedule?.id ?? dormantPostponedScheduleID,
            postponedBreak: postponedSchedule == nil ? nil : postponedEvent
        )
    }

    public func stop() {
        breakTimer?.cancel()
        breakTimer = nil
        clearPendingBreak()
        postponedSchedule = nil
        postponedExternal = nil
        interruptedBreak = nil
        pomodoro = nil
        if locker.isShowing { locker.dismissOverlay() }
        currentBreak = nil
        currentSource = nil
        escalationTiers.removeAll()
    }

    /// Ignored while a Pomodoro session runs: stop the session instead.
    public func pause(for duration: TimeInterval) {
        // Pause and the phase timer share `breakTimer`; a session is stopped, not paused.
        guard pomodoro == nil else { return }
        breakTimer?.cancel()
        breakTimer = nil
        if let id = pendingBreakScheduleID, let date = pendingBreakDate {
            pausedSlot = (id, date.timeIntervalSinceNow)
        }
        clearPendingBreak()
        isPaused = true
        let now = Date()
        let until = now.addingTimeInterval(duration)
        pauseEnd = until
        eventContinuation.yield(.schedulePaused(until: until))
        eventContinuation.yield(.historyEntry(.paused(now, until: until)))
        armPauseEnd(at: until)
    }

    private func armPauseEnd(at end: Date) {
        breakTimer?.cancel()
        breakTimer = Task {
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            resume()
        }
    }

    /// The paused slot moved by the pause's length, at least a minute out. Nil once that lands
    /// outside the schedule's hours: the slot came from inside them, the shifted date may not.
    private func pausedSlotDate() -> Date? {
        guard let slot = pausedSlot,
              let schedule = activeSchedules.first(where: { $0.id == slot.id }) else { return nil }
        let date = Date().addingTimeInterval(max(slot.remaining, Self.minimumLeadTime))
        return scheduler.isWithinActiveWindow(schedule, at: date) ? date : nil
    }

    public func resume() {
        let wasPaused = isPaused
        isPaused = false
        pauseEnd = nil
        if let slot = pausedSlot, let date = pausedSlotDate() {
            restoredPendingBreaks[slot.id] = date
        }
        pausedSlot = nil
        eventContinuation.yield(.scheduleResumed)
        if wasPaused { eventContinuation.yield(.historyEntry(.resumed(Date()))) }
        rearm()
    }

    /// Rolls the daily counters over when the calendar day has changed. Safe to call often --
    /// it is a no-op while the recorded day is still the current one.
    public func refreshDailyRollover(now: Date = Date()) {
        guard rolloverIfNeeded(now: now) else { return }
        // Re-arm on every rollover: a schedule that exhausted its daily cap left no timer
        // behind, and a timer armed before midnight was computed from the old day's cycle
        // index -- the new day's first break must come from index 0 (scheduleNextBreak
        // cancels any pending timer itself). Nothing may be armed behind a locked or
        // sleeping screen, while paused the timer holds the resume task, and re-arming
        // during a deferral would cancel the poll loop and lose the deferred break. A wait for
        // the user must not end at midnight: that starts the interval while they are away. A break on
        // screen re-arms at its end; a slot armed under it would open a second break over it.
        if currentBreak == nil && !isPaused && !isSuspended && !isDeferringBreak && !isWaitingForUser {
            scheduleNextBreak(now: now)
        }
    }

    @discardableResult
    private func rolloverIfNeeded(now: Date = Date()) -> Bool {
        guard statistics.resetDailyIfNeeded(currentDate: now) else { return false }
        statistics.resetWeeklyIfNeeded(currentDate: now)
        dailyBreakCounts.removeAll()
        // Progressive enforcement escalates within a day; a new day starts from the base tier.
        escalationTiers.removeAll()
        // Every day starts the interval cycle from its first entry.
        cycleIndices.removeAll()
        eventContinuation.yield(.statisticsUpdated(statistics))
        return true
    }

    private func updateStatistics(_ mutate: (inout BreakStatistics) -> Void) {
        rolloverIfNeeded()
        mutate(&statistics)
        eventContinuation.yield(.statisticsUpdated(statistics))
    }

    public func handleSystemSleep(now: Date = Date()) {
        beginSuspension(now: now)
    }

    public func handleSystemWake(now: Date = Date()) {
        endSuspension(now: now)
    }

    public func handleScreenLock(now: Date = Date()) {
        isScreenLocked = true
        beginSuspension(now: now)
    }

    public func handleScreenUnlock(now: Date = Date()) {
        isScreenLocked = false
        endSuspension(now: now)
    }

    private func beginSuspension(now: Date) {
        isSuspended = true
        // Time away is rest: the return starts a fresh interval, paused or not.
        pausedSlot = nil
        // A covered phase that is waiting (deferred, postponed) has not run yet: it is owed in
        // full from here, so only time away can credit it.
        if suspendedAt == nil, var session = pomodoro, session.isCovered, !locker.isShowing {
            session.phaseEnd = now.addingTimeInterval(postponedExternal?.duration ?? session.duration(of: session.phase))
            pomodoro = session
        }
        suspendedAt = suspendedAt ?? now
        awayStart = awayStart ?? now
        cancelAndDismissIfShowing()
    }

    /// Wake and unlock often both arrive; a session catches up on the first only.
    private func endSuspension(now: Date) {
        isSuspended = false
        let awayFrom = suspendedAt
        suspendedAt = nil
        if !isScreenLocked, let start = awayStart {
            awayStart = nil
            eventContinuation.yield(.historyEntry(.away(start: start, end: now)))
        }
        // The second of a wake and unlock pair, with the break already back: nothing to arm.
        guard currentBreak == nil else { return }
        // Only to an open screen: a wake can arrive before the unlock, and a break must not
        // come back behind the lock screen. That wake takes the path below, as it always has.
        if let interrupted = interruptedBreak, !isScreenLocked {
            settleInterruptedBreak(interrupted, at: now)
        } else if pomodoro != nil {
            guard let awayFrom else { return }
            catchUpPomodoro(awayFrom: awayFrom, to: now)
        } else if isPaused {
            // A pause ended behind the lock screen would arm the schedule there: the unlock settles it.
            guard !isScreenLocked else { return }
            // Every return re-arms the cancelled timer or resumes, so a pause never outlives its end.
            if let pauseEnd, pauseEnd > now {
                armPauseEnd(at: pauseEnd)
            } else {
                resume()
            }
        } else {
            rearm()
        }
    }

    private func cancelAndDismissIfShowing() {
        breakTimer?.cancel()
        breakTimer = nil
        clearPendingBreak()
        if locker.isShowing {
            locker.dismissOverlay()
            // Not a skip: the return decides. A session's break is settled by `catchUpPomodoro`.
            let isSessionBreak = currentSource?.schedule == nil && pomodoro != nil
            if let event = currentBreak, isEyeBreak(currentSource) {
                // Dropped, not kept, and first: with no session an eye break would otherwise be kept
                // and counted as a taken break on the return. The return arms a fresh 20 min. Nothing
                // reopens it, so the app clears its break state here or the panel reports a break.
                eventContinuation.yield(.breakInterrupted(event))
            } else if let event = currentBreak, let source = currentSource, !isSessionBreak {
                interruptedBreak = InterruptedBreak(event: event, source: source, canPostpone: activeBreakCanPostpone,
                                                    launchGuard: activeBreakGuard)
                eventContinuation.yield(.breakInterrupted(event))
            }
            currentBreak = nil
            currentSource = nil
        }
    }

    /// Time away is rest for a schedule break as it is for a session's: a break whose end the
    /// return has passed counts once, as taken, with no overlay; one with time left comes back
    /// for the rest. Its end never moves, so locking again only shortens what comes back.
    private func settleInterruptedBreak(_ interrupted: InterruptedBreak, at now: Date) {
        returnAttempt += 1
        let attempt = returnAttempt
        let event = interrupted.event
        // A later day has its own counters; the break belongs to neither.
        guard Calendar.current.isDate(event.scheduledAt, inSameDayAs: now) else {
            interruptedBreak = nil
            logBreak(.dropped, via: .settledAfterAway, event, shown: true, at: now)
            rearm()
            return
        }
        // Never longer than the break was: a clock set back while away must not stretch it.
        let remaining = min(event.duration, event.scheduledAt.addingTimeInterval(event.duration).timeIntervalSince(now))
        guard remaining > 0 else {
            interruptedBreak = nil
            recordTakenBreak(interrupted.source)
            eventContinuation.yield(.breakCompleted(event))
            countCompletedBreak()
            logBreak(.completed, via: .settledAfterAway, event, shown: true, at: now)
            afterBreak(interrupted.source)
            return
        }
        // A wake behind the lock screen may have armed the next break already.
        breakTimer?.cancel()
        clearPendingBreak()
        // Keeps `refreshDailyRollover` from re-arming over the context read, as for a postpone.
        isDeferringBreak = true
        breakTimer = Task {
            let context = await self.detector.currentContext()
            guard !Task.isCancelled else {
                // A lock or sleep keeps the break for the next return, and a later return has it
                // already. A skip, a pause or a new schedule that cancelled this one drops it.
                if !self.isSuspended, attempt == self.returnAttempt {
                    self.interruptedBreak = nil
                    self.logBreak(.dropped, via: .settledAfterAway, event, shown: true)
                }
                return
            }
            self.clearPendingBreak()
            self.interruptedBreak = nil
            self.launchGuard = interrupted.launchGuard ?? self.launchGuard
            self.presentBreak(for: interrupted.source, context: context, canPostpone: interrupted.canPostpone,
                              returning: event, remaining: remaining)
        }
    }

    /// The level the armed break would open at if Break now pulled it forward (#155); nil when
    /// there is none to pull. The schedules arrive gated, so Strict without its permissions is Firm.
    public var nextBreakNowLevel: DisciplineLevel? {
        guard let schedule = breakNowSchedule() else { return nil }
        return launchGuard?.level ?? schedule.disciplineLevel
    }

    /// Opens the armed schedule break now: same schedule, tier, duration and count, so the next
    /// interval runs from its end. False when there is none, so a stale button does nothing.
    @discardableResult
    public func takeNextBreakNow() -> Bool {
        guard let schedule = breakNowSchedule() else { return false }
        breakTimer?.cancel()
        let slot = pendingBreakDate
        // The slot stays pending over the context read, so a menu skip in between still concludes
        // it; the flag keeps `refreshDailyRollover` from re-arming over the read.
        isDeferringBreak = true
        breakTimer = Task {
            let context = await self.detector.currentContext()
            guard !Task.isCancelled else { return }
            await self.triggerBreak(for: .schedule(schedule), context: context, slotAt: slot, isBreakNow: true)
        }
        return true
    }

    /// Only a slot armed for today inside the schedule's hours: a pause, a session, a postpone
    /// wait, a wait for the user and a break on its way back hold no pending slot, and the guards
    /// below cover the rest. Pulling a later day's break into today would count it on the wrong day.
    /// After an unclean exit the guard's window stays break-free, pressed or not.
    private func breakNowSchedule(now: Date = Date()) -> Schedule? {
        guard currentBreak == nil, pomodoro == nil, !isPaused, !isSuspended,
              launchGuard.map({ $0.notBefore <= now }) ?? true,
              let id = pendingBreakScheduleID, let date = pendingBreakDate,
              Calendar.current.isDate(date, inSameDayAs: now),
              let schedule = activeSchedules.first(where: { $0.id == id && $0.isEnabled }),
              scheduler.isWithinActiveWindow(schedule, at: now) else { return nil }
        return schedule
    }

    /// Ignored while a Pomodoro session runs: use `skipPomodoroPhase()`. Ignored with a break
    /// on screen too: that break is not the next one, and it has its own Skip.
    public func skipNextBreak() {
        guard pomodoro == nil, currentBreak == nil else { return }
        // No break is armed during a wait, so there is none to skip: the click only shows the
        // user is back.
        if isWaitingForUser {
            userIsPresent()
            return
        }
        breakTimer?.cancel()
        breakTimer = nil
        if let id = pendingBreakScheduleID {
            cycleIndices[id, default: 0] += 1
        }
        let skipped = armedBreakEvent()
        let anchor = skipAnchor(slot: pendingBreakDate)
        clearPendingBreak()
        postponedSchedule = nil
        countSkippedBreak()
        if let skipped { logBreak(.skipped, via: .panelSkip, skipped, shown: false) }
        scheduleNextBreak(searchFrom: anchor)
    }

    /// The break a menu bar Skip ends, for the history log: the postponed one, else the armed
    /// slot's. Nil with neither, as with every schedule off.
    private func armedBreakEvent() -> BreakEvent? {
        if postponedSchedule != nil, let postponedEvent { return postponedEvent }
        guard let id = pendingBreakScheduleID ?? postponedSchedule?.id,
              let schedule = activeSchedules.first(where: { $0.id == id }) else { return nil }
        return BreakEvent(
            scheduledAt: Date(), duration: breakDuration(for: .schedule(schedule)),
            level: level(of: .schedule(schedule)), scheduleId: id,
            // A deferral or a wait moves the pending date off the slot.
            slotAt: isDeferringBreak ? nil : pendingBreakDate
        )
    }

    public func skipActiveBreak() {
        guard let event = currentBreak else { return }
        if isFocusCover(currentSource) {
            endFocusCover(.breakSkipped(event), playCue: false)
            return
        }
        if isEyeBreak(currentSource) {
            endEyeBreak(.breakSkipped(event), playCue: false)
            return
        }
        if let scheduleID = event.scheduleId {
            let maxTier = (currentSchedule?.disciplineLevel.enforcementPolicy(preferences: preferences).tiers.count ?? 5) - 1
            escalationTiers[scheduleID, default: 0] = min(escalationTiers[scheduleID, default: 0] + 1, maxTier)
        }
        locker.dismissOverlay()
        eventContinuation.yield(.breakSkipped(event))
        countSkippedBreak()
        logBreak(.skipped, via: .overlaySkip, event, shown: true)
        let source = currentSource
        let anchor = source?.schedule == nil ? nil : skipAnchor(slot: event.scheduledAt)
        currentBreak = nil
        currentSource = nil
        afterBreak(source, searchFrom: anchor)
    }

    public func escapeActiveBreak() {
        guard let event = currentBreak else { return }
        if isFocusCover(currentSource) {
            endFocusCover(.breakEscaped(event), playCue: false)
            return
        }
        if isEyeBreak(currentSource) {
            endEyeBreak(.breakEscaped(event), playCue: false)
            return
        }
        if let scheduleID = event.scheduleId {
            let maxTier = (currentSchedule?.disciplineLevel.enforcementPolicy(preferences: preferences).tiers.count ?? 5) - 1
            escalationTiers[scheduleID, default: 0] = min(escalationTiers[scheduleID, default: 0] + 1, maxTier)
        }
        locker.dismissOverlay()
        eventContinuation.yield(.breakEscaped(event))
        updateStatistics {
            $0.breaksEscaped += 1
            $0.weeklyEscapeCount += 1
        }
        logBreak(.escaped, via: .escape, event, shown: true)
        let source = currentSource
        currentBreak = nil
        currentSource = nil
        // An emergency exit must leave time to change a hostile or accidentally tiny interval.
        afterBreak(source, searchFrom: Date())
    }

    /// Closes the break screen without counting a skip and brings the same break back, at full
    /// length, once camera and microphone have both been free for `postponeReturnDelay`. The
    /// wait ignores the detection preferences: postponing is the user saying they are on a call.
    public func postponeActiveBreak() {
        guard let event = currentBreak, let source = currentSource, activeBreakCanPostpone else { return }
        breakTimer?.cancel()
        breakTimer = nil
        locker.dismissOverlay()
        postponedEvent = event
        currentBreak = nil
        currentSource = nil
        switch source {
        case .schedule(let schedule): postponedSchedule = schedule
        case .external(let request):
            postponedExternal = request
            if pomodoro != nil { pomodoroBreakPostponed = true }
        }
        eventContinuation.yield(.breakDeferred(.postponed, nextAttempt: Date().addingTimeInterval(deferralPollingInterval)))
        updateStatistics { $0.breaksDeferred += 1 }
        // A focus cover can be postponed too, and it is no break.
        if event.isCounted { logBreak(.postponed, via: .postpone, event, shown: true) }
        startPostponeWait(for: source)
    }

    private func startPostponeWait(for source: BreakSource) {
        breakTimer?.cancel()
        // Keeps `refreshDailyRollover` from re-arming over the wait. The pending slot stays nil:
        // `triggerBreak` already advanced the cycle, and a set ID would let a menu skip advance it again.
        isDeferringBreak = true
        breakTimer = Task {
            var clearSince: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self.deferralPollingInterval))
                guard !Task.isCancelled else { return }
                let context = await self.detector.currentContext()
                guard !Task.isCancelled else { return }
                if context.cameraActive || context.microphoneActive {
                    clearSince = nil
                    self.eventContinuation.yield(.breakDeferred(.postponed, nextAttempt: Date().addingTimeInterval(self.deferralPollingInterval)))
                    continue
                }
                let since = clearSince ?? Date()
                if clearSince == nil {
                    // Lets the menu bar count down to the return instead of sitting at 0:00.
                    var returnAt = since.addingTimeInterval(self.preferences.postponeReturnDelay)
                    if let notBefore = self.launchGuard?.notBefore { returnAt = max(returnAt, notBefore) }
                    self.eventContinuation.yield(.nextBreakScheduled(returnAt))
                }
                clearSince = since
                // A postponed break carried in from before an unclean exit returns here, not
                // through `scheduleNextBreak`.
                if Date().timeIntervalSince(since) >= self.preferences.postponeReturnDelay,
                   self.launchGuard.map({ $0.notBefore <= Date() }) ?? true {
                    self.clearPendingBreak()
                    if source.schedule == nil { self.postponedExternal = nil } else { self.postponedSchedule = nil }
                    let postponed = self.postponedEvent
                    self.postponedEvent = nil
                    self.presentBreak(for: source, context: context, canPostpone: false, returning: postponed)
                    return
                }
            }
        }
    }

    public func completeActiveBreak() {
        guard let event = currentBreak, let source = currentSource else { return }
        completeBreak(event: event, source: source)
    }

    public func changeDisciplineLevel(_ level: DisciplineLevel) {
        for i in activeSchedules.indices {
            activeSchedules[i].disciplineLevel = level
        }
    }

    public func updatePreferences(_ preferences: AppPreferences) {
        self.preferences = preferences
    }

    /// Opens a break no schedule owns. A pending schedule slot is dropped; the schedules arm
    /// afresh once this break ends. Ignored while a break is on screen or when the duration
    /// bounds to zero.
    public func startExternalBreak(_ request: ExternalBreak) {
        guard currentBreak == nil, BreakSafety.breakDuration(request.duration) > 0 else { return }
        breakTimer?.cancel()
        clearPendingBreak()
        breakTimer = Task {
            let context = await self.detector.currentContext()
            guard !Task.isCancelled else { return }
            await self.triggerBreak(for: .external(request), context: context, slotAt: nil)
        }
    }

    /// Starts a session. A configuration outside the form's ranges falls back to the standard
    /// one: a zero-length phase would loop. Ends an active pause, which shares the timer slot.
    public func startPomodoro(_ configuration: PomodoroConfiguration, level: DisciplineLevel, now: Date = Date()) {
        // Not while the Mac sleeps or is locked: a start from input typed at the lock screen would
        // otherwise run behind it.
        guard pomodoro == nil, currentBreak == nil, !isSuspended, !isScreenLocked else { return }
        let wasPaused = isPaused
        isPaused = false
        pauseEnd = nil
        pausedSlot = nil
        breakTimer?.cancel()
        breakTimer = nil
        clearPendingBreak()
        dropPostponedSchedule()
        let configuration = configuration.isWithinBounds ? configuration : .standard
        pomodoroLevel = Self.sessionLevel(level, for: configuration)
        pomodoro = .start(at: now, configuration: configuration)
        enterPomodoroPhase()
        // After the session, not before: each event draws a frame, and a resume first drew the
        // schedule's stale countdown between Paused and the focus.
        if wasPaused {
            eventContinuation.yield(.scheduleResumed)
            eventContinuation.yield(.historyEntry(.resumed(now)))
        }
        eventContinuation.yield(.historyEntry(.pomodoroStarted(now, cover: configuration.cover)))
    }

    /// Ends the session as abandoned; no skip is counted. Refused while its break is on screen:
    /// the overlay's own exits apply there.
    public func stopPomodoro() {
        guard pomodoro != nil, currentBreak == nil else { return }
        breakTimer?.cancel()
        breakTimer = nil
        clearPendingBreak()
        postponedExternal = nil
        endPomodoro(.stopped)
    }

    /// Picks up a session saved before a relaunch or a coordinator rebuild, caught up as after
    /// a wake. Time the app was not running is not credited as rest. A session outside the
    /// form's ranges is dropped.
    public func restorePomodoro(_ session: PomodoroSession, level: DisciplineLevel, now: Date = Date()) {
        guard pomodoro == nil, currentBreak == nil else { return }
        guard var session = session.bounded(now: now) else {
            // Closes the session the log opened before the relaunch or rebuild.
            eventContinuation.yield(.historyEntry(.pomodoroEnded(now)))
            return
        }
        // Time the app was not running, or a deferral, was not rest: a break opens in full. The
        // saved phase end cannot tell an on-screen break from a waiting one, whose end is stale.
        // A covered focus keeps its wall-clock end: a full restart on every relaunch would keep a
        // crash loop covered.
        if session.phase.isBreak && session.configuration.cover == .breaks {
            session.phaseEnd = now.addingTimeInterval(session.duration(of: session.phase))
        }
        breakTimer?.cancel()
        breakTimer = nil
        clearPendingBreak()
        dropPostponedSchedule()
        pomodoroLevel = Self.sessionLevel(level, for: session.configuration)
        pomodoro = session
        emitPomodoro()
        eventContinuation.yield(.historyEntry(.pomodoroStarted(now, cover: session.configuration.cover)))
        catchUpPomodoro(awayFrom: now, to: now)
    }

    /// During an open focus, ends it now. A covered focus that is waiting (deferred or
    /// postponed) ends like the cover's own Skip: no skip counted. Any break is skipped: counted
    /// as a skip, the next focus starts.
    public func skipPomodoroPhase() {
        guard let session = pomodoro, currentBreak == nil else { return }
        breakTimer?.cancel()
        breakTimer = nil
        clearPendingBreak()
        if case .focus = session.phase {
            if session.isCovered {
                postponedExternal = nil
                recordPomodoroTally(.focusEnded)
                advancePomodoro()
                return
            }
            breakTimer = Task {
                // A lock or wake in the same turn cancels this before it runs.
                guard !Task.isCancelled else { return }
                await self.endOpenPhase()
            }
            return
        }
        let postponed = postponedExternal == nil ? nil : postponedEvent
        postponedExternal = nil
        countSkippedBreak()
        logBreak(.skipped, via: .pomodoroSkipPhase, postponed ?? BreakEvent(
            scheduledAt: Date(), duration: session.duration(of: session.phase), level: pomodoroLevel, scheduleId: nil
        ), shown: false)
        advancePomodoro()
    }

    // MARK: - Escalation

    /// Nil keeps the default `now` anchor. A slot date is returned when the user has turned off
    /// `resetIntervalOnSkip`, which is what makes a skip cost the time it saved, and when a search
    /// from `now` cannot get past the slot: outside the schedule's hours, or too near their end,
    /// it lands on the same break, and the skip would count while the break stayed.
    private func skipAnchor(slot: Date?) -> Date? {
        guard let slot, preferences.resetIntervalOnSkip else { return slot }
        guard let schedule = activeSchedules.first(where: { $0.id == pendingBreakScheduleID }),
              let next = scheduler.nextBreakTime(
                for: schedule, after: Date(), cycleIndex: cycleIndices[schedule.id, default: 0]
              )
        else { return nil }
        return next <= slot ? slot : nil
    }

    private func currentTier(for schedule: Schedule) -> Int {
        guard schedule.progressiveEnforcement else { return 0 }
        let maxTier = schedule.disciplineLevel.enforcementPolicy(preferences: preferences).tiers.count - 1
        return min(escalationTiers[schedule.id, default: 0], maxTier)
    }

    // MARK: - Private

    private func rearm() {
        if let request = postponedExternal {
            startPostponeWait(for: .external(request))
        } else if pomodoro != nil {
            scheduleNextBreak()
        } else if let schedule = postponedSchedule {
            startPostponeWait(for: .schedule(schedule))
        } else {
            scheduleNextBreak()
        }
    }

    /// The pending slot and the deferral flag always end together: whoever concludes a slot
    /// concludes the poll that was waiting on it.
    private func clearPendingBreak() {
        pendingBreakScheduleID = nil
        pendingBreakDate = nil
        isDeferringBreak = false
        isWaitingForUser = false
    }

    private func isCapReached(_ schedule: Schedule) -> Bool {
        guard let cap = schedule.dailyBreakCap else { return false }
        return (dailyBreakCounts[schedule.id] ?? 0) >= cap
    }

    /// `now` governs both the rollover check and the search for the next break, so an injected
    /// date describes one consistent moment. Without it the rollover here would re-read the real
    /// clock and undo a caller-injected day change, since `resetDailyIfNeeded` fires in both
    /// directions.
    /// `searchFrom` is the moment the next interval is measured from. It differs from `now` only
    /// when `resetIntervalOnSkip` is off, where the skipped slot stays the anchor so a skip
    /// neither buys work time nor pulls the next break closer.
    private func scheduleNextBreak(now: Date = Date(), searchFrom: Date? = nil) {
        if pomodoro != nil {
            rolloverIfNeeded(now: now)
            armOpenPhase()
            return
        }
        breakTimer?.cancel()
        breakTimer = nil
        isWaitingForUser = false
        rolloverIfNeeded(now: now)
        guard !isPaused else { return }

        var earliest: (date: Date, schedule: Schedule)?
        // Carried slots compete with the freshly computed ones instead of overriding them, so a
        // schedule whose interval the user just shortened still wins with its earlier date. A
        // slot already in the past is dropped: it belongs to a gap the coordinator sat out --
        // every schedule disabled, then re-enabled -- and re-arming it would fire on the spot.
        let restored = restoredPendingBreaks
        restoredPendingBreaks = [:]
        for (id, date) in restored where date > now {
            guard let schedule = activeSchedules.first(where: { $0.id == id && $0.isEnabled }) else {
                dormantPendingBreaks[id] = date
                continue
            }
            if !isCapReached(schedule), earliest == nil || date < earliest!.date {
                earliest = (date, schedule)
            }
        }
        for schedule in activeSchedules where schedule.isEnabled {
            if isCapReached(schedule) { continue }
            if let next = scheduler.nextBreakTime(for: schedule, after: searchFrom ?? now,
                                                  cycleIndex: cycleIndices[schedule.id, default: 0]) {
                if earliest == nil || next < earliest!.date {
                    earliest = (next, schedule)
                }
            }
        }

        guard let target = earliest else { return }
        // An anchored slot can already have gone by; a break must never open right on top of the
        // skip that scheduled it. The unanchored path keeps its exact slot, short ones included.
        var fireDate = searchFrom == nil
            ? target.date
            : max(target.date, now.addingTimeInterval(Self.minimumLeadTime))
        if let launchGuard { fireDate = max(fireDate, launchGuard.notBefore) }
        pendingBreakScheduleID = target.schedule.id
        pendingBreakDate = fireDate
        eventContinuation.yield(.nextBreakScheduled(fireDate))

        // The slot above stays pending and unchanged: this wait only borrows the timer, so Break now,
        // Skip, pause and a rebuild still act on the real break.
        if let eyeDate = scheduleEyeBreakDate(for: target.schedule, slot: fireDate, now: now) {
            breakTimer = Task {
                try? await Task.sleep(for: .seconds(max(0, eyeDate.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                await self.openScheduleEyeBreak()
            }
            return
        }

        breakTimer = Task {
            let untilCue = fireDate.timeIntervalSince(Date()) - self.cueLead
            if untilCue > 0 {
                try? await Task.sleep(for: .seconds(untilCue))
                guard !Task.isCancelled else { return }
                await self.playApproachingCue()
                guard !Task.isCancelled else { return }
            }
            let delay = fireDate.timeIntervalSince(Date())
            let leadTime: TimeInterval = 3
            let earlyDelay = max(0, delay - leadTime)
            if earlyDelay > 0 { try? await Task.sleep(for: .seconds(earlyDelay)) }
            guard !Task.isCancelled else { return }
            let context = await self.detector.currentContext()
            let remaining = fireDate.timeIntervalSince(Date())
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            guard !Task.isCancelled else { return }
            await self.triggerBreak(for: .schedule(target.schedule), context: context, slotAt: fireDate)
        }
    }

    /// When the eye break of a schedule armed at `now` opens, or nil: the schedule has them off, a
    /// session or a launch guard is in the way, or the date is not left two minutes before the slot,
    /// on its day and inside the schedule's hours.
    private func scheduleEyeBreakDate(for schedule: Schedule, slot: Date, now: Date) -> Date? {
        guard schedule.eyeBreaks, pomodoro == nil, launchGuard == nil,
              let date = PomodoroSession.eyeBreakDate(armedAt: now, before: slot, interval: eyeBreakInterval),
              Calendar.current.isDate(date, inSameDayAs: slot),
              scheduler.isWithinActiveWindow(schedule, at: date) else { return nil }
        return date
    }

    /// Opens a 20 s Gentle eye break between a schedule's real breaks (#163, S144), or drops it
    /// uncounted: someone on a call or away from the Mac has no use for it. Either way the real
    /// slot is re-armed as it was.
    private func openScheduleEyeBreak() async {
        let context = await detector.currentContext()
        guard !Task.isCancelled, currentBreak == nil else { return }
        guard launchGuard == nil, shouldDefer(context: context) == nil, context.idleDuration < 60 else {
            rearmKeepingSlot()
            return
        }
        let chip = PomodoroChip(round: 0, rounds: 0, isLong: false, isEyeBreak: true, fromSchedule: true)
        presentBreak(for: .external(ExternalBreak(duration: PomodoroSession.eyeBreakDuration, level: .gentle, chip: chip)),
                     context: context, canPostpone: false)
    }

    /// Arms the next eye wait without moving the real slot: the slot goes back through the carried
    /// slots, which `scheduleNextBreak` takes when they are earlier than a fresh interval.
    private func rearmKeepingSlot() {
        if let id = pendingBreakScheduleID, let date = pendingBreakDate {
            restoredPendingBreaks[id] = date
        }
        scheduleNextBreak()
    }

    /// The preference is read here, not when the timer is armed: `updatePreferences` does not
    /// re-arm it. A cue for a break that will defer, or for someone who is away, would be a false alarm.
    private func playApproachingCue() async {
        guard preferences.soundBeforeBreak else { return }
        let context = await detector.currentContext()
        guard !Task.isCancelled, shouldDefer(context: context) == nil, context.idleDuration < cueLead else { return }
        eventContinuation.yield(.breakCue(.approaching))
    }

    /// `slotAt` is when the break was due, for the history log. Break now is never deferred: the
    /// user asked for it, so a call or screen sharing does not hold it back.
    private func triggerBreak(for source: BreakSource, context: DetectionContext, slotAt: Date?,
                              isBreakNow: Bool = false) async {
        // The pending break is now active; a menu skip from here on must not advance again.
        clearPendingBreak()
        rolloverIfNeeded()
        let schedule = source.schedule
        let origin: BreakRecord.Source = isBreakNow ? .breakNow : schedule == nil ? .pomodoro : .schedule
        // Idle is rest, and a focus cover is not a break.
        if preferences.idleDetectionEnabled, !isFocusCover(source) {
            let breakDuration = breakDuration(for: source)
            // A break under a minute must not be swallowed by a glance away from the keyboard:
            // idle counts as a break only once it reaches a minute, or the full break when longer.
            if context.idleDuration >= max(breakDuration, 60) {
                let idleEvent = BreakEvent(
                    scheduledAt: Date(), duration: breakDuration,
                    level: level(of: source), scheduleId: schedule?.id, slotAt: slotAt, source: origin
                )
                if let schedule {
                    if var tracker = repetitionTrackers[schedule.id] {
                        tracker.recordBreak()
                        repetitionTrackers[schedule.id] = tracker
                    }
                    dailyBreakCounts[schedule.id, default: 0] += 1
                    cycleIndices[schedule.id, default: 0] += 1
                    escalationTiers[schedule.id] = 0
                }
                eventContinuation.yield(.breakCompleted(idleEvent))
                countCompletedBreak()
                logBreak(.completed, via: .idleCredit, idleEvent, shown: false)
                // Away by definition: a long absence counts this one break, not one per interval.
                armAfterBreak(source, userAway: true)
                return
            }
        }

        if !isBreakNow, let deferral = shouldDefer(context: context) {
            // The deferred slot is still pending, so a menu skip during the poll loop
            // must conclude it for this schedule.
            pendingBreakScheduleID = schedule?.id
            pendingBreakDate = Date()
            isDeferringBreak = true
            eventContinuation.yield(.breakDeferred(deferral, nextAttempt: Date().addingTimeInterval(deferralPollingInterval)))
            updateStatistics { $0.breaksDeferred += 1 }
            breakTimer = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(self.deferralPollingInterval))
                    guard !Task.isCancelled else { return }
                    let freshContext = await self.detector.currentContext()
                    // Cancellation does not interrupt the await above, so re-check before
                    // mutating: a menu skip during it already concluded this slot.
                    guard !Task.isCancelled else { return }
                    if let newReason = self.shouldDefer(context: freshContext) {
                        self.eventContinuation.yield(.breakDeferred(newReason, nextAttempt: Date().addingTimeInterval(self.deferralPollingInterval)))
                    } else if self.shouldSkipAfterDeferral(reason: deferral) {
                        if let schedule { self.cycleIndices[schedule.id, default: 0] += 1 }
                        self.clearPendingBreak()
                        if self.isFocusCover(source) {
                            self.recordPomodoroTally(.focusEnded)
                        } else {
                            // Not counted in the day's totals, as before the log; the log keeps it.
                            self.logBreak(.skipped, via: .screenSharingSkip, BreakEvent(
                                scheduledAt: Date(), duration: self.breakDuration(for: source), level: self.level(of: source),
                                scheduleId: schedule?.id, slotAt: slotAt, source: origin
                            ), shown: false)
                        }
                        self.afterBreak(source)
                        return
                    } else {
                        // `pendingBreakDate` now holds the deferral's start, so the slot travels here.
                        await self.triggerBreak(for: source, context: freshContext, slotAt: slotAt)
                        return
                    }
                }
            }
            return
        }

        if let schedule {
            dailyBreakCounts[schedule.id, default: 0] += 1
            cycleIndices[schedule.id, default: 0] += 1
        }
        presentBreak(for: source, context: context, canPostpone: true, slotAt: slotAt, origin: origin)
    }

    /// Shows a break without counting it. A postponed break returns through here, so the daily
    /// count and the cycle advance only once, in `triggerBreak`. A break coming back (`previous`)
    /// keeps its id, slot and source; back after a lock (`remaining` set) also its first showing.
    private func presentBreak(for source: BreakSource, context: DetectionContext, canPostpone: Bool,
                              slotAt: Date? = nil, origin: BreakRecord.Source? = nil,
                              returning previous: BreakEvent? = nil, remaining: TimeInterval? = nil) {
        var effectiveLevel = level(of: source)
        if let reduction = shouldReduce(context: context) {
            effectiveLevel = reduction
        }

        let schedule = source.schedule
        let duration = remaining.map(BreakSafety.breakDuration) ?? breakDuration(for: source)
        // A focus cover is work time away from the Mac, not a stretch.
        let exercise = isFocusCover(source) ? nil : isEyeBreak(source) ? Exercise.lookAway : exercises.randomElement()
        // External breaks use the level's base tier and never move a schedule's escalation.
        var tier = schedule.map(currentTier(for:)) ?? 0
        var overlayPreferences = preferences
        activeBreakGuard = launchGuard
        if let launchGuard {
            effectiveLevel = launchGuard.level
            tier = 0
            // The day's skips may be gone; this break keeps its Skip whatever the count.
            overlayPreferences.gentleDailySkipLimit = .max
            self.launchGuard = nil
        }
        if isEyeBreak(source) {
            // 20 s that count nothing: Skip whatever the day's count, and the music plays on.
            overlayPreferences.gentleDailySkipLimit = .max
            overlayPreferences.pauseMediaDuringBreak = false
        }
        let resumes = remaining == nil ? nil : previous
        let breakEvent = BreakEvent(
            id: previous?.id ?? UUID(),
            scheduledAt: Date(), duration: duration,
            level: effectiveLevel, scheduleId: schedule?.id,
            isCounted: !isFocusCover(source) && !isEyeBreak(source),
            slotAt: previous?.slotAt ?? slotAt, source: previous?.source ?? origin,
            firstShownAt: resumes?.firstShownAt, plannedDuration: resumes?.plannedDuration
        )
        let canPostpone = canPostpone && !(schedule == nil && pomodoroBreakPostponed)
        currentBreak = breakEvent
        currentSource = source
        activeBreakCanPostpone = canPostpone

        var chip: PomodoroChip?
        if case .external(let request) = source {
            chip = request.chip
            // The covered phase runs from its overlay, not from the previous phase's end: a
            // deferral or a postpone must not eat into it.
            if var session = pomodoro, session.isCovered {
                session.phaseEnd = Date().addingTimeInterval(duration)
                pomodoro = session
                emitPomodoro()
            }
        }

        eventContinuation.yield(.breakStarted(breakEvent))
        // Every overlay open is a start, a return after a lock included. A focus cover is no break: its end plays the cue.
        if preferences.soundAtBreakStart && !isFocusCover(source) { eventContinuation.yield(.breakCue(.started)) }
        breakStartedAtUptime = uptime()
        locker.showOverlay(level: effectiveLevel, duration: duration,
                           exercise: exercise, preferences: overlayPreferences,
                           statistics: statistics, escalationTier: tier,
                           nextIntervalLabel: schedule.flatMap(nextIntervalLabel(for:)),
                           canPostpone: canPostpone, pomodoroChip: chip)
    }

    /// The cycle index was already advanced when this break triggered, so it points at the
    /// upcoming work block.
    private func nextIntervalLabel(for schedule: Schedule) -> String? {
        intervalPosition(for: schedule)?.label
    }

    /// The cycle step of the break on screen, else of the armed break: during a break the block
    /// that follows it, between breaks the block running now. Nil when no block is armed
    /// (postponed, paused, waiting, a session) or the schedule has no cycle.
    public var currentIntervalPosition: LocalStateSnapshot.IntervalPosition? {
        guard let id = currentBreak?.scheduleId ?? pendingBreakScheduleID,
              let schedule = activeSchedules.first(where: { $0.id == id }) else { return nil }
        return intervalPosition(for: schedule)
    }

    private func intervalPosition(for schedule: Schedule) -> LocalStateSnapshot.IntervalPosition? {
        guard let cycle = schedule.intervalCycle, !cycle.isEmpty else { return nil }
        let index = cycleIndices[schedule.id, default: 0] % cycle.count
        return LocalStateSnapshot.IntervalPosition(label: cycle[index].label, index: index, count: cycle.count)
    }

    private func level(of source: BreakSource) -> DisciplineLevel {
        switch source {
        case .schedule(let schedule): schedule.disciplineLevel
        case .external(let request): request.level
        }
    }

    private func breakDuration(for source: BreakSource) -> TimeInterval {
        switch source {
        case .schedule(let schedule): currentBreakDuration(for: schedule)
        case .external(let request): BreakSafety.breakDuration(request.duration)
        }
    }

    private func currentBreakDuration(for schedule: Schedule) -> TimeInterval {
        if let tracker = repetitionTrackers[schedule.id] {
            return BreakSafety.breakDuration(tracker.currentDuration)
        }
        return BreakSafety.breakDuration(schedule.breakDuration)
    }

    private func shouldDefer(context: DetectionContext) -> DeferralReason? {
        if context.cameraActive && preferences.cameraDetection == .deferBreak { return .cameraActive }
        if context.microphoneActive && preferences.microphoneDetection == .deferBreak { return .microphoneActive }
        if context.calendarEventActive && preferences.calendarDetectionEnabled { return .calendarEvent }
        if context.screenSharingActive && preferences.screenSharingDetectionEnabled { return .screenSharing }
        return nil
    }

    private func shouldSkipAfterDeferral(reason: DeferralReason) -> Bool {
        reason == .screenSharing && preferences.screenSharingPostDeferral == .skipBreak
    }

    private func shouldReduce(context: DetectionContext) -> DisciplineLevel? {
        if context.cameraActive && preferences.cameraDetection == .reduceToGentle { return .gentle }
        if context.microphoneActive && preferences.microphoneDetection == .reduceToGentle { return .gentle }
        return nil
    }

    private func completeBreak(event: BreakEvent, source: BreakSource) {
        if isFocusCover(source) {
            endFocusCover(.breakCompleted(event), playCue: true)
            return
        }
        // No lock: a 20 s look-away with no input would lock the Mac. The end cue plays: the user is
        // looking away from the screen and the sound is the only sign it is over.
        if isEyeBreak(source) {
            endEyeBreak(.breakCompleted(event), playCue: true)
            return
        }
        recordTakenBreak(source)
        // Check the last 30 seconds, or the whole time the overlay was up for a shorter break.
        let elapsed = uptime() - breakStartedAtUptime
        // No valid reading counts as 0: it never locks or waits.
        let readings = idleReadings()
        let needed = min(elapsed, 30)
        let isUnattended = readings.smallest >= needed
        locker.completeOverlay(lockScreen: preferences.lockScreenAfterUnattendedBreak && isUnattended)
        eventContinuation.yield(.breakCompleted(event))
        if preferences.soundAfterBreak { eventContinuation.yield(.breakCue(.ended)) }
        countCompletedBreak()
        logBreak(.completed, via: .timer, event, shown: true, idleAtEnd: readings, idleNeeded: needed)
        currentBreak = nil
        currentSource = nil
        armAfterBreak(source, userAway: isUnattended)
    }

    /// Arms the next break, or, with the setting on and nobody at the Mac, waits for their first
    /// input and arms from that moment. Only a schedule break waits: a session keeps wall-clock
    /// phases (S84), and with no break left today there is nothing to wait for. No overlay, no
    /// tap: the worst a wait can do is hold the next break back, and the app shows that it does.
    private func armAfterBreak(_ source: BreakSource, userAway: Bool) {
        guard userAway, preferences.waitForUserAfterBreak, source.schedule != nil, pomodoro == nil,
              hasBreakLaterToday() else {
            afterBreak(source)
            return
        }
        breakTimer?.cancel()
        clearPendingBreak()
        isWaitingForUser = true
        let endedAt = uptime()
        breakTimer = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self.returnPollingInterval),
                                      tolerance: .seconds(self.returnPollingInterval / 4))
                guard !Task.isCancelled else { return }
                let idle = self.idleReadings().smallest
                // Input came after the break ended: the interval runs from that input.
                if idle < self.uptime() - endedAt {
                    self.userIsPresent(at: Date().addingTimeInterval(-idle))
                    return
                }
            }
        }
    }

    /// The user is at the Mac. A wait for their return arms the next break, measured from
    /// `date` with the minute's floor every anchored arm gets. Does nothing when no wait runs.
    public func userIsPresent(at date: Date = Date()) {
        guard isWaitingForUser else { return }
        scheduleNextBreak(searchFrom: date)
    }

    private func hasBreakLaterToday(now: Date = Date()) -> Bool {
        activeSchedules.contains { schedule in
            guard schedule.isEnabled, !isCapReached(schedule),
                  let next = scheduler.nextBreakTime(for: schedule, after: now,
                                                     cycleIndex: cycleIndices[schedule.id, default: 0])
            else { return false }
            return Calendar.current.isDate(next, inSameDayAs: now)
        }
    }

    /// A taken break starts the next one at the first tier and moves the repetition on.
    private func recordTakenBreak(_ source: BreakSource) {
        guard let schedule = source.schedule else { return }
        escalationTiers[schedule.id] = 0
        if var tracker = repetitionTrackers[schedule.id] {
            tracker.recordBreak()
            repetitionTrackers[schedule.id] = tracker
        }
    }

    /// The history log entry of a counted break's end, sent after the counting it records.
    private func logBreak(_ outcome: BreakRecord.Outcome, via: BreakRecord.Via, _ event: BreakEvent,
                          shown: Bool, at date: Date = Date(),
                          idleAtEnd: IdleReadings? = nil, idleNeeded: TimeInterval? = nil) {
        eventContinuation.yield(.historyEntry(.break(BreakRecord(
            id: event.id, slotAt: event.slotAt, shownAt: shown ? event.firstShownAt : nil, endedAt: date,
            outcome: outcome, via: via, source: event.source, scheduleID: event.scheduleId,
            level: event.level, plannedDuration: event.plannedDuration,
            idleAtEnd: idleAtEnd, idleNeeded: idleNeeded
        ))))
    }

    private func countSkippedBreak() {
        updateStatistics {
            $0.breaksSkipped += 1
            $0.currentStreak = 0
        }
    }

    /// The one place a completed break is counted: Done, idle credit and time away all end here.
    private func countCompletedBreak() {
        updateStatistics {
            $0.breaksCompleted += 1
            $0.currentStreak += 1
        }
    }

    /// What follows a covered phase that ended: a session moves to its next phase, otherwise the
    /// schedules arm their next break.
    private func afterBreak(_ source: BreakSource?, searchFrom: Date? = nil) {
        if source?.schedule == nil, pomodoro?.isCovered == true {
            advancePomodoro()
        } else {
            scheduleNextBreak(searchFrom: searchFrom)
        }
    }

    // MARK: - Pomodoro

    private enum PomodoroTally { case focusEnded, finished, stopped }

    /// The one place a session's tallies are counted, through `updateStatistics` like every
    /// break, so the day's record gets them. Called before `pomodoro` moves on.
    private func recordPomodoroTally(_ tally: PomodoroTally, now: Date = Date()) {
        let focusRan = pomodoro?.focusElapsed(at: now) ?? 0
        updateStatistics { stats in
            var tallies = stats.pomodoroTallies ?? PomodoroTallies()
            switch tally {
            case .focusEnded:
                tallies.focusSeconds += focusRan
                tallies.rounds += 1
            case .finished: tallies.sessionsFinished += 1
            case .stopped: tallies.sessionsAbandoned += 1
            }
            stats.pomodoroTallies = tallies
        }
    }

    private func emitPomodoro() {
        eventContinuation.yield(.pomodoroChanged(pomodoro.map { PomodoroStatus(session: $0, level: pomodoroLevel) }))
    }

    private func pomodoroBreak(duration: TimeInterval) -> ExternalBreak {
        let chip = pomodoro.flatMap { PomodoroStatus(session: $0, level: pomodoroLevel).chip }
        return ExternalBreak(duration: duration, level: pomodoroLevel, chip: chip)
    }

    /// In cover mode Strict falls to Firm (S103): a focus cover runs up to an hour.
    private static func sessionLevel(_ level: DisciplineLevel, for configuration: PomodoroConfiguration) -> DisciplineLevel {
        configuration.cover == .focus && level == .strict ? .firm : level
    }

    /// A session's focus on screen. Its exits end the focus: no skip, escape or break is counted.
    private func isFocusCover(_ source: BreakSource?) -> Bool {
        guard case .external = source, let session = pomodoro, session.isCovered, case .focus = session.phase else { return false }
        return true
    }

    private func endFocusCover(_ event: CoordinatorEvent, playCue: Bool) {
        locker.dismissOverlay()
        // The app clears its break state on this; the counters are not touched.
        eventContinuation.yield(event)
        if playCue && preferences.soundAfterBreak { eventContinuation.yield(.breakCue(.ended)) }
        currentBreak = nil
        currentSource = nil
        recordPomodoroTally(.focusEnded)
        advancePomodoro()
    }

    private func isEyeBreak(_ source: BreakSource?) -> Bool {
        guard case .external(let request) = source else { return false }
        return request.chip?.isEyeBreak == true
    }

    /// Every exit of an eye break: nothing counted, the focus or the schedule's slot keeps its
    /// end and the next eye break is 20 min from here.
    private func endEyeBreak(_ event: CoordinatorEvent, playCue: Bool) {
        locker.dismissOverlay()
        // The app clears its break state on this; the counters are not touched.
        eventContinuation.yield(event)
        if playCue && preferences.soundAfterBreak { eventContinuation.yield(.breakCue(.ended)) }
        currentBreak = nil
        currentSource = nil
        if pomodoro != nil {
            armOpenPhase()
        } else {
            rearmKeepingSlot()
        }
    }

    /// Opens a 20 s Gentle eye break in the open focus (#163, S142), or drops it uncounted and
    /// arms the next one: the launch guard is kept for the next real break, and someone on a call
    /// or away from the Mac (idle a minute) has no use for it.
    private func openEyeBreak() async {
        let context = await detector.currentContext()
        guard !Task.isCancelled, let session = pomodoro, !session.isCovered else { return }
        guard launchGuard == nil, shouldDefer(context: context) == nil, context.idleDuration < 60 else {
            armOpenPhase()
            return
        }
        let status = PomodoroStatus(session: session, level: pomodoroLevel)
        let chip = PomodoroChip(round: status.round, rounds: status.rounds, isLong: false, isEyeBreak: true)
        presentBreak(for: .external(ExternalBreak(duration: PomodoroSession.eyeBreakDuration, level: .gentle, chip: chip)),
                     context: context, canPostpone: false)
    }

    /// Emits the session and starts its phase: a covered phase opens the overlay, an open one arms
    /// its timer. The overlay opens from `breakTimer`, so a lock in the same turn cancels it.
    private func enterPomodoroPhase() {
        guard let session = pomodoro else { return }
        emitPomodoro()
        guard session.isCovered else {
            armOpenPhase()
            return
        }
        breakTimer?.cancel()
        clearPendingBreak()
        breakTimer = Task { await self.openPomodoroBreak(duration: session.duration(of: session.phase)) }
    }

    /// Arms the timer of the open phase, or its eye break first when one is due before the end.
    /// Does nothing in a covered phase, which the overlay, a deferral, a postpone or a return from
    /// sleep drives.
    private func armOpenPhase() {
        guard let session = pomodoro, !session.isCovered else { return }
        breakTimer?.cancel()
        clearPendingBreak()
        let end = session.phaseEnd
        let eyeBreak = session.eyeBreakDate(armedAt: Date(), interval: eyeBreakInterval)
        eventContinuation.yield(.nextBreakScheduled(end))
        breakTimer = Task {
            if let eyeBreak {
                try? await Task.sleep(for: .seconds(max(0, eyeBreak.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                await self.openEyeBreak()
                return
            }
            let delay = end.timeIntervalSince(Date())
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self.endOpenPhase()
        }
    }

    /// The open phase ran its time. A focus moves to the break it covers; in cover mode an open
    /// break counts as a completed break (S100 streak) and the next focus covers.
    private func endOpenPhase() async {
        guard let session = pomodoro, !session.isCovered else { return }
        guard case .focus = session.phase else {
            let event = BreakEvent(
                scheduledAt: Date(), duration: session.duration(of: session.phase), level: pomodoroLevel, scheduleId: nil
            )
            eventContinuation.yield(.breakCompleted(event))
            countCompletedBreak()
            logBreak(.completed, via: .timer, event, shown: false)
            advancePomodoro()
            return
        }
        guard let onBreak = session.next(at: Date()) else { return }
        recordPomodoroTally(.focusEnded)
        pomodoro = onBreak
        emitPomodoro()
        await openPomodoroBreak(duration: onBreak.duration(of: onBreak.phase))
    }

    /// Opens the session's covered phase through the external entry, after a fresh context read.
    /// After an unclean exit it first waits out the launch guard, inside the `breakTimer` that
    /// called it, so lock, sleep, Stop and Skip phase cancel the wait as they cancel the phase.
    private func openPomodoroBreak(duration: TimeInterval) async {
        if let notBefore = launchGuard?.notBefore, notBefore > Date() {
            eventContinuation.yield(.nextBreakScheduled(notBefore))
            try? await Task.sleep(for: .seconds(notBefore.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
        }
        let request = pomodoroBreak(duration: duration)
        let context = await detector.currentContext()
        guard !Task.isCancelled, pomodoro?.isCovered == true else { return }
        await triggerBreak(for: .external(request), context: context, slotAt: nil)
    }

    /// Applies time away (S84). A break the time covered counts once, here, with no overlay;
    /// only a break left partly owed opens, through the external entry.
    private func catchUpPomodoro(awayFrom: Date, to now: Date) {
        // A session does not outlive its day (S84): away past midnight ends it as a relaunch does.
        if let stale = pomodoro, !Calendar.current.isDate(awayFrom, inSameDayAs: now) {
            dropPomodoro(stale)
            return
        }
        guard let session = pomodoro?.bounded(now: now) else {
            if pomodoro != nil { endPomodoro(.stopped) }
            return
        }
        pomodoro = session
        breakTimer?.cancel()
        breakTimer = nil
        clearPendingBreak()
        switch session.catchUp(awayFrom: awayFrom, to: now) {
        case .unchanged:
            guard session.isCovered else {
                emitPomodoro()
                armOpenPhase()
                return
            }
            if let request = postponedExternal {
                startPostponeWait(for: .external(request))
            } else {
                let remaining = session.phaseEnd.timeIntervalSince(now)
                breakTimer = Task { await self.openPomodoroBreak(duration: remaining) }
            }
        case .creditedBreaks(_, let next):
            if case .focus = session.phase { recordPomodoroTally(.focusEnded, now: now) }
            // A postponed break the time away covered keeps its id in the history log.
            let postponed = postponedExternal == nil ? nil : postponedEvent
            postponedExternal = nil
            pomodoroBreakPostponed = false
            // In cover mode the time away covered a focus, not a break: the open break starts now.
            if session.configuration.cover == .breaks {
                let credited = session.phase.isBreak ? session.phase : (session.next(at: now)?.phase ?? .longBreak)
                let event = BreakEvent(
                    id: postponed?.id ?? UUID(), scheduledAt: now, duration: session.duration(of: credited),
                    level: pomodoroLevel, scheduleId: nil
                )
                eventContinuation.yield(.breakCompleted(event))
                countCompletedBreak()
                logBreak(.completed, via: .settledAfterAway, event, shown: false, at: now)
            }
            if let next {
                pomodoro = next
                enterPomodoroPhase()
            } else {
                endPomodoro(.finished)
            }
        case .openBreak(let remaining, let next):
            recordPomodoroTally(.focusEnded, now: now)
            pomodoro = next
            emitPomodoro()
            breakTimer = Task { await self.openPomodoroBreak(duration: remaining) }
        case .coverDelayed(let delayed):
            pomodoro = delayed
            emitPomodoro()
            armOpenPhase()
        }
    }

    /// After a session break: the next focus, or the end of the session after the long break.
    private func advancePomodoro() {
        guard let session = pomodoro else { return }
        pomodoroBreakPostponed = false
        if let next = session.next(at: Date()) {
            pomodoro = next
            enterPomodoroPhase()
        } else {
            endPomodoro(.finished)
        }
    }

    /// Ends a session the app records as abandoned on its own day; nothing is tallied today.
    private func dropPomodoro(_ session: PomodoroSession) {
        breakTimer?.cancel()
        breakTimer = nil
        clearPendingBreak()
        postponedExternal = nil
        pomodoro = nil
        pomodoroBreakPostponed = false
        eventContinuation.yield(.pomodoroDropped(session))
        eventContinuation.yield(.historyEntry(.pomodoroEnded(Date())))
        emitPomodoro()
        rearm()
    }

    /// A schedule break postponed before a session is replaced by the session's breaks.
    private func dropPostponedSchedule() {
        postponedSchedule = nil
        dormantPostponedScheduleID = nil
    }

    /// The schedules start a fresh interval from here, as after a wake (S88).
    private func endPomodoro(_ tally: PomodoroTally) {
        recordPomodoroTally(tally)
        pomodoro = nil
        pomodoroBreakPostponed = false
        emitPomodoro()
        eventContinuation.yield(.historyEntry(.pomodoroEnded(Date())))
        rearm()
    }
}
