import Foundation
import Testing
@testable import TokoCore

final class PresentationTests {
    private let chinese = Presenter(language: .chinese, timeZone: TimeZone(identifier: "Asia/Taipei")!, uses12HourClock: false)
    private let english = Presenter(language: .english, timeZone: TimeZone(identifier: "UTC")!, uses12HourClock: false)

    private func reading(_ used: Double, resets: Double, captured: Double = 0) -> LimitReading {
        LimitReading(usedPercentage: used, resetsAt: date(resets), capturedAt: date(captured))
    }

    @Test func toolTipShowsTheCurrentWindow() {
        let snapshot = Snapshot(fiveHour: reading(12.4, resets: 4800), sevenDay: reading(31, resets: 90_000))
        #expect(chinese.toolTip(snapshot, now: date(0)) == "Claude 5 小時額度：已用 12%\n1 小時 20 分鐘後重置")
        #expect(english.toolTip(snapshot, now: date(1200))
            == "Claude 5-hour limit: at least 12% used (updated 20m ago)\nResets in 1h")
        #expect(chinese.toolTip(snapshot, now: date(4800)) == "Claude 5 小時額度：上一段已結束，尚無新的用量資料")
        #expect(chinese.toolTip(Snapshot(), now: date(0)) == "Claude 5 小時額度：尚無資料")
    }

    @Test func accountsWithoutAFiveHourLimitSeeTheWeek() {
        let never = Snapshot(sevenDay: reading(34, resets: 90_000))
        #expect(never.lacksFiveHourLimit)
        #expect(english.menuBarTitle(never, now: date(0)) == "7d 34%")
        #expect(english.menuBarTitle(never, now: date(90_000)) == "7d –")
        #expect(english.toolTip(never, now: date(0)) == "Claude weekly limit: 34% used\nResets in 1d 1h")

        // A response after the last window that brought no new one.
        var noLonger = Snapshot(fiveHour: reading(12, resets: 600), sevenDay: reading(34, resets: 90_000, captured: 700))
        #expect(english.menuBarTitle(noLonger, now: date(700)) == "7d 34%")
        #expect(english.rows(noLonger, now: date(700)).map(\.kind) == [.sevenDay])
        // Old news proves nothing.
        noLonger.sevenDay?.mayBeOld = true
        #expect(english.menuBarTitle(noLonger, now: date(700)) == "–")
        #expect(!Snapshot().lacksFiveHourLimit)
        #expect(!Snapshot(fiveHour: reading(12, resets: 600)).lacksFiveHourLimit)
    }

    @Test func hoveringTellsWhenTheWeekIsNearlyUsedUp() {
        func tip(_ week: Double, now: Double = 0) -> String {
            chinese.toolTip(
                Snapshot(fiveHour: reading(5, resets: 4800), sevenDay: reading(week, resets: 90_000)), now: date(now)
            )
        }
        #expect(!tip(89).contains("每週"))
        #expect(tip(92).hasSuffix("\n每週額度：已用 92%"))
        #expect(tip(100).hasSuffix("\n每週額度已用完，1 月 2 日 09:00 重置"))
        // Also once the five-hour window has ended.
        #expect(tip(100, now: 5000).hasSuffix("\n每週額度已用完，1 月 2 日 09:00 重置"))
    }

    @Test func theMenuBarTurnsRedForEitherLimitButKeepsItsFigure() {
        func snapshot(_ five: Double, _ week: Double) -> Snapshot {
            // Late in both windows, so that no forecast plays a part.
            Snapshot(fiveHour: reading(five, resets: 600), sevenDay: reading(week, resets: 600))
        }
        #expect(!snapshot(89, 89).isNearlyUsedUp(now: date(0)))
        #expect(snapshot(90, 5).isNearlyUsedUp(now: date(0)))
        #expect(snapshot(5, 90).isNearlyUsedUp(now: date(0)))
        #expect(english.menuBarTitle(snapshot(5, 90), now: date(0)) == "5%")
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
        let ready = english.menuBar(dashboard, now: date(0))
        #expect(ready.title == "5%")
        #expect(ready.fraction == 0.05)
        #expect(ready.isCritical)
        #expect(ready.toolTip.contains("Weekly limit: 95% used"))
        #expect(ready.spoken.contains("Resets in 10 minutes"))

        // Another account's figures must not stay after signing out.
        dashboard.auth = AuthStatus(isLoggedIn: false)
        #expect(english.menuBar(dashboard, now: date(0)) == MenuBarContent(
            title: "–", toolTip: "Toko: click to see the status", spoken: "Toko: click to see the status",
            fraction: 0, isCritical: false
        ))
    }

    @Test func clocksFollowTheTwelveHourSetting() {
        let taipei = Presenter(language: .chinese, timeZone: chinese.timeZone, uses12HourClock: true)
        let utc = Presenter(language: .english, timeZone: english.timeZone, uses12HourClock: true)
        #expect(taipei.clock(date(6 * 3600), now: date(0)) == "下午2:00")
        #expect(utc.clock(date(14 * 3600), now: date(0)) == "2:00 PM")
        #expect(utc.clock(date(38 * 3600), now: date(0)) == "Jan 2, 2:00 PM")
        #expect(english.clock(date(14 * 3600), now: date(0)) == "14:00")
    }

    @Test func voiceOverHearsWholeWords() {
        #expect(english.spokenDuration(3 * 3600 + 24 * 60) == "3 hours 24 minutes")
        #expect(english.spokenDuration(86_400 + 3600) == "1 day 1 hour")
        #expect(chinese.spokenDuration(3660) == "1 小時 1 分鐘")
        let snapshot = Snapshot(fiveHour: reading(12, resets: 4800))
        #expect(english.spokenSummary(snapshot, now: date(0)).hasSuffix("Resets in 1 hour 20 minutes"))
    }

    @Test func updateTimeFollowsTheOlderReading() {
        let snapshot = Snapshot(
            fiveHour: reading(1, resets: 9000, captured: 590), sevenDay: reading(1, resets: 9000, captured: 300)
        )
        #expect(english.updated(snapshot, now: date(600)) == "Updated 5m ago")
        #expect(chinese.updated(snapshot, now: date(600)) == "5 分鐘前更新")
        #expect(english.updated(Snapshot(), now: date(600)) == nil)
    }

    @Test func oldDataIsMarkedAndGivesNoForecast() {
        let snapshot = Snapshot(fiveHour: reading(50, resets: 14_400))
        #expect(!english.rows(snapshot, now: date(900))[0].isStale)
        #expect(english.rows(snapshot, now: date(900))[0].forecast != nil)
        let stale = english.rows(snapshot, now: date(901))[0]
        #expect(stale.isStale)
        #expect(stale.forecast == nil)
        #expect(stale.elapsed == nil)
        #expect(stale.percentage == "≥50%")
    }

    @Test func anEndedWindowKeepsItsRow() {
        let snapshot = Snapshot(fiveHour: reading(90, resets: 100), sevenDay: reading(30, resets: 9000))
        let rows = english.rows(snapshot, now: date(100))
        #expect(rows.map(\.kind) == [.fiveHour, .sevenDay])
        #expect(rows[0].percentage == "–")
        #expect(rows[0].fraction == 0)
        #expect(rows[0].elapsed == nil)
        #expect(rows[0].reset.hasPrefix("The last 5-hour window has ended"))
        // Accounts without a five-hour limit don't get a row for it.
        #expect(english.rows(Snapshot(sevenDay: reading(30, resets: 9000)), now: date(0)).map(\.kind) == [.sevenDay])
    }

    @Test func aUsedUpLimitStaysAWarningUntilItsReset() {
        let snapshot = Snapshot(fiveHour: reading(100, resets: 14_400))
        let row = english.rows(snapshot, now: date(14_000))[0]
        #expect(row.percentage == "100%")
        #expect(row.forecast == "Limit reached")
        #expect(row.level == .critical)
        #expect(!row.isStale)
        #expect(english.menuBarTitle(snapshot, now: date(14_000)) == "100%")
    }

    @Test func uncertainDataIsNeverShownAsCurrent() {
        var uncertain = reading(50, resets: 14_400)
        uncertain.mayBeOld = true
        let snapshot = Snapshot(fiveHour: uncertain)
        #expect(english.menuBarTitle(snapshot, now: date(0)) == "≥50%")
        #expect(english.updated(snapshot, now: date(0)) == "May be out of date")
        #expect(english.toolTip(snapshot, now: date(0)).contains("may be out of date"))
        #expect(english.rows(snapshot, now: date(0))[0].forecast == nil)
    }

    @Test func voiceOverGetsTheWholeRow() {
        let snapshot = Snapshot(fiveHour: reading(50, resets: 14_400))
        #expect(chinese.rows(snapshot, now: date(60))[0].spoken
            == "警告，已用 50%，時間已過 20%，3 小時 59 分鐘後重置，12:00，照平均速度，約 09:00 用完")
        #expect(english.rows(snapshot, now: date(1200))[0].spoken == "at least 50% used, resets in 3 hours 40 minutes, 04:00")
    }

    @Test func minutesAreLeftOutOfOldUpdateTimes() {
        let snapshot = Snapshot(sevenDay: reading(1, resets: 90_000))
        #expect(english.updated(snapshot, now: date(3599)) == "Updated 1h ago")
        #expect(english.updated(snapshot, now: date(3 * 3600 + 720)) == "Updated 3h ago")
        #expect(chinese.updated(snapshot, now: date(30)) == "剛剛更新")
    }

    @Test func aChosenLanguageWinsAndSurvivesARestart() {
        for choice in [LanguageChoice.system, .fixed(.chinese), .fixed(.english)] {
            #expect(LanguageChoice(saved: choice.saved) == choice)
        }
        #expect(LanguageChoice(saved: "xx") == .system)
        #expect(LanguageChoice.fixed(.chinese).language(preferred: ["en"]) == .chinese)
        #expect(LanguageChoice.system.language(preferred: ["zh-Hant"]) == .chinese)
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
            english.rows(Snapshot(fiveHour: reading(used, resets: 600)), now: date(now))[0].level
        }
        #expect(level(20) == .normal)
        #expect(level(69.9) == .normal)
        #expect(level(89.9) == .normal)
        #expect(level(90) == .critical)
        #expect(level(90, now: 599) == .critical)
        let old = english.rows(Snapshot(fiveHour: reading(92, resets: 9000)), now: date(2000))[0]
        #expect(old.isStale)
        #expect(old.level == .critical)
        #expect(old.spoken.hasPrefix("Critical"))
    }

    @Test func theBarNeverOverflows() {
        let row = english.rows(Snapshot(fiveHour: reading(130, resets: 14_400)), now: date(0))[0]
        #expect(row.fraction == 1)
        #expect(row.percentage == "130%")
    }

    @Test func aRunOutTimeThatHasPassedIsNotShown() {
        // Used up at 600 s at this pace, and nothing heard since 0 s.
        let snapshot = Snapshot(fiveHour: reading(96, resets: 3600))
        #expect(english.rows(snapshot, now: date(800))[0].forecast
            == "At your average pace, you may be about to run out")
    }

    @Test func nearlyFullIsNotShownAsFull() {
        #expect(english.percentage(reading(99.9, resets: 100), now: date(0)) == "99%")
    }

    @Test func durations() {
        #expect(english.duration(10) == "1m")
        #expect(english.duration(3600) == "1h")
        #expect(english.duration(86_400) == "1d")
        #expect(english.duration(3601) == "1h 1m")
    }

    @Test func resetsShowTheDayAndTime() {
        let snapshot = Snapshot(sevenDay: reading(1, resets: 6 * 86_400))
        #expect(chinese.rows(snapshot, now: date(0))[0].reset == "1 月 7 日 08:00 重置（6 天後）")
        #expect(english.rows(snapshot, now: date(0))[0].reset == "Resets Jan 7, 00:00 (in 6d)")
        let today = Snapshot(fiveHour: reading(1, resets: 4800))
        #expect(chinese.rows(today, now: date(0))[0].reset == "09:20 重置（1 小時 20 分鐘後）")
        #expect(english.rows(today, now: date(0))[0].reset == "Resets 01:20 (in 1h 20m)")
        let taipei = Presenter(language: .chinese, timeZone: chinese.timeZone, uses12HourClock: true)
        #expect(taipei.clock(date(6 * 3600), now: date(0)) == "下午2:00")
    }

    @Test func statusLineText() {
        let snapshot = Snapshot(fiveHour: reading(72, resets: 4800), sevenDay: reading(41, resets: 90_000))
        #expect(english.statusLine(snapshot, now: date(0)) == "5h 72% · 7d 41%")
        #expect(english.statusLine(snapshot, now: date(4800)) == "7d ≥41%")
    }

    @Test func language() {
        #expect(Language.preferred(["zh-Hant-TW", "en"]) == .chinese)
        #expect(Language.preferred(["en-TW", "zh-Hant-TW"]) == .english)
        #expect(Language.preferred(["ja-JP", "zh-Hant-TW", "en"]) == .chinese)
        #expect(Language.preferred(["zh_HK"]) == .chinese)
        #expect(Language.preferred(["yue-Hant-HK"]) == .chinese)
        #expect(Language.preferred(["fr"]) == .english)
        #expect(Language.preferred([]) == .english)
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
