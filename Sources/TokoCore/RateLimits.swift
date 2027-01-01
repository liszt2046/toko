import Foundation

public enum LimitKind: String, Codable, CaseIterable, Sendable {
    case fiveHour
    case sevenDay

    public var length: TimeInterval {
        switch self {
        case .fiveHour: return 5 * 3600
        case .sevenDay: return 7 * 24 * 3600
        }
    }
}

/// One limit as Claude Code last reported it.
public struct LimitReading: Codable, Equatable, Sendable {
    public var usedPercentage: Double
    public var resetsAt: Date
    public var capturedAt: Date
    /// True if the figure may already have been old when it arrived. Optional
    /// so that snapshots written by earlier versions can still be read.
    var mayBeOld: Bool?

    public init(usedPercentage: Double, resetsAt: Date, capturedAt: Date) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
        self.capturedAt = capturedAt
    }

    /// Nil if the figures can't be right. Both sources go through here: a date
    /// far in the future would never expire, and be shown for ever.
    init?(used: Double?, resetsAt: Double?, kind: LimitKind, capturedAt: Date) {
        guard let used, used.isFinite, used >= 0, let resetsAt, resetsAt.isFinite, resetsAt > 0,
              // No window can end later than its own length from now.
              resetsAt < capturedAt.timeIntervalSince1970 + kind.length + 24 * 3600
        else { return nil }
        self.init(usedPercentage: used, resetsAt: Date(timeIntervalSince1970: resetsAt), capturedAt: capturedAt)
    }

    public var isUsedUp: Bool { usedPercentage >= 100 }
    /// From here on, Toko turns red.
    public var isNearlyUsedUp: Bool { usedPercentage >= 90 }
    public var fraction: Double { min(1, max(0, usedPercentage / 100)) }

    /// Reset times of one window can differ slightly between responses.
    func isSameWindow(resettingAt date: Date) -> Bool { abs(resetsAt.timeIntervalSince(date)) < 60 }
}

/// The fields Toko uses from the JSON that Claude Code sends to a status
/// line. See https://code.claude.com/docs/en/statusline
public struct StatusLinePayload: Decodable, Sendable {
    public struct Window: Decodable, Sendable {
        public let usedPercentage: Double?
        public let resetsAt: Double?
        enum CodingKeys: String, CodingKey {
            case usedPercentage = "used_percentage"
            case resetsAt = "resets_at"
        }
    }

    struct RateLimits: Decodable, Sendable {
        let fiveHour: Window?
        let sevenDay: Window?
        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }
    }

    struct Cost: Decodable, Sendable {
        let apiDuration: Double?
        enum CodingKeys: String, CodingKey { case apiDuration = "total_api_duration_ms" }
    }

    public let sessionID: String?
    let cost: Cost?
    let rateLimits: RateLimits?

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case cost
        case rateLimits = "rate_limits"
    }

    public static func decode(_ data: Data) throws -> StatusLinePayload {
        try JSONDecoder().decode(StatusLinePayload.self, from: data)
    }

    public func reading(for kind: LimitKind, capturedAt: Date) -> LimitReading? {
        let window = kind == .fiveHour ? rateLimits?.fiveHour : rateLimits?.sevenDay
        return LimitReading(
            used: window?.usedPercentage, resetsAt: window?.resetsAt, kind: kind, capturedAt: capturedAt
        )
    }

    var apiDuration: Double? { cost?.apiDuration }
}

/// What is kept on disk between status line runs.
public struct Snapshot: Codable, Equatable, Sendable {
    struct Session: Codable, Equatable, Sendable {
        var apiDuration: Double?
        /// What this session last reported, by limit.
        var readings: [String: Report]
        var seenAt: Date
    }

    struct Report: Codable, Equatable, Sendable {
        var used: Double
        var resetsAt: Date
    }

    public var fiveHour: LimitReading?
    public var sevenDay: LimitReading?
    var sessions: [String: Session] = [:]

    public init(fiveHour: LimitReading? = nil, sevenDay: LimitReading? = nil) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    public subscript(kind: LimitKind) -> LimitReading? {
        get { kind == .fiveHour ? fiveHour : sevenDay }
        set { if kind == .fiveHour { fiveHour = newValue } else { sevenDay = newValue } }
    }

    /// A reading whose reset time has passed says nothing about the present.
    public func current(_ kind: LimitKind, now: Date) -> LimitReading? {
        guard let reading = self[kind], reading.resetsAt > now else { return nil }
        return reading
    }

    /// Whether anything was ever reported, even if it has been reset since.
    public var hasReadings: Bool { fiveHour != nil || sevenDay != nil }

    /// Some accounts have only a weekly limit. Either a five-hour limit was
    /// never reported, or a response came after the last window had ended and
    /// brought no new one, although responses are what starts a window.
    public var lacksFiveHourLimit: Bool {
        guard let sevenDay else { return false }
        guard let fiveHour else { return true }
        return sevenDay.mayBeOld != true && sevenDay.capturedAt > fiveHour.resetsAt
    }

    /// The limit that matters most: the five-hour one, except for accounts that
    /// don't have it, where it would stay empty for ever.
    public var mainKind: LimitKind { lacksFiveHourLimit ? .sevenDay : .fiveHour }

    /// Whether either limit is nearly used up, going by its last figure.
    public func isNearlyUsedUp(now: Date) -> Bool {
        LimitKind.allCases.contains { current($0, now: now)?.isNearlyUsedUp == true }
    }

    /// Whether opening the panel should ask for newer figures by itself. That
    /// sends Claude a very short message, so not when it could do more than
    /// that: start a five-hour window, or be paid for with usage credits.
    public func shouldRefreshOnOpening(now: Date, lastTried: Date) -> Bool {
        let interval: TimeInterval = 5 * 60
        let current = LimitKind.allCases.compactMap { self.current($0, now: now) }
        guard now.timeIntervalSince(lastTried) >= interval,
              !current.contains(where: \.isUsedUp),
              let shown = self.current(mainKind, now: now)
        else { return false }
        return shown.mayBeOld == true || now.timeIntervalSince(shown.capturedAt) >= interval
    }

    /// Merges one status line run. Returns false when nothing changed.
    ///
    /// Several sessions report here, and not all of them know the latest:
    /// - Claude Code also redraws the status line of idle sessions, which then
    ///   repeat old numbers. If neither the session's API time nor its numbers
    ///   changed, no response has arrived.
    /// - A session has no limits until its first response. One that has them
    ///   the first time it is seen was running before Toko was connected,
    ///   so its numbers can be of any age.
    /// - Within a window, usage only grows. A lower figure from another session
    ///   is an older one. From the same session it is real: limits are
    ///   sometimes reset early, and people switch accounts.
    @discardableResult
    public mutating func merge(_ payload: StatusLinePayload, now: Date) -> Bool {
        let readings = LimitKind.allCases.compactMap { kind in
            payload.reading(for: kind, capturedAt: now).map { (kind, $0) }
        }.filter { $0.1.resetsAt > now }

        var known: Session?
        if let id = payload.sessionID {
            known = sessions[id]
            var reports = known?.readings ?? [:]
            for (kind, reading) in readings {
                reports[kind.rawValue] = Report(used: reading.usedPercentage, resetsAt: reading.resetsAt)
            }
            if let known, known.apiDuration == payload.apiDuration, reports == known.readings { return false }
            sessions[id] = Session(apiDuration: payload.apiDuration, readings: reports, seenAt: now)
            let cutoff = now.addingTimeInterval(-8 * 24 * 3600)
            sessions = sessions.filter { $0.value.seenAt > cutoff }
        }

        for (kind, reading) in readings {
            var reading = reading
            if payload.sessionID != nil, known == nil { reading.mayBeOld = true }

            if let current = current(kind, now: now) {
                let earlier = known?.readings[kind.rawValue]
                let droppedInSession = earlier.map {
                    $0.used > reading.usedPercentage && reading.isSameWindow(resettingAt: $0.resetsAt)
                } ?? false
                let isSameWindow = reading.isSameWindow(resettingAt: current.resetsAt)
                if isSameWindow, !droppedInSession {
                    if reading.usedPercentage < current.usedPercentage { continue }
                    if reading.mayBeOld == true, reading.usedPercentage == current.usedPercentage { continue }
                }
                // An old report of an earlier window says nothing new.
                if reading.mayBeOld == true, !isSameWindow,
                   reading.resetsAt < current.resetsAt { continue }
            }
            self[kind] = reading
        }
        return payload.sessionID != nil || !readings.isEmpty
    }

    /// After signing in, the earlier account's figures no longer apply. The
    /// sessions stay, so that their repeats are still recognised as repeats.
    mutating func forgetReadings() {
        fiveHour = nil
        sevenDay = nil
    }
}

public struct SnapshotStore: Sendable {
    let paths: AppPaths
    public init(paths: AppPaths) { self.paths = paths }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    /// A missing or damaged file counts as "no data yet".
    public func load() -> Snapshot {
        guard let data = try? Data(contentsOf: paths.snapshotFile),
              let snapshot = try? Self.decoder.decode(Snapshot.self, from: data)
        else { return Snapshot() }
        return snapshot
    }

    /// Stores limits that were asked for, which are always the newest.
    public func record(_ readings: [LimitKind: LimitReading]) throws {
        try update(timeout: Self.patience) { snapshot in
            for (kind, reading) in readings { snapshot[kind] = reading }
            return true
        }
    }

    public func forgetReadings() throws {
        try update(timeout: Self.patience) { snapshot in
            snapshot.forgetReadings()
            return true
        }
    }

    /// A status line gives up quickly, as another one follows soon.
    public func record(_ payload: StatusLinePayload, now: Date = Date()) throws {
        try update(timeout: 0.25) { $0.merge(payload, now: now) }
    }

    /// For what can't simply be repeated, such as an answer that used a little
    /// of the plan. Not longer, because the app waits for it.
    private static let patience: TimeInterval = 2

    /// Saves only if `change` returns true.
    private func update(timeout: TimeInterval, _ change: (inout Snapshot) -> Bool) throws {
        try FileSupport.makePrivateDirectory(paths.support)
        try FileSupport.withLock(paths.snapshotLock, timeout: timeout) {
            var snapshot = load()
            guard change(&snapshot) else { return }
            try FileSupport.atomicWrite(Self.encoder.encode(snapshot), to: paths.snapshotFile)
        }
    }
}
