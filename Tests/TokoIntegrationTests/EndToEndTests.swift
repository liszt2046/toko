import Foundation
import Testing
@testable import TokoCore

/// Runs the real helper and the real uninstall script against a stand-in for
/// `claude`, inside a temporary home folder. Needs no account or network.
///
/// One at a time: a program started by one test can briefly hold open a script
/// that another has just written, and the system then refuses to run it.
@Suite(.serialized) final class EndToEndTests {
    private let home: URL
    private let paths: AppPaths
    private let claudePath: URL

    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Built next to the test bundle, because the tests depend on it. Where
    /// that is differs between build systems, so look upwards from here.
    private static let helper: URL = {
        let starts = [Bundle(for: EndToEndTests.self).bundleURL, URL(fileURLWithPath: CommandLine.arguments[0])]
        for start in starts {
            var folder = start
            for _ in 0..<5 {
                let candidate = folder.appendingPathComponent("toko-helper")
                if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
                folder.deleteLastPathComponent()
            }
        }
        fatalError("toko-helper was not found near \(starts.map(\.path))")
    }()

    init() throws {
        home = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath().appendingPathComponent("toko home \(UUID().uuidString)")
        paths = AppPaths(environment: ["HOME": home.path])
        try FileManager.default.createDirectory(at: paths.claudeConfig, withIntermediateDirectories: true)

        claudePath = home.appendingPathComponent(".local/bin/claude")
        try script(claudePath, """
        #!/bin/sh
        case "$1 $2" in
          "auth login") [ -f "$HOME/slow" ] && sleep 30; [ -f "$HOME/refuse" ] || touch "$HOME/signed-in" ;;
          "auth status")
            if [ -f "$HOME/signed-in" ]; then
              echo '{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max"}'
            else echo '{"loggedIn":false,"authMethod":"none"}'; exit 1; fi ;;
          "-p "*)
            pwd > "$HOME/asked"; echo "keys=$ANTHROPIC_API_KEY$ANTHROPIC_AUTH_TOKEN" >> "$HOME/asked"; echo " $* " > "$HOME/arguments"
            [ -f "$HOME/failing" ] && exit 1
            [ -f "$HOME/silent" ] && exit 0
            reset=$(($(date +%s) + 7200))
            echo '{"type":"system","subtype":"init"}'
            echo '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.29,"resetsAt":'$reset'},"seven_day":{"utilization":0.31,"resetsAt":'$reset'}}}}'
            [ -f "$HOME/at-limit" ] && exit 1; exit 0 ;;
          *) exit 2 ;;
        esac
        """)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    // MARK: Tools

    private func script(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data((text + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private var environment: [String: String] {
        ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": "/bin/sh", "TOKO_SANDBOX": "1"]
    }

    @discardableResult
    private func run(_ executable: URL, _ arguments: [String], input: String = "") throws -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let (stdin, stdout) = (Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stdout
        try process.run()
        DispatchQueue.global().async {
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Does what Claude Code does: runs the configured command in a shell.
    private func drawStatusLine(_ input: String) throws -> (code: Int32, output: String) {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.settingsFile)) as? [String: Any]
        let command = try #require((object?["statusLine"] as? [String: Any])?["command"] as? String)
        return try run(URL(fileURLWithPath: "/bin/sh"), ["-c", command], input: input)
    }

    private func session(_ id: String = "s", five: Int, api: Int = 1, extra: String = "") -> String {
        let reset = Int(Date().timeIntervalSince1970) + 7200
        return #"{"session_id":"\#(id)","cost":{"total_api_duration_ms":\#(api)},"rate_limits":{"five_hour":{"used_percentage":\#(five),"resets_at":\#(reset)}},"note":"\#(extra)"}"#
    }

    /// Every session draws its status line once before its first response.
    private func startSession(_ id: String = "s") throws {
        _ = try drawStatusLine(#"{"session_id":"\#(id)","cost":{"total_api_duration_ms":0}}"#)
    }

    private func write(_ text: String) throws { try Data(text.utf8).write(to: paths.settingsFile) }
    private func settings() throws -> String { try String(contentsOf: paths.settingsFile, encoding: .utf8) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func locate() async throws -> ClaudeCLI {
        let found = await ClaudeCLI.locate(environment: environment)
        return try #require(found)
    }

    // MARK: The whole journey

    @Test func signInConnectReadAndDisconnect() async throws {
        let claude = try await locate()
        var dashboard = Dashboard()
        dashboard.claudeFound = true
        dashboard.auth = try await claude.status()
        #expect(dashboard.stage == .signedOut)

        dashboard.auth = try await claude.login(timeout: 10)
        #expect(dashboard.auth?.planName == "Max")
        #expect(dashboard.stage == .connectStatusLine)

        let original = "{\n  \"theme\": \"dark\"\n}\n"
        try write(original)
        let integration = StatusLineIntegration(paths: paths)
        try integration.enable(helper: Self.helper)
        dashboard.isConnected = integration.isEnabled
        #expect(dashboard.stage == .waitingForData)

        try startSession()
        #expect(try drawStatusLine(session(five: 72)).output == "5h 72%\n")
        dashboard.snapshot = SnapshotStore(paths: paths).load()
        #expect(dashboard.stage == .ready)
        #expect(Presenter(language: .english).menuBarTitle(dashboard.snapshot, now: Date()) == "72%")

        try integration.disable()
        #expect(try settings() == original)
    }

    @Test func refusedSignInStaysSignedOut() async throws {
        try Data().write(to: home.appendingPathComponent("refuse"))
        let status = try await locate().login(timeout: 10)
        #expect(!status.isLoggedIn)
    }

    @Test func signInTimesOutAndCanBeCancelled() async throws {
        try Data().write(to: home.appendingPathComponent("slow"))
        let claude = try await locate()
        do {
            _ = try await claude.login(timeout: 0.3)
            Issue.record("should time out")
        } catch { #expect((error as? ProcessError) == .timedOut) }

        let started = Date()
        let task = Task { try await claude.login(timeout: 60) }
        try await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("should be cancelled")
        } catch { #expect(error is CancellationError) }
        #expect(Date().timeIntervalSince(started) < 5)
    }

    /// `claude` can be a script that starts something else. All of it has to end.
    @Test func stoppingAlsoStopsWhatClaudeStarted() async throws {
        let marker = home.appendingPathComponent("alive")
        try script(claudePath, """
        #!/bin/sh
        (trap '' TERM; while [ -d "$HOME" ]; do touch "$HOME/alive"; sleep 0.1; done) &
        wait
        """)
        let claude = try await locate()
        await #expect(throws: ProcessError.timedOut) { try await claude.login(timeout: 0.5) }
        try? FileManager.default.removeItem(at: marker)
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(!exists(marker))
    }

    /// Not a shell, as some of those unblock signals by themselves. The fastest
    /// of a few tries counts, because a busy computer can only make it slower.
    @Test func programsStopWhenAskedAndNeedNotBeForced() async throws {
        var fastest = Double.infinity
        for _ in 0..<3 {
            let started = Date()
            await #expect(throws: ProcessError.timedOut) {
                try await ProcessRunner.run(
                    URL(fileURLWithPath: "/bin/sleep"), ["20"], environment: [:], timeout: 0.1
                )
            }
            fastest = min(fastest, Date().timeIntervalSince(started))
        }
        #expect(fastest < 1) // force comes after a full second
    }

    @Test func passesOutputAndExitCodesThrough() async throws {
        try script(claudePath, "#!/bin/sh\nhead -c 300000 /dev/zero | tr '\\\\0' x\nexit 7")
        let result = try await ProcessRunner.run(claudePath, [], environment: environment, timeout: 10)
        #expect(result.output.count == 300_000)
        #expect(result.exitCode == 7)
        try script(claudePath, "#!/bin/sh\nkill -9 $$")
        #expect(try await ProcessRunner.run(claudePath, [], environment: environment, timeout: 10).exitCode == 137)
        await #expect(throws: ProcessError.couldNotStart) {
            try await ProcessRunner.run(self.home.appendingPathComponent("none"), [], environment: [:], timeout: 1)
        }
    }

    @Test func claudeNotInstalled() async throws {
        try FileManager.default.removeItem(at: claudePath)
        var environment = environment
        environment["TOKO_CLAUDE_PATH"] = "/nonexistent/claude"
        let found = await ClaudeCLI.locate(environment: environment)
        #expect(found == nil)
    }

    // MARK: Refreshing

    @Test func refreshReplacesWhatTheStatusLineSaid() async throws {
        try run(Self.helper, ["enable"])
        let idle = session(five: 12)
        _ = try drawStatusLine(idle)
        var environment = environment
        environment["ANTHROPIC_API_KEY"] = "secret"
        environment["ANTHROPIC_AUTH_TOKEN"] = "secret"
        let located = await ClaudeCLI.locate(environment: environment)
        let claude = try #require(located)

        let store = SnapshotStore(paths: paths)
        try store.record(try await claude.currentLimits(in: paths.queryFolder))
        let presenter = Presenter(language: .english)
        #expect(presenter.statusLine(store.load(), now: Date()) == "5h 29% · 7d 31%")

        // Drawing the idle session again must not bring the old figure back.
        #expect(try drawStatusLine(idle).output == "5h 29% · 7d 31%\n")

        let asked = try String(contentsOf: home.appendingPathComponent("asked"), encoding: .utf8)
        let lines = asked.split(separator: "\n").map(String.init)
        try #require(lines.count == 2)
        // Resolved, because macOS has two names for its temporary folder:
        // /var/folders and /private/var/folders.
        #expect(URL(fileURLWithPath: lines[0]).resolvingSymlinksInPath().path
            == paths.queryFolder.resolvingSymlinksInPath().path)
        #expect(lines[1] == "keys=")
        // Without these, the person's own servers, hooks or tools would run.
        let arguments = try String(contentsOf: home.appendingPathComponent("arguments"), encoding: .utf8)
        for flag in ["--strict-mcp-config", "--tools  ", "disableAllHooks", "--no-session-persistence"] {
            #expect(arguments.contains(flag), Comment(rawValue: flag))
        }
        #expect(try uninstall("--yes").code == 0)
        #expect(!exists(paths.support))
    }

    @Test func refreshWorksAtTheLimitAndReportsSilence() async throws {
        try Data().write(to: home.appendingPathComponent("at-limit"))
        #expect(try await locate().currentLimits(in: paths.queryFolder).count == 2)
        try Data().write(to: home.appendingPathComponent("silent"))
        #expect(try await locate().currentLimits(in: paths.queryFolder).isEmpty)
        try Data().write(to: home.appendingPathComponent("failing"))
        let claude = try await locate()
        await #expect(throws: ProcessError.failed(exitCode: 1)) {
            try await claude.currentLimits(in: self.paths.queryFolder)
        }
    }

    // MARK: The status line

    @Test func existingStatusLineStillGetsTheSameInputOutputAndExitCode() throws {
        let mine = home.appendingPathComponent("mine.sh")
        try script(mine, "#!/bin/sh\ncat > \"$HOME/received\"\necho 'my line'\nexit 3")
        let command = StatusLineIntegration.shellQuoted(mine.path).replacingOccurrences(of: "\"", with: "\\\"")
        try write("{\"statusLine\":{\"type\":\"command\",\"command\":\"\(command)\"}}")
        try run(Self.helper, ["enable"])

        // Larger than a pipe holds at once.
        let input = session(five: 30, extra: String(repeating: "x", count: 300_000))
        let result = try drawStatusLine(input)
        #expect(result.output == "my line\n")
        #expect(result.code == 3)
        #expect(try String(contentsOf: home.appendingPathComponent("received"), encoding: .utf8) == input)
        #expect(SnapshotStore(paths: paths).load().fiveHour?.usedPercentage == 30)
    }

    @Test func brokenInputDoesNotBreakTheStatusLine() throws {
        try run(Self.helper, ["enable"])
        for input in ["", "not json", "{}"] { #expect(try drawStatusLine(input).code == 0, Comment(rawValue: input)) }
    }

    @Test func damagedSnapshotRecovers() throws {
        try run(Self.helper, ["enable"])
        try Data("garbage".utf8).write(to: paths.snapshotFile)
        try startSession()
        #expect(try drawStatusLine(session(five: 5)).output == "5h 5%\n")
    }

    @Test func sessionsAtTheSameTimeLoseNothing() throws {
        try run(Self.helper, ["enable"])
        DispatchQueue.concurrentPerform(iterations: 20) { index in
            _ = try? self.drawStatusLine(self.session("s\(index)", five: 10 + index))
        }
        #expect(SnapshotStore(paths: paths).load().sessions.count == 20)
    }

    // MARK: Installing

    /// Runs the real install script on a copy of the project, with stand-ins
    /// for the tools that build, sign and open an app.
    private func install(_ arguments: String...) throws -> (code: Int32, output: String) {
        let files = FileManager.default
        let project = home.appendingPathComponent("project")
        let tools = home.appendingPathComponent("tools")
        let products = home.appendingPathComponent("products")
        try? files.removeItem(at: project)
        try files.createDirectory(at: project, withIntermediateDirectories: true)
        for name in ["scripts", "Resources"] {
            try files.copyItem(
                at: Self.repository.appendingPathComponent(name), to: project.appendingPathComponent(name)
            )
        }
        try script(tools.appendingPathComponent("uname"), "#!/bin/sh\necho Darwin")
        try script(tools.appendingPathComponent("swift"), "#!/bin/sh\ncase \"$*\" in *show-bin-path*) echo \"$HOME/products\" ;; esac")
        for name in ["codesign", "pkill"] { try script(tools.appendingPathComponent(name), "#!/bin/sh") }
        // Or it would wait for a Toko that is really running to quit.
        try script(tools.appendingPathComponent("pgrep"), "#!/bin/sh\nexit 1")
        try script(tools.appendingPathComponent("open"), "#!/bin/sh\necho \"$1 key=$ANTHROPIC_API_KEY code=$CLAUDECODE\" > \"$HOME/opened\"")
        try script(products.appendingPathComponent("Toko"), "#!/bin/sh")
        let helper = products.appendingPathComponent("toko-helper")
        try? files.removeItem(at: helper)
        try files.copyItem(at: Self.helper, to: helper)

        return try run(
            URL(fileURLWithPath: "/usr/bin/env"),
            ["PATH=\(tools.path):/usr/bin:/bin", "ANTHROPIC_API_KEY=secret", "CLAUDECODE=1", project.appendingPathComponent("scripts/install.sh").path] + arguments
        )
    }

    private var installedApp: URL { home.appendingPathComponent("Applications/Toko.app") }

    @Test func installConnectsAndUninstallPutsItBack() throws {
        let original = "{\n  \"theme\": \"dark\"\n}\n"
        try write(original)
        for _ in 0..<2 { // the second time is an update
            let result = try install()
            #expect(result.code == 0, Comment(rawValue: result.output))
            #expect(StatusLineIntegration(paths: paths).isEnabled)
            #expect(exists(installedApp.appendingPathComponent("Contents/Resources/AppIcon.icns")))
            #expect(!exists(home.appendingPathComponent("project/dist/Toko.app"))) // or there are two
        }
        #expect(try backups().count == 1)
        try startSession()
        #expect(try drawStatusLine(session(five: 7)).output == "5h 7%\n")

        #expect(try uninstall("--yes").code == 0)
        #expect(try settings() == original)
        #expect(!exists(installedApp))
    }

    @Test func installCanLeaveSettingsAlone() throws {
        try write("{}")
        let result = try install("--no-connect")
        #expect(result.code == 0, Comment(rawValue: result.output))
        #expect(try settings() == "{}")
        #expect(exists(installedApp))
        // Without what only this shell happens to know.
        #expect(try String(contentsOf: home.appendingPathComponent("opened"), encoding: .utf8)
            == "\(installedApp.path) key= code=\n")
    }

    @Test func installLeavesAnotherAppOfThatNameAlone() throws {
        let other = try installFakeApp(identifier: "com.example.Other")
        let result = try install()
        #expect(result.code == 1)
        #expect(result.output.contains("is a different app"))
        #expect(try String(contentsOf: other.appendingPathComponent("Contents/Info.plist"), encoding: .utf8).contains("com.example.Other"))
        #expect(!exists(paths.support))
    }

    @Test func anUpdateDoesNotReconnectAfterDisconnecting() throws {
        try write("{}")
        #expect(try install().code == 0)
        #expect(StatusLineIntegration(paths: paths).isEnabled)
        try run(Self.helper, ["disable"])

        let update = try install()
        #expect(update.code == 0)
        #expect(update.output.contains("Not connected"))
        #expect(!StatusLineIntegration(paths: paths).isEnabled)
    }

    @Test func installSurvivesSettingsItCannotRead() throws {
        try write("{ broken")
        #expect(try install().code == 0)
        #expect(try settings() == "{ broken")
        #expect(exists(installedApp))
    }

    @Test func installDoesNotInventClaudeSettings() throws {
        try FileManager.default.removeItem(at: paths.claudeConfig)
        #expect(try install().code == 0)
        #expect(!exists(paths.claudeConfig))
    }

    @Test func aStatusLineThatCallsTheHelperDoesNotStartALoop() throws {
        try run(Self.helper, ["enable"])
        let mine = home.appendingPathComponent("mine.sh")
        // Stops by itself, so that a loop fails this test and nothing worse.
        try script(mine, "#!/bin/sh\necho run >> \"$HOME/runs\"\n[ $(wc -l < \"$HOME/runs\") -gt 5 ] && exit\necho \"mine: $('\(paths.installedHelper.path)' statusline)\"")
        let command = StatusLineIntegration.shellQuoted(mine.path)
        try write("{\"statusLine\":{\"type\":\"command\",\"command\":\"\(command)\"}}")
        try run(Self.helper, ["enable"])

        #expect(try drawStatusLine(session(five: 5)).output == "mine: 5h ≥5%\n")
        #expect(try String(contentsOf: home.appendingPathComponent("runs"), encoding: .utf8) == "run\n")
    }

    @Test func aStuckLockDoesNotHoldUpTheStatusLine() throws {
        try write("{\"statusLine\":{\"type\":\"command\",\"command\":\"echo mine\"}}")
        try run(Self.helper, ["enable"])
        try FileSupport.withLock(paths.snapshotLock, timeout: 1) {
            let started = Date()
            let output = try drawStatusLine(session(five: 5)).output
            #expect(output == "mine\n")
            #expect(Date().timeIntervalSince(started) < 3)
        }
    }

    // MARK: Versions

    /// Runs Git or a project script in a new repository with the real scripts.
    private func inRepository(_ command: String) throws -> (code: Int32, output: String) {
        let project = home.appendingPathComponent("versions")
        if !exists(project) {
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: Self.repository.appendingPathComponent("scripts"), to: project.appendingPathComponent("scripts")
            )
            try FileManager.default.copyItem(
                at: Self.repository.appendingPathComponent("Resources/Info.plist"),
                to: project.appendingPathComponent("Info.plist")
            )
            _ = try inRepository("git init -q -b main && git config user.name T && git config user.email t@example.com && git add .")
        }
        return try run(URL(fileURLWithPath: "/bin/sh"), ["-c", "cd \"$HOME/versions\" && \(command)"])
    }

    private func commit(_ message: String) throws {
        let quoted = StatusLineIntegration.shellQuoted(message)
        let result = try inRepository("git commit -q --allow-empty -m \(quoted)")
        try #require(result.code == 0, Comment(rawValue: result.output))
    }

    @Test func commitMessagesDecideTheVersion() throws {
        // Each since the release before it. Nil means no release.
        let steps: [([String], String?)] = [
            (["feat: first"], "0.1.0"),
            (["fix: a"], "0.1.1"),
            (["docs: a", "doc: b", "test: c", "chore: d", "ci: e", "build: f", "style: g"], nil),
            (["fix(ui): a", "feat(ui): b", "fix: c"], "0.2.0"),
            (["refactor: a"], "0.2.1"),
            (["feat!: a", "feat: b"], "1.0.0"),
            (["fix: a\n\nBREAKING CHANGE: connect again"], "2.0.0"),
            (["fix(core)!: a"], "3.0.0"),
            (["Just some words"], nil),
        ]
        for (messages, expected) in steps {
            for message in messages { try commit(message) }
            let next = try inRepository("scripts/version.sh next")
            #expect(next.code == 0)
            #expect(next.output == (expected.map { $0 + "\n" } ?? ""), Comment(rawValue: messages.joined(separator: ", ")))
            if let expected { _ = try inRepository("git tag v\(expected)") }
        }
        // Ten comes after nine, and other tags don't count.
        try commit("fix: a")
        _ = try inRepository("git tag v3.9.0 && git tag v3.10.0 && git tag v4.0.0-beta.1 && git tag vacation")
        try commit("fix: b")
        #expect(try inRepository("scripts/version.sh next").output == "3.10.1\n")
        // A slow CI run for a commit that a newer release already includes.
        #expect(try inRepository("git checkout -q HEAD~2 && git tag v5.0.0 main && scripts/version.sh next").output == "")
    }

    @Test func unclearCommitMessagesAreTurnedDown() throws {
        try commit("feat: first")
        let start = try inRepository("git rev-parse HEAD").output.trimmingCharacters(in: .newlines)
        #expect(try inRepository("scripts/version.sh check").code == 0)
        for message in ["Fix it", "fix it: now", "feat:no space", "Feat: capital", "feature: unknown"] {
            try commit(message)
            let result = try inRepository("scripts/version.sh check HEAD~1")
            #expect(result.code == 1, Comment(rawValue: message))
            #expect(result.output.contains(message))
        }
        // Only what is new, or one mistake would fail every later run.
        try commit("fix: clear again")
        #expect(try inRepository("scripts/version.sh check HEAD~1").code == 0)
        #expect(try inRepository("scripts/version.sh check \(start)").code == 1)

        _ = try inRepository("git config core.hooksPath scripts/hooks")
        #expect(try inRepository("git commit --allow-empty -m 'Fix it'").code != 0)
        #expect(try inRepository("git commit --allow-empty -m 'fix: it'").code == 0)
    }

    @Test func releaseNotesAndBuildsCarryTheVersion() throws {
        func plist() throws -> [String: Any] {
            let text = try inRepository("scripts/version.sh plist Info.plist").output
            let object = try PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil)
            return try #require(object as? [String: Any])
        }
        try commit("feat: first")
        _ = try inRepository("git tag v1.2.3")
        #expect(try plist()["CFBundleShortVersionString"] as? String == "1.2.3")
        #expect(try plist()["CFBundleVersion"] as? String == "1")
        #expect(try plist()["TokoDevelopment"] as? String == "")

        for message in ["feat(ui): a chart", "fix: a | `crash`", "docs: nothing to see"] { try commit(message) }
        let hash = try inRepository("git rev-parse --short HEAD").output.trimmingCharacters(in: .newlines)
        #expect(try plist()["CFBundleShortVersionString"] as? String == "1.2.3")
        #expect(try plist()["CFBundleVersion"] as? String == "4")
        #expect(try plist()["TokoDevelopment"] as? String == hash)
        _ = try inRepository("touch new")
        #expect(try plist()["TokoDevelopment"] as? String == hash + "+")

        let notes = try inRepository("scripts/version.sh notes").output
        #expect(notes.hasPrefix("## New\n\n- a chart ("))
        #expect(notes.contains("## Fixed and improved\n\n- a | `crash` ("))
        #expect(!notes.contains("nothing to see"))
        #expect(!notes.contains("Breaking"))
    }

    // MARK: Uninstalling

    private func uninstall(_ arguments: String..., input: String = "") throws -> (code: Int32, output: String) {
        try run(Self.repository.appendingPathComponent("scripts/uninstall.sh"), arguments, input: input)
    }

    private func installFakeApp(identifier: String = "io.github.toko.Toko") throws -> URL {
        let app = home.appendingPathComponent("Applications/Toko.app")
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true
        )
        try Data("<string>\(identifier)</string>".utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    @Test func uninstallRestoresEverything() throws {
        let original = "{\"statusLine\":{\"type\":\"command\",\"command\":\"echo hi\"},\"x\":1}"
        try write(original)
        let app = try installFakeApp()
        let projects = paths.claudeConfig.appendingPathComponent("projects")
        let transcript = projects.appendingPathComponent("a.jsonl")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: transcript)
        try run(Self.helper, ["enable"])
        _ = try drawStatusLine(session(five: 5))
        try Data().write(to: paths.support.appendingPathComponent(".toko-tmp-left"))

        let result = try uninstall("--yes")
        #expect(result.code == 0, Comment(rawValue: result.output))
        #expect(try settings() == original)
        #expect(!exists(app))
        #expect(!exists(paths.support))
        #expect(exists(transcript))
        #expect(exists(claudePath))
        #expect(try backups().count == 1)
        #expect(try uninstall("--yes").code == 0, "running it again is harmless")
    }

    private func backups() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: paths.claudeConfig.path)
            .filter { $0.contains("toko-backup") }
    }

    @Test func purgeRemovesBackups() throws {
        try write("{}")
        try run(Self.helper, ["enable"])
        let result = try uninstall("--yes", "--purge")
        #expect(result.code == 0, Comment(rawValue: result.output))
        let left = try backups()
        #expect(left.isEmpty, Comment(rawValue: result.output))
    }

    @Test func dryRunAndCancelChangeNothing() throws {
        try write("{}")
        let app = try installFakeApp()
        try run(Self.helper, ["enable"])
        let before = try settings()
        #expect(try uninstall("--dry-run").code == 0)
        #expect(try uninstall(input: "n\n").code == 1)
        #expect(try uninstall(input: "").code == 1)
        #expect(try settings() == before)
        #expect(exists(app))
        #expect(exists(paths.installedHelper))
    }

    @Test func stopsWhenSettingsCannotBeRestored() throws {
        try write("{}")
        let app = try installFakeApp()
        try run(Self.helper, ["enable"])
        try write("{ broken")
        #expect(try uninstall("--yes").code == 1)
        #expect(exists(app))
        #expect(exists(paths.installedHelper))
    }

    @Test func uninstallKeepsAHelperThatIsStillNeeded() throws {
        try write("{}")
        let app = try installFakeApp()
        try run(Self.helper, ["enable"])
        try write("{\"statusLine\":{\"type\":\"command\",\"command\":\"toko-helper statusline | cat\"}}")
        let result = try uninstall("--yes")
        #expect(result.code == 1)
        #expect(result.output.contains("Your own status line runs toko-helper"))
        #expect(exists(paths.installedHelper))
        #expect(exists(app))
    }

    @Test func leavesOtherFilesAndOtherAppsAlone() throws {
        let app = try installFakeApp(identifier: "com.example.Other")
        try run(Self.helper, ["enable"])
        let note = paths.support.appendingPathComponent("my-note.txt")
        try Data().write(to: note)
        #expect(try uninstall("--yes").code == 0)
        #expect(exists(app))
        #expect(exists(note))
    }
}
