import AppKit
import Foundation
import TokoCore

@MainActor
final class AppModel: ObservableObject {
    private enum Setting {
        static let language = "language"
        static let opensAtLogin = "opensAtLogin"
        static let builtAt = "builtAt"
    }

    @Published private(set) var dashboard = Dashboard()
    @Published private(set) var now = Date()
    @Published private(set) var isSigningIn = false
    @Published private(set) var isRefreshing = false
    @Published private var notice: Notice?
    /// Kept here rather than in the view: with the macOS 27 SDK, `@State` needs
    /// a compiler plugin that ships with Xcode but not the Command Line Tools.
    @Published var confirmsConnect = false

    @Published private(set) var languageChoice: LanguageChoice
    @Published private(set) var loginItemState = LoginItemService.state

    var language: Language { languageChoice.language() }
    var presenter: Presenter { Presenter(language: language) }

    private var paths = AppPaths()
    private var claude: ClaudeCLI?
    private let scanner = TranscriptScanner()
    private var signIn: Task<Void, Never>?
    private var isRefreshingAccount = false
    private var isScanning = false
    private var accountCheckedAt = Date.distantPast
    private var accountTriedAt = Date.distantPast
    private var retryDelay = RetryDelay()
    private var hasUpdatedHelper = false
    private var isPanelOpen = false
    private var usageScannedAt = Date.distantPast
    private var limitsTriedAt = Date.distantPast

    private var integration: StatusLineIntegration { StatusLineIntegration(paths: paths) }

    private var bundledHelper: URL {
        (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .deletingLastPathComponent().appendingPathComponent("toko-helper")
    }

    init() {
        languageChoice = LanguageChoice(saved: UserDefaults.standard.string(forKey: Setting.language))
        let builtAt = Bundle.main.executableURL
            .flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }?
            .timeIntervalSince1970 ?? 0
        if LoginItem.shouldRegisterAgain(
            wanted: UserDefaults.standard.bool(forKey: Setting.opensAtLogin), state: loginItemState,
            appHasChanged: UserDefaults.standard.double(forKey: Setting.builtAt) != builtAt
        ) {
            try? LoginItemService.turnOn()
            loginItemState = LoginItemService.state
        }
        UserDefaults.standard.set(builtAt, forKey: Setting.builtAt)
        Task { [weak self] in
            // What is on disk shows at once, however long the first check takes.
            while let self {
                self.refreshLocal()
                self.checkAccountIfNeeded()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    var message: String? { notice?.text }

    var stage: Stage { dashboard.stage }

    var menuBar: MenuBarContent { presenter.menuBar(dashboard, now: now) }

    func panelOpened() {
        isPanelOpen = true
        loginItemState = LoginItemService.state // may have been changed in System Settings
        confirmsConnect = false
        // The answer to something pressed earlier, and read by now.
        if notice?.topic == .connection { notice = nil }
        refreshLocal()
        // Someone who has just signed in elsewhere shouldn't have to wait.
        if dashboard.auth?.usesSubscription != true || Date().timeIntervalSince(accountCheckedAt) > 60 {
            Task { await refreshAccount() }
        }
        refreshLimitsIfOld()
    }

    private func refreshLimitsIfOld() {
        if dashboard.snapshot.shouldRefreshOnOpening(now: now, lastTried: limitsTriedAt) { refreshLimits() }
    }

    func panelClosed() { isPanelOpen = false }

    // MARK: Reading

    private func refreshLocal() {
        now = Date()
        // Assigned only if different, as every change redraws the menu bar.
        let isConnected = integration.isEnabled
        if dashboard.isConnected != isConnected { dashboard.isConnected = isConnected }
        let snapshot = SnapshotStore(paths: paths).load()
        if dashboard.snapshot != snapshot { dashboard.snapshot = snapshot }
        if notice?.isResolved(by: dashboard.snapshot) == true { notice = nil }

        // An updated app brings an updated helper.
        if dashboard.isConnected, !hasUpdatedHelper {
            hasUpdatedHelper = true
            try? integration.installHelper(from: bundledHelper)
        }

        // Only the panel shows token counts. The first scan is the long one, so
        // it is done ahead of time.
        guard !isScanning, now.timeIntervalSince(usageScannedAt) > 60,
              isPanelOpen || dashboard.usage == nil
        else { return }
        isScanning = true
        let projects = paths.projects
        Task(priority: .utility) {
            dashboard.usage = await scanner.usage(in: projects)
            usageScannedAt = Date()
            isScanning = false
        }
    }

    /// Until the first check succeeds, and after one that failed or didn't find
    /// Claude Code, tries again by itself, less and less often.
    private func checkAccountIfNeeded() {
        guard dashboard.auth == nil || retryDelay.isRetrying,
              Date().timeIntervalSince(accountTriedAt) >= retryDelay.seconds
        else { return }
        Task { await refreshAccount() }
    }

    private func refreshAccount() async {
        guard !isRefreshingAccount, !isSigningIn else { return }
        isRefreshingAccount = true
        defer {
            isRefreshingAccount = false
            accountTriedAt = Date()
        }

        claude = await ClaudeCLI.locate()
        dashboard.claudeFound = claude != nil
        guard let claude else {
            retryDelay.failed()
            return
        }
        do {
            let isFirst = dashboard.auth == nil
            apply(try await claude.status())
            retryDelay.succeeded()
            accountCheckedAt = Date()
            // The panel was opened before it was known whether Toko could ask.
            // Only then: a failed refresh leads here too, and must not repeat.
            if isFirst, isPanelOpen { refreshLimitsIfOld() }
        } catch {
            // What was known before still stands: a failed check is no sign-out.
            retryDelay.failed()
            notice = Notice(.status, language.text(
                "暫時無法讀取登入狀態，會自動重試。", "Couldn't read the sign-in status. Trying again automatically."
            ))
        }
    }

    private func apply(_ auth: AuthStatus) {
        let hasSignedIn = dashboard.auth?.isLoggedIn == false && auth.isLoggedIn
        dashboard.auth = auth
        if notice?.isResolved(by: auth) == true { notice = nil }
        if let directory = auth.configDirectory, !directory.isEmpty {
            paths.claudeConfig = URL(fileURLWithPath: directory, isDirectory: true)
        }
        // It may be another account, whose limits are different ones.
        if hasSignedIn { try? SnapshotStore(paths: paths).forgetReadings() }
        refreshLocal()
    }

    // MARK: Actions

    func startSignIn() {
        guard let claude, !isSigningIn else { return }
        isSigningIn = true
        notice = nil
        signIn = Task {
            defer { isSigningIn = false }
            do {
                let auth = try await claude.login()
                apply(auth)
                if !auth.isLoggedIn { signInFailed() }
            } catch is CancellationError {
                // The person pressed Cancel.
            } catch {
                signInFailed()
            }
        }
    }

    var canRefresh: Bool {
        claude != nil && dashboard.isConnected && dashboard.auth?.usesSubscription == true
    }

    /// Asks for the limits right now. This sends Claude one very short message.
    func refreshLimits() {
        guard let claude, canRefresh, !isRefreshing else { return }
        isRefreshing = true
        limitsTriedAt = Date()
        notice = nil
        let paths = paths
        Task {
            defer { isRefreshing = false }
            do {
                let readings = try await claude.currentLimits(in: paths.queryFolder)
                if readings.isEmpty {
                    notice = Notice(.refresh, language.text(
                        "Claude Code 沒有回報額度，你的方案可能不提供這項資料。也可以執行 claude update 更新後再試。",
                        "Claude Code didn't report any limits. Your plan may not provide them. You can also run claude update, then try again."
                    ))
                } else {
                    try SnapshotStore(paths: paths).record(readings)
                    refreshLocal()
                    announce(presenter.rows(dashboard.snapshot, now: now).map { "\($0.title), \($0.spoken)" }
                        .joined(separator: "\n"))
                }
            } catch {
                notice = Notice(.refresh, language.text(
                    "無法取得目前用量。請確認網路連線與登入狀態後再試。",
                    "Couldn't get your current usage. Check your connection and sign-in, then try again."
                ))
                // Being signed out is a likely reason, and the panel can then say so.
                await refreshAccount()
            }
            refreshLocal()
            if let message { announce(message) }
        }
    }

    /// Has VoiceOver say what changed, since the button itself doesn't.
    private func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared.keyWindow ?? NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    func cancelSignIn() { signIn?.cancel() }

    private func signInFailed() {
        notice = Notice(.signIn, language.text(
            "登入沒有完成。可以改在終端機執行 claude auth login。",
            "Sign-in didn't finish. You can run claude auth login in Terminal instead."
        ))
    }

    func connect() {
        do {
            try integration.enable(helper: bundledHelper)
            notice = nil
        } catch StatusLineIntegration.IntegrationError.unreadableSettings(let fullPath) {
            let path = NSString(string: fullPath).abbreviatingWithTildeInPath
            notice = Notice(.connection, language.text(
                "無法讀取 \(path)，或它不是有效的 JSON。未做任何修改。",
                "\(path) can't be read, or isn't valid JSON. Nothing was changed."
            ))
        } catch {
            notice = Notice(.connection, language.text(
                "連接失敗，設定未變更。", "Couldn't connect. Your settings weren't changed."
            ))
        }
        refreshLocal()
    }

    func choose(_ choice: LanguageChoice) {
        UserDefaults.standard.set(choice.saved, forKey: Setting.language)
        languageChoice = choice
        notice = nil // written in the earlier language
    }

    func toggleOpensAtLogin() {
        let turnsOn = LoginItemService.state != .on
        var failed = false
        do {
            if turnsOn { try LoginItemService.turnOn() } else { try LoginItemService.turnOff() }
        } catch { failed = true }
        loginItemState = LoginItemService.state

        // macOS can ask for approval, or the person turned it off there earlier.
        // Registering then fails, although the wish itself is clear.
        if turnsOn, loginItemState == .needsApproval {
            failed = false
            LoginItemService.openSystemSettings()
        }
        if !failed { UserDefaults.standard.set(turnsOn, forKey: Setting.opensAtLogin) }
        notice = failed ? Notice(.connection, language.text(
            "無法變更這項設定。請到「系統設定 > 一般 > 登入項目與延伸功能」手動調整。",
            "Couldn't change this. You can set it in System Settings > General > Login Items & Extensions."
        )) : nil
    }

    func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}
