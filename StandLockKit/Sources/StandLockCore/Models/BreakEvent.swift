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

    public init(
        id: UUID = UUID(), scheduledAt: Date, duration: TimeInterval,
        level: DisciplineLevel, scheduleId: UUID?, isCounted: Bool = true
    ) {
        self.id = id; self.scheduledAt = scheduledAt; self.duration = duration
        self.level = level; self.scheduleId = scheduleId; self.isCounted = isCounted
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
