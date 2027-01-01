import AppKit
import TokoCore
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: AppModel

    private func text(_ chinese: String, _ english: String) -> String {
        model.language.text(chinese, english)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            content
            if let message = model.message {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.gold)
                    Text(message).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
            if let usage = model.dashboard.usage {
                Divider()
                tokens(usage)
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 320)
        .tint(Palette.clayDeep)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 32, height: 32)
                .padding(.leading, -3) // the icon's own margin
                .accessibilityHidden(true)
            Text(text("Claude 用量", "Claude usage")).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            if let auth = model.dashboard.auth, auth.usesSubscription, let plan = auth.planName {
                Text(plan)
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Palette.clay.opacity(0.2), in: Capsule())
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .loading:
            HStack {
                ProgressView().controlSize(.small)
                Text(text("正在檢查 Claude Code…", "Checking Claude Code…")).foregroundStyle(Palette.note)
            }
        case .claudeMissing:
            explanation(
                text("找不到 Claude Code。Toko 需要終端機的 claude 指令，只安裝 Claude 桌面版還不夠。安裝後，請重新開啟此面板。",
                     "Claude Code wasn't found. Toko needs the claude command for Terminal; the Claude desktop app alone isn't enough. Install it, then open this panel again."),
                button: text("安裝說明", "How to install")
            ) { model.open("https://code.claude.com/docs/en/setup") }
        case .signedOut:
            if model.isSigningIn {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(text("請在瀏覽器完成登入…", "Continue in your browser…"))
                    Spacer()
                    Button(text("取消", "Cancel")) { model.cancelSignIn() }
                }
            } else {
                explanation(
                    text("登入會在瀏覽器中由官方 Claude Code 處理，Toko 不會取得你的密碼或登入憑證。完成後，請再點一下選單列的 Toko。",
                         "Claude Code handles sign-in in your browser. Toko never sees your password or credentials. When you're done, click Toko in the menu bar again."),
                    button: text("登入 Claude", "Sign in to Claude")
                ) { model.startSignIn() }
            }
        case .noSubscription:
            Text(text("目前不是以 Claude 訂閱帳號登入，因此沒有方案額度。",
                      "You aren't signed in with a Claude subscription, so there are no plan limits."))
                .fixedSize(horizontal: false, vertical: true)
        case .connectStatusLine:
            connect
        case .waitingForData:
            Text(text("已連接，正在等待第一筆資料。請在終端機使用 Claude Code，或立即取得用量。",
                      "Connected. Waiting for the first update. Use Claude Code in Terminal, or get your usage now."))
                .foregroundStyle(Palette.note)
                .fixedSize(horizontal: false, vertical: true)
            if model.canRefresh {
                Button(text("立即取得用量", "Get usage now")) { model.refreshLimits() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isRefreshing)
                Text(refreshCost)
                    .font(.subheadline)
                    .foregroundStyle(Palette.note)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .ready:
            let rows = model.presenter.rows(model.dashboard.snapshot, now: model.now)
            ForEach(rows) { row in
                LimitRowView(row: row, isMain: row.kind == rows.first?.kind, language: model.language)
            }
            if rows.contains(where: \.isStale) {
                Text(text("可能不是最新用量，實際可能更高。在終端機使用 Claude Code 時會自動更新，或按重新整理（⌘R）。",
                          "May be out of date; actual usage may be higher. Updates while you use Claude Code in Terminal, or press Refresh (⌘R)."))
                    .font(.subheadline)
                    .foregroundStyle(Palette.note)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var connect: some View {
        // Asked inside the panel: a separate dialog would close the panel.
        if model.confirmsConnect {
            VStack(alignment: .leading, spacing: 8) {
                Text(text("Toko 會保留一份 ~/.claude/settings.json 的備份，並把 statusLine 改由 Toko 接收。原有的 status line 會照常顯示；如果原本沒有，Claude Code 底部會多一行用量。執行 make uninstall 移除 Toko 時會還原。",
                          "Toko keeps a backup of ~/.claude/settings.json and sends its statusLine through Toko. An existing status line keeps showing. If you have none, a line with your usage appears at the bottom of Claude Code. Removing Toko with make uninstall undoes this."))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(text("備份並連接", "Back up and connect")) {
                        model.confirmsConnect = false
                        model.connect()
                    }
                    .buttonStyle(.borderedProminent)
                    Button(text("取消", "Cancel")) { model.confirmsConnect = false }
                }
            }
        } else {
            explanation(
                text("要顯示額度，需要連接 Claude Code 的 status line。",
                     "To show your limits, Toko needs to connect to Claude Code's status line."),
                button: text("啟用額度顯示", "Show my limits")
            ) { model.confirmsConnect = true }
        }
    }

    private func explanation(_ words: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(words).fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).buttonStyle(.borderedProminent)
        }
    }

    private func tokens(_ usage: TokenUsage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text("這台 Mac 的 Claude Code token（含快取）", "Claude Code tokens on this Mac (incl. cache)"))
                .font(.caption)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(Palette.note)
            HStack(alignment: .top, spacing: 0) {
                tokenColumn(text("今天", "Today"), usage.today)
                tokenColumn(text("近 7 天", "Last 7 days"), usage.last7Days)
                tokenColumn(text("近 30 天", "Last 30 days"), usage.last30Days)
            }
        }
    }

    private func tokenColumn(_ title: String, _ count: TokenCount) -> some View {
        let format = model.presenter.tokens
        let details = text(
            "輸入 \(format(count.input))、輸出 \(format(count.output))、快取寫入 \(format(count.cacheWrite))、快取讀取 \(format(count.cacheRead))",
            "Input \(format(count.input)), output \(format(count.output)), cache write \(format(count.cacheWrite)), cache read \(format(count.cacheRead))"
        )
        return VStack(alignment: .leading, spacing: 2) {
            Text(format(count.total)).font(.system(size: 15, weight: .medium, design: .rounded)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(Palette.note)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(details)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(format(count.total)) token. \(details)")
    }

    private var refreshCost: String {
        text("傳送一則極短的訊息給 Claude 以取得目前用量，會用掉極少額度。如果 5 小時額度尚未開始計時，會從現在開始。",
             "Sends Claude one very short message to get your current usage. Uses a tiny part of your limit, and starts a 5-hour window if none is running.")
    }

    /// Stays in place while it works, so that keyboard focus isn't lost.
    private var refreshButton: some View {
        let label = text("重新整理", "Refresh")
        return Button { model.refreshLimits() } label: {
            // A fixed size, so that the button doesn't change its own.
            HStack {
                if model.isRefreshing {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .frame(width: 14, height: 14)
        }
        .keyboardShortcut("r")
        .disabled(model.isRefreshing || !model.canRefresh)
        .help(text("重新整理（⌘R）：", "Refresh (⌘R): ") + refreshCost)
        .accessibilityLabel(label)
        .accessibilityHint(refreshCost)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            refreshButton
            Text(model.isRefreshing
                ? text("更新中…", "Updating…")
                : model.presenter.updated(model.dashboard.snapshot, now: model.now) ?? "Toko")
                .font(.caption)
                .foregroundStyle(Palette.note)
                .lineLimit(1)
            Spacer()
            MenuButton(label: text("更多", "More"), menu: moreMenu).fixedSize()
        }
        .controlSize(.small)
    }
}

extension PanelView {
    fileprivate func moreMenu() -> NSMenu {
        let menu = NSMenu()
        let needsApproval = model.loginItemState == .needsApproval
        menu.addItem(ActionItem(
            needsApproval
                ? text("登入時打開（需要在系統設定中允許）…", "Open at Login (Allow in System Settings)…")
                : text("登入時打開", "Open at Login"),
            isOn: model.loginItemState == .on
        ) { model.toggleOpensAtLogin() })

        let languages = NSMenu()
        languages.addItem(ActionItem(text("系統預設", "System Default"), isOn: model.languageChoice == .system) {
            model.choose(.system)
        })
        languages.addItem(.separator())
        for language in Language.allCases {
            languages.addItem(ActionItem(language.name, isOn: model.languageChoice == .fixed(language)) {
                model.choose(.fixed(language))
            })
        }
        let item = NSMenuItem(title: text("語言", "Language"), action: nil, keyEquivalent: "")
        item.submenu = languages
        menu.addItem(item)

        menu.addItem(.separator())
        menu.addItem(ActionItem(text("在 claude.ai 查看用量", "View Usage on claude.ai")) {
            model.open("https://claude.ai/settings/usage")
        })
        menu.addItem(.separator())
        let info = Bundle.main.infoDictionary
        if var version = info?["CFBundleShortVersionString"] as? String {
            // Built from something else than exactly that release.
            if let commit = info?["TokoDevelopment"] as? String, !commit.isEmpty {
                version += text("（開發版 \(commit)）", " (development, \(commit))")
            }
            // Without an action, a menu item is shown dimmed.
            menu.addItem(NSMenuItem(title: text("版本 \(version)", "Version \(version)"), action: nil, keyEquivalent: ""))
        }
        menu.addItem(ActionItem(text("結束 Toko", "Quit Toko"), key: "q") {
            NSApplication.shared.terminate(nil)
        })
        return menu
    }
}

private struct LimitRowView: View {
    let row: LimitRow
    /// The one that the menu bar shows.
    let isMain: Bool
    let language: Language

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.title).font(isMain ? .body : .callout)
                Spacer()
                if row.hasFigure, language == .chinese { usedWord("已用") }
                if row.level != .normal {
                    // Another shape too, for people who can't tell the colors apart.
                    Image(systemName: row.level == .critical
                        ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: isMain ? 15 : 12))
                        .foregroundStyle(Palette.color(for: row.level))
                }
                Text(row.percentage)
                    .font(.system(size: isMain && row.hasFigure ? 30 : 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(!row.hasFigure || row.isStale && row.level == .normal ? Palette.note : Color.primary)
                if row.hasFigure, language == .english { usedWord("used") }
            }
            UsageBar(fraction: row.fraction, elapsed: row.elapsed, color: Palette.color(for: row.level, isStale: row.isStale))
            Text(row.reset)
                .font(.subheadline)
                .foregroundStyle(Palette.note)
                .fixedSize(horizontal: false, vertical: true)
            if let forecast = row.forecast {
                Text(forecast)
                    .font(.subheadline)
                    .foregroundStyle(row.level == .normal ? Palette.note : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .contentShape(Rectangle())
        .help(row.elapsed == nil ? "" : language.text(
            "直線標示這段時間已過了多少。用量超過直線，表示照平均速度會提早用完。",
            "The line shows how much of the window has passed. If the bar is past it, your average pace would use it up before the reset."
        ))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title)
        .accessibilityValue(row.spoken)
    }

    private func usedWord(_ word: String) -> some View {
        Text(word).font(.caption).foregroundStyle(Palette.note)
    }
}

/// How much is used, with a line for how much of the time has passed.
private struct UsageBar: View {
    let fraction: Double
    let elapsed: Double?
    let color: Color

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 8)
                Capsule().strokeBorder(Palette.edge, lineWidth: 1).frame(height: 8)
                Capsule().fill(color).frame(width: fraction > 0 ? max(8, area.size.width * fraction) : 0, height: 8)
                if let elapsed {
                    // A gap on both sides, to set the line apart from the bar.
                    Rectangle().fill(Color.black)
                        .frame(width: 6, height: 14)
                        .offset(x: (area.size.width - 2) * elapsed - 2)
                        .blendMode(.destinationOut)
                    Capsule().fill(Color.primary)
                        .frame(width: 2, height: 14)
                        .offset(x: (area.size.width - 2) * elapsed)
                }
            }
            .frame(height: 14)
            .compositingGroup()
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}
