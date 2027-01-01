import Foundation

/// What `claude auth status` reports. Toko ignores the email address and
/// organization, and never sees a token.
public struct AuthStatus: Equatable, Sendable {
    public var isLoggedIn: Bool
    public var method: String?
    public var plan: String?
    public var configDirectory: String?

    public init(isLoggedIn: Bool, method: String? = nil, plan: String? = nil, configDirectory: String? = nil) {
        self.isLoggedIn = isLoggedIn
        self.method = method
        self.plan = plan
        self.configDirectory = configDirectory
    }

    private struct Report: Decodable {
        var loggedIn: Bool?
        var authMethod: String?
        var subscriptionType: String?
        var configDirectory: String?
    }

    /// Documented: exit code 0 means logged in and 1 means not. The plan name
    /// (`subscriptionType`) is not documented and may be missing. Programs also
    /// end with 1 when they crash, so that only counts along with a report.
    /// Otherwise `claude` itself didn't work, which says nothing about the
    /// sign-in.
    static func parse(_ result: ProcessResult) throws -> AuthStatus {
        let report = try? JSONDecoder().decode(Report.self, from: result.output)
        let isReport = report?.loggedIn != nil || report?.authMethod != nil
        guard result.exitCode == 0 || isReport else {
            throw ProcessError.failed(exitCode: result.exitCode)
        }
        return AuthStatus(
            isLoggedIn: result.exitCode == 0 && report?.loggedIn != false,
            method: report?.authMethod,
            plan: report?.subscriptionType,
            configDirectory: report?.configDirectory
        )
    }

    /// Plan limits only exist for people signed in with a Claude account.
    public var usesSubscription: Bool {
        isLoggedIn && (method == nil || method == "claude.ai" || method == "oauth_token")
    }

    public var planName: String? {
        guard let plan, !plan.isEmpty else { return nil }
        return plan.split(whereSeparator: { $0 == "_" || $0 == " " })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}

/// Runs the official `claude` program. Signing in happens entirely inside it
/// and the browser.
public struct ClaudeCLI: Sendable {
    public let executable: URL
    let environment: [String: String]

    public init(executable: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable
        // Apps opened from Finder get a very short PATH.
        var environment = environment
        let extra = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
        environment["PATH"] = (extra + [environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"])
            .joined(separator: ":")
        self.environment = environment
    }

    public static func candidates(home: URL) -> [URL] {
        [
            home.appendingPathComponent(".local/bin/claude"),
            home.appendingPathComponent(".claude/local/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
            home.appendingPathComponent(".npm-global/bin/claude"),
        ]
    }

    /// Looks in the usual places, then asks the user's login shell.
    public static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> ClaudeCLI? {
        let manager = FileManager.default
        if let override = environment["TOKO_CLAUDE_PATH"], !override.isEmpty {
            guard manager.isExecutableFile(atPath: override) else { return nil }
            return ClaudeCLI(executable: URL(fileURLWithPath: override), environment: environment)
        }
        let home = AppPaths(environment: environment).home
        if let found = candidates(home: home).first(where: { manager.isExecutableFile(atPath: $0.path) }) {
            return ClaudeCLI(executable: found, environment: environment)
        }
        let shell = URL(fileURLWithPath: environment["SHELL"] ?? "/bin/zsh")
        guard let result = try? await ProcessRunner.run(
            shell, ["-ilc", "command -v claude"], environment: environment, timeout: 10
        ) else { return nil }
        // Shell start-up files may print text of their own first.
        let path = String(decoding: result.output, as: UTF8.self)
            .split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let path, path.hasPrefix("/"), manager.isExecutableFile(atPath: path) else { return nil }
        return ClaudeCLI(executable: URL(fileURLWithPath: path), environment: environment)
    }

    public func status() async throws -> AuthStatus {
        try AuthStatus.parse(try await ProcessRunner.run(
            executable, ["auth", "status"], environment: environment, timeout: 20
        ))
    }

    /// Fetches the limits now. See `LimitQuery` for what this costs. An empty
    /// result means that Claude Code answered without reporting any limits.
    public func currentLimits(in directory: URL, timeout: TimeInterval = 60) async throws -> [LimitKind: LimitReading] {
        // An empty folder, so that no project's settings or files are loaded.
        try FileSupport.makePrivateDirectory(directory)
        // The question is about the plan. A key would bill an API account instead.
        var environment = environment
        environment["ANTHROPIC_API_KEY"] = nil
        environment["ANTHROPIC_AUTH_TOKEN"] = nil
        // The person's own instructions would only make the message longer.
        environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
        let result = try await ProcessRunner.run(
            executable, LimitQuery.arguments, environment: environment, directory: directory, timeout: timeout
        )
        // At the limit the message is refused, but the limits are reported all
        // the same, so the exit code only matters if there are none.
        let readings = LimitQuery.parse(result.output, now: Date())
        if readings.isEmpty, result.exitCode != 0 { throw ProcessError.failed(exitCode: result.exitCode) }
        return readings
    }

    /// Opens the browser and waits until the person has finished there.
    public func login(timeout: TimeInterval = 300) async throws -> AuthStatus {
        _ = try await ProcessRunner.run(
            executable, ["auth", "login"], environment: environment, timeout: timeout
        )
        return try await status()
    }
}
