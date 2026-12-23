import Foundation

/// The text of a diagnostic report, for the user to read and post on a public issue. It is an
/// allowlist: every value is named here, no struct is encoded or dumped, and no stored `String`
/// from preferences, schedules or history is written. No clock time, date, time zone or working
/// hours either: times are offsets from `now`.
public struct ProblemReport {
    public struct AppFacts: Sendable {
        let version, build, system, architecture, language: String
        let isHomebrew, opensAtLogin: Bool
        let displays: Int
        let accessibility, inputMonitoring, calendar: String
        let launchedAt, lastUncleanExit: Date?
        let idle: IdleReadings

        public init(
            version: String, build: String, system: String, architecture: String, language: String,
            isHomebrew: Bool, opensAtLogin: Bool, displays: Int,
            accessibility: String, inputMonitoring: String, calendar: String,
            launchedAt: Date?, lastUncleanExit: Date?, idle: IdleReadings
        ) {
            self.version = version; self.build = build; self.system = system
            self.architecture = architecture; self.language = language
            self.isHomebrew = isHomebrew; self.opensAtLogin = opensAtLogin; self.displays = displays
            self.accessibility = accessibility; self.inputMonitoring = inputMonitoring; self.calendar = calendar
            self.launchedAt = launchedAt; self.lastUncleanExit = lastUncleanExit; self.idle = idle
        }
    }

    static let window: TimeInterval = 24 * 60 * 60
    /// A GitHub issue body holds 65,536 characters.
    static let maximumEntries = 200

    public let text: String

    public init(
        app: AppFacts, state: NextBreakState, today: BreakStatistics, pomodoro: PomodoroStatus?,
        preferences: AppPreferences, schedules: [Schedule], history: [HistoryEntry],
        now: Date, calendar: Calendar
    ) {
        func yesNo(_ value: Bool) -> String { value ? "yes" : "no" }
        func ago(_ date: Date?) -> String {
            date.map { "\(Self.duration(now.timeIntervalSince($0))) ago" } ?? "none"
        }
        var lines = [
            "StandLock \(app.version) (\(app.build))" + (app.isHomebrew ? ", Homebrew" : ""),
            "macOS \(app.system), \(app.architecture), displays \(app.displays)",
            "Language \(app.language), opens at login \(yesNo(app.opensAtLogin))",
            "Accessibility \(app.accessibility), Input Monitoring \(app.inputMonitoring), Calendar \(app.calendar)",
            "Launched \(ago(app.launchedAt)), last unclean exit \(ago(app.lastUncleanExit))",
            "Idle now: \(Self.readings(app.idle))",
            "",
            "Now: " + Self.stateText(state, pomodoro: pomodoro, schedules: schedules, now: now, calendar: calendar),
        ]
        if let pomodoro {
            let phase = switch pomodoro.phase {
            case .focus: "focus"
            case .shortBreak: "short break"
            case .longBreak: "long break"
            }
            lines.append("Pomodoro: \(phase), round \(pomodoro.round) of \(pomodoro.rounds), "
                         + "\(Self.duration(pomodoro.phaseEnd.timeIntervalSince(now))) left, \(pomodoro.level.rawValue)")
        } else {
            lines.append("Pomodoro: none")
        }
        lines.append("Today: completed \(today.breaksCompleted), skipped \(today.breaksSkipped), "
                     + "escaped \(today.breaksEscaped), deferred \(today.breaksDeferred)")

        let changed = Self.changes(Self.preferenceFields, preferences, from: AppPreferences())
            + Self.changes(Self.breakScreenFields, preferences.breakScreen, from: BreakScreenPreferences(), prefix: "breakScreen.")
            + Self.changes(Self.pomodoroFields, preferences.pomodoro, from: .standard, prefix: "pomodoro.")
        lines += [""] + (changed.isEmpty ? ["Settings changed from the default: none"]
                                         : ["Settings changed from the default"] + changed)

        let fields = Self.scheduleFields(now: now, calendar: calendar)
        for (index, schedule) in schedules.enumerated() {
            lines += ["", "Schedule \(index + 1)"]
            lines += fields.compactMap { field in field.render.map { "  \(field.name): \($0(schedule))" } }
        }
        if schedules.isEmpty { lines += ["", "Schedules: none"] }

        lines += ["", "Last 24 hours (time before this report)"]
        lines += Self.log(history, schedules: schedules, now: now, calendar: calendar)
        text = lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Fields

    /// One stored property: how it is printed, or nil for one that never is. A test checks each
    /// list against the struct, so a new property has to be decided here. No factory takes a
    /// `String` key path: showing text takes a closure a reviewer sees.
    struct Field<Root> {
        let name: String
        let render: ((Root) -> String)?

        static func shown(_ name: String, _ path: KeyPath<Root, Bool>) -> Field {
            Field(name: name) { String($0[keyPath: path]) }
        }
        static func shown(_ name: String, _ path: KeyPath<Root, Int>) -> Field {
            Field(name: name) { String($0[keyPath: path]) }
        }
        static func shown(_ name: String, _ path: KeyPath<Root, TimeInterval>) -> Field {
            Field(name: name) { ProblemReport.duration($0[keyPath: path]) }
        }
        static func shown<Value: RawRepresentable>(_ name: String, _ path: KeyPath<Root, Value>) -> Field where Value.RawValue == String {
            Field(name: name) { $0[keyPath: path].rawValue }
        }
        static func derived(_ name: String, _ render: @escaping (Root) -> String) -> Field {
            Field(name: name, render: render)
        }
        static func hidden(_ name: String) -> Field {
            Field(name: name, render: nil)
        }
    }

    static var preferenceFields: [Field<AppPreferences>] {
        [
            .shown("gentleDailySkipLimit", \.gentleDailySkipLimit),
            .shown("firmSkipDelay", \.firmSkipDelay),
            .derived("firmEscapePhrase") {
                $0.firmEscapePhrase == AppPreferences.defaultFirmEscapePhrase ? "default" : "custom"
            },
            .shown("firmDailySkipLimit", \.firmDailySkipLimit),
            .shown("strictEscapeHoldDuration", \.strictEscapeHoldDuration),
            .shown("cameraDetection", \.cameraDetection),
            .shown("microphoneDetection", \.microphoneDetection),
            .shown("calendarDetectionEnabled", \.calendarDetectionEnabled),
            .shown("calendarLookAheadMinutes", \.calendarLookAheadMinutes),
            .shown("calendarSelectionMode", \.calendarSelectionMode),
            .derived("selectedCalendarIdentifiers") { String($0.selectedCalendarIdentifiers.count) },
            .shown("screenSharingDetectionEnabled", \.screenSharingDetectionEnabled),
            .shown("screenSharingPostDeferral", \.screenSharingPostDeferral),
            .shown("postponeReturnDelay", \.postponeReturnDelay),
            .shown("idleDetectionEnabled", \.idleDetectionEnabled),
            .shown("waitForUserAfterBreak", \.waitForUserAfterBreak),
            .shown("pauseMediaDuringBreak", \.pauseMediaDuringBreak),
            .shown("soundBeforeBreak", \.soundBeforeBreak),
            .shown("soundAfterBreak", \.soundAfterBreak),
            .shown("soundAtBreakStart", \.soundAtBreakStart),
            .shown("breakSoundsOnBuiltInSpeakers", \.breakSoundsOnBuiltInSpeakers),
            .shown("lockScreenAfterUnattendedBreak", \.lockScreenAfterUnattendedBreak),
            .shown("resetIntervalOnSkip", \.resetIntervalOnSkip),
            .shown("confirmEveryBreakNow", \.confirmEveryBreakNow),
            .shown("showFullWorkTimer", \.showFullWorkTimer),
            .shown("menuBarCountdownMinutes", \.menuBarCountdownMinutes),
            .shown("menuScene", \.menuScene),
            .hidden("breakScreen"),
            .hidden("pomodoro"),
            .shown("sharesLocalState", \.sharesLocalState),
        ]
    }

    static var breakScreenFields: [Field<BreakScreenPreferences>] {
        func color(_ hex: String?) -> String {
            hex.map { HexColor(hex: $0) == nil ? "invalid" : "valid" } ?? "none"
        }
        return [
            .derived("backgroundHex") { color($0.backgroundHex) },
            .derived("textHex") { color($0.textHex) },
            .shown("showsStatistics", \.showsStatistics),
            .derived("message") { $0.displayMessage.isEmpty ? "none" : "custom" },
            .shown("showsImage", \.showsImage),
            .shown("changesImageEachBreak", \.changesImageEachBreak),
            .derived("imageName") { $0.imageName == nil ? "none" : "set" },
        ]
    }

    static var pomodoroFields: [Field<PomodoroConfiguration>] {
        [
            .shown("focus", \.focus),
            .shown("shortBreak", \.shortBreak),
            .shown("longBreak", \.longBreak),
            .shown("rounds", \.rounds),
            .shown("cover", \.cover),
            .shown("startAtFirstInput", \.startAtFirstInput),
            .shown("eyeBreaks", \.eyeBreaks),
        ]
    }

    static func scheduleFields(now: Date, calendar: Calendar) -> [Field<Schedule>] {
        [
            .hidden("id"),
            .hidden("name"),
            .shown("isEnabled", \.isEnabled),
            .derived("days") { "\($0.days.activeDays.count) a week" },
            .derived("windows") { schedule in
                let inside = schedule.isWithinActiveWindow(at: now, calendar: calendar)
                return "\(schedule.windows.count), inside now: \(inside ? "yes" : "no")"
            },
            .shown("breakInterval", \.breakInterval),
            .shown("breakDuration", \.breakDuration),
            .derived("intervalCycle") { schedule in
                schedule.intervalCycle.map { $0.map { duration($0.duration) }.joined(separator: ", ") } ?? "none"
            },
            .derived("repetitionRule") { schedule in
                schedule.repetitionRule.map {
                    "\($0.shortBreakCount) short of \(duration($0.shortBreakDuration)), then long \(duration($0.longBreakDuration))"
                } ?? "none"
            },
            .shown("disciplineLevel", \.disciplineLevel),
            .derived("dailyBreakCap") { $0.dailyBreakCap.map(String.init) ?? "none" },
            .shown("progressiveEnforcement", \.progressiveEnforcement),
            .shown("eyeBreaks", \.eyeBreaks),
        ]
    }

    private static func changes<Root>(_ fields: [Field<Root>], _ value: Root, from standard: Root,
                                      prefix: String = "") -> [String] {
        fields.compactMap { field in
            guard let render = field.render else { return nil }
            let text = render(value)
            return text == render(standard) ? nil : "  \(prefix)\(field.name): \(text)"
        }
    }

    // MARK: - State

    private static func stateText(_ state: NextBreakState, pomodoro: PomodoroStatus?, schedules: [Schedule],
                                  now: Date, calendar: Calendar) -> String {
        switch state {
        case .breakActive: "break on screen"
        // No time: "until tomorrow" ends at local midnight, which gives away the time zone.
        case .paused: "paused"
        case .deferred(let reason): "deferred, \(reason.rawValue)"
        case .waitingForUser: "waiting for you"
        case .countingDown(let date):
            if pomodoro != nil {
                // The phase end, a postponed break's return or the launch guard's time.
                "counting down, next event in \(duration(date.timeIntervalSince(now)))"
            } else if showsTimeLeft(to: date, schedules: schedules, now: now, calendar: calendar) {
                "counting down, next break in \(duration(date.timeIntervalSince(now)))"
            } else {
                "counting down, next break time not shown"
            }
        case .laterDay: "next break on a later day"
        case .noSchedules: "no schedules"
        case .noActiveSchedules: "no active schedules"
        }
    }

    /// Outside a schedule's hours the engine arms `window start + interval`, so the time left minus
    /// the printed interval would give the start of the user's hours. It is left out when it is
    /// longer than the shortest interval (the window has not begun), and when the slot is exactly
    /// one interval after a window's start (it has just begun).
    private static func showsTimeLeft(to date: Date, schedules: [Schedule], now: Date, calendar: Calendar) -> Bool {
        let armed = schedules.filter(\.isEnabled).map { schedule in
            (schedule, ([schedule.breakInterval] + (schedule.intervalCycle ?? []).map(\.duration))
                .map(BreakSafety.breakInterval))
        }
        guard let shortest = armed.flatMap(\.1).min(), date.timeIntervalSince(now) <= shortest else { return false }
        return !armed.contains { schedule, steps in
            steps.contains { step in
                let anchor = date.timeIntervalSinceReferenceDate - step
                let second = Date(timeIntervalSinceReferenceDate: anchor.rounded())
                let parts = calendar.dateComponents([.hour, .minute, .second], from: second)
                return abs(anchor - anchor.rounded()) < 0.5 && parts.second == 0
                    && schedule.windows.contains { $0.startHour == parts.hour && $0.startMinute == parts.minute }
            }
        }
    }

    // MARK: - Log

    private static func log(_ history: [HistoryEntry], schedules: [Schedule], now: Date, calendar: Calendar) -> [String] {
        let cutoff = now.addingTimeInterval(-window)
        // By end, and anything after `now` stays: the clock may have been set back.
        let recent = history.compactMap { entry -> (entry: HistoryEntry, end: Date)? in
            let end: Date
            switch entry {
            case .break(let record): end = record.endedAt
            case .away(_, let date): end = date
            case .launched(let date), .quit(let date), .paused(let date, _), .pomodoroStarted(let date, _),
                 .pomodoroEnded(let date): end = date
            case .resumed(let date):
                // "Until tomorrow" resumes at local midnight, which gives away the time zone.
                guard date.timeIntervalSince(calendar.startOfDay(for: date)) >= 60 else { return nil }
                end = date
            case .unknown: return nil
            }
            return end >= cutoff ? (entry, end) : nil
        }
        let kept = recent.suffix(maximumEntries)

        let scheduleNumbers = Dictionary(schedules.enumerated().map { ($1.id, $0 + 1) }) { first, _ in first }
        var breakNumbers: [UUID: Int] = [:]
        var lines: [String] = []
        if recent.count > kept.count { lines.append("  (\(recent.count - kept.count) older entries left out)") }

        func offset(_ date: Date) -> String {
            let interval = date.timeIntervalSince(now)
            return (interval > 0 ? "+" : "-") + duration(abs(interval))
        }
        for (entry, end) in kept {
            let what: String
            var idle: String?
            switch entry {
            case .break(let record):
                // A postponed break and its return share an id, so a number.
                let number = breakNumbers[record.id] ?? breakNumbers.count + 1
                breakNumbers[record.id] = number
                var parts = ["break \(number)"]
                if let id = record.scheduleID {
                    parts.append(scheduleNumbers[id].map { "schedule \($0)" } ?? "removed schedule")
                }
                parts += [record.level.rawValue, duration(record.plannedDuration)]
                var line = parts.joined(separator: ", ") + ": \(record.outcome.rawValue) (\(record.via.rawValue))"
                if record.source != .schedule { line += ", source \(record.source.rawValue)" }
                if let slot = record.slotAt { line += ", due \(offset(slot))" }
                if let shown = record.shownAt { line += ", shown \(offset(shown))" }
                what = line
                if record.idleAtEnd != nil || record.idleNeeded != nil {
                    idle = "idle at end: " + (record.idleAtEnd.map(readings) ?? "none")
                        + ", needed " + (record.idleNeeded.map(duration) ?? "none")
                }
            case .away(let start, let end): what = "away for \(duration(end.timeIntervalSince(start)))"
            case .launched: what = "launched"
            case .quit: what = "quit"
            case .paused: what = "paused"
            case .resumed: what = "resumed"
            case .pomodoroStarted(_, let cover): what = "Pomodoro started, cover \(cover?.rawValue ?? "unknown")"
            case .pomodoroEnded: what = "Pomodoro ended"
            case .unknown: continue
            }
            let time = offset(end)
            lines.append("  " + time + String(repeating: " ", count: max(1, 13 - time.count)) + what)
            if let idle { lines.append(String(repeating: " ", count: 15) + idle) }
        }
        return lines.isEmpty ? ["  nothing"] : lines
    }

    // MARK: - Values

    private static func readings(_ idle: IdleReadings) -> String {
        func text(_ value: TimeInterval?) -> String { value.map(duration) ?? "none" }
        return "kernel \(text(idle.kernel)), combined \(text(idle.combined)), hid \(text(idle.hid))"
    }

    /// Every duration in the report. History dates and preferences come from files, and
    /// `Int(Double)` traps on NaN, infinity and huge values: those print "?".
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, abs(seconds) <= 366 * 24 * 60 * 60 else { return "?" }
        let total = Int(seconds.rounded())
        let sign = total < 0 ? "-" : ""
        let (hours, minutes, rest) = (abs(total) / 3600, abs(total) / 60 % 60, abs(total) % 60)
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        if hours > 0 { return "\(sign)\(hours)h \(two(minutes))m \(two(rest))s" }
        if minutes > 0 { return "\(sign)\(minutes)m \(two(rest))s" }
        return "\(sign)\(rest)s"
    }
}
