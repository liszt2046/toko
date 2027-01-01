import Foundation

/// Asks for the current limits by sending Claude the shortest possible message
/// through `claude -p`, Claude Code's documented mode for use by programs.
///
/// Limits only come with a response, so this uses a little of the plan, and it
/// starts a new five-hour window if none is running. Toko therefore does it
/// only when the person presses Refresh, or opens the panel while its figures
/// are old, and never in the background.
/// https://code.claude.com/docs/en/headless
enum LimitQuery {
    static let arguments = [
        "-p", "Reply with OK.",
        "--model", "haiku",
        "--system-prompt", "Reply with OK.",
        "--max-turns", "1",
        "--output-format", "stream-json", "--verbose",
        // Nothing of the person's own setup is needed, or should run.
        "--tools", "",
        "--strict-mcp-config",
        "--disable-slash-commands",
        "--settings", #"{"disableAllHooks":true}"#,
        "--no-session-persistence",
    ]

    private struct Event: Decodable {
        struct Window: Decodable { var utilization: Double?; var resetsAt: Double? }
        struct Windows: Decodable { var five_hour: Window?; var seven_day: Window? }
        struct Info: Decodable {
            // Documented: one window at a time.
            var status: String?
            var rateLimitType: String?
            var utilization: Double?
            var resetsAt: Double?
            // Not documented, but it holds both windows.
            var unifiedWindows: Windows?
        }
        var type: String
        var rate_limit_info: Info?
    }

    /// Reads the `rate_limit_event` lines. Other lines are ignored.
    static func parse(_ output: Data, now: Date) -> [LimitKind: LimitReading] {
        var readings: [LimitKind: LimitReading] = [:]
        func add(_ kind: LimitKind, _ used: Double?, _ resets: Double?) {
            // Seconds, but some descriptions of the format say milliseconds.
            let seconds = resets.map { $0 > 100_000_000_000 ? $0 / 1000 : $0 }
            guard let reading = LimitReading(
                used: used.map { $0 * 100 }, resetsAt: seconds, kind: kind, capturedAt: now
            ), reading.resetsAt > now else { return }
            readings[kind] = reading
        }
        for line in output.split(separator: 0x0A) {
            guard let event = try? JSONDecoder().decode(Event.self, from: Data(line)),
                  event.type == "rate_limit_event", let info = event.rate_limit_info
            else { continue }
            // A refused message means the limit is used up, with or without a figure.
            let used = info.utilization ?? (info.status == "rejected" ? 1 : nil)
            switch info.rateLimitType {
            case "five_hour": add(.fiveHour, used, info.resetsAt)
            case "seven_day": add(.sevenDay, used, info.resetsAt)
            default: break
            }
            add(.fiveHour, info.unifiedWindows?.five_hour?.utilization, info.unifiedWindows?.five_hour?.resetsAt)
            add(.sevenDay, info.unifiedWindows?.seven_day?.utilization, info.unifiedWindows?.seven_day?.resetsAt)
        }
        return readings
    }
}
