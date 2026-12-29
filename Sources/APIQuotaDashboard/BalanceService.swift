import AppKit
import Network
import SystemConfiguration

// MARK: - Balance service

final class BalanceService {
    static let allowedRefreshIntervals: [TimeInterval] = [15, 30, 60, 120, 300]
    static let defaultRefreshInterval: TimeInterval = 120
    static let staleMinimumAge: TimeInterval = 300
    static let maximumLogSize: UInt64 = 512 * 1_024

    private enum FetchContext {
        @TaskLocal static var provider: Provider?
        @TaskLocal static var generation: Int?
    }

    // DeepSeek
    private(set) var dsBalance: DSBalanceInfo?
    private(set) var dsIsAvailable = false
    private(set) var dsScaleMax: Double?

    // Volcengine
    private(set) var volcSummary: VolcSummary?
    private(set) var volcPlanSummary: VolcPlanSummary?

    // Codex
    private(set) var codexSummary: CodexSummary?
    private let codexConnection = CodexConnection()
    let history: UsageHistory
    private var accountTag = ""
    private var measured: [UsageMetric] = []
    private var lastCodexAccount: String?
    private(set) var externalSummary: ExternalQuotaSummary?
    private(set) var doubaoSummary: DoubaoQuotaSummary?
    private(set) var antigravitySummary: AntigravityQuotaSummary?

    // Common
    private(set) var provider: Provider
    private(set) var refreshIntervalSeconds: TimeInterval
    private(set) var enabledProviders: [Provider]
    private(set) var iconAppearance: IconAppearance
    private(set) var menuBarDisplayMode: MenuBarDisplayMode
    private(set) var menuBarQuotaDisplayMode: MenuBarQuotaDisplayMode
    private(set) var useSystemProxy: Bool
    private(set) var localProviderPath: String?
    private(set) var nextAllowedRefresh: Date?
    private(set) var errorMessage: String? {
        didSet { nextAllowedRefresh = nil }
    }
    private(set) var lastUpdated: Date?
    private(set) var lastAttempted: Date?
    private(set) var isRefreshing = false
    private(set) var consecutiveFailures = 0

    var invalidateReading: ((Provider) -> Void)?
    var onUpdate: (() -> Void)?
    var onIconChange: (() -> Void)?

    private let configDir: URL
    private let configURL: URL
    private var timer: Timer?
    private let pathMonitor = NWPathMonitor()
    private var proxyStore: SCDynamicStore?
    private var unchanged = 0
    private var lastReading: String?
    private(set) var adaptive = true
    private var credentialID: Int?
    private var observedPath = false
    private let cooldowns = Cooldowns()
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private let arkcliPath: String

    private var secondary = false

    init(mirroring main: BalanceService, provider: Provider) {
        configDir = main.configDir
        configURL = main.configURL
        history = main.history
        arkcliPath = main.arkcliPath
        self.provider = provider
        enabledProviders = main.enabledProviders
        refreshIntervalSeconds = main.refreshIntervalSeconds
        iconAppearance = main.iconAppearance
        menuBarDisplayMode = main.menuBarDisplayMode
        menuBarQuotaDisplayMode = main.menuBarQuotaDisplayMode
        useSystemProxy = main.useSystemProxy
        secondary = true
    }

    func importPlan(_ plan: DisplayPlan) throws {
        try plan.validate()
        var cfg = AppConfig.load(from: configURL)
        cfg.provider = plan.selected
        cfg.enabledProviders = plan.platforms
        cfg.refreshIntervalSeconds = plan.interval
        cfg.adaptive = plan.adaptive
        cfg.iconAppearance = plan.icon
        cfg.menuBarDisplayMode = plan.layout
        cfg.menuBarQuotaDisplayMode = plan.period
        guard cfg.save(to: configURL) else { throw BoardError("无法保存配置") }
        enabledProviders = plan.platforms
        refreshIntervalSeconds = plan.interval
        adaptive = plan.adaptive
        iconAppearance = plan.icon
        menuBarDisplayMode = plan.layout
        menuBarQuotaDisplayMode = plan.period
        onIconChange?()
        activate(plan.selected)
    }

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        configDir = home.appendingPathComponent(".api-quota-dashboard", isDirectory: true)
        history = UsageHistory(directory: configDir)
        configURL = configDir.appendingPathComponent("config.json")

        let legacyConfigURL = home
            .appendingPathComponent(".deepseek-balance", isDirectory: true)
            .appendingPathComponent("config.json")
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: configURL.path),
           FileManager.default.fileExists(atPath: legacyConfigURL.path) {
            try? FileManager.default.copyItem(at: legacyConfigURL, to: configURL)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: configURL.path
            )
        }

        var cfg = AppConfig.load(from: configURL)

        if let legacyKey = cfg.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !legacyKey.isEmpty,
           DeepSeekKeychain.accounts().isEmpty,
           DeepSeekKeychain.save(account: "默认账户", apiKey: legacyKey) {
            cfg.selectedDeepSeekAccount = "默认账户"
            cfg.apiKey = nil
        }

        // Older versions added locally installed apps even when they could not
        // provide quota data. Keep only providers this app can actually query.
        adaptive = cfg.adaptive ?? true
        var providers = cfg.enabledProviders?.filter { $0.supportsQuotaQuery }
            ?? Provider.queryableCases.filter { Self.isConfiguredForDisplay($0, config: cfg) }
        if (cfg.providerCatalogVersion ?? 0) < 7 {
            for provider in Provider.queryableCases
                where !provider.requiresAccountSetupForDisplay
                    && Self.isConfiguredForDisplay(provider, config: cfg)
                    && !providers.contains(provider) {
                providers.append(provider)
            }
            cfg.providerCatalogVersion = 7
        }
        if providers.isEmpty { providers = [.deepseek] }

        self.enabledProviders = providers
        self.provider = providers.contains(cfg.provider) ? cfg.provider : providers[0]
        if let account = cfg.selectedDeepSeekAccount, cfg.scales == nil, let previous = cfg.deepSeekLastBalance {
            cfg.scales = [account: .init(previous: previous, peak: cfg.deepSeekScaleMax)]
            cfg.deepSeekScaleMax = nil
            cfg.deepSeekLastBalance = nil
        }
        self.dsScaleMax = cfg.scales?[cfg.selectedDeepSeekAccount ?? ""]?.peak
        self.refreshIntervalSeconds = Self.normalizedRefreshInterval(cfg.refreshIntervalSeconds)
        self.iconAppearance = cfg.iconAppearance ?? .system
        self.menuBarDisplayMode = cfg.menuBarDisplayMode ?? .ringAndValue
        self.menuBarQuotaDisplayMode = cfg.menuBarQuotaDisplayMode ?? .all
        self.useSystemProxy = cfg.useSystemProxy ?? true
        cfg.provider = self.provider
        cfg.enabledProviders = providers
        cfg.iconAppearance = self.iconAppearance
        cfg.menuBarDisplayMode = self.menuBarDisplayMode
        cfg.menuBarQuotaDisplayMode = self.menuBarQuotaDisplayMode
        cfg.useSystemProxy = self.useSystemProxy
        cfg.autoDiscoverProviders = false
        cfg.save(to: configURL)

        // Locate arkcli
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            let paths = envPath.split(separator: ":").map(String.init)
            var found = ""
            for p in paths {
                let candidate = (p as NSString).appendingPathComponent("arkcli")
                if FileManager.default.fileExists(atPath: candidate) {
                    found = candidate
                    break
                }
            }
            if found.isEmpty {
                let fallback = home.appendingPathComponent(".local/bin/arkcli").path
                if FileManager.default.fileExists(atPath: fallback) {
                    found = fallback
                }
            }
            self.arkcliPath = found
        } else {
            self.arkcliPath = home.appendingPathComponent(".local/bin/arkcli").path
        }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.observedPath && path.status == .satisfied { self.networkChanged() }
                self.observedPath = true
            }
        }
        pathMonitor.start(queue: .main)
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        proxyStore = SCDynamicStoreCreate(nil, "QuotaProxy" as CFString, { _, _, info in
            guard let info else { return }
            let service = Unmanaged<BalanceService>.fromOpaque(info).takeUnretainedValue()
            if service.useSystemProxy { service.networkChanged() }
        }, &context)
        if let proxyStore {
            SCDynamicStoreSetNotificationKeys(proxyStore, [SCDynamicStoreKeyCreateProxies(nil)] as CFArray, nil)
            SCDynamicStoreSetDispatchQueue(proxyStore, .main)
        }
        requestRefresh(force: true)
    }

    private func networkChanged() {
        if errorMessage != nil || isDataStale { requestRefresh() }
    }

    deinit {
        pathMonitor.cancel()
        if let proxyStore { SCDynamicStoreSetDispatchQueue(proxyStore, nil) }
        timer?.invalidate()
        refreshTask?.cancel()
    }

    func setProvider(_ p: Provider) {
        guard enabledProviders.contains(p) else { return }
        if provider == p {
            requestRefresh(force: true)
            return
        }
        var cfg = AppConfig.load(from: configURL)
        cfg.provider = p
        guard cfg.save(to: configURL) else { return }
        activate(p)
    }

    private func activate(_ p: Provider) {
        provider = p
        history.current = []
        credentialID = nil
        unchanged = 0
        lastReading = nil
        dsBalance = nil
        volcSummary = nil
        volcPlanSummary = nil
        codexSummary = nil
        lastCodexAccount = nil
        consecutiveFailures = 0
        externalSummary = nil
        doubaoSummary = nil
        antigravitySummary = nil
        localProviderPath = nil
        errorMessage = nil
        lastUpdated = nil
        requestRefresh(force: true)
    }

    static func normalizedRefreshInterval(_ value: Double?) -> TimeInterval {
        guard let value, value >= 5, value <= 86_400 else {
            return defaultRefreshInterval
        }
        return value
    }

    func setRefreshInterval(_ seconds: TimeInterval) {
        let normalized = Self.normalizedRefreshInterval(seconds)
        var cfg = AppConfig.load(from: configURL)
        cfg.refreshIntervalSeconds = normalized
        guard cfg.save(to: configURL) else { return }
        refreshIntervalSeconds = normalized
        unchanged = 0
        scheduleRefreshTimer()
        onUpdate?()
    }

    func setEnabledProviders(_ providers: [Provider]) {
        let available = Provider.queryableCases
        let unique = available.filter { providers.contains($0) }
        let selected = unique.isEmpty ? [.deepseek] : unique
        let switchProvider = !selected.contains(provider)
        var cfg = AppConfig.load(from: configURL)
        cfg.enabledProviders = selected
        guard cfg.save(to: configURL) else { return }
        enabledProviders = selected
        if switchProvider {
            setProvider(enabledProviders[0])
            return
        }
        onUpdate?()
        requestRefresh(force: true)
    }

    @discardableResult
    func discoverInstalledProviders() -> [LocalProviderDetection] {
        []
    }

    @discardableResult
    func saveDeepSeekAccount(name: String, apiKey: String) -> Bool {
        let account = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let old = AppConfig.load(from: configURL)
        var cfg = AppConfig.load(from: configURL)
        cfg.selectedDeepSeekAccount = name.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.apiKey = nil
        cfg.scales?[account] = nil
        guard cfg.save(to: configURL) else { return false }
        guard DeepSeekKeychain.save(account: account, apiKey: apiKey) else {
            old.save(to: configURL)
            return false
        }
        invalidateReading?(.deepseek)
        if provider == .deepseek { resetAccount() }
        onUpdate?()
        return true
    }

    func selectDeepSeekAccount(_ name: String) {
        guard DeepSeekKeychain.accounts().contains(name) else { return }
        var cfg = AppConfig.load(from: configURL)
        cfg.selectedDeepSeekAccount = name
        guard cfg.save(to: configURL) else { return }
        invalidateReading?(.deepseek)
        if provider == .deepseek { resetAccount() }
        onUpdate?()
    }

    @discardableResult
    func deleteDeepSeekAccount(_ name: String) -> Bool {
        let old = AppConfig.load(from: configURL)
        var cfg = AppConfig.load(from: configURL)
        cfg.scales?[name] = nil
        let remaining = DeepSeekKeychain.accounts().filter { $0 != name }
        if cfg.selectedDeepSeekAccount == name { cfg.selectedDeepSeekAccount = remaining.first }
        guard cfg.save(to: configURL) else { return false }
        guard DeepSeekKeychain.delete(account: name) else {
            old.save(to: configURL)
            return false
        }
        invalidateReading?(.deepseek)
        if provider == .deepseek { resetAccount() }
        onUpdate?()
        return true
    }

    private func resetAccount() {
        history.current = []
        dsBalance = nil
        dsScaleMax = nil
        externalSummary = nil
        volcSummary = nil
        volcPlanSummary = nil
        lastUpdated = nil
        lastReading = nil
        credentialID = nil
        errorMessage = nil
        unchanged = 0
        consecutiveFailures = 0
        requestRefresh(force: true)
    }

    @discardableResult
    func setProxyConfiguration(useSystem: Bool, manualProxy: String?) -> Bool {
        let trimmed = manualProxy?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedProxy = trimmed.isEmpty ? nil : ProxySettings.parse(trimmed)
        if !useSystem, !trimmed.isEmpty, parsedProxy == nil { return false }
        var cfg = AppConfig.load(from: configURL)
        cfg.useSystemProxy = useSystem
        cfg.codexProxy = parsedProxy == nil ? nil : trimmed
        guard cfg.save(to: configURL) else { return false }
        useSystemProxy = useSystem
        for p in enabledProviders where p != provider { invalidateReading?(p) }
        requestRefresh(force: true)
        onUpdate?()
        return true
    }

    func setIconAppearance(_ appearance: IconAppearance) {
        guard iconAppearance != appearance else { return }
        var cfg = AppConfig.load(from: configURL)
        cfg.iconAppearance = appearance
        guard cfg.save(to: configURL) else { return }
        iconAppearance = appearance
        onIconChange?()
        onUpdate?()
    }

    func setMenuBarDisplayMode(_ mode: MenuBarDisplayMode) {
        var cfg = AppConfig.load(from: configURL)
        cfg.menuBarDisplayMode = mode
        guard cfg.save(to: configURL) else { return }
        menuBarDisplayMode = mode
        onUpdate?()
    }

    func setMenuBarQuotaDisplayMode(_ mode: MenuBarQuotaDisplayMode) {
        var cfg = AppConfig.load(from: configURL)
        cfg.menuBarQuotaDisplayMode = mode
        guard cfg.save(to: configURL) else { return }
        menuBarQuotaDisplayMode = mode
        onUpdate?()
    }

    func setAdaptive(_ enabled: Bool) {
        var cfg = AppConfig.load(from: configURL)
        cfg.adaptive = enabled
        guard cfg.save(to: configURL) else { return }
        adaptive = enabled
        unchanged = 0
        scheduleRefreshTimer()
    }

    static func interval(base: Double, adaptive: Bool, unchanged: Int, failures: Int) -> Double {
        if failures > 0 { return max(base, min(300, 15 * pow(2.0, Double(min(5, failures))))) }
        guard adaptive else { return base }
        return max(base, unchanged >= 12 ? 300 : unchanged >= 6 ? 120 : unchanged >= 3 ? 60 : base)
    }

    private func scheduleRefreshTimer() {
        timer?.invalidate()
        guard !isRefreshing else { return }
        var delay = Self.interval(base: refreshIntervalSeconds, adaptive: adaptive,
                                  unchanged: unchanged, failures: consecutiveFailures)
        if adaptive, let summary = codexSummary {
            for reset in [summary.weeklyResetAt, summary.fiveHourResetAt].compactMap({ $0 }) where reset > Date() {
                delay = min(delay, reset.timeIntervalSinceNow + 1)
            }
        }
        if errorMessage == nil {
            for key in history.current {
                guard let track = history.archive.tracks[key], track.enabled, let end = track.latest?.reset else { continue }
                let seconds = end.timeIntervalSinceNow
                let advance = seconds - Double(track.lead * 60)
                if advance > 0 { delay = min(delay, advance + 1) }
                if seconds > 0 { delay = min(delay, seconds + 1) }
            }
        }
        if let until = nextAllowedRefresh, until > Date() { delay = max(1, until.timeIntervalSinceNow) }
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.requestRefresh()
        }
        timer?.tolerance = min(delay * 0.05, 10)
    }

    var apiKey: String {
        let cfg = AppConfig.load(from: configURL)
        if let account = cfg.selectedDeepSeekAccount,
           let key = DeepSeekKeychain.apiKey(account: account),
           !key.isEmpty {
            return key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var key = cfg.apiKey ?? ""
        if key.isEmpty {
            key = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"] ?? ""
        }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var codexProxy: String? {
        let cfg = AppConfig.load(from: configURL)
        return cfg.codexProxy
    }

    var selectedDeepSeekAccount: String? {
        AppConfig.load(from: configURL).selectedDeepSeekAccount
    }

    var deepSeekAccounts: [String] {
        DeepSeekKeychain.accounts()
    }

    var providersAvailableForDisplay: [Provider] {
        let cfg = AppConfig.load(from: configURL)
        return Provider.queryableCases.filter { Self.isConfiguredForDisplay($0, config: cfg) }
    }

    private static func isConfiguredForDisplay(_ provider: Provider, config: AppConfig) -> Bool {
        guard provider.supportsQuotaQuery else { return false }
        switch provider {
        case .claude, .kimi, .minimax, .openai, .openrouter, .siliconflow:
            return !(ProviderCredentialKeychain.apiKey(provider: provider) ?? "").isEmpty
        case .qwen:
            return !(ProviderCredentialKeychain.apiKey(provider: provider) ?? "").isEmpty
                && !(config.qwenWorkspaceID ?? "").isEmpty
        case .volcengine:
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            return (paths + [home + "/.local/bin"]).contains { FileManager.default.isExecutableFile(atPath: $0 + "/arkcli") }
        case .gemini:
            return config.geminiLoginConfirmed ?? false
        case .doubao:
            return ProviderDiscovery.scan().contains(where: { $0.provider == .doubao })
        case .zhipu:
            return ZhipuQuotaReader.hasChromeProfile
        case .antigravity:
            return AntigravityQuotaReader.isInstalled
        case .workbuddy:
            return WorkBuddyCreditReader.hasLocalSession
        case .qoder:
            return QoderCreditReader.hasLocalSession
        default:
            return true
        }
    }

    static func validWorkspace(_ input: String?) -> String? {
        guard let id = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              id.range(of: "^[A-Za-z0-9][A-Za-z0-9-]{0,62}$", options: .regularExpression) != nil,
              !id.hasSuffix("-") else { return nil }
        return id
    }

    func hasCredential(for provider: Provider) -> Bool {
        !(ProviderCredentialKeychain.apiKey(provider: provider) ?? "").isEmpty
    }

    @discardableResult
    func saveCredential(for provider: Provider, apiKey: String, workspaceID: String? = nil) -> Bool {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let old = AppConfig.load(from: configURL)
        if provider == .qwen {
            guard let workspace = Self.validWorkspace(workspaceID) else { return false }
            var cfg = old
            cfg.qwenWorkspaceID = workspace
            guard cfg.save(to: configURL) else { return false }
        }
        guard ProviderCredentialKeychain.save(provider: provider, apiKey: apiKey) else {
            if provider == .qwen { old.save(to: configURL) }
            return false
        }
        invalidateReading?(provider)
        if self.provider == provider { resetAccount() }
        onUpdate?()
        return true
    }

    @discardableResult
    func deleteCredential(for provider: Provider) -> Bool {
        let deleted = ProviderCredentialKeychain.delete(provider: provider)
        guard deleted else { return false }
        if provider == .qwen {
            var cfg = AppConfig.load(from: configURL)
            cfg.qwenWorkspaceID = nil
            cfg.save(to: configURL)
        }
        setEnabledProviders(enabledProviders.filter { $0 != provider })
        onUpdate?()
        return deleted
    }

    func setGeminiLoginConfirmed(_ confirmed: Bool) {
        var cfg = AppConfig.load(from: configURL)
        cfg.geminiLoginConfirmed = confirmed
        cfg.save(to: configURL)
        if !confirmed {
            setEnabledProviders(enabledProviders.filter { $0 != .gemini })
        } else {
            onUpdate?()
        }
    }

    var isGeminiLoginConfirmed: Bool {
        AppConfig.load(from: configURL).geminiLoginConfirmed ?? false
    }

    var qwenWorkspaceID: String? {
        AppConfig.load(from: configURL).qwenWorkspaceID
    }

    func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        if useSystemProxy,
           let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [AnyHashable: Any] {
            configuration.connectionProxyDictionary = settings
        } else if let proxyString = codexProxy,
                  !proxyString.isEmpty,
                  let proxy = ProxySettings.parse(proxyString) {
            configuration.connectionProxyDictionary = proxy.connectionProxyDictionary
        }
        return configuration
    }

    private func configuredURLSession() -> URLSession {
        URLSession(configuration: sessionConfiguration())
    }

    func refresh() { requestRefresh(force: true) }

    func refreshIfStale() {
        guard !isRefreshing else { return }
        guard lastUpdated == nil || errorMessage != nil || isDataStale || adaptive else { return }
        requestRefresh()
    }

    static func shouldStartRefresh(isRefreshing: Bool, force: Bool) -> Bool {
        !isRefreshing || force
    }

    static func shouldApplyFetchResult(
        requestedProvider: Provider,
        currentProvider: Provider,
        generation: Int,
        currentGeneration: Int
    ) -> Bool {
        requestedProvider == currentProvider && generation == currentGeneration
    }

    private func requestRefresh(force: Bool = false) {
        guard Self.shouldStartRefresh(isRefreshing: isRefreshing, force: force) else { return }
        timer?.invalidate()
        if force { refreshTask?.cancel(); unchanged = 0 }

        refreshGeneration += 1
        let generation = refreshGeneration
        let requestedProvider = provider
        measured = []
        isRefreshing = true
        lastAttempted = Date()
        onUpdate?()

        refreshTask = Task { [weak self] in
            guard let self else { return }
            await FetchContext.$provider.withValue(requestedProvider) {
                await FetchContext.$generation.withValue(generation) {
                    await self.fetch(requestedProvider)
                }
            }
            await MainActor.run {
                guard Self.shouldApplyFetchResult(
                    requestedProvider: requestedProvider,
                    currentProvider: self.provider,
                    generation: generation,
                    currentGeneration: self.refreshGeneration
                ) else { return }
                if self.errorMessage != nil && !self.showingCachedReading { self.lastUpdated = nil }
                self.isRefreshing = false
                self.consecutiveFailures = self.errorMessage == nil ? 0 : self.consecutiveFailures + 1
                let reading = self.currentSummaryRows.map { $0.1 }.joined(separator: "|")
                self.unchanged = self.errorMessage == nil && self.lastReading == reading ? self.unchanged + 1 : 0
                self.lastReading = self.errorMessage == nil ? reading : nil
                if self.secondary { self.onUpdate?(); return }
                if self.errorMessage != nil { self.history.current = [] }
                if self.errorMessage == nil, let date = self.lastUpdated {
                    self.recordUsage(at: date)
                }
                self.scheduleRefreshTimer()
                self.onUpdate?()
            }
        }
    }

    var balanceTrackID: String? {
        guard provider == .deepseek, let balance = dsBalance, !accountTag.isEmpty else { return nil }
        let account = accountTag + (selectedDeepSeekAccount ?? "")
        let unit = balance.currency == "USD" ? "USD" : "CNY"
        return UsageHistory.identity("deepseek|" + account + "|余额|" + unit)
    }

    func recordUsage(at date: Date) {
        var account = accountTag
        var metrics = measured
        func add(_ name: String, _ value: Double?, _ reset: Date?) {
            if let value { metrics.append(UsageMetric(name, "%", value, reset: reset)) }
        }
        switch provider {
        case .codex:
            guard let id = lastCodexAccount, let summary = codexSummary else { history.invalidate(provider.rawValue); return }
            account = id
            add("5 小时", summary.fiveHourRemaining, summary.fiveHourResetAt)
            add("每周", summary.weeklyRemaining, summary.weeklyResetAt)
        case .deepseek:
            account += selectedDeepSeekAccount ?? ""
            if let balance = dsBalance, let amount = Double(balance.totalBalance) {
                metrics = [UsageMetric("余额", balance.currency == "USD" ? "USD" : "CNY", amount)]
            }
        case .doubao:
            add("5 小时", doubaoSummary?.currentPeriodRemaining, doubaoSummary?.shortReset)
            add("近 7 天", doubaoSummary?.lastSevenDaysRemaining, doubaoSummary?.weekReset)
        case .antigravity:
            guard let summary = antigravitySummary, let email = summary.userEmail, !email.isEmpty else {
                history.invalidate(provider.rawValue); if !secondary { history.current = [] }
                return
            }
            account = email
            add("Gemini 5 小时", summary.geminiFiveHourRemaining, summary.geminiFiveHourResetAt)
            add("Gemini 每周", summary.geminiWeeklyRemaining, summary.geminiWeeklyResetAt)
            add("Claude/GPT 5 小时", summary.claudeFiveHourRemaining, summary.claudeFiveHourResetAt)
            add("Claude/GPT 每周", summary.claudeWeeklyRemaining, summary.claudeWeeklyResetAt)
        case .volcengine:
            guard let tag = volcProfileTag else { history.invalidate(provider.rawValue); if !secondary { history.current = [] }; return }
            account = tag
            for period in volcPlanSummary?.primaryItem?.periods ?? [] {
                let labels = ["weekly":"每周", "5h":"5 小时", "monthly":"每月", "session":"会话"]
                if let label = labels[period.label] {
                    add(label, period.remainingPercent, period.resetAt.flatMap { ISO8601DateFormatter().date(from:$0) })
                }
            }
            if let free = volcSummary { metrics.append(UsageMetric("免费额度", "Token", free.totalRemaining, capacity: free.totalQuota)) }
        default: break
        }
        history.record(provider:provider, account:account, metrics:metrics, now:date, primary:!secondary)
    }

    private var volcProfileTag: String?

    // MARK: - Fetch dispatcher

    private func fetch(_ requestedProvider: Provider) async {
        switch requestedProvider {
        case .deepseek: await fetchDeepSeek()
        case .volcengine: await fetchVolcengine()
        case .codex: await fetchCodex()
        case .kimi: await fetchKimi()
        case .qwen: await fetchQwen()
        case .minimax: await fetchMiniMax()
        case .claude: await fetchClaude()
        case .openai: await fetchOpenAI()
        case .openrouter: await fetchOpenRouter()
        case .siliconflow: await fetchSiliconFlow()
        case .doubao: await fetchDoubao()
        case .zhipu: await fetchZhipu()
        case .antigravity: await fetchAntigravity()
        case .workbuddy: await fetchWorkBuddy()
        case .qoder: await fetchQoder()
        case .gemini:
            await setState {
                self.externalSummary = ExternalQuotaSummary(
                    menuBarTitle: "网页登录",
                    rows: [("查询方式", "登录 Google AI Studio → Usage / Billing")]
                )
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
        case .wenxin, .hunyuan:
            await fetchLocalProvider()
        }
    }

    private func fetchAntigravity() async {
        do {
            let summary = try await AntigravityQuotaReader.fetch()
            await setState {
                self.antigravitySummary = summary
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
            log("Antigravity ok: 5h=\(summary.primaryFiveHourRemaining ?? -1)% weekly=\(summary.primaryWeeklyRemaining ?? -1)%")
        } catch {
            let msg = Self.message(for: error)
            await setState {
                self.antigravitySummary = nil
                self.errorMessage = msg
            }
            log("Antigravity error: " + msg)
        }
    }

    private func fetchZhipu() async {
        do {
            let summary = try await ZhipuQuotaReader.fetch(send: sessionQuery)
            await setState {
                let expiry = summary.effectivePackages.compactMap { $0.expirationTime.flatMap(ZhipuQuotaSummary.parseDate) }.filter { $0 > Date() }.min()
                if summary.tokenTotal > 0 {
                    self.measured = [UsageMetric("Token 包合计", "Token", summary.tokenAvailable, expiry: expiry, capacity: summary.tokenTotal)]
                }
                if let balance = summary.financeBalance {
                    self.measured.append(UsageMetric("账户余额","CNY",balance.availableBalance))
                }
                let times = summary.effectivePackages.filter { $0.consumeType.uppercased() == "TIMES" }
                if !times.isEmpty {
                    self.measured.append(UsageMetric("次数包合计","次",times.reduce(0) { $0 + $1.available },
                                                    expiry:expiry,capacity:times.reduce(0) { $0 + $1.total }))
                }
                self.externalSummary = ExternalQuotaSummary(
                    menuBarTitle: summary.menuBarTitle,
                    rows: summary.rows,
                    fractionRemaining: summary.fractionRemaining
                )
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
        } catch { await setExternalError(.zhipu, error) }
    }

    private func fetchWorkBuddy() async {
        do {
            let summary = try await WorkBuddyCreditReader.fetch(send: sessionQuery)
            await setState {
                self.measured = [UsageMetric("剩余积分", "积分", summary.remainingCredits, capacity: summary.totalCredits)]
                self.externalSummary = ExternalQuotaSummary(
                    menuBarTitle: summary.menuBarTitle,
                    rows: summary.rows,
                    fractionRemaining: summary.fractionRemaining
                )
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
            log("WorkBuddy ok: remaining=\(summary.remainingCredits)/\(summary.totalCredits) packages=\(summary.packages.count)")
        } catch { await setExternalError(.workbuddy, error) }
    }

    private func fetchQoder() async {
        do {
            let summary = try await QoderCreditReader.fetch(send: sessionQuery)
            await setState {
                if !summary.isEnterprise && !summary.buckets.isEmpty {
                    self.measured = [UsageMetric("剩余积分", "积分", summary.isQuotaExceeded ? 0 : summary.remainingCredits,
                        reset: summary.renewsAt, expiry: summary.buckets.compactMap { $0.expiresAt }.filter { $0 > Date() }.min(), capacity: summary.totalCredits)]
                }
                self.externalSummary = ExternalQuotaSummary(
                    menuBarTitle: summary.menuBarTitle,
                    rows: summary.rows,
                    fractionRemaining: summary.fractionRemaining
                )
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
            log("Qoder ok: remaining=\(summary.remainingCredits)/\(summary.totalCredits) buckets=\(summary.buckets.count)")
        } catch { await setExternalError(.qoder, error) }
    }

    private func fetchDoubao() async {
        do {
            let summary = try await DoubaoQuotaReader.fetch(send: sessionQuery)
            await setState {
                self.doubaoSummary = summary
                self.localProviderPath = ProviderDiscovery.scan()
                    .first(where: { $0.provider == .doubao })?.path
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
        } catch { await setExternalError(.doubao, error) }
    }

    private func fetchLocalProvider() async {
        let detection = ProviderDiscovery.scan().first(where: { $0.provider == provider })
        await setState {
            self.localProviderPath = detection?.path
            self.errorMessage = nil
            self.lastUpdated = Date()
        }
    }

    // MARK: - DeepSeek fetch

    private func fetchDeepSeek() async {
        let account = selectedDeepSeekAccount ?? ""
        let key = apiKey
        guard !key.isEmpty else {
            await setState { self.dsBalance = nil; self.lastUpdated = nil; self.errorMessage = "未配置 API Key，请在设置的“账号”中添加" }
            log("DS: no api key")
            return
        }

        guard let url = URL(string: "https://api.deepseek.com/user/balance") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15

        do {
            let (data, _) = try await performRequest(req)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let decoded = try decoder.decode(DSBalanceResponse.self, from: data)
            guard let info = decoded.balanceInfos.first, let current = Double(info.totalBalance),
                  current.isFinite else { throw queryError("未返回有效余额") }
            await setState {
                var cfg = AppConfig.load(from: self.configURL)
                guard (cfg.selectedDeepSeekAccount ?? "") == account else { return }
                let prior = cfg.scales?[account]
                let peak = Self.updatedDeepSeekScale(current: current, previous: prior?.previous, scaleMax: prior?.peak)
                if !self.secondary && (prior?.previous != current || prior?.peak != peak) {
                    if cfg.scales == nil { cfg.scales = [:] }
                    cfg.scales?[account] = .init(previous: current, peak: peak)
                    cfg.save(to: self.configURL)
                }
                self.dsBalance = info
                self.dsIsAvailable = decoded.isAvailable
                self.dsScaleMax = peak
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
        } catch {
            let msg = Self.message(for: error)
            await setState {
                if !Self.canKeepReading(error) {
                    self.dsBalance = nil
                    self.lastUpdated = nil
                }
                self.errorMessage = msg
                self.nextAllowedRefresh = (error as? HTTPFailure)?.retryAt
            }
            log("DS error " + msg)
        }
    }

    // MARK: - Volcengine fetch

    private func runArkcli(arguments: [String], skill: String) async throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arkcliPath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        env["ARKCLI_CALLER_TYPE"] = "ai_agent"
        env["ARKCLI_CALLER_NAME"] = "balance_menubar"
        env["ARKCLI_SKILL_NAME"] = skill
        process.environment = env

        return try await Self.runCommand(process, timeout: skill == "arkcli-auth" ? 180 : 20)
    }

    func loadVolcProfiles(completion: @escaping (Result<VolcProfileList, Error>) -> Void) {
        Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self else { return }
            let result: Result<VolcProfileList, Error>
            do {
                let data = try await self.runArkcli(
                    arguments: ["profile", "list", "--format", "json"],
                    skill: "arkcli-profile"
                )
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                result = .success(try decoder.decode(VolcProfileList.self, from: data))
            } catch {
                result = .failure(error)
            }
            completion(result)
        }
    }

    func switchVolcProfile(_ name: String, completion: @escaping (Result<Void, Error>) -> Void) {
        Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self else { return }
            let result: Result<Void, Error>
            do {
                _ = try await self.runArkcli(
                    arguments: ["profile", "use", name, "--format", "json"],
                    skill: "arkcli-profile"
                )
                result = .success(())
            } catch {
                result = .failure(error)
            }
            completion(result)
            if case .success = result { self.invalidateReading?(.volcengine) }
            if case .success = result, self.provider == .volcengine {
                self.volcProfileTag = nil
                self.resetAccount()
            }
        }
    }

    func loginVolc(completion: @escaping (Result<Void, Error>) -> Void) {
        Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self else { return }
            let result: Result<Void, Error>
            do {
                _ = try await self.runArkcli(
                    arguments: ["auth", "login", "volc-sso"],
                    skill: "arkcli-auth"
                )
                result = .success(())
            } catch {
                result = .failure(error)
            }
            completion(result)
            if case .success = result { self.invalidateReading?(.volcengine) }
            if case .success = result, self.provider == .volcengine {
                self.volcProfileTag = nil
                self.resetAccount()
            }
        }
    }

    private func fetchVolcengine() async {
        guard !arkcliPath.isEmpty, FileManager.default.fileExists(atPath: arkcliPath) else {
            await setState { self.errorMessage = "未找到 arkcli，请先安装：npm i -g @volcengine/ark-cli" }
            log("Volc: arkcli not found")
            return
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if await MainActor.run(body: { self.volcProfileTag == nil }),
           let data = try? await runArkcli(arguments: ["profile", "list", "--format", "json"], skill: "arkcli-profile"),
           let profiles = try? decoder.decode(VolcProfileList.self, from: data),
           let name = profiles.defaultProfile ?? profiles.profiles.first(where: { $0.isDefault == true })?.name {
            await setState { self.volcProfileTag = UsageHistory.identity(name) }
        }
        var planSummary: VolcPlanSummary?

        do {
            let data = try await runArkcli(
                arguments: ["usage", "plan", "--format", "json"],
                skill: "arkcli-usage"
            )
            let response = try decoder.decode(VolcPlanResponse.self, from: data)
            let subscribed = response.items.filter { $0.subscribed && !$0.periods.isEmpty }
            if !subscribed.isEmpty { planSummary = VolcPlanSummary(items: subscribed) }
        } catch {
            guard !Task.isCancelled else { return }
            log("Volc plan unavailable: " + Self.message(for: error))
        }

        do {
            var items: [VolcModelItem] = []
            var page = 1
            while true {
                let data = try await runArkcli(
                    arguments: ["usage", "balance", "--type", "free-quota", "--page-size", "20",
                                "--page-number", String(page), "--format", "json"], skill: "arkcli-usage")
                let quota = try decoder.decode(VolcFreeQuota.self, from: data)
                guard (quota.pageNumber ?? page) == page else { throw queryError("免费额度分页异常") }
                items += quota.items
                if let total = quota.totalCount {
                    if items.count >= total { break }
                } else if quota.items.count < 20 { break }
                guard !quota.items.isEmpty, page < 50 else { throw queryError("免费额度列表不完整") }
                page += 1
            }

            var totalRemaining = 0.0
            var totalQuota = 0.0
            var modelsWithQuota = 0
            for item in items {
                let rem = item.remaining
                let tot = item.total
                totalRemaining += rem
                totalQuota += tot
                if rem > 0 { modelsWithQuota += 1 }
            }

            // state=Unavailable 只代表当前不可推理，不代表免费额度行无效。
            let sorted = items.sorted { $0.remaining > $1.remaining }
            let topModels = Array(sorted.prefix(8))

            let summary = VolcSummary(
                totalRemaining: totalRemaining,
                totalQuota: totalQuota,
                modelsWithQuota: modelsWithQuota,
                totalModels: items.count,
                topModels: topModels,
                lastUpdated: Date()
            )

            await setState {
                self.volcSummary = summary
                self.volcPlanSummary = planSummary
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
            let planCount = planSummary?.items.count ?? 0
            log("Volc ok: plans=\(planCount), totalRemaining=\(totalRemaining), modelsWithQuota=\(modelsWithQuota)/\(items.count)")
        } catch {
            let msg = Self.message(for: error)
            if let planSummary {
                await setState {
                    self.volcPlanSummary = planSummary
                    self.volcSummary = nil
                    self.errorMessage = nil
                    self.lastUpdated = Date()
                }
                log("Volc plan ok, free quota unavailable: " + msg.prefix(200))
                return
            }
            await setState {
                self.volcPlanSummary = nil
                self.volcSummary = nil
                self.lastUpdated = nil
                self.errorMessage = msg
            }
            log("Volc error: " + msg)
        }
    }

    // MARK: - Codex fetch

    private func clearCodexReading() {
        codexSummary = nil
        lastCodexAccount = nil
        lastUpdated = nil
    }

    static func mayReuseCodexReading(error: Error, previousAccount: String?, account: String) -> Bool {
        guard previousAccount == account, !account.isEmpty else { return false }
        return isTransientNetworkError(error) || (error as? HTTPFailure)?.retryable == true
    }

    private func fetchCodex() async {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let authURL = home.appendingPathComponent(".codex").appendingPathComponent("auth.json")

        guard let authData = try? Data(contentsOf: authURL),
              let authObj = try? JSONSerialization.jsonObject(with: authData) as? [String: Any],
              let tokens = authObj["tokens"] as? [String: Any],
              let accessToken = tokens["access_token"] as? String,
              let accountId = tokens["account_id"] as? String, !accountId.isEmpty, !accessToken.isEmpty else {
            await setState {
                self.clearCodexReading()
                self.errorMessage = "未找到 Codex 登录凭证 (~/.codex/auth.json)"
            }
            log("Codex: no auth")
            return
        }

        if await MainActor.run(body: { self.lastCodexAccount != nil && self.lastCodexAccount != accountId }) {
            await setState {
                self.clearCodexReading()
                self.errorMessage = nil
            }
        }
        guard let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        req.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        req.setValue("https://chatgpt.com", forHTTPHeaderField: "Origin")
        req.setValue("https://chatgpt.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 20

        do {
            let (data, _) = try await Self.requestWithRetry(cooldowns: cooldowns, scope: accountId) { attempt in
                if attempt > 0 { self.log("Codex retry #"+String(attempt)) }
                let session = await self.codexConnection.session(for: accountId,
                    configuration: self.sessionConfiguration(), reconnect: attempt > 0)
                return try await session.data(for: req)
            }

            let summary = try CodexSummary.parse(data)

            await setState {
                self.lastCodexAccount = accountId
                self.codexSummary = summary
                self.errorMessage = nil
                self.lastUpdated = Date()
            }
            log("Codex ok: plan=\(summary.planType) weekly=\(summary.weeklyRemaining ?? -1)% 5h=\(summary.fiveHourRemaining ?? -1)%")
        } catch {
            guard !Task.isCancelled else { return }
            let msg = Self.message(for: error)
            await setState {
                if !Self.mayReuseCodexReading(error: error, previousAccount: self.lastCodexAccount, account: accountId) {
                    self.clearCodexReading()
                }
                self.errorMessage = msg
                self.nextAllowedRefresh = (error as? HTTPFailure)?.retryAt
            }
            log("Codex error: " + msg)
        }
    }

    // MARK: - API-key providers

    func credential(for provider: Provider) async -> String? {
        let key = ProviderCredentialKeychain.apiKey(provider: provider)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            await setState {
                self.externalSummary = nil
                self.errorMessage = "尚未配置 \(provider.displayName) 凭证，请在设置的“账号”中添加"
            }
            return nil
        }
        return key
    }

    func reportMissingWorkspace() async {
        await setState { self.errorMessage = "尚未配置通义千问 Workspace ID" }
    }

    func performRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await query(request, passClientErrors: false)
    }

    private func sessionQuery(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await query(request, passClientErrors: true)
    }

    private func query(_ request: URLRequest, passClientErrors: Bool) async throws -> (Data, HTTPURLResponse) {
        let key = request.value(forHTTPHeaderField: "Authorization")
            ?? request.value(forHTTPHeaderField: "x-api-key")
            ?? request.value(forHTTPHeaderField: "Cookie") ?? ""
        // Ephemeral identity only. Never retain credentials in the cooldown table.
        let identity = key.hashValue
        await MainActor.run {
            guard FetchContext.generation == self.refreshGeneration else { return }
            if self.credentialID != identity {
                self.externalSummary = nil
                self.doubaoSummary = nil
                self.dsBalance = nil
                self.lastUpdated = nil
                self.credentialID = identity
                self.accountTag = UsageHistory.identity(key)
            }
        }
        let scope = (FetchContext.provider?.rawValue ?? "api") + "/" + String(key.hashValue)
        return try await Self.requestWithRetry(cooldowns: cooldowns, scope: scope, passClientErrors: passClientErrors) { _ in
            try await self.configuredURLSession().data(for: request)
        }
    }

    func queryError(_ message: String) -> Error {
        NSError(domain: "APIQuotaDashboard.Query", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func setExternalSummary(
        title: String,
        rows: [(String, String)],
        fractionRemaining: Double? = nil,
        metric: UsageMetric? = nil
    ) async {
        await setState {
            self.measured = metric.map { [$0] } ?? []
            self.externalSummary = ExternalQuotaSummary(
                menuBarTitle: title,
                rows: rows,
                fractionRemaining: fractionRemaining
            )
            self.errorMessage = nil
            self.lastUpdated = Date()
        }
    }

    static func canKeepReading(_ error: Error) -> Bool {
        isTransientNetworkError(error) || (error as? HTTPFailure)?.retryable == true
    }

    func setExternalError(_ provider: Provider, _ error: Error) async {
        let safeMessage = Self.message(for: error)
        await setState {
            if !Self.canKeepReading(error) {
                self.doubaoSummary = nil
                self.externalSummary = nil
                self.lastUpdated = nil
            }
            self.errorMessage = safeMessage
            self.nextAllowedRefresh = (error as? HTTPFailure)?.retryAt
        }
        log("\(provider.displayName) error: " + safeMessage)
    }

    private func setState(_ body: @escaping () -> Void) async {
        let requestedProvider = FetchContext.provider
        let generation = FetchContext.generation
        await MainActor.run {
            if let requestedProvider, let generation {
                guard Self.shouldApplyFetchResult(
                    requestedProvider: requestedProvider,
                    currentProvider: self.provider,
                    generation: generation,
                    currentGeneration: self.refreshGeneration
                ) else { return }
            }
            body()
            self.onUpdate?()
        }
    }

    private func log(_ msg: String) {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let f = configDir.appendingPathComponent("app.log")
        rotateLogIfNeeded(at: f)
        let line = "[" + ISO8601DateFormatter().string(from: Date()) + "] "
            + Self.sanitizedErrorMessage(msg) + "\n"
        if let h = try? FileHandle(forWritingTo: f) {
            h.seekToEndOfFile()
            if let d = line.data(using: .utf8) { h.write(d) }
            try? h.close()
        } else {
            try? line.write(to: f, atomically: true, encoding: .utf8)
        }
    }

    private func rotateLogIfNeeded(at url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.uint64Value >= Self.maximumLogSize else { return }
        let archived = url.deletingLastPathComponent().appendingPathComponent("app.log.1")
        try? FileManager.default.removeItem(at: archived)
        try? FileManager.default.moveItem(at: url, to: archived)
    }
}
