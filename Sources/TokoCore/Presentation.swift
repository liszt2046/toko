import Foundation

/// How much attention a limit needs. Shown as a color and always as a symbol
/// too, for people who can't tell the colors apart.
public enum Level: Sendable { case normal, warning, critical }

/// One limit, ready to be drawn.
public struct LimitRow: Equatable, Sendable, Identifiable {
    public var kind: LimitKind
    public var title: String
    public var percentage: String
    /// False once the window is over, when `percentage` is only a dash.
    public var hasFigure: Bool
    public var fraction: Double
    /// How much of the window's time has passed, to compare with `fraction`.
    /// Nil for old data: time moves on and usage would seem to stand still.
    public var elapsed: Double?
    public var reset: String
    public var forecast: String?
    public var level: Level
    public var isStale: Bool
    /// Everything in the row as one sentence, for VoiceOver.
    public var spoken: String
    public var id: LimitKind { kind }
}

/// Everything that the menu bar item shows.
public struct MenuBarContent: Equatable, Sendable {
    public var title: String
    public var toolTip: String
    /// How full the coin is.
    public var fraction: Double
    /// Turns the item red. The figure stays the same, and `toolTip` says which
    /// limit it is about.
    public var isCritical: Bool
}

/// Turns readings into words. No SwiftUI here, so every rule can be tested.
public struct Presenter: Sendable {
    /// After this long without news, the real figure is probably higher.
    public static let staleAfter: TimeInterval = 15 * 60
    /// Stands for a figure that isn't known.
    private static let dash = "–"

    public var timeZone: TimeZone
    public var uses12HourClock: Bool

    public init(
        timeZone: TimeZone = .autoupdatingCurrent,
        uses12HourClock: Bool = Presenter.systemUses12HourClock
    ) {
        self.timeZone = timeZone
        self.uses12HourClock = uses12HourClock
    }

    /// From the person's region, or their own choice in System Settings.
    public static var systemUses12HourClock: Bool {
        DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .autoupdatingCurrent)?.contains("a") == true
    }

    public func isStale(_ reading: LimitReading, now: Date) -> Bool {
        // A used-up limit stays used up until it is reset.
        if reading.isUsedUp { return false }
        return reading.mayBeOld == true || now.timeIntervalSince(reading.capturedAt) > Self.staleAfter
    }

    /// Without figures to show, a dash and a hint to open the panel.
    public func menuBar(_ dashboard: Dashboard, now: Date) -> MenuBarContent {
        guard dashboard.stage == .ready else {
            let hint = "Toko：點一下查看狀態"
            return MenuBarContent(title: Self.dash, toolTip: hint, fraction: 0, isCritical: false)
        }
        let snapshot = dashboard.snapshot
        return MenuBarContent(
            title: menuBarTitle(snapshot, now: now),
            toolTip: toolTip(snapshot, now: now),
            fraction: snapshot.current(snapshot.mainKind, now: now)?.fraction ?? 0,
            isCritical: snapshot.isNearlyUsedUp(now: now)
        )
    }

    /// Such as `12%`, or `7d 34%` for the weekly limit. `≥` marks old data.
    /// The robot beside it says whose figure it is, and `toolTip` the rest.
    func menuBarTitle(_ snapshot: Snapshot, now: Date) -> String {
        let kind = snapshot.mainKind
        let figure = snapshot.current(kind, now: now).map { percentage($0, now: now) } ?? Self.dash
        return kind == .sevenDay ? "7d \(figure)" : figure
    }

    func toolTip(_ snapshot: Snapshot, now: Date) -> String {
        let kind = snapshot.mainKind
        let name = "Claude " + title(kind)
        guard let reading = snapshot.current(kind, now: now) else {
            return ([snapshot[kind] == nil
                ? "\(name)：尚無資料"
                : "\(name)：上一段已結束，尚無新的用量資料"]
                + weeklyWarning(snapshot, now: now, shown: kind)).joined(separator: "\n")
        }
        let left = duration(reading.resetsAt.timeIntervalSince(now))
        var note = ""
        if isStale(reading, now: now) {
            note = reading.mayBeOld == true
                ? "（可能不是最新）"
                : "（\(age(of: reading, now: now))）"
        }
        return (["\(name)：\(used(reading, now: now))\(note)\n\(left)後重置"]
            + weeklyWarning(snapshot, now: now, shown: kind)).joined(separator: "\n")
    }

    /// A used-up week stops everything, however calm the menu bar looks.
    private func weeklyWarning(_ snapshot: Snapshot, now: Date, shown: LimitKind) -> [String] {
        guard shown != .sevenDay, let week = snapshot.current(.sevenDay, now: now), week.isNearlyUsedUp
        else { return [] }
        if week.isUsedUp {
            return ["每週額度已用完，\(clock(week.resetsAt, now: now)) 重置"]
        }
        return ["每週額度：\(used(week, now: now))"]
    }

    /// Such as `已用 12%`, or `至少已用 12%` for old data.
    private func used(_ reading: LimitReading, now: Date) -> String {
        let percentage = whole(reading.usedPercentage)
        return isStale(reading, now: now)
            ? "至少已用 \(percentage)%"
            : "已用 \(percentage)%"
    }

    /// Without minutes after the first hour, when they no longer matter.
    private func age(of reading: LimitReading, now: Date) -> String {
        let age = now.timeIntervalSince(reading.capturedAt)
        if age < 60 { return "剛剛更新" }
        let words = duration(age < 3600 ? age : (age / 3600).rounded(.down) * 3600)
        return "\(words)前更新"
    }

    public func rows(_ snapshot: Snapshot, now: Date) -> [LimitRow] {
        LimitKind.allCases.compactMap { kind in
            if kind == .fiveHour, snapshot.lacksFiveHourLimit { return nil }
            guard let reading = snapshot.current(kind, now: now) else {
                return snapshot[kind] == nil ? nil : endedRow(kind)
            }
            let stale = isStale(reading, now: now)
            let left = reading.resetsAt.timeIntervalSince(now)
            let forecast = stale ? nil : Forecast.make(for: reading, kind: kind)
            var runsOut = false
            switch forecast {
            case .exhausted, .runsOut: runsOut = true
            default: break
            }
            let reset = "\(duration(left))後重置 · \(clock(reading.resetsAt, now: now))"
            let elapsed = min(1, max(0, 1 - left / kind.length))
            let description = forecast.map { describe($0, now: now) }
            // Old figures are a minimum, so a nearly used-up limit still is one.
            let level: Level = reading.isNearlyUsedUp ? .critical
                : runsOut ? .warning : .normal
            return LimitRow(
                kind: kind,
                title: title(kind),
                percentage: percentage(reading, now: now),
                hasFigure: true,
                fraction: reading.fraction,
                elapsed: stale ? nil : elapsed,
                reset: reset,
                forecast: description,
                level: level,
                isStale: stale,
                spoken: [
                    level == .critical ? "嚴重警告"
                        : level == .warning ? "警告" : nil,
                    used(reading, now: now),
                    stale ? nil : "時間已過 \(Int(elapsed * 100))%",
                    "\(duration(left))後重置",
                    description,
                ].compactMap { $0 }.joined(separator: "，")
            )
        }
    }

    private func title(_ kind: LimitKind) -> String {
        kind == .fiveHour
            ? "5 小時額度"
            : "每週額度"
    }

    /// The window is over. A row that just disappeared would look like a fault.
    private func endedRow(_ kind: LimitKind) -> LimitRow {
        let explanation = kind == .fiveHour
            ? "上一段 5 小時已結束，尚無新的用量資料。如果之後用過 Claude，請按重新整理。"
            : "每週額度已重置，尚無新的用量資料。"
        return LimitRow(
            kind: kind, title: title(kind), percentage: Self.dash, hasFigure: false, fraction: 0, elapsed: nil,
            reset: explanation, forecast: nil, level: .normal, isStale: false, spoken: explanation
        )
    }

    /// One line for both limits. The older reading counts, so that it never
    /// makes a figure look fresher than it is.
    public func updated(_ snapshot: Snapshot, now: Date) -> String? {
        let current = LimitKind.allCases.compactMap { snapshot.current($0, now: now) }
        if current.contains(where: { $0.mayBeOld == true }) {
            return "可能不是最新"
        }
        return current.min { $0.capturedAt < $1.capturedAt }.map { age(of: $0, now: now) }
    }

    /// Drawn in Claude Code when no other status line was configured.
    public func statusLine(_ snapshot: Snapshot, now: Date) -> String {
        LimitKind.allCases.compactMap { kind in
            snapshot.current(kind, now: now).map {
                "\(kind == .fiveHour ? "5h" : "7d") \(percentage($0, now: now))"
            }
        }.joined(separator: " · ")
    }

    func percentage(_ reading: LimitReading, now: Date) -> String {
        "\(isStale(reading, now: now) ? "≥" : "")\(whole(reading.usedPercentage))%"
    }

    /// Rounded down, so 99.6% doesn't read as used up. The tiny addition is for
    /// fractions such as 0.29, which times 100 comes out just below 29.
    private func whole(_ percentage: Double) -> Int { Int(min(percentage, 9999) + 0.000_001) }

    func describe(_ forecast: Forecast, now: Date) -> String {
        switch forecast {
        case .exhausted:
            return "額度已用完"
        case .runsOut(let date):
            guard date > now else {
                return "照平均速度，可能快用完了"
            }
            return "照平均速度，約 \(clock(date, now: now)) 用完"
        case .lasts(let projected):
            return "照平均速度，重置時約用到 \(Int(projected))%"
        }
    }

    func duration(_ interval: TimeInterval) -> String {
        // Rounded up: with 30 seconds left, "0m" would look like a mistake.
        let minutes = max(1, Int((min(interval, 1e9) / 60).rounded(.up)))
        let (days, hours, rest) = (minutes / 1440, minutes / 60 % 24, minutes % 60)
        var parts: [String] = []
        if days > 0 { parts.append("\(days) 天") }
        if hours > 0 { parts.append("\(hours) 小時") }
        // Minutes don't matter when there are days left.
        if days == 0, rest > 0 { parts.append("\(rest) 分鐘") }
        return parts.joined(separator: " ")
    }

    /// The time alone for today, and the weekday with it for other days.
    func clock(_ date: Date, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hant_TW")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        let time = uses12HourClock ? "ah:mm" : "HH:mm"
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? time : "EEE " + time
        return formatter.string(from: date)
    }

    public func tokens(_ count: Int) -> String {
        func scaled(_ divisor: Double, _ unit: String) -> String {
            String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(count) / divisor) + unit
        }
        switch count {
        case ..<1_000: return "\(count)"
        case ..<999_950: return scaled(1_000, "K")
        case ..<999_950_000: return scaled(1_000_000, "M")
        default: return scaled(1_000_000_000, "B")
        }
    }
}
