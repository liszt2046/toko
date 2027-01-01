import Foundation
import Testing
@testable import TokoCore

final class PresentationTests {
    private let presenter = Presenter(timeZone: TimeZone(identifier: "Asia/Taipei")!, uses12HourClock: false)

    private func reading(_ used: Double, resets: Double, captured: Double = 0) -> LimitReading {
        LimitReading(usedPercentage: used, resetsAt: date(resets), capturedAt: date(captured))
    }

    @Test func toolTipShowsTheCurrentWindow() {
        let snapshot = Snapshot(fiveHour: reading(12.4, resets: 4800), sevenDay: reading(31, resets: 90_000))
        #expect(presenter.toolTip(snapshot, now: date(0)) == "Claude 5 小時額度：已用 12%\n1 小時 20 分鐘後重置")
        #expect(presenter.toolTip(snapshot, now: date(1200))
            == "Claude 5 小時額度：至少已用 12%（20 分鐘前更新）\n1 小時後重置")
        #expect(presenter.toolTip(snapshot, now: date(4800)) == "Claude 5 小時額度：上一段已結束，尚無新的用量資料")
        #expect(presenter.toolTip(Snapshot(), now: date(0)) == "Claude 5 小時額度：尚無資料")
    }

    @Test func accountsWithoutAFiveHourLimitSeeTheWeek() {
        let never = Snapshot(sevenDay: reading(34, resets: 90_000))
        #expect(never.lacksFiveHourLimit)
        #expect(presenter.menuBarTitle(never, now: date(0)) == "7d 34%")
        #expect(presenter.menuBarTitle(never, now: date(90_000)) == "7d –")
        #expect(presenter.toolTip(never, now: date(0)) == "Claude 每週額度：已用 34%\n1 天 1 小時後重置")

        // A response after the last window that brought no new one.
        var noLonger = Snapshot(fiveHour: reading(12, resets: 600), sevenDay: reading(34, resets: 90_000, captured: 700))
        #expect(presenter.menuBarTitle(noLonger, now: date(700)) == "7d 34%")
        #expect(presenter.rows(noLonger, now: date(700)).map(\.kind) == [.sevenDay])
        // Old news proves nothing.
        noLonger.sevenDay?.mayBeOld = true
        #expect(presenter.menuBarTitle(noLonger, now: date(700)) == "–")
        #expect(!Snapshot().lacksFiveHourLimit)
        #expect(!Snapshot(fiveHour: reading(12, resets: 600)).lacksFiveHourLimit)
    }

    @Test func hoveringTellsWhenTheWeekIsNearlyUsedUp() {
        func tip(_ week: Double, now: Double = 0) -> String {
            presenter.toolTip(
                Snapshot(fiveHour: reading(5, resets: 4800), sevenDay: reading(week, resets: 90_000)), now: date(now)
            )
        }
        #expect(!tip(89).contains("每週"))
        #expect(tip(92).hasSuffix("\n每週額度：已用 92%"))
        #expect(tip(100).hasSuffix("\n每週額度已用完，週五 09:00 重置"))
        // Also once the five-hour window has ended.
        #expect(tip(100, now: 5000).hasSuffix("\n每週額度已用完，週五 09:00 重置"))
    }

    @Test func theMenuBarTurnsRedForEitherLimitButKeepsItsFigure() {
        func snapshot(_ five: Double, _ week: Double) -> Snapshot {
            // Late in both windows, so that no forecast plays a part.
            Snapshot(fiveHour: reading(five, resets: 600), sevenDay: reading(week, resets: 600))
        }
        #expect(!snapshot(89, 89).isNearlyUsedUp(now: date(0)))
        #expect(snapshot(90, 5).isNearlyUsedUp(now: date(0)))
        #expect(snapshot(5, 90).isNearlyUsedUp(now: date(0)))
        #expect(presenter.menuBarTitle(snapshot(5, 90), now: date(0)) == "5%")
        // Back to normal after the reset, and nothing to warn of without data.
        #expect(!snapshot(90, 90).isNearlyUsedUp(now: date(600)))
        #expect(!Snapshot().isNearlyUsedUp(now: date(0)))
    }

    @Test func theMenuBarShowsFiguresOnlyWhenTheyApply() {
        var dashboard = Dashboard()
        dashboard.claudeFound = true
        dashboard.isConnected = true
        dashboard.auth = AuthStatus(isLoggedIn: true)
        dashboard.snapshot = Snapshot(fiveHour: reading(5, resets: 600), sevenDay: reading(95, resets: 600))
        let ready = presenter.menuBar(dashboard, now: date(0))
        #expect(ready.title == "5%")
        #expect(ready.fraction == 0.05)
        #expect(ready.isCritical)
        #expect(ready.toolTip.contains("每週額度：已用 95%"))

        // Another account's figures must not stay after signing out.
        dashboard.auth = AuthStatus(isLoggedIn: false)
        #expect(presenter.menuBar(dashboard, now: date(0)) == MenuBarContent(
            title: "–", toolTip: "Toko：點一下查看狀態", fraction: 0, isCritical: false
        ))
    }

    @Test func clocksFollowTheTwelveHourSetting() {
        let twelve = Presenter(timeZone: presenter.timeZone, uses12HourClock: true)
        #expect(twelve.clock(date(6 * 3600), now: date(0)) == "下午2:00")
        #expect(twelve.clock(date(30 * 3600), now: date(0)) == "週五 下午2:00")
        #expect(presenter.clock(date(6 * 3600), now: date(0)) == "14:00")
    }

    @Test func updateTimeFollowsTheOlderReading() {
        let snapshot = Snapshot(
            fiveHour: reading(1, resets: 9000, captured: 590), sevenDay: reading(1, resets: 9000, captured: 300)
        )
        #expect(presenter.updated(snapshot, now: date(600)) == "5 分鐘前更新")
        #expect(presenter.updated(Snapshot(), now: date(600)) == nil)
    }

    @Test func oldDataIsMarkedAndGivesNoForecast() {
        let snapshot = Snapshot(fiveHour: reading(50, resets: 14_400))
        #expect(!presenter.rows(snapshot, now: date(900))[0].isStale)
        #expect(presenter.rows(snapshot, now: date(900))[0].forecast != nil)
        let stale = presenter.rows(snapshot, now: date(901))[0]
        #expect(stale.isStale)
        #expect(stale.forecast == nil)
        #expect(stale.elapsed == nil)
        #expect(stale.percentage == "≥50%")
    }

    @Test func anEndedWindowKeepsItsRow() {
        let snapshot = Snapshot(fiveHour: reading(90, resets: 100), sevenDay: reading(30, resets: 9000))
        let rows = presenter.rows(snapshot, now: date(100))
        #expect(rows.map(\.kind) == [.fiveHour, .sevenDay])
        #expect(rows[0].percentage == "–")
        #expect(rows[0].fraction == 0)
        #expect(rows[0].elapsed == nil)
        #expect(rows[0].reset.hasPrefix("上一段 5 小時已結束"))
        // Accounts without a five-hour limit don't get a row for it.
        #expect(presenter.rows(Snapshot(sevenDay: reading(30, resets: 9000)), now: date(0)).map(\.kind) == [.sevenDay])
    }

    @Test func aUsedUpLimitStaysAWarningUntilItsReset() {
        let snapshot = Snapshot(fiveHour: reading(100, resets: 14_400))
        let row = presenter.rows(snapshot, now: date(14_000))[0]
        #expect(row.percentage == "100%")
        #expect(row.forecast == "額度已用完")
        #expect(row.level == .critical)
        #expect(!row.isStale)
        #expect(presenter.menuBarTitle(snapshot, now: date(14_000)) == "100%")
    }

    @Test func uncertainDataIsNeverShownAsCurrent() {
        var uncertain = reading(50, resets: 14_400)
        uncertain.mayBeOld = true
        let snapshot = Snapshot(fiveHour: uncertain)
        #expect(presenter.menuBarTitle(snapshot, now: date(0)) == "≥50%")
        #expect(presenter.updated(snapshot, now: date(0)) == "可能不是最新")
        #expect(presenter.toolTip(snapshot, now: date(0)).contains("可能不是最新"))
        #expect(presenter.rows(snapshot, now: date(0))[0].forecast == nil)
    }

    @Test func voiceOverGetsTheWholeRow() {
        let snapshot = Snapshot(fiveHour: reading(50, resets: 14_400))
        #expect(presenter.rows(snapshot, now: date(60))[0].spoken
            == "警告，已用 50%，時間已過 20%，3 小時 59 分鐘後重置，照平均速度，約 09:00 用完")
        #expect(presenter.rows(snapshot, now: date(1200))[0].spoken == "至少已用 50%，3 小時 40 分鐘後重置")
    }

    @Test func minutesAreLeftOutOfOldUpdateTimes() {
        let snapshot = Snapshot(sevenDay: reading(1, resets: 90_000))
        #expect(presenter.updated(snapshot, now: date(3599)) == "1 小時前更新")
        #expect(presenter.updated(snapshot, now: date(3 * 3600 + 720)) == "3 小時前更新")
        #expect(presenter.updated(snapshot, now: date(30)) == "剛剛更新")
    }

    @Test func aLoginItemTurnedOffInSystemSettingsStaysOff() {
        func again(_ wanted: Bool, _ state: LoginItem.State, changed: Bool = true) -> Bool {
            LoginItem.shouldRegisterAgain(wanted: wanted, state: state, appHasChanged: changed)
        }
        #expect(again(true, .off))
        #expect(!again(true, .off, changed: false))
        #expect(!again(true, .needsApproval))
        #expect(!again(true, .on))
        #expect(!again(false, .off))
    }

    @Test func levelsFollowUsageAndForecastAndOutliveOldData() {
        // Late in the window, so that the forecast itself is calm.
        func level(_ used: Double, now: Double = 0) -> Level {
            presenter.rows(Snapshot(fiveHour: reading(used, resets: 600)), now: date(now))[0].level
        }
        #expect(level(20) == .normal)
        #expect(level(69.9) == .normal)
        #expect(level(89.9) == .normal)
        #expect(level(90) == .critical)
        #expect(level(90, now: 599) == .critical)
        let old = presenter.rows(Snapshot(fiveHour: reading(92, resets: 9000)), now: date(2000))[0]
        #expect(old.isStale)
        #expect(old.level == .critical)
        #expect(old.spoken.hasPrefix("嚴重警告"))
    }

    @Test func theBarNeverOverflows() {
        let row = presenter.rows(Snapshot(fiveHour: reading(130, resets: 14_400)), now: date(0))[0]
        #expect(row.fraction == 1)
        #expect(row.percentage == "130%")
    }

    @Test func aRunOutTimeThatHasPassedIsNotShown() {
        // Used up at 600 s at this pace, and nothing heard since 0 s.
        let snapshot = Snapshot(fiveHour: reading(96, resets: 3600))
        #expect(presenter.rows(snapshot, now: date(800))[0].forecast
            == "照平均速度，可能快用完了")
    }

    @Test func nearlyFullIsNotShownAsFull() {
        #expect(presenter.percentage(reading(99.9, resets: 100), now: date(0)) == "99%")
    }

    @Test func durations() {
        #expect(presenter.duration(10) == "1 分鐘")
        #expect(presenter.duration(3600) == "1 小時")
        #expect(presenter.duration(86_400) == "1 天")
        #expect(presenter.duration(3601) == "1 小時 1 分鐘")
    }

    @Test func tokenCounts() {
        #expect([0, 999, 1500, 999_949, 999_950, 2_340_000, 1_200_000_000].map(presenter.tokens) == ["0", "999", "1.5K", "999.9K", "1.0M", "2.3M", "1.2B"])
    }

    @Test func otherDaysShowTheWeekday() {
        // 1970-01-01 was a Thursday.
        let snapshot = Snapshot(sevenDay: reading(1, resets: 6 * 86_400))
        #expect(presenter.rows(snapshot, now: date(0))[0].reset == "6 天後重置 · 週三 08:00")
    }

    @Test func statusLineText() {
        let snapshot = Snapshot(fiveHour: reading(72, resets: 4800), sevenDay: reading(41, resets: 90_000))
        #expect(presenter.statusLine(snapshot, now: date(0)) == "5h 72% · 7d 41%")
        #expect(presenter.statusLine(snapshot, now: date(4800)) == "7d ≥41%")
    }

}

final class DashboardTests {
    @Test func stages() {
        var dashboard = Dashboard()
        #expect(dashboard.stage == .loading)
        dashboard.claudeFound = false
        #expect(dashboard.stage == .claudeMissing)
        dashboard.claudeFound = true
        #expect(dashboard.stage == .loading)
        dashboard.auth = AuthStatus(isLoggedIn: false)
        #expect(dashboard.stage == .signedOut)
        dashboard.auth = AuthStatus(isLoggedIn: true, method: "api_key")
        #expect(dashboard.stage == .noSubscription)
        dashboard.auth = AuthStatus(isLoggedIn: true, method: "claude.ai")
        #expect(dashboard.stage == .connectStatusLine)
        dashboard.isConnected = true
        #expect(dashboard.stage == .waitingForData)
        dashboard.snapshot.fiveHour = LimitReading(usedPercentage: 1, resetsAt: date(10), capturedAt: date(0))
        #expect(dashboard.stage == .ready)
    }

    @Test func authStatus() throws {
        func parse(_ code: Int32, _ text: String) throws -> AuthStatus {
            try .parse(ProcessResult(exitCode: code, output: Data(text.utf8)))
        }
        let full = try parse(0, #"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max_20x","configDirectory":"/c"}"#)
        #expect(full.planName == "Max 20x")
        #expect(full.configDirectory == "/c")
        #expect(try parse(0, "future format").isLoggedIn)
        #expect(try parse(0, "{}").planName == nil)
        #expect(try !parse(1, #"{"authMethod":"none"}"#).isLoggedIn)
    }

    @Test func aBrokenClaudeIsNotASignOut() {
        for code: Int32 in [2, 9, 126, 127, 143] {
            #expect(throws: ProcessError.failed(exitCode: code)) {
                try AuthStatus.parse(ProcessResult(exitCode: code, output: Data()))
            }
        }
        // Signed out and crashed both end with 1; only one brings a report.
        for output in ["", "Error: Cannot find module", "{}"] {
            #expect(throws: ProcessError.failed(exitCode: 1)) {
                try AuthStatus.parse(ProcessResult(exitCode: 1, output: Data(output.utf8)))
            }
        }
    }

    @Test func figuresShowWhileTheSignInIsUnknown() {
        var dashboard = Dashboard()
        dashboard.isConnected = true
        dashboard.snapshot.fiveHour = LimitReading(usedPercentage: 1, resetsAt: date(10), capturedAt: date(0))
        #expect(dashboard.stage == .ready)
        dashboard.claudeFound = true
        #expect(dashboard.stage == .ready)
        dashboard.auth = AuthStatus(isLoggedIn: false)
        #expect(dashboard.stage == .signedOut)
    }

    @Test func noticesGoAwayWhenTheirCauseDoes() {
        let (signedIn, signedOut) = (AuthStatus(isLoggedIn: true), AuthStatus(isLoggedIn: false))
        #expect(Notice(.status, "").isResolved(by: signedOut))
        #expect(Notice(.signIn, "").isResolved(by: signedIn))
        #expect(!Notice(.signIn, "").isResolved(by: signedOut))
        #expect(!Notice(.refresh, "").isResolved(by: signedIn))
        #expect(!Notice(.connection, "").isResolved(by: signedIn))

        let failed = Notice(.refresh, "", since: date(100))
        func snapshot(_ captured: Double) -> Snapshot {
            Snapshot(fiveHour: LimitReading(usedPercentage: 1, resetsAt: date(900), capturedAt: date(captured)))
        }
        #expect(!failed.isResolved(by: Snapshot()))
        #expect(!failed.isResolved(by: snapshot(50)))
        #expect(failed.isResolved(by: snapshot(101)))
        #expect(!Notice(.status, "", since: date(100)).isResolved(by: snapshot(101)))
    }

    @Test func retriesSlowDownAndStartOver() {
        var delay = RetryDelay()
        #expect(delay.seconds == 0)
        var seen: [Double] = []
        for _ in 0..<8 { delay.failed(); seen.append(delay.seconds) }
        #expect(seen == [15, 30, 60, 120, 240, 480, 600, 600])
        delay.succeeded()
        #expect(delay.seconds == 0)
        #expect(!delay.isRetrying)
        delay.failed()
        #expect(delay.isRetrying)
    }
}
