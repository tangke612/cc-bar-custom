import SwiftUI
import AppKit

// MARK: - PopoverRootView
//
// 见 docs/界面布局.md §1。
// 结构:Header(标题 + 副标题 + 状态点 + 刷新 / 统计 / 设置 / 退出 四个一级图标) /
//      每个已启用 Provider 一个 ServiceBlockView(tile + 服务名/plan + 主额度大字 +
//      进度条 + reset + today/week cost + 次要额度行),block 间 0.5pt Divider。
// 退出是 header 上的一级图标；发现新版本后仅显示版本号与打开更新窗口的下载按钮。

struct PopoverRootView: View {
    @Environment(AppState.self) private var appState
    @Environment(MenuBarPopoverState.self) private var popoverState
    @Environment(\.colorScheme) private var colorScheme
    @State private var refreshRotation: Double = 0

    private var isDarkMode: Bool {
        switch SettingsStore.shared.appAppearanceMode {
        case .dark: return true
        case .light: return false
        case .system: return colorScheme == .dark
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            content

            if SettingsStore.shared.showRecentConversations {
                RecentSessionsQuickSection(onOpenSession: openSessionInStats)
            }

            if let version = AppUpdater.shared.availableVersion {
                HStack(spacing: 8) {
                    Spacer()
                    Text(version)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    Button(tr("Download", "下载")) {
                        AppUpdater.shared.showUpdateWindow()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .font(.system(size: 11.5))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .frame(width: 340)
        // 深色模式下为透光毛玻璃压一层深色底，避免桌面背后是白色网页时把弹窗透亮晃眼。
        .background(
            isDarkMode
                ? Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255).opacity(0.55)
                : Color.clear
        )
        .ccPreferredAppearance()
        // 诊断用：记录弹窗窗口挂上屏幕时的真实 frame，排查偶发的空白弹窗。
        .background(PopoverWindowProbe(isBootstrapped: appState.hasBootstrapped))
        .onAppear {
            AppLog.info(.app, "[popover] content appeared bootstrapped=\(appState.hasBootstrapped)")
            // MenuBarExtra 的窗口会被复用，第二次打开未必再触发 viewDidMoveToWindow，
            // 所以每次出现都主动抓一次窗口快照，并在一小段延迟后再抓一次，
            // 覆盖打开动画结束后才稳定下来的 frame。
            PopoverWindowProbe.logWindows("appear")
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                PopoverWindowProbe.logWindows("appear+0.4s")
            }
        }
        .onDisappear {
            AppLog.info(.app, "[popover] content disappeared")
        }
        // 转圈由 appState.isRefreshing 统一驱动:无论刷新从哪个入口发起
        // (点击刷新按钮、⌘R 全局快捷键),只要整体刷新真正开始,按钮就转一圈。
        .onChange(of: appState.isRefreshing) { _, refreshing in
            if refreshing { refreshRotation += 360 }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 3) {
            VStack(alignment: .leading, spacing: 1) {
                Text(tr("Quota", "额度"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PopoverPalette.primaryText)

                // 用 TimelineView 每秒重新渲染一次,让 "Xs 前已刷新" 实时滚动。
                // Popover 不可见时 TimelineView 不会被调度,几乎零 CPU 成本。
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(headerSubtitle(now: context.date))
                        .font(.system(size: 11))
                        .foregroundStyle(PopoverPalette.secondaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }

            Spacer()

            if let state = headerState {
                Circle()
                    .fill(state.color)
                    .frame(width: 7, height: 7)
                    .help(headerStateTooltip(state))
                    .padding(.trailing, 4)
            }

            Button {
                SettingsStore.shared.appAppearanceMode = isDarkMode ? .light : .dark
            } label: {
                Image(systemName: isDarkMode ? "moon.stars.fill" : "sun.max")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PopoverPalette.secondaryText)
            }
            .buttonStyle(PopoverIconButtonStyle())
            .help(
                isDarkMode
                    ? tr("Dark mode (click for Light; System option in Settings)", "当前深色模式（点击切换浅色，设置中可选跟随系统）")
                    : tr("Light mode (click for Dark; System option in Settings)", "当前浅色模式（点击切换深色，设置中可选跟随系统）")
            )

            if popoverState.isPinned {
                Button {
                    MenuBarStatusController.shared.togglePinFromHeader()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(tr("Pinned", "已固定"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(tr("Pinned (click to unpin or press Esc)", "已固定面板（点击取消固定或按 Esc 恢复自动收起）"))
            } else {
                Button {
                    MenuBarStatusController.shared.togglePinFromHeader()
                } label: {
                    Image(systemName: "pin")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PopoverPalette.secondaryText)
                }
                .buttonStyle(PopoverIconButtonStyle())
                .help(tr("Pin panel", "固定面板"))
            }

            Button(action: refresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PopoverPalette.secondaryText)
                    .rotationEffect(.degrees(refreshRotation))
                    .animation(.easeInOut(duration: 0.7), value: refreshRotation)
            }
            .buttonStyle(PopoverIconButtonStyle())
            // 不加 disabled:按钮永远可点;AppState.refreshNow() 内部已经做了
            // in-flight 去重,不会重复发请求。刷新真正开始时由 isRefreshing 驱动转圈。
            .help(tr("Refresh now", "立即刷新"))

            Button { activateAndOpenMain(tab: .stats) } label: {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PopoverPalette.secondaryText)
            }
            .buttonStyle(PopoverIconButtonStyle())
            .help(tr("Open Statistics", "查看统计"))

            Button { activateAndOpenMain(tab: .settings) } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PopoverPalette.secondaryText)
            }
            .buttonStyle(PopoverIconButtonStyle())
            .help(tr("Settings", "设置"))

            Button { NSApp.terminate(nil) } label: {
                Image(systemName: "power")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PopoverPalette.secondaryText)
            }
            .buttonStyle(PopoverIconButtonStyle())
            .help(tr("Quit", "退出"))
        }
        .animation(.snappy(duration: 0.18, extraBounce: 0), value: popoverState.isPinned)
        .padding(.top, 14)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    /// `now` 由 header 的 TimelineView 提供,让"Xs 前已刷新"实时滚动。
    ///
    /// 刷新失败时必须说出来。旧实现只要有过一次成功就报"X 前已刷新",于是断网时
    /// header 说"刚刷新过"、下面每个服务却挂着报错,自相矛盾;而 `lastSuccessAt`
    /// 冷启动是从缓存的 `updatedAt` 恢复的,完全离线启动也会显示"X 前已刷新"。
    private func headerSubtitle(now: Date) -> String {
        // 额度刷新批次进行中时先显示过程,等所有 Provider 的请求结束后再显示
        // "X 前已刷新"。用批次状态而不是 `isRefreshing`:后者还包含本地用量扫描
        // 和 statuspage 请求,会让"刷新中"在额度已经取完后继续停留。
        if appState.isRefreshingQuotas {
            return tr("refreshing…", "刷新中…")
        }

        let states = popoverPrimaryApps.map { appState.refreshState(for: $0) }
        let latest = states.compactMap(\.lastSuccessAt).max()
        let failing = states.contains { $0.lastError != nil }
        let networkDown = Self.allFailuresAreNetwork(states)

        if let latest {
            let age = Self.relativeAge(from: latest, now: now)
            if failing {
                return networkDown
                    ? tr("network unavailable · data from \(age) ago", "网络不可用 · \(age) 前的数据")
                    : tr("refresh failed · data from \(age) ago", "刷新失败 · \(age) 前的数据")
            }
            return tr("refreshed \(age) ago", "\(age) 前已刷新")
        }
        if failing {
            return networkDown ? tr("network unavailable", "网络不可用") : tr("refresh failed", "刷新失败")
        }
        return tr("waiting…", "等待数据")
    }

    /// 正在失败的服务是否**全部**败在网络上。
    ///
    /// 网络不可用是全局事实,归 header 表达;凭据过期一类是单个服务的事实,留在各自的
    /// block 里。这样断网时 header 说"网络不可用"、Claude 块说"凭据已过期",两条各自
    /// 成立,合起来用户就知道根因——不必把网络状态耦合进每个 Provider 的错误文案。
    ///
    /// 判定要求"全部":只要有一个服务败在别的原因上(比如 401),就说明网络是通的。
    private static func allFailuresAreNetwork(_ states: [QuotaRefreshState]) -> Bool {
        let failing = states.filter { $0.lastError != nil }
        return !failing.isEmpty && failing.allSatisfy(\.lastErrorIsNetwork)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let settings = SettingsStore.shared
        let providers = settings.orderedPopoverProviders.filter {
            settings.effectivePopoverVisibility(for: $0.app)
        }
        let hasAnyEnabledProvider = settings.orderedProviders.contains {
            settings.isProviderEnabled($0.app)
        }
        let hasImported = appState.importedCodexAccounts.contains(where: \.visibleInPopover)
        let includesCodex = providers.contains(where: { $0.app == .codex })
        // 主 Codex 卡片会展示时,「其他账号」区去掉与主账号同身份的镜像项后是否还有内容。
        let hasOtherCodexAfterDedup = appState.importedCodexAccounts.contains {
            $0.visibleInPopover && !appState.importedCodexAccountMirrorsPrimary($0)
        }

        if providers.isEmpty && !hasImported {
            VStack(spacing: 6) {
                Text(hasAnyEnabledProvider
                    ? tr("No agents shown in Popover", "未在弹出面板中显示任何 Agent")
                    : tr("No agents turned on", "未开启任何 Agent"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(hasAnyEnabledProvider
                    ? tr("Turn on Popover display in Settings → Agents & Accounts", "到「设置 → Agent 与账号」勾选「弹出面板」")
                    : tr("Turn one on in Settings → Agents & Accounts", "到「设置 → Agent 与账号」开启"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            VStack(spacing: 0) {
                if hasImported && !includesCodex {
                    OtherCodexAccountsSection()
                    if !providers.isEmpty {
                        Divider().padding(.horizontal, 16)
                    }
                }

                ForEach(Array(providers.enumerated()), id: \.element.app) { index, provider in
                    if index > 0 {
                        Divider().padding(.horizontal, 16)
                    }
                    primaryServiceBlock(provider)

                    if provider.app == .codex && hasOtherCodexAfterDedup {
                        Divider().padding(.horizontal, 16)
                        OtherCodexAccountsSection(dedupPrimary: true)
                    }
                }
            }
        }
    }

    private func providerHeaderMeta(for app: QuotaApp) -> ProviderHeaderMeta {
        let showsEmail = !SettingsStore.shared.privacyMode && SettingsStore.shared.popoverShowsEmail
        let email: String?
        let plan: String?
        let fallback: String
        switch app {
        case .codex:
            email = appState.codexAccount?.email
            plan = appState.codexPlanName
            fallback = "OpenAI"
        case .claude:
            email = appState.claudeDisplayEmail
            plan = appState.claudePlanName
            fallback = "Anthropic"
        case .antigravity:
            email = appState.antigravityAccount?.email
            plan = appState.quotaSnapshot(for: .antigravity)?.planType ?? appState.antigravityAccount?.planType
            fallback = "Google"
        case .cursor:
            email = appState.cursorAccount?.email
            plan = appState.quotaSnapshot(for: .cursor)?.planType
            fallback = "Cursor"
        case .commandCode:
            email = appState.commandCodeAccount?.email ?? appState.commandCodeAccount?.login
            plan = nil
            fallback = "Command Code"
        case .opencodeGo:
            // Go 没有可读的账号信息，副标题只显示 vendor。
            email = nil
            plan = nil
            fallback = "OpenCode"
        case .googleAPI:
            email = nil
            plan = appState.googleAPIAccount?.planLabel ?? appState.quotaSnapshot(for: .googleAPI)?.planType
            fallback = "Google"
        }
        if app == .googleAPI, SettingsStore.shared.googleAPIHotKeyEnabled {
            let base = nonEmptyText(plan) ?? fallback
            return ProviderHeaderMeta(
                plan: "\(base) · \(SettingsStore.shared.googleAPIHotKeyPreset.symbol)",
                email: nil,
                fallback: fallback
            )
        }
        return ProviderHeaderMeta(
            plan: nonEmptyText(plan),
            email: showsEmail ? nonEmptyText(email) : nil,
            fallback: fallback
        )
    }

    private func nonEmptyText(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func primaryServiceBlock(
        _ provider: QuotaProviderDescriptor
    ) -> some View {
        let snap = appState.quotaSnapshot(for: provider.app)
        return ServiceBlockView(
            app: provider.app,
            title: provider.title,
            headerMeta: providerHeaderMeta(for: provider.app),
            tint: provider.app.tintColor,
            logoName: provider.logoName,
            fallback: provider.fallback,
            snapshot: snap,
            resetCredits: appState.resetCredits(for: provider.app),
            error: providerDisplayError(for: provider.app),
            periodSpend: periodSpend(for: provider.app),
            periodIsBillingCycle: cursorCycleBounds(for: provider.app) != nil
                || (provider.app == .googleAPI && SettingsStore.shared.googleAPIMonthlyBudgetUSD > 0),
            todayCost: todayCost(for: provider.app),
            serviceStatus: serviceStatus(for: provider.app),
            showsCost: provider.showsCost
        )
    }

    /// 存进 `AppState` 的已经是 `QuotaError.userMessage`——一句人话、双语、不含技术串,
    /// 所以这里不再需要把 Cursor / Command Code 抹成通用的"刷新失败"
    /// (那样断网时它们只会说"刷新失败",看不出是网络问题还是账号问题)。
    private func providerDisplayError(for app: QuotaApp) -> String? {
        appState.quotaError(for: app)
    }

    /// Cursor 额度按计费周期重置，拿得到周期时费用跟周期对齐（本期）；
    /// 其余服务及拿不到周期的 Cursor 仍按自然周（本周）。
    private func periodSpend(for app: QuotaApp) -> Decimal? {
        if app == .googleAPI {
            return SettingsStore.shared.googleAPIMonthlyBudgetUSD > 0
                ? appState.googleAPIUsageSummary?.monthCostUSD
                : appState.googleAPIUsageSummary?.weekCostUSD
        }
        if let cycle = cursorCycleBounds(for: app) { return cursorCost(from: cycle.0, to: cycle.1) }
        let (from, to) = Self.weekBounds()
        if app == .cursor { return cursorCost(from: from, to: to) }
        guard let usageApp = app.usageApp else { return nil }
        return appState.usageService.aggregator.subscriptionCost(for: usageApp, from: from, to: to)
            + otherAgentSubscriptionCost(for: app, from: from, to: to)
    }

    private func otherAgentSubscriptionCost(for app: QuotaApp, from: Date, to: Date) -> Decimal {
        guard let usageApp = app.usageApp else { return 0 }
        let bridge = appState.usageService.antigravityBridge
        let bridgeCost = usageApp == .antigravity ? bridge.cost(from: from, to: to) : 0
        guard let sources = SettingsStore.shared.enabledCycleSubscriptionSourcesByApp[usageApp],
              !sources.isEmpty
        else { return bridgeCost }
        return bridgeCost + appState.usageService.aggregator.otherAgentSubscriptionCost(
            for: usageApp, sources: sources, from: from, to: to,
            excludingBridged: usageApp == .antigravity && (bridge.coverageStart.map { $0 < to } ?? false)
        )
    }

    /// 远端计量按自然日分桶，起点取周期开始那天的 0 点，与补拉范围一致。
    private func cursorCycleBounds(for app: QuotaApp) -> (Date, Date)? {
        guard app == .cursor,
              let cycle = appState.quotaSnapshot(for: .cursor)?.billingCycleWindow
        else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let startOfToday = cal.startOfDay(for: Date())
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday
        let cycleStart = cal.startOfDay(for: cycle.lowerBound)
        guard cycleStart < startOfTomorrow else { return nil }
        return (cycleStart, startOfTomorrow)
    }

    /// Cursor 没有本地日志费用。只要远端缓存已有相交日桶，就展示已知 `chargedCents`
    /// 汇总；完整覆盖由刷新链路在后台补齐，不能让一个缺口抹掉已有金额。
    private func cursorCost(from: Date, to: Date) -> Decimal? {
        guard appState.usageService.hasCursorRemoteUsage(in: from..<to) else { return nil }
        return appState.usageService.aggregator.totals(app: .cursor, from: from, to: to).costUSD
    }

    private func todayCost(for app: QuotaApp) -> Decimal? {
        switch app {
        case .codex:
            return todayCostIncludingOtherAgents(appState.codexTodayCost, for: .codex)
        case .claude:
            return appState.claudeTodayCost
        case .antigravity:
            return todayCostIncludingOtherAgents(appState.antigravityTodayCost, for: .antigravity)
        case .cursor:
            return cursorTodayCost
        case .commandCode, .opencodeGo:
            return nil
        case .googleAPI:
            return appState.googleAPIUsageSummary?.todayCostUSD
        }
    }

    private func todayCostIncludingOtherAgents(_ baseCost: Decimal?, for app: QuotaApp) -> Decimal? {
        baseCost.map { cost in
            let (from, to) = Self.todayBounds()
            return cost + otherAgentSubscriptionCost(for: app, from: from, to: to)
        }
    }

    private var cursorTodayCost: Decimal? {
        let (from, to) = Self.todayBounds()
        return cursorCost(from: from, to: to)
    }

    private func serviceStatus(for app: QuotaApp) -> ServiceStatus? {
        guard SettingsStore.shared.showServiceStatus else { return nil }
        return appState.serviceStatuses[app]
    }

    // MARK: Header state (live / stale / offline)

    /// 状态点。判定同时看**数据新鲜度**和**当前是否在失败**。
    ///
    /// 旧实现只要有 `lastSuccessAt` 就纯按 age 判定,完全忽略 `lastError`:默认 2 分钟
    /// 间隔下断网后仍有 3 分钟显示绿色"在线",6 分钟后才变红。`lastError` 在每次成功时
    /// 由 `storeXxx` 清空,所以它非空就等于"最近一次尝试没成功"。
    private var headerState: CCRefreshState? {
        let settings = SettingsStore.shared
        let states = popoverPrimaryApps.map { appState.refreshState(for: $0) }
        guard !states.isEmpty else { return nil }
        let latest = states.compactMap(\.lastSuccessAt).max()
        let failing = states.contains { $0.lastError != nil }

        guard let latest else {
            return failing ? .offline : nil
        }

        let interval = settings.quotaInterval.seconds ?? 300
        let age = Date().timeIntervalSince(latest)
        // 正在失败就不给绿灯:数据还新是"停止更新"(橙),已经旧了就是离线(红)。
        if failing {
            return age <= interval * 3 ? .stale : .offline
        }
        if age <= interval * 1.5 { return .live }
        if age <= interval * 3 { return .stale }
        return .offline
    }

    /// 状态点 tooltip。失败态用专门文案,而不是只说"数据陈旧"——用户需要知道
    /// 看到的数字是上一次成功留下的,不是现在的。
    private func headerStateTooltip(_ state: CCRefreshState) -> String {
        let states = popoverPrimaryApps.map { appState.refreshState(for: $0) }
        guard states.contains(where: { $0.lastError != nil }) else { return state.tooltip }
        if Self.allFailuresAreNetwork(states) {
            return tr(
                "Network unavailable — showing the last data that came through",
                "网络不可用,显示的是上次成功取到的数据"
            )
        }
        return tr(
            "Refresh failing — showing the last data that came through",
            "刷新失败,显示的是上次成功取到的数据"
        )
    }

    private var popoverPrimaryApps: [QuotaApp] {
        SettingsStore.shared.orderedPopoverProviders.compactMap {
            SettingsStore.shared.effectivePopoverVisibility(for: $0.app) ? $0.app : nil
        }
    }

    // MARK: Open main window

    /// 菜单栏 App (`.accessory`) 默认不抢焦点,打开窗口后会被压在其他 App 后面;
    /// 先 `activate(ignoringOtherApps:)` 把进程置前,再 `openWindow` 才会出现在最前。
    /// 先设置 `mainTab` 再 openWindow,确保点「统计」/「设置」总是落到对应 tab,
    /// 不受上次窗口停留 tab 影响(与 ⌘, / ⌘1 命令行为一致)。
    private func activateAndOpenMain(tab: MainTab) {
        MenuBarStatusController.shared.openMainWindow(tab: tab)
    }

    /// 「最近会话」快捷行：打开统计页对话视图并选中该会话。
    private func openSessionInStats(key: String, app: UsageApp) {
        appState.pendingStatsConversation = PendingStatsConversation(key: key, app: app)
        activateAndOpenMain(tab: .stats)
    }

    // MARK: Refresh

    /// 用户点刷新按钮的处理:
    /// - 只负责启动一个非阻塞 Task 去做真正的刷新工作;UI 不等
    /// - 真正的去重 / 协调放在 `AppState.refreshNow()` 内部
    /// - 转圈动画不在这里手动触发,而由 body 上监听 `appState.isRefreshing` 统一驱动,
    ///   让点击和 ⌘R 两个入口的视觉反馈完全一致(刷新真正开始才转,in-flight 去重时不转)
    /// - 数据更新通过 @Observable 自动驱动 UI 刷新,不需要在这里 await 结果
    private func refresh() {
        Task { await appState.refreshNow() }
    }

    // MARK: Helpers

    private static func todayBounds(now: Date = Date()) -> (Date, Date) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let start = cal.startOfDay(for: now)
        return (start, cal.date(byAdding: .day, value: 1, to: start) ?? start)
    }

    private static func weekBounds(now: Date = Date()) -> (Date, Date) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        cal.firstWeekday = 2
        let startOfToday = cal.startOfDay(for: now)
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday
        let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        let weekStart = cal.date(from: comps) ?? startOfToday
        return (weekStart, startOfTomorrow)
    }

    /// 计算相对时间字符串。`now` 默认是当前时间;header 用 `TimelineView` 驱动时
    /// 把 timeline 提供的 `context.date` 传进来,避免和 `Date()` 真实时间细微偏差。
    static func relativeAge(from date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        return "\(hours / 24)d"
    }
}

// MARK: - Reset Credits Formatting & Badge

enum ResetCreditsFormatting {
    static func displayTitle(for credit: ResetCreditItem) -> String {
        let raw = credit.title.isEmpty ? credit.status : credit.title
        if raw == "Full reset" || raw == "full_reset" {
            return tr("Full reset (weekly + 5-hour)", "完全重置（每周 + 5 小时）")
        }
        return raw
    }

    static func tooltip(for snapshot: ResetCreditsSnapshot, now: Date = Date()) -> String {
        let count = snapshot.effectiveAvailableCount(at: now)
        if let earliest = snapshot.earliestExpiration(after: now) {
            let dateText = compactExpiry(earliest, now: now)
            return tr(
                "\(count) \(count == 1 ? "reset credit" : "reset credits") available · earliest expires \(dateText)",
                "可用 \(count) 次额度重置 · 最早 \(dateText) 到期"
            )
        }
        return tr(
            "\(count) \(count == 1 ? "reset credit" : "reset credits") available",
            "可用 \(count) 次额度重置"
        )
    }

    static func compactExpiry(_ date: Date, now: Date = Date()) -> String {
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: now)
        let formatter = sameYear ? sameYearFormatter : crossYearFormatter
        return formatter.string(from: date)
    }

    private static let sameYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static let crossYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

struct ResetCreditsBadgeButton: View {
    enum Style {
        case regular
        case compact
    }

    let snapshot: ResetCreditsSnapshot
    let isExpanded: Bool
    var style: Style = .regular
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let count = snapshot.effectiveAvailableCount()
        Button(action: action) {
            HStack(spacing: style == .regular ? 3 : 2) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: style == .regular ? 9 : 8, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: style == .regular ? 10.5 : 9.5, weight: .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(isExpanded || isHovered ? .primary : .secondary)
            .padding(.horizontal, style == .regular ? 5.5 : 4)
            .padding(.vertical, style == .regular ? 2 : 1)
            .background(
                RoundedRectangle(cornerRadius: style == .regular ? 4.5 : 3.5, style: .continuous)
                    .fill(Color.primary.opacity(isExpanded ? 0.11 : (isHovered ? 0.09 : 0.06)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointingHandCursor()
        .fixedSize()
        .onHover { isHovered = $0 }
        .help(ResetCreditsFormatting.tooltip(for: snapshot))
    }
}

struct ResetCreditsInlinePanel: View {
    let snapshot: ResetCreditsSnapshot

    private let maxVisibleCredits = 5

    var body: some View {
        let now = Date()
        let count = snapshot.effectiveAvailableCount(at: now)
        let active = snapshot.activeCredits(at: now)
        let visible = Array(active.prefix(maxVisibleCredits))
        let hiddenCount = max(0, active.count - visible.count)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(tr("Reset Credits", "额度重置次数"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(tr("\(count) available", "可用 \(count) 次"))
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            ForEach(Array(visible.enumerated()), id: \.offset) { _, credit in
                HStack(spacing: 8) {
                    Text(ResetCreditsFormatting.displayTitle(for: credit))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.primary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let expiresAt = credit.expiresAt {
                        let stamp = ResetCreditsFormatting.compactExpiry(expiresAt, now: now)
                        Text(tr("Exp \(stamp)", "\(stamp) 到期"))
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                    }
                }
            }

            if hiddenCount > 0 {
                Text(tr("+\(hiddenCount) more in Settings", "其余 \(hiddenCount) 条请在设置中查看"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }
}

// MARK: - ServiceBlockView

private struct ProviderHeaderMeta {
    var plan: String?
    var email: String?
    var fallback: String
}

private struct ServiceBlockView: View {
    let app: QuotaApp
    let title: String
    let headerMeta: ProviderHeaderMeta
    let tint: Color
    let logoName: String
    let fallback: String
    let snapshot: QuotaSnapshot?
    let resetCredits: ResetCreditsSnapshot?
    let error: String?
    let periodSpend: Decimal?
    /// true 时第二项费用是本计费周期（本期），否则是自然周（本周）。
    let periodIsBillingCycle: Bool
    let todayCost: Decimal?
    let serviceStatus: ServiceStatus?
    let showsCost: Bool

    @State private var isResetCreditsExpanded = false

    var body: some View {
        let resetCount = resetCredits?.effectiveAvailableCount() ?? 0
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            bodyRow
            ForEach(compactLimits) { limit in
                compactLimitRow(limit)
            }
            if isResetCreditsExpanded, let resetCredits, resetCount > 0 {
                ResetCreditsInlinePanel(snapshot: resetCredits)
            }
            if let message = shortError(error) {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                    Text(PrivacyDisplay.error(message))
                        .font(.system(size: 11))
                        .lineLimit(2)
                }
                .foregroundStyle(.orange)
                if let snapshot {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        let age = PopoverRootView.relativeAge(from: snapshot.fetchedAt, now: context.date)
                        Text(tr("Quota last updated \(age) ago", "额度更新于 \(age) 前"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: resetCount) { _, newCount in
            if newCount == 0 {
                isResetCreditsExpanded = false
            }
        }
    }

    private var headerRow: some View {
        let resetCount = resetCredits?.effectiveAvailableCount() ?? 0
        return HStack(spacing: 9) {
            ServiceTile(logoName: logoName, fallback: fallback, tint: tint)

            // 服务名与副标题之间用固定 8pt 间距，不用空格字符（空格宽度随字体变化）；
            // 有邮箱时套餐固定不截断、只截断邮箱，避免长邮箱把套餐和角标挤掉。
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .kerning(-0.1)
                    .foregroundStyle(PopoverPalette.primaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                headerSubtitleView
            }

            Spacer(minLength: 4)

            if app == .googleAPI || resetCount > 0 || serviceStatus != nil {
                HStack(spacing: 6) {
                    if app == .googleAPI {
                        GoogleAPIHeaderButtons()
                    }

                    if let resetCredits, resetCount > 0 {
                        ResetCreditsBadgeButton(
                            snapshot: resetCredits,
                            isExpanded: isResetCreditsExpanded,
                            style: .regular
                        ) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                isResetCreditsExpanded.toggle()
                            }
                        }
                    }

                    // `.unknown` 也要显示(灰点):它现在还承担"本机拉不到 statuspage"这一档,
                    // 直接隐藏会让用户以为功能没了,而继续显示绿点则是在说一件不成立的事。
                    if let status = serviceStatus {
                        Circle()
                            .fill(status.indicator.dotColor)
                            .frame(width: 6, height: 6)
                            .help(serviceStatusTooltip(status))
                    }
                }
                .layoutPriority(1)
            }
        }
    }

    @ViewBuilder
    private var headerSubtitleView: some View {
        if let email = headerMeta.email, let plan = headerMeta.plan {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(plan)
                    .font(.system(size: 11))
                    .foregroundStyle(PopoverPalette.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                Text(" · ")
                    .font(.system(size: 11))
                    .foregroundStyle(PopoverPalette.secondaryText)
                    .fixedSize()
                Text(email)
                    .font(.system(size: 11))
                    .foregroundStyle(PopoverPalette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else if let email = headerMeta.email {
            Text(email)
                .font(.system(size: 11))
                .foregroundStyle(PopoverPalette.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            Text(headerMeta.plan ?? headerMeta.fallback)
                .font(.system(size: 11))
                .foregroundStyle(PopoverPalette.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    /// 时间一律用 `fetchedAt`(本机上次成功拉到 statuspage 的时刻),不用 `updatedAt`
    /// (statuspage 页面自己的更新时间)。用户要判断的是"这个状态有多新",
    /// 而断网时后者根本不动,会让陈旧数据看起来仍然及时。
    private func serviceStatusTooltip(_ status: ServiceStatus) -> String {
        let age = PopoverRootView.relativeAge(from: status.fetchedAt)
        if status.indicator == .unknown {
            return tr(
                "Couldn't check official status · last updated \(age) ago",
                "官方状态获取失败 · \(age) 前的数据"
            )
        }
        let trimmed = status.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let head = trimmed.isEmpty ? status.indicator.label : trimmed
        return tr("\(head) · checked \(age) ago", "\(head) · \(age) 前获取")
    }

    private var bodyRow: some View {
        HStack(alignment: .center, spacing: 10) {
            // 左:主要额度大百分比 + 动态窗口标签
            VStack(alignment: .center, spacing: 4) {
                // 与 Codex / Claude 的「数值 + 窗口标签」同构：这里放值，下面的
                // UNLIMITED 才是标签，不把同一个词写两遍。∞ 与菜单栏、悬浮窗一致。
                if isUnlimited {
                    Text("∞")
                        .font(.system(size: 32, weight: .semibold))
                        .kerning(-0.8)
                        .foregroundStyle(PopoverPalette.primaryText)
                        .lineLimit(1)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(primaryValueText)
                            .font(.system(size: 32, weight: .semibold))
                            .monospacedDigit()
                            .kerning(-0.8)
                            .foregroundStyle(primaryTextColor)
                            .lineLimit(1)
                        if hasPrimaryLimit {
                            Text("%")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(primaryTextColor.opacity(0.85))
                        }
                    }
                    .fixedSize()
                }

                Text(primaryLimitTitle)
                    .font(.system(size: 9, weight: .semibold))
                    .kerning(0.5)
                    .foregroundStyle(PopoverPalette.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(app == .antigravity ? 0.75 : 1)
            }
            .frame(width: 72, alignment: .center)

            // 右:主要额度进度条 + 两行(数值 / label)
            VStack(alignment: .leading, spacing: 8) {
                // Unlimited 没有可填充的比例，进度条会被读成「已用满」；左栏已经写了
                // 「不限额度」，这里不再重复第二遍，只保留计费周期重置时间。
                if !isUnlimited {
                    ProgressBar(value: primaryRemaining / 100, tint: primaryBarColor, height: 7)
                }

                VStack(spacing: 1) {
                    HStack(spacing: 0) {
                        QuotaWindowStatusText(
                            window: snapshot?.primaryLimit?.window,
                            isApplicable: !isUnlimited
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PopoverPalette.primaryText)
                        .lineLimit(1)

                        Spacer(minLength: 8)

                        if showsCost {
                            HStack(spacing: 10) {
                                statInline(value: formatCost(todayCost), english: "today", chinese: "今日")
                                statInline(
                                    value: formatCost(periodSpend),
                                    english: periodIsBillingCycle ? "this cycle" : "this week",
                                    chinese: periodIsBillingCycle ? "本期" : "本周"
                                )
                            }
                        }
                    }

                    if !isPrimaryUnused || showsCost {
                        HStack(spacing: 0) {
                            if !isPrimaryUnused {
                                BilingualInline(english: "reset", chinese: "重置")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(PopoverPalette.mutedText)
                            }

                            // Spacer 必须在 showsCost 之外：showsCost 为 false 时这行只剩
                            // 一个子视图，HStack 会把它居中，"重置"会跑到行中间。
                            Spacer(minLength: 0)

                            if showsCost {
                                BilingualInline(english: "cost", chinese: "费用")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(PopoverPalette.mutedText)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func compactLimitRow(_ limit: QuotaLimit) -> some View {
        let remaining = limit.window.remainingPercent
        let barColor = PopoverPalette.barFill(remainingPercent: remaining)
        let textColor = PopoverPalette.valueText(remainingPercent: remaining)
        return HStack(spacing: 10) {
            Text(compactLimitLabel(limit))
                .font(.system(size: 9, weight: .semibold))
                .kerning(0.6)
                .foregroundStyle(PopoverPalette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(app == .antigravity ? 0.75 : 1)
                .frame(width: 72, alignment: .leading)

            ProgressBar(value: remaining / 100, tint: barColor, height: 3.5)

            Text("\(Int(remaining.rounded()))%")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(textColor)
                .frame(width: 32, alignment: .trailing)

            compactLimitStatus(limit)
                // 68pt 放得下悬浮 /「绝对时间」下的跨天格式 `MM-dd HH:mm`（10.5pt 约 61pt）。
                .frame(width: 68, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func compactLimitStatus(_ limit: QuotaLimit) -> some View {
        QuotaWindowStatusText(window: limit.window)
            .font(.system(size: 10.5))
            .foregroundStyle(limit.window.resetsAt != nil ? PopoverPalette.secondaryText : PopoverPalette.mutedText)
            .lineLimit(1)
    }

    private func compactLimitLabel(_ limit: QuotaLimit) -> String {
        // Antigravity 的共享窗口及 Argon / Carbon 独立额度带官方组名，
        // 用 displayName 显示；其余服务仍按窗口类型回落。
        if app == .antigravity, let name = normalizedModelLabel(limit.displayName) {
            return name.uppercased()
        }
        if app == .cursor, let name = normalizedModelLabel(limit.displayName) {
            return name.uppercased()
        }
        switch limit.kind {
        case .fiveHour:
            return "5HOUR"
        case .weekly:
            return app == .claude ? "ALL" : "WEEKLY"
        case .modelWeekly:
            return normalizedModelLabel(limit.displayName) ?? "MODEL"
        case .unknown:
            return normalizedModelLabel(limit.displayName) ?? "CURRENT"
        }
    }

    private func normalizedModelLabel(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty
        else { return nil }
        return name.caseInsensitiveCompare("Fable") == .orderedSame ? "Fable" : name
    }

    private func statInline(value: String, english: String, chinese: String) -> some View {
        HStack(spacing: 4) {
            BilingualInline(english: english, chinese: chinese)
                .font(.system(size: 10))
                .foregroundStyle(PopoverPalette.mutedText)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(PopoverPalette.primaryText)
        }
    }

    // MARK: Derived data

    private var primaryRemaining: Double {
        snapshot?.primaryWindow?.remainingPercent ?? 0
    }

    private var primaryBarColor: Color {
        guard hasPrimaryLimit, !isUnlimited else { return PopoverPalette.mutedText }
        return PopoverPalette.barFill(remainingPercent: primaryRemaining)
    }

    private var primaryTextColor: Color {
        guard hasPrimaryLimit, !isUnlimited else { return PopoverPalette.mutedText }
        return PopoverPalette.valueText(remainingPercent: primaryRemaining)
    }

    private var visibleSecondaryLimit: QuotaLimit? {
        guard let secondary = snapshot?.secondaryLimit,
              secondary.id != snapshot?.primaryLimit?.id
        else { return nil }
        return secondary
    }

    private var compactLimits: [QuotaLimit] {
        let candidates = [visibleSecondaryLimit].compactMap { $0 }
            + (snapshot?.auxiliaryLimits ?? [])
            + (snapshot?.modelLimits ?? [])
        return candidates.reduce(into: [QuotaLimit]()) { result, limit in
            if !result.contains(where: { $0.id == limit.id }) {
                result.append(limit)
            }
        }
    }

    private var hasPrimaryLimit: Bool {
        snapshot?.primaryLimit != nil
    }

    private var isUnlimited: Bool {
        snapshot?.isUnlimited == true
    }

    private var isPrimaryUnused: Bool {
        guard !isUnlimited, let window = snapshot?.primaryWindow else { return false }
        return window.usedPercent == 0 && window.resetsAt == nil
    }

    private var primaryValueText: String {
        guard let window = snapshot?.primaryWindow else { return "--" }
        return "\(Int(window.remainingPercent.rounded()))"
    }

    private var primaryLimitTitle: String {
        if isUnlimited { return "UNLIMITED" }
        guard let limit = snapshot?.primaryLimit else { return "CURRENT" }
        // Antigravity 主条优先显示 Gemini 5H，标签使用实际 displayName。
        if app == .antigravity, let name = normalizedModelLabel(limit.displayName) {
            return name.uppercased()
        }
        switch limit.kind {
        case .fiveHour: return "5HOUR"
        case .weekly: return app == .claude ? "ALL" : "WEEKLY"
        case .modelWeekly: return normalizedModelLabel(limit.displayName) ?? "MODEL"
        case .unknown:
            if app == .cursor, let name = normalizedModelLabel(limit.displayName) {
                return name.uppercased()
            }
            return normalizedModelLabel(limit.displayName) ?? "CURRENT"
        }
    }

    private func formatCost(_ value: Decimal?) -> String {
        app == .googleAPI ? formatAPICost(value) : formatCostInt(value)
    }

    private func formatAPICost(_ value: Decimal?) -> String {
        guard let value else { return "—" }
        let d = NSDecimalNumber(decimal: value).doubleValue
        if d <= 0 { return "$0" }
        if d < 0.01 { return "<$0.01" }
        if d >= 100 { return formatCostInt(value) }
        return String(format: "$%.2f", d)
    }

    /// 取整美元金额:`<$1` 用于 0 ~ 0.99,`$0` 仅在 nil/0 时显示。
    private func formatCostInt(_ value: Decimal?) -> String {
        guard let value else { return "—" }
        let d = NSDecimalNumber(decimal: value).doubleValue
        if d <= 0 { return "$0" }
        if d < 1 { return "<$1" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.maximumFractionDigits = 0
        formatter.minimumFractionDigits = 0
        return "$\(formatter.string(from: NSDecimalNumber(decimal: value)) ?? "0")"
    }

    private func shortError(_ error: String?) -> String? {
        guard let error, !error.isEmpty else { return nil }
        let oneLine = error.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.count <= 110 { return oneLine }
        return String(oneLine.prefix(107)) + "..."
    }
}

// MARK: - GoogleAPIHeaderButtons

private struct GoogleAPIHeaderButtons: View {
    @Environment(AppState.self) private var appState
    @State private var copied = false
    @State private var isLaunchHovered = false
    @State private var isCopyHovered = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 5) {
            launchButton
            copyButton
        }
    }

    private var launchButton: some View {
        let terminal = SettingsStore.shared.resumeTerminalApp
        let tip = appState.googleAPIAccount == nil
            ? tr("Configure Google API & Quick Launch", "配置 Google API 与快速启动")
            : tr("Launch Gemini CLI in \(terminal.displayName)", "在 \(terminal.displayName) 中启动 Gemini CLI")
        return HStack(spacing: 3.5) {
            Image(systemName: "play.fill")
                .font(.system(size: 8.5, weight: .semibold))
            Text(tr("Launch", "启动"))
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(isLaunchHovered ? PopoverPalette.primaryText : PopoverPalette.secondaryText)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isLaunchHovered ? Color.primary.opacity(0.09) : Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color.primary.opacity(isLaunchHovered ? 0.16 : 0.09), lineWidth: 0.5)
        )
        .fixedSize()
        .overlay {
            ResumeButtonClickOverlay(
                toolTip: tip,
                preventAppActivation: true,
                isHovered: $isLaunchHovered,
                onTap: {
                    GoogleAPIQuickLaunch.launchInTerminal(appState: appState)
                }
            )
        }
        .animation(.easeOut(duration: 0.12), value: isLaunchHovered)
    }

    private var copyButton: some View {
        let tip = tr("Copy Gemini CLI launch command", "复制 Gemini CLI 快速启动命令")
        return HStack(spacing: 3.5) {
            Image(systemName: copied ? "checkmark" : "terminal")
                .font(.system(size: 9.5, weight: .semibold))
            Text(copied ? tr("Copied", "已复制") : tr("Copy", "复制"))
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(
            copied
                ? PopoverPalette.barNormalFill
                : (isCopyHovered ? PopoverPalette.primaryText : PopoverPalette.secondaryText)
        )
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    copied
                        ? Color.green.opacity(0.14)
                        : (isCopyHovered ? Color.primary.opacity(0.09) : Color.primary.opacity(0.045))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(
                    copied
                        ? Color.green.opacity(0.35)
                        : Color.primary.opacity(isCopyHovered ? 0.16 : 0.09),
                    lineWidth: 0.5
                )
        )
        .fixedSize()
        .overlay {
            ResumeButtonClickOverlay(
                toolTip: tip,
                preventAppActivation: true,
                isHovered: $isCopyHovered,
                onTap: {
                    if GoogleAPIQuickLaunch.copyCommand(appState: appState) {
                        copied = true
                        resetTask?.cancel()
                        resetTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            guard !Task.isCancelled else { return }
                            copied = false
                        }
                    } else {
                        appState.mainWindowSession.settingsCategory = .services
                        appState.shouldPresentGoogleAPISheet = true
                        MenuBarStatusController.shared.openMainWindow(tab: .settings)
                    }
                }
            )
        }
        .animation(.easeOut(duration: 0.14), value: copied)
        .animation(.easeOut(duration: 0.12), value: isCopyHovered)
    }
}

// MARK: - RecentSessionsQuickSection (Popover 底部最近会话快捷区 + 搜索 + 一键复制恢复命令)

private struct RecentSessionsQuickSection: View {
    @Environment(AppState.self) private var appState
    @Environment(MenuBarPopoverState.self) private var popoverState
    let onOpenSession: (String, UsageApp) -> Void

    @State private var keyboardCopiedKey: String?
    @State private var keyboardCopyResetTask: Task<Void, Never>?

    var body: some View {
        @Bindable var bindablePopover = popoverState
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let trimmedQuery = popoverState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let isSearching = !trimmedQuery.isEmpty
            let rows = matchingRows(query: trimmedQuery, isSearching: isSearching)
            let shouldRenderSection = isSearching || !rows.isEmpty || !appState.sessionHistory.records.isEmpty

            if shouldRenderSection {
                VStack(spacing: 6) {
                    Divider().padding(.horizontal, 16)

                    sectionHeader

                    PopoverSearchField(
                        placeholder: tr("Search project, prompt, branch or pinyin…", "搜索项目、提问、分支或拼音…"),
                        text: $bindablePopover.searchText,
                        focusToken: popoverState.focusSearchToken,
                        onActivateFocus: {
                            MenuBarStatusController.shared.activateForSearch()
                        },
                        onEscape: {
                            MenuBarStatusController.shared.handleEscapeKey()
                        },
                        onMove: { delta in
                            moveSelection(delta, count: rows.count)
                        },
                        onSubmit: {
                            copySelection(rows: rows)
                        }
                    )
                    .padding(.horizontal, 12)

                    if rows.isEmpty {
                        Text(isSearching
                             ? tr("No matching sessions", "未找到匹配的会话")
                             : tr("No recent sessions", "暂无最近会话"))
                            .font(.system(size: 11))
                            .foregroundStyle(PopoverPalette.mutedText)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 10)
                    } else if rows.count > 5 {
                        ScrollViewReader { proxy in
                            ScrollView {
                                rowsStack(rows: rows, lowerQuery: trimmedQuery.lowercased(), now: context.date)
                            }
                            .frame(maxHeight: 220)
                            .padding(.bottom, 6)
                            .onChange(of: popoverState.keyboardSelection) { _, index in
                                guard let index, rows.indices.contains(index) else { return }
                                withAnimation(.easeOut(duration: 0.12)) {
                                    proxy.scrollTo(rows[index].key, anchor: .center)
                                }
                            }
                        }
                    } else {
                        rowsStack(rows: rows, lowerQuery: trimmedQuery.lowercased(), now: context.date)
                            .padding(.bottom, 6)
                    }
                }
                .onChange(of: popoverState.searchText) { _, _ in
                    popoverState.keyboardSelection = nil
                }
            }
        }
    }

    private func moveSelection(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        let current = popoverState.keyboardSelection ?? (delta > 0 ? -1 : count)
        popoverState.keyboardSelection = min(max(current + delta, 0), count - 1)
    }

    private func copySelection(rows: [SessionHistoryRecord]) {
        let index = popoverState.keyboardSelection ?? 0
        guard rows.indices.contains(index) else { return }
        let record = rows[index]
        popoverState.keyboardSelection = index
        if record.isRemoteSynced {
            onOpenSession(record.key, record.origin.usageApp)
            return
        }
        SessionActions.copyResumeCommand(record.resumeCommand)
        keyboardCopiedKey = record.key
        keyboardCopyResetTask?.cancel()
        keyboardCopyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            keyboardCopiedKey = nil
        }
    }

    private func rowsStack(
        rows: [SessionHistoryRecord],
        lowerQuery: String,
        now: Date
    ) -> some View {
        VStack(spacing: 1) {
            ForEach(Array(rows.enumerated()), id: \.element.key) { index, record in
                QuickSessionResumeRow(
                    record: record,
                    lowercasedQuery: lowerQuery,
                    now: now,
                    isKeyboardSelected: popoverState.keyboardSelection == index,
                    showsKeyboardCopied: keyboardCopiedKey == record.key,
                    onOpen: {
                        onOpenSession(record.key, record.origin.usageApp)
                    },
                    onHoverDesktopHintChange: { hovering in
                        popoverState.desktopResumeHintVisible = hovering
                    }
                )
                .id(record.key)
            }
        }
        .padding(.horizontal, 6)
    }

    private func matchingRows(query: String, isSearching: Bool) -> [SessionHistoryRecord] {
        let limit = isSearching ? 12 : SettingsStore.shared.recentConversationLimit
        return appState.sessionHistory.querySessions(
            search: query,
            includeSubagentsWhenEmptySearch: false,
            limit: limit
        )
    }

    private var sectionHeader: some View {
        HStack(spacing: 6) {
            Text(tr("Recent sessions", "最近会话"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PopoverPalette.secondaryText)

            Spacer(minLength: 4)

            if popoverState.desktopResumeHintVisible {
                Text(tr("Run /resume in terminal", "进终端后输入 /resume 恢复桌面端会话"))
                    .font(.system(size: 10))
                    .foregroundStyle(PopoverPalette.secondaryText)
                    .lineLimit(1)
                    .transition(.opacity)
            } else if popoverState.isSearchFocused {
                Text(tr("↑↓ select · ↩ copy · esc close", "↑↓ 选择 · ↩ 复制 · esc 关闭"))
                    .font(.system(size: 10))
                    .foregroundStyle(PopoverPalette.mutedText)
                    .lineLimit(1)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: popoverState.desktopResumeHintVisible)
        .animation(.easeOut(duration: 0.15), value: popoverState.isSearchFocused)
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }
}

private struct QuickSessionResumeRow: View {
    let record: SessionHistoryRecord
    let lowercasedQuery: String
    let now: Date
    let isKeyboardSelected: Bool
    let showsKeyboardCopied: Bool
    let onOpen: () -> Void
    let onHoverDesktopHintChange: (Bool) -> Void

    @State private var hovering = false

    private var displayTitle: String {
        if PrivacyDisplay.isEnabled {
            return PrivacyDisplay.conversation(record.privacyConversationInfo)
        }
        return record.primaryTitle ?? tr("Untitled", "（无标题）")
    }

    private var hasRealTitle: Bool {
        record.primaryTitle != nil
    }

    private var metaLine: String {
        let age = PopoverRootView.relativeAge(from: record.lastActiveAt, now: now)
        let projectPart: String
        if PrivacyDisplay.isEnabled {
            projectPart = record.cwd.map { PrivacyDisplay.project("path:\($0)") } ?? tr("No project", "无项目")
        } else if !record.projectName.isEmpty {
            projectPart = record.projectName
        } else {
            projectPart = tr("No cwd", "无目录")
        }
        var parts = [projectPart]
        if !PrivacyDisplay.isEnabled, let branch = record.gitBranch, !branch.isEmpty {
            parts.append("⎇ \(branch)")
        }
        if !PrivacyDisplay.isEnabled,
           let matchedSnippet = record.matchingSnippet(lowercasedQuery: lowercasedQuery) {
            parts.append(matchedSnippet)
        } else {
            parts.append(age)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let cwdMissing = record.cwdIsMissing
        HStack(alignment: .center, spacing: 8) {
            Button(action: onOpen) {
                HStack(alignment: .center, spacing: 8) {
                    ServiceTile(app: record.origin.usageApp, size: 16)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            HighlightedText(
                                text: displayTitle,
                                query: PrivacyDisplay.isEnabled ? "" : lowercasedQuery
                            )
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(hasRealTitle || PrivacyDisplay.isEnabled
                                ? PopoverPalette.primaryText
                                : PopoverPalette.mutedText)
                            .lineLimit(1)
                            .truncationMode(.tail)

                            if let badge = record.origin.sourceBadge {
                                Text(badge)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(PopoverPalette.secondaryText)
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(PopoverPalette.secondaryText.opacity(0.14), in: Capsule())
                                    .fixedSize()
                            }
                        }

                        HStack(spacing: 3) {
                            if cwdMissing {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(PopoverPalette.barLowFill)
                            }
                            Text(metaLine)
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(cwdMissing ? PopoverPalette.mutedText : PopoverPalette.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(cwdMissing
                  ? tr("Directory no longer exists; the command will skip `cd`", "工作目录已不存在，恢复命令将不带 cd")
                  : PrivacyDisplay.help(record.cwd ?? record.sessionID))

            if let syncedDevice = record.syncedDeviceName {
                SyncedDeviceBadge(deviceName: syncedDevice, compact: true)
            } else if showsKeyboardCopied {
                Label(tr("Copied", "已复制"), systemImage: "checkmark")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PopoverPalette.barNormalFill)
                    .labelStyle(.titleAndIcon)
                    .transition(.opacity)
            } else {
                CopyResumeCommandButton(
                    resumeCommand: record.resumeCommand,
                    compact: true,
                    preventAppActivation: true,
                    onHoverDesktopHintChange: onHoverDesktopHintChange
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isKeyboardSelected
                      ? Color.accentColor.opacity(0.16)
                      : Color.primary.opacity(hovering ? 0.045 : 0))
        )
        .onHover { hovering = $0 }
        .contextMenu {
            SessionContextMenuItems(record: record) {
                MenuBarStatusController.shared.closePanel(animated: true)
            }
        }
    }
}

// MARK: - 诊断窗口探针

/// 只写日志、不参与布局的背景视图：记录 Popover 窗口挂上屏幕时的真实 frame。
/// 用于排查偶发的空白弹窗——对比窗口出现时间和内容 `onAppear` 时间，
/// 能区分「窗口先出现、内容后渲染」和「内容根本没渲染」。
private struct PopoverWindowProbe: NSViewRepresentable {
    let isBootstrapped: Bool

    /// 每次弹窗出现时记录当前进程内可见窗口的 frame 与层级，一行一个窗口。
    @MainActor
    static func logWindows(_ event: String) {
        for window in NSApp.windows where window.isVisible {
            let frame = window.frame
            AppLog.info(.app, """
                [popover] \(event) type=\(type(of: window)) \
                frame=\(Int(frame.width))x\(Int(frame.height)) \
                at=(\(Int(frame.minX)),\(Int(frame.minY))) \
                level=\(window.level.rawValue) key=\(window.isKeyWindow) alpha=\(window.alphaValue)
                """)
        }
    }

    func makeNSView(context: Context) -> ProbeView { ProbeView(frame: .zero) }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.isBootstrapped = isBootstrapped
    }

    final class ProbeView: NSView {
        var isBootstrapped = false
        private var reportedFrames = 0

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else {
                // 窗口关闭后重置，下次打开再记。
                reportedFrames = 0
                return
            }
            report(window, phase: "attach")
            DispatchQueue.main.async { [weak self, weak window] in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.report(window, phase: "next-frame")
                }
            }
        }

        /// 不接收点击，避免背景视图挡住 Popover 里的按钮。
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func report(_ window: NSWindow, phase: String) {
            guard reportedFrames < 2 else { return }
            reportedFrames += 1
            let frame = window.frame
            AppLog.info(.app, """
                [popover] window \(phase) \
                frame=\(Int(frame.width))x\(Int(frame.height)) \
                at=(\(Int(frame.minX)),\(Int(frame.minY))) \
                level=\(window.level.rawValue) visible=\(window.isVisible) \
                key=\(window.isKeyWindow) alpha=\(window.alphaValue) \
                screens=\(NSScreen.screens.count) bootstrapped=\(isBootstrapped)
                """)
        }
    }
}
