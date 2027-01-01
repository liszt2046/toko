import Foundation
import Testing
@testable import TokoCore

func payload(
    session: String? = "s1", api: Double? = 100,
    five: (Double, Double)? = nil, seven: (Double, Double)? = nil
) throws -> StatusLinePayload {
    var object: [String: Any] = [:]
    if let session { object["session_id"] = session }
    if let api { object["cost"] = ["total_api_duration_ms": api] }
    var limits: [String: Any] = [:]
    if let five { limits["five_hour"] = ["used_percentage": five.0, "resets_at": five.1] }
    if let seven { limits["seven_day"] = ["used_percentage": seven.0, "resets_at": seven.1] }
    if !limits.isEmpty { object["rate_limits"] = limits }
    return try .decode(JSONSerialization.data(withJSONObject: object))
}

func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

final class RefreshOnOpeningTests {
    private func snapshot(_ five: Double?, resets: Double = 9000, week: Double = 30, captured: Double = 0) -> Snapshot {
        Snapshot(
            fiveHour: five.map { LimitReading(usedPercentage: $0, resetsAt: date(resets), capturedAt: date(captured)) },
            sevenDay: LimitReading(usedPercentage: week, resetsAt: date(90_000), capturedAt: date(captured))
        )
    }

    private func refreshes(_ snapshot: Snapshot, now: Double, lastTried: Date = .distantPast) -> Bool {
        snapshot.shouldRefreshOnOpening(now: date(now), lastTried: lastTried)
    }

    @Test func onlyWhenTheFiguresAreOld() {
        #expect(!refreshes(snapshot(12), now: 299))
        #expect(refreshes(snapshot(12), now: 300))
        var uncertain = snapshot(12)
        uncertain.fiveHour?.mayBeOld = true
        #expect(refreshes(uncertain, now: 1))
    }

    @Test func notAgainRightAfterATry() {
        #expect(!refreshes(snapshot(12), now: 1000, lastTried: date(701)))
        #expect(refreshes(snapshot(12), now: 1000, lastTried: date(700)))
    }

    @Test func neverStartsAFiveHourWindow() {
        #expect(!refreshes(snapshot(12, resets: 600), now: 600))
        #expect(!refreshes(Snapshot(), now: 1000))
        // Without a five-hour limit there is none to start.
        #expect(refreshes(snapshot(nil), now: 1000))
    }

    @Test func neverSpendsUsageCredits() {
        #expect(!refreshes(snapshot(100), now: 1000))
        #expect(!refreshes(snapshot(12, week: 100), now: 1000))
    }
}

final class RateLimitTests {
    @Test func decodesTheDocumentedExample() throws {
        let json = #"{"session_id":"abc","cost":{"total_api_duration_ms":2300},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},"seven_day":{"used_percentage":41.2,"resets_at":1738857600},"spend_limit":{"used_percentage":62.8,"resets_at":1740787200}}}"#
        let decoded = try StatusLinePayload.decode(Data(json.utf8))
        #expect(decoded.reading(for: .fiveHour, capturedAt: date(1_738_420_000))?.usedPercentage == 23.5)
        #expect(decoded.reading(for: .sevenDay, capturedAt: date(1_738_420_000))?.resetsAt == date(1_738_857_600))
    }

    @Test func missingOrNonsenseLimitsGiveNoReading() throws {
        #expect(try payload().reading(for: .fiveHour, capturedAt: date(0)) == nil)
        #expect(try payload(five: (-1, 5000)).reading(for: .fiveHour, capturedAt: date(0)) == nil)
        #expect(try payload(five: (10, 0)).reading(for: .fiveHour, capturedAt: date(0)) == nil)
        let empty = try StatusLinePayload.decode(Data(#"{"rate_limits":{"five_hour":{}}}"#.utf8))
        #expect(empty.reading(for: .fiveHour, capturedAt: date(0)) == nil)
    }

    /// A session as it normally looks: seen before its first response.
    private func start(_ session: String = "s1", in snapshot: inout Snapshot, at time: Double = 0) throws {
        snapshot.merge(try payload(session: session, api: 0), now: date(time))
    }

    @Test func payloadWithoutLimitsKeepsEarlierReadings() throws {
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(five: (10, 5000), seven: (20, 9000)), now: date(1000))
        snapshot.merge(try payload(session: "s2"), now: date(1100))
        #expect(snapshot.fiveHour?.usedPercentage == 10)
    }

    @Test func oneMissingWindowKeepsTheOther() throws {
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(five: (10, 5000), seven: (20, 9000)), now: date(1000))
        snapshot.merge(try payload(api: 200, seven: (25, 9000)), now: date(1100))
        #expect(snapshot.fiveHour?.usedPercentage == 10)
        #expect(snapshot.sevenDay?.usedPercentage == 25)
    }

    @Test func aNewSessionsFirstResponseIsCurrent() throws {
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(five: (10, 5000)), now: date(1000))
        #expect(snapshot.fiveHour?.mayBeOld == nil)
        #expect(snapshot.fiveHour?.capturedAt == date(1000))
    }

    @Test func aSessionFromBeforeConnectingMayBeOld() throws {
        var snapshot = Snapshot()
        snapshot.merge(try payload(five: (10, 5000)), now: date(1000))
        #expect(snapshot.fiveHour?.mayBeOld == true)
        // Its next response settles it.
        snapshot.merge(try payload(api: 200, five: (12, 5000)), now: date(1100))
        #expect(snapshot.fiveHour?.usedPercentage == 12)
        #expect(snapshot.fiveHour?.mayBeOld == nil)
    }

    @Test func connectingWithSeveralSessionsOpenKeepsTheNewestFigure() throws {
        for order in [["busy", "idle"], ["idle", "busy"]] {
            var snapshot = Snapshot()
            for name in order {
                snapshot.merge(try payload(session: name, five: (name == "busy" ? 60 : 10, 5000)), now: date(1000))
            }
            #expect(snapshot.fiveHour?.usedPercentage == 60)
            #expect(snapshot.fiveHour?.mayBeOld == true)
        }
    }

    @Test func anUnknownSessionNeitherLowersNorRefreshes() throws {
        var snapshot = Snapshot()
        try start("busy", in: &snapshot)
        snapshot.merge(try payload(session: "busy", five: (60, 5000)), now: date(1000))
        snapshot.merge(try payload(session: "idle", five: (10, 5000)), now: date(1100))
        snapshot.merge(try payload(session: "same", five: (60, 5000)), now: date(1200))
        snapshot.merge(try payload(session: "last window", five: (95, 3000)), now: date(1300))
        #expect(snapshot.fiveHour?.usedPercentage == 60)
        #expect(snapshot.fiveHour?.capturedAt == date(1000))
        #expect(snapshot.fiveHour?.mayBeOld == nil)
    }

    @Test func idleSessionNeitherOverwritesNorRefreshes() throws {
        var snapshot = Snapshot()
        try start("idle", in: &snapshot)
        try start("busy", in: &snapshot)
        snapshot.merge(try payload(session: "idle", five: (10, 5000)), now: date(1000))
        snapshot.merge(try payload(session: "busy", five: (40, 5000)), now: date(1100))
        #expect(!snapshot.merge(try payload(session: "idle", five: (10, 5000)), now: date(1200)))
        #expect(snapshot.fiveHour?.usedPercentage == 40)
        #expect(snapshot.fiveHour?.capturedAt == date(1100))
    }

    @Test func overlappingSessionsKeepTheHigherFigure() throws {
        var snapshot = Snapshot()
        try start("a", in: &snapshot)
        try start("b", in: &snapshot)
        snapshot.merge(try payload(session: "a", api: 1, five: (38, 5000)), now: date(1000))
        snapshot.merge(try payload(session: "b", api: 1, five: (45, 5000)), now: date(1100))
        snapshot.merge(try payload(session: "a", api: 2, five: (40, 5010)), now: date(1200))
        #expect(snapshot.fiveHour?.usedPercentage == 45)
    }

    @Test func newNumbersCountEvenIfTheApiTimeLags() throws {
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(api: 100, five: (10, 5000)), now: date(1000))
        snapshot.merge(try payload(api: 100, five: (15, 5000)), now: date(1100))
        #expect(snapshot.fiveHour?.usedPercentage == 15)
    }

    @Test func windowDroppingOutOfAnIdleSessionIsNotNews() throws {
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(five: (10, 5000), seven: (20, 90_000)), now: date(1000))
        #expect(!snapshot.merge(try payload(seven: (20, 90_000)), now: date(6000)))
        #expect(snapshot.sevenDay?.capturedAt == date(1000))
    }

    @Test func samePercentageAfterANewResponseCountsAsFresh() throws {
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(api: 100, five: (10, 5000)), now: date(1000))
        #expect(snapshot.merge(try payload(api: 150, five: (10, 5000)), now: date(1500)))
        #expect(snapshot.fiveHour?.capturedAt == date(1500))
    }

    @Test func lowerPercentageInOneSessionIsAccepted() throws {
        // Limits can be reset early, and people switch accounts.
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(api: 100, five: (80, 5000)), now: date(1000))
        snapshot.merge(try payload(api: 200, five: (3, 5000)), now: date(1100))
        #expect(snapshot.fiveHour?.usedPercentage == 3)
    }

    @Test func aNewWindowReplacesTheOldOneWhateverItsFigure() throws {
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(api: 1, five: (80, 5000)), now: date(1000))
        snapshot.merge(try payload(api: 2, five: (2, 9000)), now: date(1100))
        #expect(snapshot.fiveHour?.usedPercentage == 2)
    }

    @Test func signingInForgetsFiguresButNotSessions() throws {
        var snapshot = Snapshot()
        try start(in: &snapshot)
        snapshot.merge(try payload(five: (80, 5000), seven: (70, 9000)), now: date(1000))
        snapshot.forgetReadings()
        #expect(!snapshot.hasReadings)
        snapshot.merge(try payload(five: (80, 5000), seven: (70, 9000)), now: date(1100))
        #expect(!snapshot.hasReadings, "a repeat from the earlier account must not come back")
    }

    @Test func readsSnapshotsFromEarlierVersions() throws {
        let old = #"{"fiveHour":{"capturedAt":1,"resetsAt":9,"usedPercentage":12},"sessions":{}}"#
        let snapshot = try SnapshotStore.decoder.decode(Snapshot.self, from: Data(old.utf8))
        #expect(snapshot.fiveHour?.usedPercentage == 12)
    }

    @Test func readingEndsAtItsReset() throws {
        var snapshot = Snapshot()
        snapshot.merge(try payload(five: (80, 5000)), now: date(1000))
        #expect(snapshot.current(.fiveHour, now: date(4999)) != nil)
        #expect(snapshot.current(.fiveHour, now: date(5000)) == nil)
        snapshot.merge(try payload(api: 300, five: (90, 5000)), now: date(6000))
        #expect(snapshot.fiveHour?.usedPercentage == 80, "a reading of a window that is over is ignored")
    }

    @Test func forgetsOldSessions() throws {
        var snapshot = Snapshot()
        snapshot.merge(try payload(session: "old", api: 1), now: date(0))
        snapshot.merge(try payload(session: "new", api: 1), now: date(9 * 86_400))
        #expect(Array(snapshot.sessions.keys) == ["new"])
    }
}

final class ForecastTests {
    private func reading(_ used: Double, elapsed: Double, kind: LimitKind = .fiveHour) -> LimitReading {
        LimitReading(usedPercentage: used, resetsAt: date(kind.length), capturedAt: date(elapsed))
    }

    @Test func runsOutBeforeReset() {
        #expect(Forecast.make(for: reading(50, elapsed: 3600), kind: .fiveHour) == .runsOut(at: date(7200)))
    }

    @Test func lastsUntilReset() {
        #expect(Forecast.make(for: reading(10, elapsed: 9000), kind: .fiveHour) == .lasts(projectedPercentage: 20))
    }

    @Test func exhausted() {
        #expect(Forecast.make(for: reading(100, elapsed: 60), kind: .fiveHour) == .exhausted)
    }

    @Test func staysQuietWithTooLittleData() {
        #expect(Forecast.make(for: reading(5, elapsed: 600), kind: .fiveHour) == nil)
        #expect(Forecast.make(for: reading(0.5, elapsed: 9000), kind: .fiveHour) == nil)
        #expect(Forecast.make(for: reading(5, elapsed: -10), kind: .fiveHour) == nil)
    }

    @Test func startsAtFivePercentOfTheWindow() {
        #expect(Forecast.make(for: reading(5, elapsed: 899), kind: .fiveHour) == nil)
        #expect(Forecast.make(for: reading(5, elapsed: 900), kind: .fiveHour) != nil)
    }

    @Test func weeklyWindowUsesItsOwnLength() {
        #expect(Forecast.make(for: reading(25, elapsed: 3.5 * 86_400, kind: .sevenDay), kind: .sevenDay) == .lasts(projectedPercentage: 50))
    }
}
