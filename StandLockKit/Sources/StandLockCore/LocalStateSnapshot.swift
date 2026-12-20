import Foundation

/// The state StandLock shares with local tools when the user turns it on: version 1 of a small
/// JSON file. Built from what the app already shows; it reads and never changes anything.
/// Keys and state names are a public contract: a rename or a change of meaning bumps
/// `schemaVersion`, a new key does not.
public struct LocalStateSnapshot: Encodable, Equatable, Sendable {
    public static let schemaVersion = 1
    public static let fileName = "state.json"

    public var updatedAt: Date
    public let pid: Int32
    public let state: State
    public let until: Date?
    public let source: Source
    public let interval: IntervalPosition?
    public let lastBreak: LastBreak?

    public enum State: String, Encodable, Sendable {
        case working, `break`, paused, postponed, deferred, waiting, inactive
    }

    public enum Source: String, Encodable, Sendable {
        case schedule, pomodoro
    }

    /// A step of a schedule's `intervalCycle`: the user's label, its 0-based index, the cycle length.
    public struct IntervalPosition: Encodable, Equatable, Sendable {
        public let label: String?
        public let index: Int
        public let count: Int

        public init(label: String?, index: Int, count: Int) {
            self.label = label
            self.index = index
            self.count = count
        }

        private enum CodingKeys: String, CodingKey { case label, index, count }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            // The overlay treats an empty label as none; readers get null for it.
            let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty { try c.encode(label, forKey: .label) } else { try c.encodeNil(forKey: .label) }
            try c.encode(index, forKey: .index)
            try c.encode(count, forKey: .count)
        }
    }

    public struct LastBreak: Encodable, Equatable, Sendable {
        public enum Outcome: String, Encodable, Sendable {
            case completed, skipped, escaped, interrupted
        }

        public let outcome: Outcome
        public let endedAt: Date

        public init(outcome: Outcome, endedAt: Date) {
            self.outcome = outcome
            self.endedAt = endedAt
        }
    }

    /// `breakEndsAt` is the end of the break on screen. `interval` is ignored in a session.
    public init(
        state: NextBreakState, pomodoro: PomodoroStatus?, breakEndsAt: Date?,
        interval: IntervalPosition?, lastBreak: LastBreak?, pid: Int32, now: Date
    ) {
        updatedAt = now
        self.pid = pid
        self.lastBreak = lastBreak
        source = pomodoro == nil ? .schedule : .pomodoro
        self.interval = pomodoro == nil ? interval : nil

        // The file says work or rest, never which phase a session covers.
        if let pomodoro, state == .breakActive, pomodoro.isCovered, !pomodoro.phase.isBreak {
            // A focus cover on screen is work time.
            (self.state, until) = (.working, pomodoro.phaseEnd)
        } else if let pomodoro, state != .breakActive, !pomodoro.isCovered {
            // An open phase has no overlay: its end is the next change.
            (self.state, until) = (pomodoro.phase.isBreak ? .break : .working, pomodoro.phaseEnd)
        } else {
            (self.state, until) = Self.map(state, breakEndsAt: breakEndsAt)
        }
    }

    private static func map(_ state: NextBreakState, breakEndsAt: Date?) -> (State, Date?) {
        switch state {
        case .breakActive: (.break, breakEndsAt)
        case .paused(let until): (.paused, until)
        case .deferred(.postponed): (.postponed, nil)
        case .deferred: (.deferred, nil)
        case .waitingForUser: (.waiting, nil)
        case .countingDown(let next): (.working, next)
        case .laterDay(let next): (.inactive, next)
        case .noSchedules, .noActiveSchedules: (.inactive, nil)
        }
    }

    /// The same state, ignoring when it was taken: a write happens only when this differs.
    public func hasSameState(as other: LocalStateSnapshot) -> Bool {
        var copy = other
        copy.updatedAt = updatedAt
        return copy == self
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, updatedAt, pid, state, until, source, interval, lastBreak
    }

    /// Every key is always written, with null for no value, so a reader can tell "none" from a
    /// key an older schema did not have.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.schemaVersion, forKey: .schemaVersion)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(pid, forKey: .pid)
        try c.encode(state, forKey: .state)
        if let until { try c.encode(until, forKey: .until) } else { try c.encodeNil(forKey: .until) }
        try c.encode(source, forKey: .source)
        if let interval { try c.encode(interval, forKey: .interval) } else { try c.encodeNil(forKey: .interval) }
        if let lastBreak { try c.encode(lastBreak, forKey: .lastBreak) } else { try c.encodeNil(forKey: .lastBreak) }
    }

    /// ISO 8601 in UTC, sorted keys, so the same state gives the same bytes.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}
