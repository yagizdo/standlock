/// What the menu bar icon draws for a `NextBreakState`.
public enum MenuBarIconGlyph: Equatable, Sendable {
    /// The progress slice. A break on screen is the full disc.
    case progress(Double)
    case paused
    /// A break that is due but held back, by the camera, the microphone or a full-screen app.
    case breakWaiting
    /// The ring alone: nothing is counting toward a break today.
    case idle
    case noSchedules

    public init(state: NextBreakState, progress: Double) {
        switch state {
        case .countingDown: self = .progress(progress)
        case .breakActive: self = .progress(1)
        case .paused: self = .paused
        case .deferred: self = .breakWaiting
        case .waitingForUser, .laterDay: self = .idle
        case .noSchedules, .noActiveSchedules: self = .noSchedules
        }
    }
}
