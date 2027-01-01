import Foundation
import Testing
@testable import TokoCore

final class TokenUsageTests {
    private let folder: URL
    private let scanner = TranscriptScanner()
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return calendar
    }()
    private let now = ISO8601DateFormatter().date(from: "2026-12-26T04:00:00Z")! // noon in Taipei

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("toko-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("p/sub"), withIntermediateDirectories: true
        )
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func line(_ id: String, _ time: String, input: Int = 1, output: Int = 0) -> String {
        #"{"type":"assistant","timestamp":"\#(time)","requestId":"r","message":{"id":"\#(id)","usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_creation_input_tokens":10,"cache_read_input_tokens":100}}}"# + "\n"
    }

    private func write(_ text: String, to name: String = "p/a.jsonl") throws {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        // Tests run on any date, so make the file look recent to `now`.
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    }

    private func usage() async -> TokenUsage { await scanner.usage(in: folder, now: now, calendar: calendar) }

    @Test func daysFollowTheLocalTimeZone() async throws {
        try write(
            line("today", "2026-12-25T16:00:00.000Z") // midnight in Taipei
                + line("yesterday", "2026-12-25T15:59:59.999Z", input: 2)
                + line("week-edge", "2026-12-19T16:00:00Z", input: 4)
                + line("before-week", "2026-12-19T15:59:59Z", input: 8)
                + line("too-old", "2026-11-26T15:59:59Z", input: 16)
        )
        let usage = await usage()
        #expect(usage.today.input == 1)
        #expect(usage.last7Days.input == 7)
        #expect(usage.last30Days.input == 15)
        #expect(usage.today.total == 111)
    }

    @Test func aMessageCountsOnceAcrossLinesAndFiles() async throws {
        let early = line("m", "2026-12-26T01:00:00Z", output: 5)
        let final = line("m", "2026-12-26T01:00:00Z", output: 50)
        try write(early + final + early)
        try write(final, to: "p/sub/copy.jsonl")
        let usage = await usage()
        #expect(usage.today.output == 50)
        #expect(usage.today.cacheRead == 100)
    }

    @Test func skipsUnknownAndBrokenLines() async throws {
        try write("not json \"usage\"\n{\"type\":\"user\",\"usage\":1}\n\n{\"type\":\"assistant\"}\n" + line("ok", "2026-12-26T01:00:00Z"))
        let usage = await usage()
        #expect(usage.today.input == 1)
    }

    @Test func readsOnlyWhatWasAddedAndWaitsForTheLineEnd() async throws {
        let first = line("1", "2026-12-26T01:00:00Z")
        let second = line("2", "2026-12-26T02:00:00Z")
        try write(first + second.prefix(40))
        var result = await usage()
        #expect(result.today.input == 1)
        try write(first + second)
        result = await usage()
        #expect(result.today.input == 2)
        try write(second) // replaced by a shorter file
        result = await usage()
        #expect(result.today.input == 1)
    }

    @Test func readsLinesLongerThanAChunkAndAcrossChunks() async throws {
        // Chunks are 1 MiB. One line is longer than two of them, and many
        // small ones make sure that some lie across a boundary.
        let long = #"{"type":"user","text":""# + String(repeating: "x", count: 2_500_000) + "\"}\n"
        let small = (0..<9000).map { line("m\($0)", "2026-12-26T01:00:00Z") }.joined()
        try write(line("first", "2026-12-26T01:00:00Z") + long + small)
        let usage = await usage()
        #expect(usage.today.input == 9001)
    }

    @Test func aSecondScanReadsOnlyTheNewPart() async throws {
        let first = line("1", "2026-12-26T01:00:00Z")
        try write(first)
        _ = await usage()
        #expect(await scanner.bytesRead == first.utf8.count)
        _ = await usage()
        #expect(await scanner.bytesRead == first.utf8.count)
        try write(first + first)
        _ = await usage()
        #expect(await scanner.bytesRead == first.utf8.count * 2)
    }

    @Test func ignoresMessagesFromTheFuture() async throws {
        try write(line("later", "2026-12-26T05:00:00Z") + line("now", "2026-12-26T03:00:00Z"))
        let usage = await usage()
        #expect(usage.today.input == 1)
    }

    @Test func missingFolderIsZero() async {
        let usage = await scanner.usage(in: folder.appendingPathComponent("none"), now: now, calendar: calendar)
        #expect(usage == TokenUsage())
    }
}
