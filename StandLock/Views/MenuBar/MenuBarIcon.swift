import AppKit
import StandLockCore

enum MenuBarIcon {
    static func make(_ glyph: MenuBarIconGlyph, accessibilityDescription: String? = nil) -> NSImage {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let outerRadius: CGFloat = 6.5
            let strokeWidth: CGFloat = 1.5
            let fillRadius: CGFloat = outerRadius - strokeWidth

            NSColor.black.setStroke()
            NSColor.black.setFill()

            let circleRect = CGRect(
                x: center.x - outerRadius, y: center.y - outerRadius,
                width: outerRadius * 2, height: outerRadius * 2
            )
            let circle = NSBezierPath(ovalIn: circleRect)
            circle.lineWidth = strokeWidth
            if glyph == .noSchedules {
                // Eight dashes, each a little longer than its gap.
                let segment = 2 * .pi * outerRadius / 8
                circle.setLineDash([segment * 0.55, segment * 0.45], count: 2, phase: 0)
                circle.lineCapStyle = .butt
            }
            circle.stroke()

            switch glyph {
            case .progress(let progress):
                drawProgress(progress, center: center, radius: fillRadius)
            case .paused:
                let barWidth: CGFloat = 1.6
                let barHeight: CGFloat = 5.5
                let gap: CGFloat = 1.6
                for x in [center.x - gap / 2 - barWidth, center.x + gap / 2] {
                    NSBezierPath(rect: CGRect(
                        x: x, y: center.y - barHeight / 2, width: barWidth, height: barHeight
                    )).fill()
                }
            case .breakWaiting:
                let hands = NSBezierPath()
                hands.lineWidth = 1.4
                hands.lineCapStyle = .round
                hands.lineJoinStyle = .round
                hands.move(to: CGPoint(x: center.x, y: center.y + 3.6))
                hands.line(to: center)
                hands.line(to: CGPoint(x: center.x + 2.6, y: center.y))
                hands.stroke()
            case .idle, .noSchedules:
                break
            }

            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    /// What VoiceOver says for the icon: one panel title per state. The panel's finer titles
    /// ("Break soon", "Time to stand", "Focus 1/4") are not used here.
    static func accessibilityTitle(
        for state: NextBreakState, pomodoroPhase: PomodoroPhase?
    ) -> LocalizedStringResource {
        // An open Pomodoro break reads `.countingDown`; "Working" would contradict the panel.
        switch pomodoroPhase {
        case .shortBreak: return "Short break"
        case .longBreak: return "Long break"
        case .focus, nil: break
        }
        return switch state {
        case .countingDown: "Working"
        case .breakActive: "Break in progress"
        case .paused: "Paused"
        case .deferred: "Break waiting"
        case .waitingForUser: "Waiting for you"
        case .laterDay: "No more breaks today"
        case .noSchedules: "No schedules configured"
        case .noActiveSchedules: "No active schedules"
        }
    }

    private static func drawProgress(_ progress: Double, center: CGPoint, radius: CGFloat) {
        switch ProgressDisplayBranch(progress: progress) {
        case .empty:
            break
        case .full:
            let fillRect = CGRect(
                x: center.x - radius, y: center.y - radius,
                width: radius * 2, height: radius * 2
            )
            NSBezierPath(ovalIn: fillRect).fill()
        case .partial:
            let clamped = min(1.0, max(0.0, progress))
            let startAngle: CGFloat = 90
            let endAngle = 90 - 360 * clamped
            let sector = NSBezierPath()
            sector.move(to: center)
            sector.appendArc(
                withCenter: center, radius: radius,
                startAngle: startAngle, endAngle: endAngle,
                clockwise: true
            )
            sector.close()
            sector.fill()
        }
    }
}
