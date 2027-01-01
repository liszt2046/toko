import Foundation

/// A straight-line projection from the average pace since the window began.
public enum Forecast: Equatable, Sendable {
    case exhausted
    case runsOut(at: Date)
    case lasts(projectedPercentage: Double)

    /// Returns nil when there is too little to go on: less than 5% of the
    /// window has passed, or almost nothing has been used.
    public static func make(for reading: LimitReading, kind: LimitKind) -> Forecast? {
        if reading.usedPercentage >= 100 { return .exhausted }
        let start = reading.resetsAt.addingTimeInterval(-kind.length)
        let elapsed = reading.capturedAt.timeIntervalSince(start)
        guard elapsed >= kind.length * 0.05, elapsed <= kind.length, reading.usedPercentage >= 1
        else { return nil }

        let pace = reading.usedPercentage / elapsed
        let runOut = reading.capturedAt.addingTimeInterval((100 - reading.usedPercentage) / pace)
        return runOut < reading.resetsAt
            ? .runsOut(at: runOut)
            : .lasts(projectedPercentage: pace * kind.length)
    }
}
