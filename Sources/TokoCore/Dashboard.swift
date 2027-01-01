import Foundation

/// The one thing the panel should show right now.
public enum Stage: Equatable, Sendable {
    case loading
    case claudeMissing
    case signedOut
    /// Signed in with an API key or a cloud provider: there are no plan limits.
    case noSubscription
    case connectStatusLine
    case waitingForData
    case ready
}

public struct Dashboard: Equatable, Sendable {
    public var claudeFound: Bool?
    public var auth: AuthStatus?
    public var isConnected = false
    public var snapshot = Snapshot()
    public var usage: TokenUsage?

    public init() {}

    /// Figures that are already on disk are shown while the sign-in is still
    /// being checked, or can't be checked right now.
    public var stage: Stage {
        let hasFigures = isConnected && snapshot.hasReadings
        guard let claudeFound else { return hasFigures ? .ready : .loading }
        guard claudeFound else { return .claudeMissing }
        guard let auth else { return hasFigures ? .ready : .loading }
        guard auth.isLoggedIn else { return .signedOut }
        guard auth.usesSubscription else { return .noSubscription }
        guard isConnected else { return .connectStatusLine }
        return hasFigures ? .ready : .waitingForData
    }
}

/// The one message shown in the panel, which goes away when what it is about
/// has been resolved.
public struct Notice: Equatable, Sendable {
    public enum Topic: Sendable { case status, signIn, refresh, connection }
    public var topic: Topic
    public var text: String
    public var since: Date

    public init(_ topic: Topic, _ text: String, since: Date = Date()) {
        self.topic = topic
        self.text = text
        self.since = since
    }

    public func isResolved(by auth: AuthStatus) -> Bool {
        topic == .status || (topic == .signIn && auth.isLoggedIn)
    }

    public func isResolved(by snapshot: Snapshot) -> Bool {
        topic == .refresh && LimitKind.allCases.contains { (snapshot[$0]?.capturedAt ?? since) > since }
    }
}

/// How long to wait before checking again while the check keeps failing.
public struct RetryDelay: Equatable, Sendable {
    private var failures = 0
    public init() {}
    public mutating func failed() { failures += 1 }
    public mutating func succeeded() { failures = 0 }
    public var isRetrying: Bool { failures > 0 }
    /// 15 seconds at first, then doubling up to 10 minutes.
    public var seconds: TimeInterval { failures == 0 ? 0 : min(600, 15 * pow(2, Double(min(failures, 10) - 1))) }
}
