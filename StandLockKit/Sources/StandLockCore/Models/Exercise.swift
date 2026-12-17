import Foundation

public struct Exercise: Codable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let description: String
    public let durationSeconds: Int?

    public init(id: UUID = UUID(), title: String, description: String,
                durationSeconds: Int? = nil) {
        self.id = id; self.title = title; self.description = description
        self.durationSeconds = durationSeconds
    }

    /// The one text of a Pomodoro eye break (#163), in place of an exercise from the list. English
    /// here, a catalog key in the app.
    public static let lookAway = Exercise(
        title: "Look Far Away",
        description: "Look at something about 6 m (20 ft) away until the timer ends."
    )
}
