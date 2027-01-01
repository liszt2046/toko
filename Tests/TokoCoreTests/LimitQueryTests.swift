import Foundation
import Testing
@testable import TokoCore

@Suite struct LimitQueryTests {
    private func parse(_ lines: String..., now: Double = 1000) -> [LimitKind: LimitReading] {
        LimitQuery.parse(Data(lines.joined(separator: "\n").utf8), now: date(now))
    }

    @Test func readsBothWindows() {
        let found = parse(
            #"{"type":"system","subtype":"init"}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":5000,"rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":0.12,"resetsAt":5000},"seven_day":{"utilization":0.31,"resetsAt":9000}}}}"#,
            #"{"type":"result","result":"OK"}"#
        )
        #expect(found[.fiveHour]?.resetsAt == date(5000))
        #expect(found[.fiveHour]?.capturedAt == date(1000))
        let presenter = Presenter(language: .english)
        #expect(found.mapValues { presenter.percentage($0, now: date(1000)) } == [.fiveHour: "12%", .sevenDay: "31%"])
    }

    @Test func readsTheDocumentedFieldsAlone() {
        let found = parse(#"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","rateLimitType":"seven_day","utilization":0.8,"resetsAt":5000}}"#)
        #expect(found.keys.map(\.self) == [.sevenDay])
    }

    @Test func aRefusedMessageMeansTheLimitIsUsedUp() {
        let found = parse(#"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","resetsAt":5000}}"#)
        #expect(found[.fiveHour]?.usedPercentage == 100)
        #expect(parse(#"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour","resetsAt":5000}}"#).isEmpty)
    }

    @Test func acceptsMilliseconds() {
        let found = parse(#"{"type":"rate_limit_event","rate_limit_info":{"rateLimitType":"five_hour","utilization":0.5,"resetsAt":1700000000000}}"#, now: 1_699_999_000)
        #expect(found[.fiveHour]?.resetsAt == date(1_700_000_000))
    }

    @Test func ignoresResetsThatCannotBeRight() throws {
        for resets in ["1e300", "99999999999", "110000"] { // 30 hours ahead
            #expect(parse(#"{"type":"rate_limit_event","rate_limit_info":{"rateLimitType":"five_hour","utilization":0.5,"resetsAt":\#(resets)}}"#).isEmpty)
            let payload = try StatusLinePayload.decode(Data(#"{"rate_limits":{"five_hour":{"used_percentage":50,"resets_at":\#(resets)}}}"#.utf8))
            #expect(payload.reading(for: .fiveHour, capturedAt: date(1000)) == nil)
        }
        // One that an earlier version saved must not end the app either.
        let saved = Snapshot(fiveHour: LimitReading(usedPercentage: 1, resetsAt: date(1e300), capturedAt: date(0)))
        #expect(!Presenter(language: .english).toolTip(saved, now: date(0)).isEmpty)
        #expect(Presenter(language: .english).rows(saved, now: date(0)).count == 1)
    }

    @Test func ignoresEverythingElse() {
        #expect(parse("", "warning: text", #"{"type":"rate_limit_event"}"#, "[1]").isEmpty)
        #expect(parse(#"{"type":"rate_limit_event","rate_limit_info":{"rateLimitType":"five_hour","utilization":0.5,"resetsAt":999}}"#).isEmpty)
    }

    @Test func everyWholePercentageIsShownExactly() {
        let presenter = Presenter(language: .english)
        for percent in 0...100 {
            let reading = LimitReading(
                usedPercentage: Double(percent) / 100 * 100, resetsAt: date(10), capturedAt: date(0)
            )
            #expect(presenter.percentage(reading, now: date(0)) == "\(percent)%")
        }
    }
}
