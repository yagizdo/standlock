import Foundation

public struct BreakEvent: Sendable, Identifiable {
    public let id: UUID
    public let scheduledAt: Date
    public let duration: TimeInterval
    public let level: DisciplineLevel
    /// Nil for a break no schedule owns: a Pomodoro break.
    public let scheduleId: UUID?
    /// False for a Pomodoro focus cover and an eye break: their end counts nothing, so it is not
    /// the "last break" the local state file reports.
    public let isCounted: Bool
    /// When the break was due, for the history log; nil when not known.
    public let slotAt: Date?
    public let source: BreakRecord.Source
    /// When the break first came on screen and its full length. A break back after a lock keeps
    /// them, while `scheduledAt` and `duration` describe only the part shown now.
    public let firstShownAt: Date
    public let plannedDuration: TimeInterval

    /// `source` defaults to a schedule break when `scheduleId` is set, else a Pomodoro break.
    public init(
        id: UUID = UUID(), scheduledAt: Date, duration: TimeInterval,
        level: DisciplineLevel, scheduleId: UUID?, isCounted: Bool = true,
        slotAt: Date? = nil, source: BreakRecord.Source? = nil,
        firstShownAt: Date? = nil, plannedDuration: TimeInterval? = nil
    ) {
        self.id = id; self.scheduledAt = scheduledAt; self.duration = duration
        self.level = level; self.scheduleId = scheduleId; self.isCounted = isCounted
        self.slotAt = slotAt
        self.source = source ?? (scheduleId == nil ? .pomodoro : .schedule)
        self.firstShownAt = firstShownAt ?? scheduledAt
        self.plannedDuration = plannedDuration ?? duration
    }
}

public enum DeferralReason: String, Sendable, Codable {
    case cameraActive
    case microphoneActive
    case calendarEvent
    case screenSharing
    case postponed

    public var displayName: String {
        switch self {
        case .cameraActive: "Camera in use"
        case .microphoneActive: "Microphone in use"
        case .calendarEvent: "Calendar event active"
        case .screenSharing: "Screen sharing active"
        case .postponed: "Break postponed"
        }
    }
}
