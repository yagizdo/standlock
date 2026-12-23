import Foundation

/// One line of the break history log (`HistoryLogFile`): a counted break's outcome, a time away,
/// an app launch or quit, a schedule pause or resume, or a Pomodoro session's start or end. Stored as JSON with a `kind` key. A kind, outcome, path or source a
/// newer build added decodes to `unknown`, never a failure, so this build keeps reading the month.
public enum HistoryEntry: Sendable, Equatable {
    case `break`(BreakRecord)
    /// The screen was locked or the Mac asleep, from the first of the two to the unlock.
    case away(start: Date, end: Date)
    case launched(Date)
    case quit(Date)
    /// The schedules were paused; `until` is when the pause runs out on its own. A pause that
    /// runs out during a coordinator rebuild logs no `resumed`, so `until` closes it.
    case paused(Date, until: Date)
    /// Only after a pause: a resume with nothing paused logs nothing.
    case resumed(Date)
    /// Also logged when a rebuild or relaunch restores a session, so one session may start twice.
    /// `cover` is nil for a cover a newer build added.
    case pomodoroStarted(Date, cover: PomodoroCover?)
    case pomodoroEnded(Date)
    case unknown
}

/// A counted break: when it was due, shown and ended, and how it ended. A break that comes back
/// after a postpone or a lock keeps its `id`, so a postponed break logs twice under one id.
public struct BreakRecord: Sendable, Equatable {
    public enum Outcome: String, Sendable, Codable {
        case completed, skipped, escaped, postponed
        /// A break a lock or sleep took off screen that never came back: the return came on a
        /// later day, or a skip, pause or schedule change cancelled it.
        case dropped
        case unknown
    }

    /// What ended it.
    public enum Via: String, Sendable, Codable {
        /// The break screen ran its time, or a session's open break its phase.
        case timer
        /// The user was already idle for the whole break when it was due; nothing was shown.
        case idleCredit
        /// Decided on the return from a lock or sleep.
        case settledAfterAway
        case overlaySkip
        /// The menu bar Skip of the armed break; nothing was shown.
        case panelSkip
        case pomodoroSkipPhase
        /// Held back by screen sharing, then dropped by the "skip break" setting.
        case screenSharingSkip
        case escape
        case postpone
        case unknown
    }

    public enum Source: String, Sendable, Codable {
        case schedule, pomodoro, breakNow, unknown
    }

    public var id: UUID
    /// When it was due; nil when not known.
    public var slotAt: Date?
    /// When it first came on screen; nil when it never did (idle credit, menu bar skip).
    public var shownAt: Date?
    public var endedAt: Date
    public var outcome: Outcome
    public var via: Via
    public var source: Source
    public var scheduleID: UUID?
    /// The level it opened at, after any reduction.
    public var level: DisciplineLevel
    public var plannedDuration: TimeInterval
    /// The idle counters at the break's end, and how long they had to reach for the break to
    /// count as unattended. Only a break that ran its time on screen has them.
    public var idleAtEnd: IdleReadings?
    public var idleNeeded: TimeInterval?

    public init(
        id: UUID, slotAt: Date?, shownAt: Date?, endedAt: Date, outcome: Outcome, via: Via,
        source: Source, scheduleID: UUID?, level: DisciplineLevel, plannedDuration: TimeInterval,
        idleAtEnd: IdleReadings? = nil, idleNeeded: TimeInterval? = nil
    ) {
        self.id = id; self.slotAt = slotAt; self.shownAt = shownAt; self.endedAt = endedAt
        self.outcome = outcome; self.via = via; self.source = source
        self.scheduleID = scheduleID; self.level = level; self.plannedDuration = plannedDuration
        self.idleAtEnd = idleAtEnd; self.idleNeeded = idleNeeded
    }
}

extension BreakRecord: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, slotAt, shownAt, endedAt, outcome, via, source, scheduleID, level, plannedDuration, idleAtEnd, idleNeeded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        slotAt = try c.decodeIfPresent(Date.self, forKey: .slotAt)
        shownAt = try c.decodeIfPresent(Date.self, forKey: .shownAt)
        endedAt = try c.decode(Date.self, forKey: .endedAt)
        outcome = try c.decode(Outcome.self, forKey: .outcome)
        via = try c.decode(Via.self, forKey: .via)
        source = try c.decode(Source.self, forKey: .source)
        scheduleID = try c.decodeIfPresent(UUID.self, forKey: .scheduleID)
        // Its own fallback: `DisciplineLevel` falls back only under `StoredData`'s lenient flag.
        level = (try? c.decode(String.self, forKey: .level)).flatMap(DisciplineLevel.init(rawValue:)) ?? .gentle
        plannedDuration = try c.decode(TimeInterval.self, forKey: .plannedDuration)
        // Diagnostic only: a shape this build cannot read must not drop the break.
        idleAtEnd = try? c.decodeIfPresent(IdleReadings.self, forKey: .idleAtEnd)
        idleNeeded = try? c.decodeIfPresent(TimeInterval.self, forKey: .idleNeeded)
    }
}

// A raw value this build does not know reads as `unknown`.
extension BreakRecord.Outcome {
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

extension BreakRecord.Via {
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

extension BreakRecord.Source {
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

extension HistoryEntry {
    /// When the entry begins: a break's first showing (else its end), an away's start, a point's
    /// date. Nil for `unknown`.
    var startDate: Date? {
        switch self {
        case .break(let record): record.shownAt ?? record.endedAt
        case .away(let start, _): start
        case .launched(let date), .quit(let date), .paused(let date, _), .resumed(let date),
             .pomodoroStarted(let date, _), .pomodoroEnded(let date): date
        case .unknown: nil
        }
    }
}

extension HistoryEntry: Codable {
    private enum CodingKeys: String, CodingKey { case kind, start, end, at, until, cover }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "break": self = .break(try BreakRecord(from: decoder))
        case "away": self = .away(start: try c.decode(Date.self, forKey: .start), end: try c.decode(Date.self, forKey: .end))
        case "launched": self = .launched(try c.decode(Date.self, forKey: .at))
        case "quit": self = .quit(try c.decode(Date.self, forKey: .at))
        case "paused": self = .paused(try c.decode(Date.self, forKey: .at), until: try c.decode(Date.self, forKey: .until))
        case "resumed": self = .resumed(try c.decode(Date.self, forKey: .at))
        case "pomodoroStarted":
            let cover = (try? c.decode(String.self, forKey: .cover)).flatMap(PomodoroCover.init(rawValue:))
            self = .pomodoroStarted(try c.decode(Date.self, forKey: .at), cover: cover)
        case "pomodoroEnded": self = .pomodoroEnded(try c.decode(Date.self, forKey: .at))
        default: self = .unknown
        }
    }

    /// One flat object: the record's keys sit beside `kind`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .break(let record):
            try c.encode("break", forKey: .kind)
            try record.encode(to: encoder)
        case .away(let start, let end):
            try c.encode("away", forKey: .kind)
            try c.encode(start, forKey: .start)
            try c.encode(end, forKey: .end)
        case .launched(let date):
            try c.encode("launched", forKey: .kind)
            try c.encode(date, forKey: .at)
        case .quit(let date):
            try c.encode("quit", forKey: .kind)
            try c.encode(date, forKey: .at)
        case .paused(let date, let until):
            try c.encode("paused", forKey: .kind)
            try c.encode(date, forKey: .at)
            try c.encode(until, forKey: .until)
        case .resumed(let date):
            try c.encode("resumed", forKey: .kind)
            try c.encode(date, forKey: .at)
        case .pomodoroStarted(let date, let cover):
            try c.encode("pomodoroStarted", forKey: .kind)
            try c.encode(date, forKey: .at)
            try c.encodeIfPresent(cover, forKey: .cover)
        case .pomodoroEnded(let date):
            try c.encode("pomodoroEnded", forKey: .kind)
            try c.encode(date, forKey: .at)
        case .unknown:
            try c.encode("unknown", forKey: .kind)
        }
    }
}
