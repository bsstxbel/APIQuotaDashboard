import AppKit

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let statusItemHorizontalPadding: CGFloat = 2
    private static let minimumStatusItemWidth: CGFloat = 18
    private static let maximumStatusItemWidth: CGFloat = 96
    static let initialStatusItemWidth: CGFloat = 52
    static let statusItemAutosaveName = "APIQuotaDashboardQuotaV3"
    static let statusItemBaselineOffset: CGFloat = 0
    private var statusItem: NSStatusItem?
    private var statusTitleView: StatusItemTitleView?
    private var menu: NSMenu?
    private var service: BalanceService?
    private var appearanceObservation: NSKeyValueObservation?
    private var lastIconPreference: IconAppearance?
    private var lastDarkAppearance: Bool?
    private var dashboard: DashboardWindow?
    private let releases = Releases()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStatusItem()
        releases.start()
        let launch = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = launch?.paramDescriptor(forKeyword:keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !CommandLine.arguments.contains("--show-settings") && (!atLogin || CommandLine.arguments.contains("--show-home")) {
            homeTapped()
        }
        if CommandLine.arguments.contains("--show-settings") {
            DispatchQueue.main.async { [weak self] in
                self?.showSettingsWindow()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        service?.history.flush()
        appearanceObservation?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func setup() {
        guard service == nil else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(saveFailed),
            name: AppConfig.saveFailed, object: nil)
        let service = BalanceService()
        self.service = service

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        self.menu = menu

        service.onUpdate = { [weak self] in
            guard let self else { return }
            self.updateStatusItem()
            self.dashboard?.model.changed()
        }
        service.onIconChange = { [weak self] in self?.updateApplicationIconForCurrentAppearance() }
        updateApplicationIconForCurrentAppearance(force: true)
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateApplicationIconForCurrentAppearance() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    private var warnedSave = false
    @objc private func saveFailed() {
        guard !warnedSave else { return }
        warnedSave = true
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "设置未能保存"
            alert.informativeText = "请检查配置文件格式、磁盘空间和写入权限。原文件无法读取时会保留原件。"
            alert.runModal()
        }
    }

    @objc private func workspaceDidWake() {
        updateApplicationIconForCurrentAppearance()
        service?.refreshIfStale()
    }

    private func installStatusItem() {
        guard statusItem == nil, let menu else { return }

        // Create the item only after AppKit finishes launching, when macOS has
        // established the system menu extras. Reserve a stable slot first, then
        // shrink it after the status bar has placed the new window.
        let item = NSStatusBar.system.statusItem(withLength: Self.initialStatusItemWidth)
        statusItem = item
        item.isVisible = true
        item.button?.alignment = .center
        item.button?.cell?.wraps = true
        item.button?.cell?.usesSingleLineMode = false
        item.button?.cell?.lineBreakMode = .byClipping
        if let button = item.button {
            let titleView = StatusItemTitleView(frame: button.bounds)
            titleView.autoresizingMask = [.width, .height]
            button.addSubview(titleView)
            statusTitleView = titleView
        }
        item.menu = menu
        updateStatusItem(adjustLength: false)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.statusItem?.isVisible = true
            self.updateStatusItem()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            // Binding autosaveName during creation makes macOS 26 place the
            // item beneath the clock. Bind it only after the initial placement
            // so Command-dragged positions can still be restored and saved.
            self?.statusItem?.autosaveName = Self.statusItemAutosaveName
            self?.statusItem?.isVisible = true
            self?.logStatusItemState()
        }
    }

    private func logStatusItemState() {
        guard let item = statusItem, let button = item.button else { return }
        let frame = button.window?.frame.debugDescription ?? "nil"
        let line = "[" + ISO8601DateFormatter().string(from: Date()) + "] StatusItem visible=\(item.isVisible) length=\(item.length) hidden=\(button.isHidden) title=\(button.title) window=\(frame)\n"
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".api-quota-dashboard", isDirectory: true)
            .appendingPathComponent("app.log")
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            if let data = line.data(using: .utf8) { handle.write(data) }
            try? handle.close()
        }
    }

    private func updateApplicationIconForCurrentAppearance(force: Bool = false) {
        let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        let isDark = match == .darkAqua
        let appearance = service?.iconAppearance ?? .system
        guard force || lastDarkAppearance != isDark || appearance != lastIconPreference else { return }
        lastDarkAppearance = isDark
        lastIconPreference = appearance
        let resourceName: String
        switch appearance {
        case .white: resourceName = "APIQuotaDashboard"
        case .black: resourceName = "APIQuotaDashboardDark"
        case .system:
            // Preserve the adaptive Icon Composer asset so macOS can render
            // its light/dark material variants instead of replacing it with a
            // legacy static image after every quota refresh.
            if let adaptiveIcon = NSImage(named: NSImage.applicationIconName) {
                NSApp.applicationIconImage = adaptiveIcon
            }
            return
        case .transparent:
            if let url = Bundle.main.url(forResource: "APIQuotaDashboard", withExtension: "icns"),
               let image = NSImage(contentsOf: url),
               let transparent = transparentIcon(from: image) {
                NSApp.applicationIconImage = transparent
            }
            return
        }
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
        }
    }

    private func transparentIcon(from source: NSImage) -> NSImage? {
        guard let tiff = source.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        for y in 0..<height {
            for x in 0..<width {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let saturation = max(color.redComponent, color.greenComponent, color.blueComponent)
                    - min(color.redComponent, color.greenComponent, color.blueComponent)
                let alpha = saturation > 0.08 ? color.alphaComponent * 0.78 : 0
                bitmap.setColor(color.withAlphaComponent(alpha), atX: x, y: y)
            }
        }
        let result = NSImage(size: source.size)
        result.addRepresentation(bitmap)
        return result
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateStatusItem()
    }

    @objc private func refreshTapped() {
        guard let service, !service.isRefreshing, (service.nextAllowedRefresh?.timeIntervalSinceNow ?? 0) <= 0 else { return }
        service.refresh()
    }
    @objc private func quitTapped() { NSApp.terminate(nil) }
    @objc private func switchToDeepSeek() { service?.setProvider(.deepseek) }
    @objc private func switchToVolcengine() { service?.setProvider(.volcengine) }
    @objc private func switchToCodex() { service?.setProvider(.codex) }
    @objc private func switchToAntigravity() { service?.setProvider(.antigravity) }
    @objc private func switchProviderTapped(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let provider = Provider(rawValue: rawValue) else { return }
        service?.setProvider(provider)
    }
    @objc private func openProviderDashboardTapped() {
        guard let url = service?.provider.dashboardURL else { return }
        NSWorkspace.shared.open(url)
    }
    @objc private func refreshIntervalTapped(_ sender: NSMenuItem) {
        guard let seconds = (sender.representedObject as? NSNumber)?.doubleValue else { return }
        service?.setRefreshInterval(seconds)
    }
    @objc private func quotaDisplayModeTapped(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let mode = MenuBarQuotaDisplayMode(rawValue: rawValue) else { return }
        service?.setMenuBarQuotaDisplayMode(mode)
    }

    private func refreshIntervalTitle(_ seconds: TimeInterval) -> String {
        switch Int(seconds) {
        case 15: return "15 秒"
        case 30: return "30 秒"
        case 60: return "1 分钟"
        case 120: return "2 分钟"
        case 300: return "5 分钟"
        default: return "\(Int(seconds)) 秒"
        }
    }

    @objc private func customRefreshTapped() {
        guard let service else { return }
        let alert = NSAlert()
        alert.messageText = "自定义刷新时间"
        alert.informativeText = "请输入 5–86400 秒之间的时间。"
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(string: String(Int(service.refreshIntervalSeconds)))
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let seconds = Double(field.stringValue),
              seconds >= 5, seconds <= 86_400 else { return }
        service.setRefreshInterval(seconds)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        homeTapped()
        return true
    }

    @objc private func homeTapped() { show(.home) }
    @objc private func settingsTapped() { show(.general) }

    private func show(_ panel: Panel) {
        guard let service else { return }
        if dashboard == nil { dashboard = DashboardWindow(service, releases) }
        dashboard?.present(panel)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSettingsWindow() {
        settingsTapped()
    }

    private func updateStatusItem(adjustLength: Bool = true) {
        guard let item = statusItem, let button = item.button, let menu = menu, let service = service else { return }

        // --- Menu bar title ---
        let ring = service.quotaRing
        statusTitleView?.update(ring)
        button.attributedTitle = NSAttributedString(string: "")
        let summary = service.provider.displayName + " · " + ring.description
        let status = service.showingCachedReading ? summary + " · " + service.freshnessDescription : summary
        button.setAccessibilityLabel("余刻，" + status)
        if let failure = service.errorMessage {
            button.toolTip = status + " · " + BalanceService.sanitizedErrorMessage(failure)
        } else {
            button.toolTip = summary + " · " + service.freshnessDescription
        }
        if adjustLength {
            item.length = Self.statusItemLength(contentWidth: statusTitleView?.contentWidth ?? 0)
        }

        // --- Menu ---
        menu.removeAllItems()
        let home = NSMenuItem(title: "打开余刻", action: #selector(homeTapped), keyEquivalent: "0")
        home.target = self
        menu.addItem(home)
        menu.addItem(.separator())

        // Header
        let header = NSMenuItem()
        header.attributedTitle = NSAttributedString(
            string: service.provider.displayName,
            attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .bold), .foregroundColor: NSColor.labelColor]
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        // Content
        switch service.provider {
        case .deepseek: buildDeepSeekMenu(menu, service: service)
        case .volcengine: buildVolcengineMenu(menu, service: service)
        case .codex: buildCodexMenu(menu, service: service)
        case .doubao: buildDoubaoMenu(menu, service: service)
        case .antigravity: buildAntigravityMenu(menu, service: service)
        case .claude, .gemini, .kimi, .qwen, .minimax, .openai, .openrouter, .siliconflow, .zhipu, .workbuddy, .qoder:
            buildExternalProviderMenu(menu, service: service)
        case .wenxin, .hunyuan:
            buildLocalProviderMenu(menu, service: service)
        }

        menu.addItem(.separator())

        // Provider switch submenu
        let providerItem = NSMenuItem(title: "切换提供方", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.title = "切换提供方"

        for (index, provider) in service.enabledProviders.enumerated() {
            let providerOption = NSMenuItem(
                title: provider.displayName,
                action: #selector(switchProviderTapped(_:)),
                keyEquivalent: index < 9 ? String(index + 1) : ""
            )
            providerOption.target = self
            if index < 9 { providerOption.keyEquivalentModifierMask = [.command] }
            providerOption.representedObject = provider.rawValue
            if service.provider == provider { providerOption.state = .on }
            submenu.addItem(providerOption)
        }

        providerItem.submenu = submenu
        menu.addItem(providerItem)

        let intervalItem = NSMenuItem(title: "自动刷新时间", action: nil, keyEquivalent: "")
        let intervalMenu = NSMenu()
        intervalMenu.title = "自动刷新时间"
        for seconds in BalanceService.allowedRefreshIntervals {
            let option = NSMenuItem(
                title: refreshIntervalTitle(seconds),
                action: #selector(refreshIntervalTapped(_:)),
                keyEquivalent: ""
            )
            option.target = self
            option.representedObject = NSNumber(value: seconds)
            if abs(service.refreshIntervalSeconds - seconds) < 0.1 { option.state = .on }
            intervalMenu.addItem(option)
        }
        intervalMenu.addItem(.separator())
        let custom = NSMenuItem(title: "自定义…", action: #selector(customRefreshTapped), keyEquivalent: "")
        custom.target = self
        if !BalanceService.allowedRefreshIntervals.contains(service.refreshIntervalSeconds) {
            custom.title = "自定义：\(Int(service.refreshIntervalSeconds)) 秒"
            custom.state = .on
        }
        intervalMenu.addItem(custom)
        intervalItem.submenu = intervalMenu
        menu.addItem(intervalItem)

        if service.hasFiveHourQuota {
            let quotaDisplayItem = NSMenuItem(title: "5 小时显示方式", action: nil, keyEquivalent: "")
            let quotaDisplayMenu = NSMenu()
            quotaDisplayMenu.title = "5 小时显示方式"
            for mode in MenuBarQuotaDisplayMode.allCases {
                let option = NSMenuItem(
                    title: mode.displayName,
                    action: #selector(quotaDisplayModeTapped(_:)),
                    keyEquivalent: ""
                )
                option.target = self
                option.representedObject = mode.rawValue
                if service.menuBarQuotaDisplayMode == mode { option.state = .on }
                quotaDisplayMenu.addItem(option)
            }
            quotaDisplayItem.submenu = quotaDisplayMenu
            menu.addItem(quotaDisplayItem)
        }

        menu.addItem(.separator())

        let limited = (service.nextAllowedRefresh?.timeIntervalSinceNow ?? 0) > 0
        let refresh = NSMenuItem(
            title: limited ? "等待限流解除…" : (service.isRefreshing ? "正在刷新…" : "立即刷新"),
            action: #selector(refreshTapped),
            keyEquivalent: "r"
        )
        refresh.target = self
        refresh.isEnabled = !service.isRefreshing && !limited
        menu.addItem(refresh)

        let openDashboard = NSMenuItem(title: "打开官方控制台", action: #selector(openProviderDashboardTapped), keyEquivalent: "")
        openDashboard.target = self
        openDashboard.isEnabled = service.provider.dashboardURL != nil
        menu.addItem(openDashboard)

        let settings = NSMenuItem(title: "设置…", action: #selector(settingsTapped), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let quit = NSMenuItem(title: "退出", action: #selector(quitTapped), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    static func statusItemLength(contentWidth: CGFloat) -> CGFloat {
        min(
            maximumStatusItemWidth,
            max(minimumStatusItemWidth, ceil(contentWidth) + statusItemHorizontalPadding)
        )
    }

    private func buildDeepSeekMenu(_ menu: NSMenu, service: BalanceService) {
        if let b = service.dsBalance {
            let sym = service.symbol(for: b.currency)
            menu.addItem(row(label: "总余额", value: sym + b.totalBalance, bold: true))
            menu.addItem(row(label: "充值余额", value: sym + b.toppedUpBalance))
            menu.addItem(row(label: "赠送余额", value: sym + b.grantedBalance))

            if let max = service.dsScaleMax, max > 0 {
                menu.addItem(row(label: "十档基准", value: sym + String(format: "%.2f", max)))
            }

            menu.addItem(timestampRow(service.freshnessDescription))
        } else if let e = service.errorMessage {
            menu.addItem(errorRow("查询失败", detail: e))
        } else {
            menu.addItem(loadingRow())
        }
    }

    private func buildVolcengineMenu(_ menu: NSMenu, service: BalanceService) {
        var displayed = false

        if let plan = service.volcPlanSummary, !plan.items.isEmpty {
            displayed = true
            let planHeader = NSMenuItem()
            planHeader.attributedTitle = NSAttributedString(
                string: "订阅额度",
                attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
            )
            planHeader.isEnabled = false
            menu.addItem(planHeader)

            for item in plan.items {
                let planName = [item.product, item.tier].compactMap { $0 }.joined(separator: " · ")
                menu.addItem(row(label: "套餐", value: planName, color: .labelColor, bold: true))
                for period in item.periods {
                    let label: String
                    switch period.label {
                    case "5h": label = "5 小时剩余"
                    case "weekly": label = "每周剩余"
                    case "monthly": label = "每月剩余"
                    case "session": label = "会话剩余"
                    default: label = period.label + " 剩余"
                    }
                    if let remaining = period.remainingPercent {
                        menu.addItem(row(
                            label: label,
                            value: String(format: "%.0f%%", remaining),
                            bold: true
                        ))
                    }
                }
            }
        }

        if let s = service.volcSummary {
            if displayed { menu.addItem(.separator()) }
            displayed = true
            let freeHeader = NSMenuItem()
            freeHeader.attributedTitle = NSAttributedString(
                string: "免费额度",
                attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
            )
            freeHeader.isEnabled = false
            menu.addItem(freeHeader)

            let totalStr = service.formatTokens(s.totalRemaining) + " tokens"
            menu.addItem(row(label: "剩余总额度", value: totalStr, bold: true))
            menu.addItem(row(label: "有额度模型", value: "\(s.modelsWithQuota) / \(s.totalModels) 个"))

            if s.totalQuota > 0 {
                let pct = Double(s.totalRemaining) / Double(s.totalQuota) * 100
                menu.addItem(row(label: "剩余比例", value: String(format: "%.1f%%", pct)))
            }

            menu.addItem(.separator())

            let topHeader = NSMenuItem()
            topHeader.attributedTitle = NSAttributedString(
                string: "模型额度明细（Top \(s.topModels.count)）",
                attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
            )
            topHeader.isEnabled = false
            menu.addItem(topHeader)

            for m in s.topModels {
                let rem = service.formatTokens(m.remaining)
                let color: NSColor = m.remaining > 0 ? .labelColor : .tertiaryLabelColor
                menu.addItem(row(label: m.name, value: rem, color: color))
            }

        }

        if displayed {
            menu.addItem(timestampRow(service.freshnessDescription))
        } else if !displayed, let e = service.errorMessage {
            menu.addItem(errorRow("查询失败", detail: e))
        } else if !displayed {
            menu.addItem(loadingRow())
        }
    }

    private func buildLocalProviderMenu(_ menu: NSMenu, service: BalanceService) {
        if let path = service.localProviderPath {
            menu.addItem(row(label: "本机状态", value: "已安装", color: .systemGreen, bold: true))
            menu.addItem(row(label: "位置", value: path))
            menu.addItem(timestampRow(service.provider.queryAvailabilityDescription))
        } else {
            menu.addItem(errorRow("未检测到软件", detail: "可在设置中重新扫描"))
        }
    }

    private func buildDoubaoMenu(_ menu: NSMenu, service: BalanceService) {
        if let summary = service.doubaoSummary {
            for (index, entry) in summary.rows.enumerated() {
                menu.addItem(row(label: entry.0, value: entry.1, bold: index == 0))
            }
            menu.addItem(timestampRow(service.freshnessDescription))
        } else if let error = service.errorMessage {
            menu.addItem(errorRow("尚未查询", detail: error))
            menu.addItem(timestampRow("确认豆包客户端仍保持登录后，点击刷新"))
        } else {
            menu.addItem(loadingRow())
        }
    }

    private func buildExternalProviderMenu(_ menu: NSMenu, service: BalanceService) {
        if let summary = service.externalSummary {
            for (index, entry) in summary.rows.enumerated() {
                menu.addItem(row(label: entry.0, value: entry.1, bold: index == 0))
            }
            menu.addItem(timestampRow(service.freshnessDescription))
        } else if let error = service.errorMessage {
            menu.addItem(errorRow("尚未查询", detail: error))
        } else {
            menu.addItem(loadingRow())
        }
    }

    private func buildCodexMenu(_ menu: NSMenu, service: BalanceService) {
        if let s = service.codexSummary {
            // Plan
            menu.addItem(row(label: "订阅计划", value: s.planType.uppercased()))

            // Weekly
            if let pct = s.weeklyRemaining {
                menu.addItem(row(label: "每周剩余", value: String(format: "%.0f%%", pct), bold: true))
            }
            if let reset = s.weeklyResetAt {
                menu.addItem(row(label: "每周重置", value: Self.dateTimeFormatter.string(from: reset)))
            }

            // 5h
            if let pct = s.fiveHourRemaining {
                menu.addItem(row(label: "5小时剩余", value: String(format: "%.0f%%", pct), bold: true))
            }
            if let reset = s.fiveHourResetAt {
                menu.addItem(row(label: "5h重置", value: Self.dateTimeFormatter.string(from: reset)))
            }

            // Limit reached warning
            if s.limitReached {
                let warn = NSMenuItem()
                warn.attributedTitle = NSAttributedString(
                    string: "⚠ 已达限额",
                    attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 12, weight: .semibold)]
                )
                warn.isEnabled = false
                menu.addItem(warn)
            }

            menu.addItem(timestampRow(service.freshnessDescription))
        } else if let e = service.errorMessage {
            menu.addItem(errorRow("查询失败", detail: e))
        } else {
            menu.addItem(loadingRow())
        }
    }

    private func buildAntigravityMenu(_ menu: NSMenu, service: BalanceService) {
        if let s = service.antigravitySummary {
            // Plan & Account
            if let plan = s.planName, !plan.isEmpty {
                menu.addItem(row(label: "订阅计划", value: plan))
            }
            if let email = s.userEmail, !email.isEmpty {
                menu.addItem(row(label: "账号", value: email))
            }

            // Gemini Models
            if let pct = s.geminiFiveHourRemaining {
                menu.addItem(row(label: "Gemini 5小时剩余", value: String(format: "%.0f%%", pct), bold: true))
            }
            if let reset = s.geminiFiveHourResetAt {
                menu.addItem(row(label: "Gemini 5h重置", value: Self.dateTimeFormatter.string(from: reset)))
            }
            if let pct = s.geminiWeeklyRemaining {
                menu.addItem(row(label: "Gemini 每周剩余", value: String(format: "%.0f%%", pct)))
            }
            if let reset = s.geminiWeeklyResetAt {
                menu.addItem(row(label: "Gemini 每周重置", value: Self.dateTimeFormatter.string(from: reset)))
            }

            // Claude / GPT Models (if present)
            if let pct = s.claudeFiveHourRemaining {
                menu.addItem(row(label: "Claude/GPT 5小时剩余", value: String(format: "%.0f%%", pct), bold: true))
            }
            if let reset = s.claudeFiveHourResetAt {
                menu.addItem(row(label: "Claude/GPT 5h重置", value: Self.dateTimeFormatter.string(from: reset)))
            }
            if let pct = s.claudeWeeklyRemaining {
                menu.addItem(row(label: "Claude/GPT 每周剩余", value: String(format: "%.0f%%", pct)))
            }
            if let reset = s.claudeWeeklyResetAt {
                menu.addItem(row(label: "Claude/GPT 每周重置", value: Self.dateTimeFormatter.string(from: reset)))
            }

            // Fallback rows if neither gemini nor claude 5h/weekly were set
            if s.geminiFiveHourRemaining == nil && s.claudeFiveHourRemaining == nil {
                for (label, value) in s.rows {
                    menu.addItem(row(label: label, value: value))
                }
            }

            // Limit reached warning
            if s.limitReached {
                let warn = NSMenuItem()
                warn.attributedTitle = NSAttributedString(
                    string: "⚠ 已达限额",
                    attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 12, weight: .semibold)]
                )
                warn.isEnabled = false
                menu.addItem(warn)
            }

            menu.addItem(timestampRow(service.freshnessDescription))
        } else if let e = service.errorMessage {
            menu.addItem(errorRow("查询失败", detail: e))
        } else {
            menu.addItem(loadingRow())
        }
    }

    private func row(label: String, value: String, color: NSColor = .labelColor, bold: Bool = false) -> NSMenuItem {
        let full = label + "    " + value
        let a = NSMutableAttributedString(string: full)
        a.addAttribute(.font, value: NSFont.systemFont(ofSize: 13), range: NSRange(location: 0, length: a.length))
        a.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: a.length))
        if let r = full.range(of: value) {
            let nsr = NSRange(r, in: full)
            a.addAttribute(.foregroundColor, value: color, range: nsr)
            if bold {
                a.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .semibold), range: nsr)
            }
        }
        let item = NSMenuItem()
        item.attributedTitle = a
        item.isEnabled = false
        return item
    }

    private func timestampRow(_ text: String) -> NSMenuItem {
        let t = NSMenuItem()
        t.attributedTitle = NSAttributedString(
            string: text,
            attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11)]
        )
        t.isEnabled = false
        return t
    }

    private func loadingRow() -> NSMenuItem {
        let loading = NSMenuItem(title: "正在加载…", action: nil, keyEquivalent: "")
        loading.isEnabled = false
        return loading
    }

    private func errorRow(_ title: String, detail: String) -> NSMenuItem {
        let container = NSMenuItem()
        container.isEnabled = false
        let full = title + "\n" + detail
        let a = NSMutableAttributedString(string: full)
        a.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .semibold), range: NSRange(location: 0, length: title.count))
        a.addAttribute(.foregroundColor, value: NSColor.systemRed, range: NSRange(location: 0, length: title.count))
        if detail.count > 0 {
            let detailRange = NSRange(location: title.count + 1, length: detail.count)
            a.addAttribute(.font, value: NSFont.systemFont(ofSize: 11), range: detailRange)
            a.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: detailRange)
        }
        container.attributedTitle = a
        return container
    }
}

// MARK: - Entry point

@main
final class Main {
    private static var appDelegate: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let edit = NSMenu(title:"编辑")
        for (name,action,key) in [("撤销","undo:","z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:name,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        let bar = NSMenu()
        let item = NSMenuItem()
        item.submenu = edit
        bar.addItem(item)
        app.mainMenu = bar
        let delegate = AppDelegate()
        appDelegate = delegate
        app.delegate = delegate
        // Initialize data services before entering AppKit's run loop. The
        // status item itself is installed from applicationDidFinishLaunching,
        // after macOS has placed the system menu extras.
        delegate.setup()
        app.run()
    }
}
