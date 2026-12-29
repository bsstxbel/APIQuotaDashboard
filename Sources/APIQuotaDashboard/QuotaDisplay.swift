import AppKit

extension BalanceService {
    // MARK: - Computed display properties

    var menuBarTitle: String {
        switch provider {
        case .deepseek:
            if let b = dsBalance { return b.totalBalance }
            if errorMessage != nil { return "!" }
            return "…"
        case .volcengine:
            if let pct = volcPlanSummary?.primaryPeriod?.remainingPercent {
                return String(format: "%.0f%%", pct)
            }
            if let s = volcSummary { return formatTokens(s.totalRemaining) }
            if errorMessage != nil { return "!" }
            return "…"
        case .codex:
            if let s = codexSummary, let pct = s.weeklyRemaining {
                return String(format: "%.0f%%", pct)
            }
            if errorMessage != nil { return "!" }
            return "…"
        case .claude, .kimi, .qwen, .minimax, .openai, .openrouter, .siliconflow, .zhipu, .workbuddy, .qoder:
            if let summary = externalSummary { return summary.menuBarTitle }
            if errorMessage != nil { return "!" }
            return "…"
        case .gemini:
            return "网页登录"
        case .doubao:
            if let summary = doubaoSummary { return summary.menuBarTitle }
            if errorMessage != nil { return "!" }
            return "…"
        case .antigravity:
            if let summary = antigravitySummary { return summary.menuBarTitle }
            if errorMessage != nil { return "!" }
            return "…"
        case .wenxin, .hunyuan:
            return localProviderPath == nil ? "未找到" : "已安装"
        }
    }

    static func quotaLineValues(
        total: String?,
        fiveHour: String?,
        mode: MenuBarQuotaDisplayMode
    ) -> [String] {
        switch mode {
        case .fiveHourOnly:
            return [fiveHour ?? total].compactMap { $0 }
        case .totalOnly:
            return [total ?? fiveHour].compactMap { $0 }
        case .all:
            return [total, fiveHour].compactMap { $0 }
        }
    }

    var quotaDisplayLines: [MenuBarDisplayLine] {
        var total: MenuBarDisplayLine?
        var fiveHour: MenuBarDisplayLine?

        switch provider {
        case .codex:
            total = codexSummary?.weeklyRemaining.map {
                MenuBarDisplayLine(text: String(format: "%.0f%%", $0), percentage: $0)
            }
            fiveHour = codexSummary?.fiveHourRemaining.map {
                MenuBarDisplayLine(text: String(format: "%.0f%%", $0), percentage: $0)
            }
        case .volcengine:
            let periods = volcPlanSummary?.primaryItem?.periods ?? []
            let totalPeriod = periods.first(where: { $0.label == "weekly" })
                ?? periods.first(where: { $0.label == "monthly" })
                ?? periods.first(where: { $0.label == "session" })
                ?? periods.first(where: { $0.label != "5h" })
            total = totalPeriod?.remainingPercent.map {
                MenuBarDisplayLine(text: String(format: "%.0f%%", $0), percentage: $0)
            } ?? volcSummary.map {
                MenuBarDisplayLine(text: formatTokens($0.totalRemaining), percentage: nil)
            }
            fiveHour = periods.first(where: { $0.label == "5h" })?.remainingPercent
                .map { MenuBarDisplayLine(text: String(format: "%.0f%%", $0), percentage: $0) }
        case .doubao:
            total = doubaoSummary.map {
                MenuBarDisplayLine(text: $0.lastSevenDays, percentage: $0.lastSevenDaysRemaining)
            }
            fiveHour = doubaoSummary.map {
                MenuBarDisplayLine(text: $0.currentPeriod, percentage: $0.currentPeriodRemaining)
            }
        case .antigravity:
            total = antigravitySummary?.primaryWeeklyRemaining.map {
                MenuBarDisplayLine(text: String(format: "%.0f%%", $0), percentage: $0)
            }
            fiveHour = antigravitySummary?.primaryFiveHourRemaining.map {
                MenuBarDisplayLine(text: String(format: "%.0f%%", $0), percentage: $0)
            }
        default:
            total = MenuBarDisplayLine(text: menuBarTitle, percentage: nil)
            fiveHour = nil
        }

        if total?.percentage != nil {
            total?.period = provider == .volcengine ? "订阅" : "周"
        }
        fiveHour?.period = "5h"
        switch menuBarQuotaDisplayMode {
        case .fiveHourOnly:
            return [fiveHour ?? total].compactMap { $0 }
        case .totalOnly:
            return [total ?? fiveHour].compactMap { $0 }
        case .all:
            return [total, fiveHour].compactMap { $0 }
        }
    }

    var hasFiveHourQuota: Bool {
        BalanceService.hasFiveHourQuota(
            provider: provider,
            codexSummary: codexSummary,
            volcPlanSummary: volcPlanSummary,
            doubaoSummary: doubaoSummary,
            antigravitySummary: antigravitySummary
        )
    }

    static func hasFiveHourQuota(
        provider: Provider,
        codexSummary: CodexSummary?,
        volcPlanSummary: VolcPlanSummary?,
        doubaoSummary: DoubaoQuotaSummary? = nil,
        antigravitySummary: AntigravityQuotaSummary? = nil
    ) -> Bool {
        switch provider {
        case .codex:
            return codexSummary?.fiveHourRemaining != nil || codexSummary?.fiveHourResetAt != nil
        case .volcengine:
            return volcPlanSummary?.primaryItem?.periods.contains(where: { $0.label == "5h" }) == true
        case .doubao:
            return doubaoSummary != nil
        case .antigravity:
            return antigravitySummary?.primaryFiveHourRemaining != nil || antigravitySummary?.primaryFiveHourResetAt != nil
        default:
            return false
        }
    }

    var showingCachedReading: Bool {
        guard errorMessage != nil, lastUpdated != nil else { return false }
        return codexSummary != nil || dsBalance != nil || externalSummary != nil || doubaoSummary != nil
    }

    var showingLastCodexReading: Bool {
        provider == .codex && errorMessage != nil && codexSummary != nil && lastUpdated != nil
    }

    static func cachedReadingIsStale(updated: Date, now: Date, resetDates: [Date?]) -> Bool {
        now.timeIntervalSince(updated) >= 60 ||
            resetDates.compactMap { $0 }.contains { $0 > updated && $0 <= now }
    }

    var isDataStale: Bool {
        guard let lastUpdated else { return false }
        if showingCachedReading {
            return Self.cachedReadingIsStale(updated: lastUpdated, now: Date(),
                resetDates: [codexSummary?.weeklyResetAt, codexSummary?.fiveHourResetAt])
        }
        let staleAge = max(Self.staleMinimumAge, refreshIntervalSeconds * 2.5)
        return Date().timeIntervalSince(lastUpdated) > staleAge
    }

    var freshnessDescription: String {
        if let errorMessage, let nextAllowedRefresh, nextAllowedRefresh > Date() {
            return (lastUpdated == nil ? "" : "上次读数 · ") + errorMessage
        }
        if showingCachedReading, let lastUpdated, let errorMessage {
            let status = isDataStale ? "数据已过期" : "上次读数"
            return status + " · " + Self.relativeAgeDescription(since: lastUpdated)
                + " · " + (isRefreshing ? "正在重试" : errorMessage)
        }
        if isRefreshing {
            guard let lastUpdated else { return "正在首次刷新…" }
            return "正在刷新 · 上次" + Self.relativeAgeDescription(since: lastUpdated)
        }
        guard let lastUpdated else {
            return errorMessage == nil ? "尚未完成刷新" : "刷新失败"
        }
        let age = Self.relativeAgeDescription(since: lastUpdated)
        return isDataStale ? "⚠ 数据可能已过期 · " + age : "更新于" + age
    }

    static func relativeAgeDescription(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case 0..<5: return "刚刚"
        case 5..<60: return "\(seconds) 秒前"
        case 60..<3_600: return "\(seconds / 60) 分钟前"
        case 3_600..<86_400: return "\(seconds / 3_600) 小时前"
        default: return "\(seconds / 86_400) 天前"
        }
    }

    var currentSummaryRows: [(String, String)] {
        switch provider {
        case .deepseek:
            guard let balance = dsBalance else { return [] }
            let currency = symbol(for: balance.currency)
            return [
                ("总余额", currency + balance.totalBalance),
                ("充值余额", currency + balance.toppedUpBalance),
                ("赠送余额", currency + balance.grantedBalance)
            ]
        case .volcengine:
            if let period = volcPlanSummary?.primaryPeriod,
               let remaining = period.remainingPercent {
                return [("订阅剩余", String(format: "%.0f%%", remaining))]
            }
            guard let summary = volcSummary else { return [] }
            return [
                ("剩余总额度", formatTokens(summary.totalRemaining) + " tokens"),
                ("有额度模型", "\(summary.modelsWithQuota) / \(summary.totalModels) 个")
            ]
        case .codex:
            guard let summary = codexSummary else { return [] }
            return [
                ("每周剩余", summary.weeklyRemaining.map { String(format: "%.0f%%", $0) } ?? "未知"),
                ("5 小时剩余", summary.fiveHourRemaining.map { String(format: "%.0f%%", $0) } ?? "未知")
            ]
        case .claude, .gemini, .kimi, .qwen, .minimax, .openai, .openrouter, .siliconflow, .zhipu, .workbuddy, .qoder:
            return externalSummary?.rows ?? []
        case .doubao:
            return doubaoSummary?.rows ?? []
        case .antigravity:
            return antigravitySummary?.rows ?? []
        case .wenxin, .hunyuan:
            return [("本机状态", localProviderPath == nil ? "未检测到" : "已安装")]
        }
    }

    var currentSummaryText: String {
        let displayed = quotaDisplayLines.map { $0.period + $0.text }.joined(separator: " · ")
        var lines = [provider.displayName, "菜单栏：" + (displayed.isEmpty ? menuBarTitle : displayed)]
        lines.append(contentsOf: currentSummaryRows.map { "\($0.0)：\($0.1)" })
        if let errorMessage { lines.append("状态：" + Self.sanitizedErrorMessage(errorMessage)) }
        lines.append(freshnessDescription)
        return lines.joined(separator: "\n")
    }

    var diagnosticReport: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发构建"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        let credentialState: String
        if provider == .deepseek {
            credentialState = apiKey.isEmpty ? "未配置" : "已配置"
        } else if provider.requiresAccountSetupForDisplay && provider != .gemini {
            credentialState = hasCredential(for: provider) ? "已配置" : "未配置"
        } else {
            credentialState = "不适用"
        }
        return [
            "余刻 \(version) (\(build))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "提供方：\(provider.displayName)",
            "刷新：\(isRefreshing ? "进行中" : "空闲")，间隔 \(Int(refreshIntervalSeconds)) 秒",
            "连续失败：\(consecutiveFailures)",
            "凭证：\(credentialState)（不包含密钥内容）",
            "代理：\(useSystemProxy ? "系统" : (codexProxy == nil ? "直连" : "手动"))",
            "数据：\(freshnessDescription)",
            "最近错误：\(errorMessage.map(Self.sanitizedErrorMessage) ?? "无")"
        ].joined(separator: "\n")
    }

    // MARK: - Discrete quota colors (red → green, exactly 10 steps)

    static func tenStepIndex(value: Double, max: Double) -> Int {
        guard max > 0 else { return 0 }
        return QuotaPalette.band(value / max * 100)
    }

    static func tenStepColor(value: Double, max: Double) -> NSColor {
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return QuotaPalette(dark: dark).tint(max > 0 ? value / max * 100 : 0)
    }

    static func updatedDeepSeekScale(current: Double, previous: Double?, scaleMax: Double?) -> Double? {
        guard current > 0 else { return scaleMax }
        if previous == nil || current > (previous ?? current) + 0.0001 || (scaleMax ?? 0) <= 0 {
            return current
        }
        return scaleMax
    }

    /// DeepSeek: 余额增加时以新余额重设十档基准，随后随消耗逐档由绿转红。
    var dsColor: NSColor {
        guard errorMessage == nil, let b = dsBalance, let v = Double(b.totalBalance) else { return .secondaryLabelColor }
        guard let scaleMax = dsScaleMax, scaleMax > 0 else { return .systemRed }
        return BalanceService.tenStepColor(value: v, max: scaleMax)
    }

    var dsStep: Int {
        guard let b = dsBalance,
              let value = Double(b.totalBalance),
              let scaleMax = dsScaleMax,
              scaleMax > 0 else { return 1 }
        return BalanceService.tenStepIndex(value: value, max: scaleMax) + 1
    }

    /// Codex/OpenAI: 0–100% 十档渐变
    var codexColor: NSColor {
        guard errorMessage == nil, let s = codexSummary, let pct = s.weeklyRemaining else { return .secondaryLabelColor }
        return BalanceService.tenStepColor(value: pct, max: 100)
    }

    /// Antigravity: 0–100% 十档渐变（优先以 5 小时限额为基准，若无则以周限额）
    var antigravityColor: NSColor {
        guard errorMessage == nil, let s = antigravitySummary,
              let pct = s.primaryFiveHourRemaining ?? s.primaryWeeklyRemaining else {
            return .secondaryLabelColor
        }
        return BalanceService.tenStepColor(value: pct, max: 100)
    }

    var menuBarColor: NSColor {
        if isDataStale { return .systemOrange }
        switch provider {
        case .deepseek: return dsColor
        case .volcengine: return volcLevel.color
        case .codex: return codexColor
        case .claude, .kimi, .qwen, .minimax, .openai, .openrouter, .siliconflow, .zhipu, .workbuddy, .qoder:
            return errorMessage == nil && externalSummary != nil ? .systemGreen : .secondaryLabelColor
        case .gemini:
            return .systemBlue
        case .doubao:
            return errorMessage == nil && doubaoSummary != nil ? .systemGreen : .secondaryLabelColor
        case .antigravity:
            return antigravityColor
        case .wenxin, .hunyuan:
            return localProviderPath == nil ? .secondaryLabelColor : .systemGreen
        }
    }

    var dsLevel: BalanceLevel {
        guard errorMessage == nil, dsBalance != nil else { return .unknown }
        guard let v = Double(dsBalance!.totalBalance) else { return .unknown }
        switch v {
        case ..<2.0:  return .low
        case ..<4.0:  return .warning
        case ..<8.0:  return .medium
        default:      return .healthy
        }
    }

    var volcLevel: BalanceLevel {
        if let remaining = volcPlanSummary?.primaryPeriod?.remainingPercent {
            switch remaining {
            case ..<10: return .low
            case ..<30: return .warning
            case ..<60: return .medium
            default: return .healthy
            }
        }
        guard errorMessage == nil, let s = volcSummary else { return .unknown }
        guard s.totalQuota > 0 else { return .low }
        let pct = Double(s.totalRemaining) / Double(s.totalQuota)
        switch pct {
        case ..<0.1:  return .low
        case ..<0.3:  return .warning
        case ..<0.6:  return .medium
        default:      return .healthy
        }
    }

    var codexLevel: BalanceLevel {
        guard errorMessage == nil, let s = codexSummary, let pct = s.weeklyRemaining else { return .unknown }
        switch pct {
        case ..<10:  return .low
        case ..<30:  return .warning
        case ..<60:  return .medium
        default:     return .healthy
        }
    }

    var antigravityLevel: BalanceLevel {
        guard errorMessage == nil, let s = antigravitySummary,
              let pct = s.primaryFiveHourRemaining ?? s.primaryWeeklyRemaining else { return .unknown }
        switch pct {
        case ..<10:  return .low
        case ..<30:  return .warning
        case ..<60:  return .medium
        default:     return .healthy
        }
    }

    func symbol(for currency: String) -> String {
        switch currency.uppercased() {
        case "CNY": return "¥"
        case "USD": return "$"
        default:    return currency + " "
        }
    }

    func formatTokens(_ n: Double) -> String {
        if abs(n) >= 1_000_000_000 {
            return String(format: "%.1fB", n / 1_000_000_000)
        } else if abs(n) >= 1_000_000 {
            return String(format: "%.1fM", n / 1_000_000)
        } else if abs(n) >= 1_000 {
            return String(format: "%.0fK", n / 1_000)
        }
        return String(format: "%.0f", n)
    }
}
