import AppKit
import TokoCore
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: AppModel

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
            Text("Claude 用量").font(.headline).accessibilityAddTraits(.isHeader)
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
                Text("正在檢查 Claude Code…").foregroundStyle(Palette.note)
            }
        case .claudeMissing:
            explanation(
                "找不到 Claude Code。Toko 需要終端機的 claude 指令，只安裝 Claude 桌面版還不夠。安裝後，請重新開啟此面板。",
                button: "安裝說明"
            ) { model.open("https://code.claude.com/docs/en/setup") }
        case .signedOut:
            if model.isSigningIn {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("請在瀏覽器完成登入…")
                    Spacer()
                    Button("取消") { model.cancelSignIn() }
                }
            } else {
                explanation(
                    "登入會在瀏覽器中由官方 Claude Code 處理，Toko 不會取得你的密碼或登入憑證。完成後，請再點一下選單列的 Toko。",
                    button: "登入 Claude"
                ) { model.startSignIn() }
            }
        case .noSubscription:
            Text("目前不是以 Claude 訂閱帳號登入，因此沒有方案額度。")
                .fixedSize(horizontal: false, vertical: true)
        case .connectStatusLine:
            connect
        case .waitingForData:
            Text("已連接，正在等待第一筆資料。請在終端機使用 Claude Code，或立即取得用量。")
                .foregroundStyle(Palette.note)
                .fixedSize(horizontal: false, vertical: true)
            if model.canRefresh {
                Button("立即取得用量") { model.refreshLimits() }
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
                LimitRowView(row: row, isMain: row.kind == rows.first?.kind)
            }
            if rows.contains(where: \.isStale) {
                Text("可能不是最新用量，實際可能更高。在終端機使用 Claude Code 時會自動更新，或按重新整理（⌘R）。")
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
                Text("Toko 會保留一份 ~/.claude/settings.json 的備份，並把 statusLine 改由 Toko 接收。原有的 status line 會照常顯示；如果原本沒有，Claude Code 底部會多一行用量。執行 make uninstall 移除 Toko 時會還原。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("備份並連接") {
                        model.confirmsConnect = false
                        model.connect()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("取消") { model.confirmsConnect = false }
                }
            }
        } else {
            explanation(
                "要顯示額度，需要連接 Claude Code 的 status line。",
                button: "啟用額度顯示"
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
            Text("這台 Mac 的 Claude Code token（含快取）")
                .font(.caption)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(Palette.note)
            HStack(alignment: .top, spacing: 0) {
                tokenColumn("今天", usage.today)
                tokenColumn("近 7 天", usage.last7Days)
                tokenColumn("近 30 天", usage.last30Days)
            }
        }
    }

    private func tokenColumn(_ title: String, _ count: TokenCount) -> some View {
        let format = model.presenter.tokens
        let details = "輸入 \(format(count.input))、輸出 \(format(count.output))、快取寫入 \(format(count.cacheWrite))、快取讀取 \(format(count.cacheRead))"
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
        "傳送一則極短的訊息給 Claude 以取得目前用量，會用掉極少額度。如果 5 小時額度尚未開始計時，會從現在開始。"
    }

    /// Stays in place while it works, so that keyboard focus isn't lost.
    private var refreshButton: some View {
        let label = "重新整理"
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
        .help("重新整理（⌘R）：" + refreshCost)
        .accessibilityLabel(label)
        .accessibilityHint(refreshCost)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            refreshButton
            Text(model.isRefreshing
                ? "更新中…"
                : model.presenter.updated(model.dashboard.snapshot, now: model.now) ?? "Toko")
                .font(.caption)
                .foregroundStyle(Palette.note)
                .lineLimit(1)
            Spacer()
            MenuButton(label: "更多", menu: moreMenu).fixedSize()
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
                ? "登入時打開（需要在系統設定中允許）…"
                : "登入時打開",
            isOn: model.loginItemState == .on
        ) { model.toggleOpensAtLogin() })

        menu.addItem(.separator())
        menu.addItem(ActionItem("在 claude.ai 查看用量") {
            model.open("https://claude.ai/settings/usage")
        })
        menu.addItem(.separator())
        let info = Bundle.main.infoDictionary
        if var version = info?["CFBundleShortVersionString"] as? String {
            // Built from something else than exactly that release.
            if let commit = info?["TokoDevelopment"] as? String, !commit.isEmpty {
                version += "（開發版 \(commit)）"
            }
            // Without an action, a menu item is shown dimmed.
            menu.addItem(NSMenuItem(title: "版本 \(version)", action: nil, keyEquivalent: ""))
        }
        menu.addItem(ActionItem("結束 Toko", key: "q") {
            NSApplication.shared.terminate(nil)
        })
        return menu
    }
}

private struct LimitRowView: View {
    let row: LimitRow
    /// The one that the menu bar shows.
    let isMain: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.title).font(isMain ? .body : .callout)
                Spacer()
                if row.hasFigure { usedWord("已用") }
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
        .help(row.elapsed == nil ? "" : "直線標示這段時間已過了多少。用量超過直線，表示照平均速度會提早用完。")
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
