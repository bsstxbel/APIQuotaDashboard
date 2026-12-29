import AppKit

private final class SettingsDocument: NSView {
    override var isFlipped: Bool { true }
}

private final class ProviderCardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: 8,
            yRadius: 8
        )
        NSColor.secondaryLabelColor.withAlphaComponent(0.06).setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class SettingsWindowController: NSObject {
    private let service: BalanceService
    private var providerButtons: [Provider: NSButton] = [:]
    private var providerCards: [String: NSView] = [:]
    private let providerStatus = NSTextField(labelWithString: "")
    private let accountSearchField = NSSearchField()

    private let deepSeekPopup = NSPopUpButton()
    private let deepSeekNameField = NSTextField()
    private let deepSeekKeyField = NSSecureTextField()

    private let volcProfilePopup = NSPopUpButton()
    private let volcStatus = NSTextField(labelWithString: "")
    private let codexStatus = NSTextField(labelWithString: "")
    private var credentialFields: [Provider: NSSecureTextField] = [:]
    private var credentialStatuses: [Provider: NSTextField] = [:]
    private let qwenWorkspaceField = NSTextField()

    private let launchAtLoginButton = NSButton(checkboxWithTitle: "开机自动启动", target: nil, action: nil)
    private let systemProxyButton = NSButton(checkboxWithTitle: "自动使用 macOS 系统代理", target: nil, action: nil)
    private let manualProxyField = NSTextField()
    private let proxyStatus = NSTextField(labelWithString: "")
    private let diagnosticsStatus = NSTextField(labelWithString: "")
    private let iconPopup = NSPopUpButton()
    private let menuBarDisplayPopup = NSPopUpButton()
    private let menuBarQuotaDisplayPopup = NSPopUpButton()
    private let adaptiveButton = NSButton(checkboxWithTitle: "智能刷新（额度长时间不变时降低频率）", target: nil, action: nil)
    private var shownInterval: Double?
    private let refreshPopup = NSPopUpButton()
    private let customRefreshField = NSTextField()

    private(set) var pages: [Panel: NSView] = [:]

    init(service: BalanceService) {
        self.service = service
        super.init()
        pages = [.general: makeGeneralView(), .platforms: makeProvidersView(), .accounts: makeAccountsView()]
        reloadAll()
        syncMenuBarQuotaDisplayMode()
    }

    private func makeGeneralView() -> NSView {
        let stack = baseStack()
        stack.spacing = 11
        stack.addArrangedSubview(sectionTitle("启动与网络"))
        launchAtLoginButton.target = self
        launchAtLoginButton.action = #selector(launchAtLoginChanged)
        stack.addArrangedSubview(launchAtLoginButton)

        systemProxyButton.target = self
        systemProxyButton.action = #selector(proxyChanged)
        stack.addArrangedSubview(systemProxyButton)

        manualProxyField.placeholderString = "手动代理（可选），例如 socks5://127.0.0.1:1080"
        manualProxyField.target = self
        manualProxyField.action = #selector(proxyChanged)
        stack.addArrangedSubview(formRow(label: "手动代理", control: manualProxyField))
        proxyStatus.textColor = .secondaryLabelColor
        stack.addArrangedSubview(proxyStatus)

        stack.addArrangedSubview(sectionTitle("菜单栏外观"))
        iconPopup.addItems(withTitles: IconAppearance.allCases.map(\.displayName))
        iconPopup.target = self
        iconPopup.action = #selector(iconChanged)
        stack.addArrangedSubview(formRow(label: "图标颜色", control: iconPopup))

        menuBarDisplayPopup.addItems(withTitles: MenuBarDisplayMode.allCases.map(\.displayName))
        menuBarDisplayPopup.target = self
        menuBarDisplayPopup.action = #selector(menuBarDisplayChanged)
        stack.addArrangedSubview(formRow(label: "双周期图标", control: menuBarDisplayPopup))

        menuBarQuotaDisplayPopup.addItems(withTitles: MenuBarQuotaDisplayMode.allCases.map(\.displayName))
        menuBarQuotaDisplayPopup.target = self
        menuBarQuotaDisplayPopup.action = #selector(menuBarQuotaDisplayChanged)
        stack.addArrangedSubview(formRow(label: "限额显示", control: menuBarQuotaDisplayPopup))

        let position = NSTextField(wrappingLabelWithString:"左上为总余量，右下为 5 小时余量。按住 ⌘ 拖动菜单栏图标可调整位置。")
        position.textColor = .secondaryLabelColor
        stack.addArrangedSubview(position)
        stack.addArrangedSubview(sectionTitle("自动刷新"))
        refreshPopup.addItems(withTitles: BalanceService.allowedRefreshIntervals.map(refreshTitle))
        refreshPopup.target = self
        refreshPopup.action = #selector(refreshPresetChanged)
        stack.addArrangedSubview(formRow(label: "刷新档位", control: refreshPopup))

        customRefreshField.placeholderString = "5–86400 秒"
        let applyCustom = NSButton(title: "应用", target: self, action: #selector(applyCustomRefresh))
        let customRow = NSStackView(views: [customRefreshField, applyCustom])
        customRow.orientation = .horizontal
        customRow.spacing = 8
        stack.addArrangedSubview(formRow(label: "自定义刷新", control: customRow))

        adaptiveButton.target = self
        adaptiveButton.action = #selector(adaptiveChanged)
        adaptiveButton.state = service.adaptive ? .on : .off
        stack.addArrangedSubview(adaptiveButton)
        stack.addArrangedSubview(sectionTitle("诊断"))
        let copyActions = NSStackView()
        copyActions.orientation = .horizontal
        copyActions.spacing = 10

        let summary = NSButton(title: "复制当前摘要", target: self, action: #selector(copyCurrentSummary))
        summary.toolTip = "复制当前提供方的额度与刷新状态"
        copyActions.addArrangedSubview(summary)

        let diagnostics = NSButton(title: "复制脱敏诊断", target: self, action: #selector(copyDiagnostics))
        diagnostics.toolTip = "复制版本、刷新状态和错误摘要，不包含 API Key"
        copyActions.addArrangedSubview(diagnostics)
        stack.addArrangedSubview(copyActions)
        diagnosticsStatus.textColor = .secondaryLabelColor
        stack.addArrangedSubview(diagnosticsStatus)
        return scrollWrapped(stack)
    }

    private func makeProvidersView() -> NSView {
        let stack = baseStack()
        let intro = NSTextField(wrappingLabelWithString: "选择在总览和菜单栏中显示的平台。需要登录或密钥的平台，请先在“账号管理”中配置。")
        intro.textColor = .secondaryLabelColor
        stack.addArrangedSubview(intro)

        for provider in Provider.queryableCases {
            let button = NSButton(checkboxWithTitle: provider.displayName, target: nil, action: nil)
            providerButtons[provider] = button
            stack.addArrangedSubview(button)
        }

        let actions = NSStackView()
        actions.orientation = .horizontal
        actions.spacing = 10
        actions.addArrangedSubview(NSButton(title: "保存显示项目", target: self, action: #selector(saveProviders)))
        stack.addArrangedSubview(actions)
        providerStatus.textColor = .secondaryLabelColor
        stack.addArrangedSubview(providerStatus)
        return scrollWrapped(stack)
    }

    private func makeAccountsView() -> NSView {
        let stack = baseStack()
        accountSearchField.placeholderString = "搜索提供方"
        accountSearchField.target = self
        accountSearchField.action = #selector(filterAccountCards)
        accountSearchField.sendsSearchStringImmediately = true
        stack.addArrangedSubview(accountSearchField)

        let deepSeekMethod = NSTextField(wrappingLabelWithString: "查询方式：使用 DeepSeek 开放平台 API Key 查询可用、充值和赠送余额。密钥只保存在 macOS 钥匙串。")
        deepSeekMethod.textColor = .secondaryLabelColor

        deepSeekPopup.target = self
        deepSeekPopup.action = #selector(deepSeekSelectionChanged)

        deepSeekNameField.placeholderString = "账号名称"
        deepSeekKeyField.placeholderString = "DeepSeek API Key（存入钥匙串）"

        let dsActions = NSStackView()
        dsActions.orientation = .horizontal
        dsActions.spacing = 10
        dsActions.addArrangedSubview(NSButton(title: "保存并切换", target: self, action: #selector(saveDeepSeekAccount)))
        dsActions.addArrangedSubview(NSButton(title: "删除当前账号", target: self, action: #selector(deleteDeepSeekAccount)))
        addProviderCard(
            to: stack,
            title: "DeepSeek",
            views: [
                deepSeekMethod,
                formRow(label: "当前账号", control: deepSeekPopup),
                formRow(label: "名称", control: deepSeekNameField),
                formRow(label: "API Key", control: deepSeekKeyField),
                dsActions
            ]
        )

        let volcMethod = NSTextField(wrappingLabelWithString: "登录方式：使用 arkcli 官方 SSO 登录并选择 Profile；可查询 Agent/Coding Plan 与免费模型额度。")
        volcMethod.textColor = .secondaryLabelColor

        let volcActions = NSStackView()
        volcActions.orientation = .horizontal
        volcActions.spacing = 10
        volcActions.addArrangedSubview(NSButton(title: "切换 Profile", target: self, action: #selector(switchVolcProfile)))
        volcActions.addArrangedSubview(NSButton(title: "刷新列表", target: self, action: #selector(refreshVolcProfiles)))
        volcActions.addArrangedSubview(NSButton(title: "登录 / 更换账号", target: self, action: #selector(loginVolc)))
        volcStatus.textColor = .secondaryLabelColor
        addProviderCard(
            to: stack,
            title: "火山引擎",
            views: [
                volcMethod,
                formRow(label: "当前 Profile", control: volcProfilePopup),
                volcActions,
                volcStatus
            ]
        )

        let doubaoMethod = NSTextField(wrappingLabelWithString: "查询方式：使用本机已登录的豆包会话，在后台读取官方额度接口的当前时段和近 7 天额度。不会读取聊天记录，也不会保存登录凭证。")
        doubaoMethod.textColor = .secondaryLabelColor
        let doubaoSteps = NSTextField(wrappingLabelWithString: "无需打开“额度状态”，也不需要辅助功能权限。首次刷新时 macOS 如询问钥匙串访问，请允许本应用读取豆包的本机登录会话。")
        doubaoSteps.textColor = .secondaryLabelColor
        addProviderCard(to: stack, title: "豆包个人订阅", views: [doubaoMethod, doubaoSteps])

        let zhipuMethod = NSTextField(wrappingLabelWithString: "查询方式：使用本机 Chrome 中已登录的智谱 BigModel 会话，读取官方资源包接口，显示 Token/次数包的剩余量、适用范围、到期时间及账户余额。不会读取浏览记录，也不会保存登录凭证。")
        zhipuMethod.textColor = .secondaryLabelColor
        let zhipuSteps = NSTextField(wrappingLabelWithString: "请先在 Chrome 登录 open.bigmodel.cn。首次刷新时 macOS 如询问钥匙串访问，请允许本应用读取 Chrome Safe Storage；普通 API Key 不能查询这些账户资源包。")
        zhipuSteps.textColor = .secondaryLabelColor
        addProviderCard(to: stack, title: Provider.zhipu.displayName, views: [zhipuMethod, zhipuSteps])

        let codexMethod = NSTextField(wrappingLabelWithString: "登录方式：使用本机 Codex 的 ChatGPT 登录状态；切换到 Codex 后自动查询每周和 5 小时额度。")
        codexMethod.textColor = .secondaryLabelColor
        codexStatus.textColor = .secondaryLabelColor
        addProviderCard(to: stack, title: "Codex", views: [codexMethod, codexStatus])

        let antigravityMethod = NSTextField(wrappingLabelWithString: "查询方式：使用本机运行中的 Antigravity 客户端（或 agy CLI）语言服务，读取模型可用配额、5 小时限额与周额度；支持跟随“限额显示”配置显示 5 小时与周额度。")
        antigravityMethod.textColor = .secondaryLabelColor
        let openAntigravity = NSButton(title: "打开 Antigravity", target: self, action: #selector(openAntigravityApp))
        let antigravityStatus = NSTextField(wrappingLabelWithString: AntigravityQuotaReader.isInstalled ? "已检测到本机 Antigravity 安装" : "未检测到本机 Antigravity 安装")
        antigravityStatus.textColor = .secondaryLabelColor
        addProviderCard(to: stack, title: "Antigravity", views: [antigravityMethod, antigravityStatus, openAntigravity])

        let workBuddyMethod = NSTextField(wrappingLabelWithString: "查询方式：复用本机已登录的 WorkBuddy 桌面客户端会话，只读查询官方计费接口的账户积分（剩余 / 总量 / 本期已用）。不会读取对话内容，也不会保存登录凭证。")
        workBuddyMethod.textColor = .secondaryLabelColor
        let workBuddySteps = NSTextField(wrappingLabelWithString: "请先在 WorkBuddy 客户端完成登录。软件仅向官方域名发送一次只读请求；若提示登录状态过期，请在客户端重新登录后点击刷新。")
        workBuddySteps.textColor = .secondaryLabelColor
        let workBuddyStatus = NSTextField(
            wrappingLabelWithString: WorkBuddyCreditReader.hasLocalSession
                ? "已检测到本机 WorkBuddy 登录状态"
                : "未检测到本机 WorkBuddy 登录状态"
        )
        workBuddyStatus.textColor = .secondaryLabelColor
        addProviderCard(
            to: stack,
            title: Provider.workbuddy.displayName,
            views: [workBuddyMethod, workBuddySteps, workBuddyStatus]
        )

        let qoderMethod = NSTextField(wrappingLabelWithString: "查询方式：复用本机已登录的 Qoder 桌面客户端会话（解密客户端自己保存的 auth.v1.dat），只读查询订阅额度与加量包剩余积分。不会读取对话内容，不展示账号手机号，也不会保存登录凭证。")
        qoderMethod.textColor = .secondaryLabelColor
        let qoderSteps = NSTextField(wrappingLabelWithString: "请先在 Qoder 客户端完成登录。首次查询时 macOS 会弹窗请求访问「Qoder CN App Safe Storage」钥匙串条目，请选择「始终允许」，否则会提示钥匙串不可访问。软件仅向 Qoder 官方域名发送一次只读请求；若提示登录状态过期，请在客户端重新登录后点击刷新。")
        qoderSteps.textColor = .secondaryLabelColor
        let qoderStatus = NSTextField(
            wrappingLabelWithString: QoderCreditReader.hasLocalSession
                ? "已检测到本机 Qoder 登录状态"
                : "未检测到本机 Qoder 登录状态"
        )
        qoderStatus.textColor = .secondaryLabelColor
        let openQoder = NSButton(title: "打开 Qoder", target: self, action: #selector(openQoderApp))
        addProviderCard(
            to: stack,
            title: Provider.qoder.displayName,
            views: [qoderMethod, qoderSteps, qoderStatus, openQoder]
        )

        addCredentialSection(
            to: stack,
            provider: .kimi,
            method: "查询方式：输入 Moonshot API Key，查询 Kimi 开放平台的可用、现金和代金券余额。"
        )

        addCredentialSection(
            to: stack,
            provider: .qwen,
            method: "查询方式：输入 DashScope API Key 和阿里云百炼 Workspace ID，查询各模型的请求与 Token 限额。",
            needsWorkspace: true
        )

        addCredentialSection(
            to: stack,
            provider: .minimax,
            method: "查询方式：输入 MiniMax Token Plan Key，查询 5 小时、周额度及套餐剩余。"
        )

        addCredentialSection(
            to: stack,
            provider: .claude,
            method: "查询方式：输入组织管理员 Admin API Key，查询最近 7 天组织 API 用量；个人 Claude 订阅不支持此接口。"
        )

        addCredentialSection(
            to: stack,
            provider: .openai,
            method: "查询方式：输入 OpenAI 组织 Admin API Key，通过官方 Costs API 查询最近 30 天成本；普通项目 API Key 无此权限。"
        )

        addCredentialSection(
            to: stack,
            provider: .openrouter,
            method: "查询方式：输入 OpenRouter Management Key，查询已购额度、累计用量和剩余额度。"
        )

        addCredentialSection(
            to: stack,
            provider: .siliconflow,
            method: "查询方式：输入硅基流动 API Key，查询总余额、充值余额和赠送余额。"
        )

        let geminiMethod = NSTextField(wrappingLabelWithString: "查询方式：登录 Google AI Studio，在 Dashboard → Usage / Billing 查看 API 用量与余额。")
        geminiMethod.textColor = .secondaryLabelColor
        let openGemini = NSButton(title: "打开 Google AI Studio", target: self, action: #selector(openGeminiUsage))
        let geminiConfirmed = NSButton(title: "我已登录，加入显示提供方", target: self, action: #selector(confirmGeminiLogin))
        let geminiHide = NSButton(title: "取消登录标记", target: self, action: #selector(clearGeminiLogin))
        let geminiActions = NSStackView(views: [geminiConfirmed, geminiHide])
        geminiActions.orientation = .horizontal
        geminiActions.spacing = 10
        addProviderCard(to: stack, title: "Gemini", views: [geminiMethod, openGemini, geminiActions])

        return scrollWrapped(stack)
    }

    private func addCredentialSection(
        to stack: NSStackView,
        provider: Provider,
        method: String,
        needsWorkspace: Bool = false
    ) {
        let description = NSTextField(wrappingLabelWithString: method)
        description.textColor = .secondaryLabelColor

        let field = NSSecureTextField()
        switch provider {
        case .claude, .openai:
            field.placeholderString = "Admin API Key（存入钥匙串）"
        case .openrouter:
            field.placeholderString = "Management Key（存入钥匙串）"
        default:
            field.placeholderString = "API Key（存入钥匙串）"
        }
        credentialFields[provider] = field
        var views: [NSView] = [description, formRow(label: "API Key", control: field)]

        if needsWorkspace {
            qwenWorkspaceField.placeholderString = "例如 llm-xxxxxxxx"
            views.append(formRow(label: "Workspace ID", control: qwenWorkspaceField))
        }

        let save = NSButton(title: "保存凭证", target: self, action: #selector(saveCredential(_:)))
        save.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
        let delete = NSButton(title: "删除凭证", target: self, action: #selector(deleteCredential(_:)))
        delete.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
        let actions = NSStackView(views: [save, delete])
        actions.orientation = .horizontal
        actions.spacing = 10
        views.append(actions)

        let status = NSTextField(labelWithString: "")
        status.textColor = .secondaryLabelColor
        credentialStatuses[provider] = status
        views.append(status)
        addProviderCard(to: stack, title: provider.displayName, views: views)
    }

    private func addProviderCard(
        to stack: NSStackView,
        title: String,
        views: [NSView]
    ) {
        let card = ProviderCardView()

        let content = baseStack()
        content.spacing = 10
        content.addArrangedSubview(sectionTitle(title))
        for view in views {
            content.addArrangedSubview(view)
        }

        card.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])

        for view in content.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }

        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        providerCards[title.lowercased()] = card
    }

    private func baseStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    @objc private func adaptiveChanged() {
        service.setAdaptive(adaptiveButton.state == .on)
        adaptiveButton.state = service.adaptive ? .on : .off
    }

    private func scrollWrapped(_ stack: NSStackView) -> NSView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.drawsBackground = false

        let document = SettingsDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -22),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor)
        ])

        let fit = document.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor)
        fit.priority = .defaultLow
        fit.isActive = true
        return scroll
    }

    private func sectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        return label
    }

    private func formRow(label: String, control: NSView) -> NSView {
        let title = NSTextField(labelWithString: label)
        title.alignment = .right
        title.widthAnchor.constraint(equalToConstant: 105).isActive = true
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [title, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func refreshTitle(_ seconds: TimeInterval) -> String {
        switch Int(seconds) {
        case 15: return "15 秒"
        case 30: return "30 秒"
        case 60: return "1 分钟"
        case 120: return "2 分钟"
        case 300: return "5 分钟"
        default: return "\(Int(seconds)) 秒"
        }
    }

    private func reloadAll() {
        reloadProviderButtons()
        reloadDeepSeekAccounts()
        launchAtLoginButton.state = LaunchAtLoginManager.isEnabled ? .on : .off
        systemProxyButton.state = service.useSystemProxy ? .on : .off
        manualProxyField.stringValue = service.codexProxy ?? ""
        updateProxyState()
        if let index = IconAppearance.allCases.firstIndex(of: service.iconAppearance) {
            iconPopup.selectItem(at: index)
        }
        if let index = MenuBarDisplayMode.allCases.firstIndex(of: service.menuBarDisplayMode) {
            menuBarDisplayPopup.selectItem(at: index)
        }
        if let index = MenuBarQuotaDisplayMode.allCases.firstIndex(of: service.menuBarQuotaDisplayMode) {
            menuBarQuotaDisplayPopup.selectItem(at: index)
        }
        if let index = BalanceService.allowedRefreshIntervals.firstIndex(of: service.refreshIntervalSeconds) {
            refreshPopup.selectItem(at: index)
        }
        customRefreshField.stringValue = String(Int(service.refreshIntervalSeconds))
        reloadCodexStatus()
        reloadCredentialStatuses()
        loadVolcProfiles()
    }

    func syncMenuBarQuotaDisplayMode() {
        if shownInterval != service.refreshIntervalSeconds {
            shownInterval = service.refreshIntervalSeconds
            refreshPopup.selectItem(at: BalanceService.allowedRefreshIntervals.firstIndex(of: service.refreshIntervalSeconds) ?? -1)
            customRefreshField.stringValue = String(Int(service.refreshIntervalSeconds))
        }
        if let index = MenuBarQuotaDisplayMode.allCases.firstIndex(of: service.menuBarQuotaDisplayMode) {
            menuBarQuotaDisplayPopup.selectItem(at: index)
        }
    }

    private func reloadProviderButtons() {
        let available = Set(service.providersAvailableForDisplay + service.enabledProviders)
        for (provider, button) in providerButtons {
            button.isHidden = !available.contains(provider)
            button.state = service.enabledProviders.contains(provider) ? .on : .off
        }
    }

    private func reloadDeepSeekAccounts() {
        let accounts = service.deepSeekAccounts
        deepSeekPopup.removeAllItems()
        deepSeekPopup.addItems(withTitles: accounts)
        if let selected = service.selectedDeepSeekAccount { deepSeekPopup.selectItem(withTitle: selected) }
    }

    @objc private func launchAtLoginChanged() {
        do {
            try LaunchAtLoginManager.setEnabled(launchAtLoginButton.state == .on)
        } catch {
            showError(error.localizedDescription)
            launchAtLoginButton.state = LaunchAtLoginManager.isEnabled ? .on : .off
        }
    }

    @objc private func proxyChanged() {
        guard service.setProxyConfiguration(
            useSystem: systemProxyButton.state == .on,
            manualProxy: manualProxyField.stringValue
        ) else {
            proxyStatus.stringValue = "代理格式无效；请使用 socks5://主机:端口 或 http://主机:端口"
            proxyStatus.textColor = .systemRed
            return
        }
        updateProxyState()
    }

    private func updateProxyState() {
        manualProxyField.isEnabled = systemProxyButton.state == .off
        proxyStatus.textColor = .secondaryLabelColor
        if systemProxyButton.state == .on {
            proxyStatus.stringValue = "当前使用 macOS 系统代理设置"
        } else if manualProxyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            proxyStatus.stringValue = "当前使用直连"
        } else {
            proxyStatus.stringValue = "手动代理格式有效"
        }
    }

    @objc private func iconChanged() {
        let index = iconPopup.indexOfSelectedItem
        guard IconAppearance.allCases.indices.contains(index) else { return }
        service.setIconAppearance(IconAppearance.allCases[index])
    }


    @objc private func menuBarDisplayChanged() {
        let index = menuBarDisplayPopup.indexOfSelectedItem
        guard MenuBarDisplayMode.allCases.indices.contains(index) else { return }
        service.setMenuBarDisplayMode(MenuBarDisplayMode.allCases[index])
    }

    @objc private func menuBarQuotaDisplayChanged() {
        let index = menuBarQuotaDisplayPopup.indexOfSelectedItem
        guard MenuBarQuotaDisplayMode.allCases.indices.contains(index) else { return }
        service.setMenuBarQuotaDisplayMode(MenuBarQuotaDisplayMode.allCases[index])
    }

    @objc private func refreshPresetChanged() {
        let index = refreshPopup.indexOfSelectedItem
        guard BalanceService.allowedRefreshIntervals.indices.contains(index) else { return }
        let seconds = BalanceService.allowedRefreshIntervals[index]
        customRefreshField.stringValue = String(Int(seconds))
        service.setRefreshInterval(seconds)
    }

    @objc private func applyCustomRefresh() {
        guard let seconds = Double(customRefreshField.stringValue), seconds >= 5, seconds <= 86_400 else {
            showError("自定义刷新时间必须在 5–86400 秒之间。")
            return
        }
        service.setRefreshInterval(seconds)
    }

    @objc private func saveProviders() {
        let selected = Provider.queryableCases.filter { providerButtons[$0]?.state == .on }
        guard !selected.isEmpty else { showError("请至少选择一个提供方。"); return }
        service.setEnabledProviders(selected)
        guard service.enabledProviders == selected else { return }
        reloadAll()
        providerStatus.stringValue = "已保存"
    }

    @objc private func deepSeekSelectionChanged() {
        if let account = deepSeekPopup.titleOfSelectedItem { service.selectDeepSeekAccount(account) }
    }

    @objc private func saveDeepSeekAccount() {
        guard service.saveDeepSeekAccount(name: deepSeekNameField.stringValue, apiKey: deepSeekKeyField.stringValue) else {
            showError("账号名称或 API Key 无效，或者钥匙串写入失败。")
            return
        }
        deepSeekKeyField.stringValue = ""
        reloadDeepSeekAccounts()
    }

    @objc private func deleteDeepSeekAccount() {
        guard let account = deepSeekPopup.titleOfSelectedItem else { return }
        guard confirmDeletion(title: "删除 DeepSeek 账号？", detail: "将从钥匙串删除“\(account)”的 API Key，此操作无法撤销。") else { return }
        if service.deleteDeepSeekAccount(account) { reloadDeepSeekAccounts() }
    }

    @objc private func refreshVolcProfiles() { loadVolcProfiles() }

    private func loadVolcProfiles() {
        volcStatus.stringValue = "正在读取…"
        service.loadVolcProfiles { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let response):
                self.volcProfilePopup.removeAllItems()
                for profile in response.profiles {
                    self.volcProfilePopup.addItem(withTitle: profile.name)
                }
                if let current = response.defaultProfile { self.volcProfilePopup.selectItem(withTitle: current) }
                self.volcStatus.stringValue = response.profiles.isEmpty ? "没有可用 Profile，请先登录" : "已读取 \(response.profiles.count) 个 Profile"
            case .failure(let error):
                self.volcStatus.stringValue = "读取失败：" + error.localizedDescription
            }
        }
    }

    @objc private func switchVolcProfile() {
        guard let name = volcProfilePopup.titleOfSelectedItem else { return }
        volcStatus.stringValue = "正在切换到 \(name)…"
        service.switchVolcProfile(name) { [weak self] result in
            switch result {
            case .success: self?.volcStatus.stringValue = "已切换到 \(name)"
            case .failure(let error): self?.volcStatus.stringValue = "切换失败：" + error.localizedDescription
            }
        }
    }

    @objc private func loginVolc() {
        volcStatus.stringValue = "正在启动火山 SSO，请在浏览器完成登录…"
        service.loginVolc { [weak self] result in
            switch result {
            case .success:
                self?.volcStatus.stringValue = "登录成功"
                self?.loadVolcProfiles()
            case .failure(let error):
                self?.volcStatus.stringValue = "登录失败：" + error.localizedDescription
            }
        }
    }

    private func reloadCodexStatus() {
        let authURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json")
        codexStatus.stringValue = FileManager.default.fileExists(atPath: authURL.path)
            ? "当前状态：已检测到登录文件，凭证有效性以查询结果为准"
            : "当前状态：未检测到 Codex 登录，请先在 Codex 中完成登录"
    }

    private func reloadCredentialStatuses() {
        for (provider, status) in credentialStatuses {
            status.stringValue = service.hasCredential(for: provider)
                ? "当前状态：已保存凭证，可切换到该提供方查询"
                : "当前状态：尚未配置凭证"
        }
        qwenWorkspaceField.stringValue = service.qwenWorkspaceID ?? ""
    }

    @objc private func saveCredential(_ sender: NSButton) {
        guard let rawValue = sender.identifier?.rawValue,
              let provider = Provider(rawValue: rawValue),
              let field = credentialFields[provider] else { return }
        let workspace = provider == .qwen ? qwenWorkspaceField.stringValue : nil
        guard service.saveCredential(for: provider, apiKey: field.stringValue, workspaceID: workspace) else {
            showError(provider == .qwen
                ? "请检查 API Key、Workspace ID 格式和钥匙串权限。"
                : "API Key 不能为空，或者钥匙串写入失败。")
            return
        }
        field.stringValue = ""
        reloadCredentialStatuses()
        reloadProviderButtons()
    }

    @objc private func deleteCredential(_ sender: NSButton) {
        guard let rawValue = sender.identifier?.rawValue,
              let provider = Provider(rawValue: rawValue) else { return }
        guard confirmDeletion(
            title: "删除 \(provider.displayName) 凭证？",
            detail: "将从钥匙串删除该提供方的凭证，此操作无法撤销。"
        ) else { return }
        guard service.deleteCredential(for: provider) else { showError("凭证未能删除，请检查钥匙串权限。"); return }
        reloadCredentialStatuses()
        reloadProviderButtons()
    }

    @objc private func openGeminiUsage() {
        guard let url = URL(string: "https://aistudio.google.com/") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func confirmGeminiLogin() {
        service.setGeminiLoginConfirmed(true)
        reloadProviderButtons()
    }

    @objc private func clearGeminiLogin() {
        service.setGeminiLoginConfirmed(false)
        reloadProviderButtons()
    }

    @objc private func openAntigravityApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else if FileManager.default.fileExists(atPath: "/Applications/Antigravity.app") {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Antigravity.app"))
        } else if let url = Provider.antigravity.dashboardURL {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openQoderApp() {
        for bundleIdentifier in ["com.qoder.cn.app", "com.qoder.app"] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
        let fm = FileManager.default
        for path in ["/Applications/Qoder CN.app", "/Applications/Qoder.app"] where fm.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        if let url = Provider.qoder.dashboardURL {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func filterAccountCards() {
        let query = accountSearchField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        for (name, card) in providerCards {
            card.isHidden = !query.isEmpty && !name.contains(query)
        }
    }

    @objc private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(service.diagnosticReport, forType: .string)
        diagnosticsStatus.stringValue = "已复制，不包含 API Key 或登录令牌"
    }

    @objc private func copyCurrentSummary() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(service.currentSummaryText, forType: .string)
        diagnosticsStatus.stringValue = "当前摘要已复制"
    }

    private func confirmDeletion(title: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "设置未保存"
        alert.informativeText = message
        alert.runModal()
    }
}
