import Foundation
import Testing
@testable import StandLockCore

@Suite("Local State Snapshot Tests")
struct LocalStateSnapshotTests {
    /// 2026-12-20T12:00:00Z
    private static let now = Date(timeIntervalSince1970: 1797768000)

    private static func at(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    private static func session(_ cover: PomodoroCover, _ phase: PomodoroPhase, endsIn seconds: TimeInterval) -> PomodoroStatus {
        let configuration = PomodoroConfiguration(focus: 25 * 60, shortBreak: 5 * 60, longBreak: 15 * 60, rounds: 4, cover: cover)
        let session = PomodoroSession(startedAt: at(-600), configuration: configuration, phase: phase, phaseEnd: at(seconds))
        return PomodoroStatus(session: session, level: .gentle)
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let state: NextBreakState
        var pomodoro: PomodoroStatus?
        var breakEndsAt: Date?
        var interval: LocalStateSnapshot.IntervalPosition?
        var lastBreak: LocalStateSnapshot.LastBreak?
        let json: String
    }

    private static let standing = LocalStateSnapshot.IntervalPosition(label: "Standing", index: 1, count: 2)

    /// A renamed key or state string, or a session break, pause or deferral reported as working,
    /// silently breaks every reader of the file.
    @Test(arguments: [
        Case(testDescription: "counting down, labelled block, last break skipped",
             state: .countingDown(to: at(2700)), interval: standing,
             lastBreak: .init(outcome: .skipped, endedAt: at(-110)),
             json: #"{"interval":{"count":2,"index":1,"label":"Standing"},"lastBreak":{"endedAt":"2026-12-20T11:58:10Z","outcome":"skipped"},"pid":4821,"schemaVersion":1,"source":"schedule","state":"working","until":"2026-12-20T12:45:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "schedule break on screen",
             state: .breakActive, breakEndsAt: at(300), interval: standing,
             json: #"{"interval":{"count":2,"index":1,"label":"Standing"},"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"schedule","state":"break","until":"2026-12-20T12:05:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "paused",
             state: .paused(until: at(1800)),
             json: #"{"interval":null,"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"schedule","state":"paused","until":"2026-12-20T12:30:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "postponed",
             state: .deferred(.postponed),
             json: #"{"interval":null,"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"schedule","state":"postponed","until":null,"updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "deferred by the camera",
             state: .deferred(.cameraActive), interval: standing,
             json: #"{"interval":{"count":2,"index":1,"label":"Standing"},"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"schedule","state":"deferred","until":null,"updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "waiting for the user",
             state: .waitingForUser,
             json: #"{"interval":null,"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"schedule","state":"waiting","until":null,"updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "session, open break in focus-cover mode",
             state: .countingDown(to: at(240)), pomodoro: session(.focus, .shortBreak(afterRound: 1), endsIn: 240), interval: standing,
             json: #"{"interval":null,"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"pomodoro","state":"break","until":"2026-12-20T12:04:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "session, focus cover on screen",
             state: .breakActive, pomodoro: session(.focus, .focus(round: 2), endsIn: 1500), breakEndsAt: at(1500),
             json: #"{"interval":null,"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"pomodoro","state":"working","until":"2026-12-20T12:25:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "session, covered break on screen",
             state: .breakActive, pomodoro: session(.breaks, .shortBreak(afterRound: 1), endsIn: 300), breakEndsAt: at(300),
             json: #"{"interval":null,"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"pomodoro","state":"break","until":"2026-12-20T12:05:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "next break on a later day",
             state: .laterDay(next: at(86400)),
             json: #"{"interval":null,"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"schedule","state":"inactive","until":"2026-12-21T12:00:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "no schedules",
             state: .noSchedules,
             json: #"{"interval":null,"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"schedule","state":"inactive","until":null,"updatedAt":"2026-12-20T12:00:00Z"}"#),
        Case(testDescription: "blank label",
             state: .countingDown(to: at(600)), interval: .init(label: "  ", index: 0, count: 3),
             json: #"{"interval":{"count":3,"index":0,"label":null},"lastBreak":null,"pid":4821,"schemaVersion":1,"source":"schedule","state":"working","until":"2026-12-20T12:10:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#),
    ])
    func fileContents(_ c: Case) throws {
        let snapshot = LocalStateSnapshot(
            state: c.state, pomodoro: c.pomodoro, breakEndsAt: c.breakEndsAt,
            interval: c.interval, lastBreak: c.lastBreak, pid: 4821, now: Self.now
        )
        #expect(String(decoding: try snapshot.encoded(), as: UTF8.self) == c.json)
    }
}
