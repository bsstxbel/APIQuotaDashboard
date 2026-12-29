import AppKit

// MARK: - Provider

enum Provider: String, Codable, CaseIterable {
    case deepseek = "deepseek"
    case volcengine = "volcengine"
    case codex = "codex"
    case claude = "claude"
    case gemini = "gemini"
    case kimi = "kimi"
    case qwen = "qwen"
    case doubao = "doubao"
    case zhipu = "zhipu"
    case minimax = "minimax"
    case openai = "openai"
    case openrouter = "openrouter"
    case siliconflow = "siliconflow"
    case antigravity = "antigravity"
    case workbuddy = "workbuddy"
    case qoder = "qoder"
    case wenxin = "wenxin"
    case hunyuan = "hunyuan"

    var displayName: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .volcengine: return "火山引擎"
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .kimi: return "Kimi"
        case .qwen: return "通义千问"
        case .doubao: return "豆包"
        case .zhipu: return "智谱 GLM"
        case .minimax: return "MiniMax"
        case .openai: return "OpenAI API"
        case .openrouter: return "OpenRouter"
        case .siliconflow: return "硅基流动"
        case .antigravity: return "Antigravity"
        case .workbuddy: return "WorkBuddy"
        case .qoder: return "Qoder"
        case .wenxin: return "文心千帆"
        case .hunyuan: return "腾讯混元"
        }
    }

    var shortName: String {
        switch self {
        case .deepseek: return "DS"
        case .volcengine: return "火山"
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .kimi: return "Kimi"
        case .qwen: return "千问"
        case .doubao: return "豆包"
        case .zhipu: return "GLM"
        case .minimax: return "MiniMax"
        case .openai: return "OpenAI"
        case .openrouter: return "OR"
        case .siliconflow: return "硅基"
        case .antigravity: return "AG"
        case .workbuddy: return "WB"
        case .qoder: return "Qoder"
        case .wenxin: return "文心"
        case .hunyuan: return "混元"
        }
    }

    var dashboardURL: URL? {
        let address: String
        switch self {
        case .deepseek: address = "https://platform.deepseek.com/usage"
        case .volcengine, .doubao: address = "https://console.volcengine.com/ark"
        case .codex: address = "https://chatgpt.com/codex/settings"
        case .claude: address = "https://console.anthropic.com/settings/usage"
        case .gemini: address = "https://aistudio.google.com/usage"
        case .kimi: address = "https://platform.moonshot.cn/console"
        case .qwen: address = "https://bailian.console.aliyun.com/"
        case .zhipu: address = "https://open.bigmodel.cn/finance-center/resource-package/package-mgmt?tab=my"
        case .minimax: address = "https://platform.minimaxi.com/"
        case .openai: address = "https://platform.openai.com/usage"
        case .openrouter: address = "https://openrouter.ai/activity"
        case .siliconflow: address = "https://cloud.siliconflow.cn/account/expense"
        case .antigravity: address = "https://antigravity.google"
        case .workbuddy: address = "https://www.workbuddy.cn/"
        case .qoder: address = "https://qoder.com/account/usage"
        case .wenxin: address = "https://console.bce.baidu.com/qianfan/overview"
        case .hunyuan: address = "https://console.cloud.tencent.com/hunyuan"
        }
        return URL(string: address)
    }

    var supportsQuotaQuery: Bool {
        switch self {
        case .deepseek, .volcengine, .codex, .claude, .gemini, .kimi, .qwen, .minimax,
             .openai, .openrouter, .siliconflow, .doubao, .zhipu, .antigravity, .workbuddy, .qoder:
            return true
        case .wenxin, .hunyuan:
            return false
        }
    }

    static var queryableCases: [Provider] {
        allCases.filter(\.supportsQuotaQuery)
    }

    var requiresAccountSetupForDisplay: Bool {
        switch self {
        case .claude, .gemini, .kimi, .qwen, .minimax, .openai, .openrouter, .siliconflow:
            return true
        default: return false
        }
    }

    var queryAvailabilityDescription: String {
        switch self {
        case .claude:
            return "个人订阅暂无官方余额接口；组织管理员可接入 Usage API"
        case .gemini:
            return "官方用量目前需通过 AI Studio / Cloud Billing 查看"
        case .kimi:
            return "开放平台支持 API Key 查询余额，个人会员与开放平台分开"
        case .qwen:
            return "开放平台支持 API Key 查询模型限额"
        case .minimax:
            return "Token Plan 可通过官方 mmx quota 查询"
        case .openai:
            return "组织管理员可通过官方 Costs API 查询最近 30 天成本"
        case .openrouter:
            return "使用 Management Key 查询已购额度、累计用量与剩余额度"
        case .siliconflow:
            return "使用 API Key 查询账户总余额、充值余额与赠送余额"
        case .doubao:
            return "使用本机已登录豆包会话后台查询当前时段和近 7 天额度；不读取聊天记录，也不会保存登录凭证"
        case .zhipu:
            return "使用本机 Chrome 中已登录的智谱会话查询资源包剩余量、适用范围、到期时间和账户余额；不保存登录凭证"
        case .antigravity:
            return "使用本机运行中的 Antigravity 客户端或 agy 语言服务查询模型额度；支持 5 小时与周额度显示"
        case .workbuddy:
            return "使用本机已登录的 WorkBuddy 客户端会话，只读查询账户积分余额；不保存登录凭证"
        case .qoder:
            return "使用本机已登录的 Qoder 客户端会话，只读查询订阅额度与加量包剩余积分；不保存登录凭证"
        case .wenxin, .hunyuan:
            return "当前仅检测本机软件，尚无已验证的通用余额接口"
        case .deepseek, .volcengine, .codex:
            return "已支持额度查询"
        }
    }

}

enum MenuBarDisplayMode: String, Codable, CaseIterable {
    case valueOnly = "value_only"
    // Preserve the saved selection when upgrading from the provider-name layout.
    case ringAndValue = "provider_and_value"

    var displayName: String {
        switch self {
        case .valueOnly: return "仅显示额度"
        case .ringAndValue: return "断环 + 额度"
        }
    }
}

enum MenuBarQuotaDisplayMode: String, Codable, CaseIterable {
    case fiveHourOnly = "five_hour_only"
    case totalOnly = "total_only"
    case all = "all"

    var displayName: String {
        switch self {
        case .fiveHourOnly: return "只显示 5 小时"
        case .totalOnly: return "只显示总额"
        case .all: return "全部显示"
        }
    }
}

struct MenuBarDisplayLine {
    let text: String
    let percentage: Double?
    var period: String = ""
}

enum IconAppearance: String, Codable, CaseIterable {
    case white
    case black
    case transparent
    case system

    var displayName: String {
        switch self {
        case .white: return "白色"
        case .black: return "黑色"
        case .transparent: return "透明"
        case .system: return "跟随系统"
        }
    }
}

// MARK: - DeepSeek Models

struct DSBalanceInfo: Codable {
    let currency: String
    let totalBalance: String
    let grantedBalance: String
    let toppedUpBalance: String
}

struct DSBalanceResponse: Codable {
    let isAvailable: Bool
    let balanceInfos: [DSBalanceInfo]
}

// MARK: - Volcengine Models

struct VolcFreeQuota: Codable {
    let pageNumber: Int?
    let pageSize: Int?
    let totalCount: Int?
    let items: [VolcModelItem]
}

struct VolcModelItem: Codable {
    let model: String?
    let displayName: String?
    let vendor: String?
    let state: String?
    let isOverdue: Bool?
    let freeUsage: VolcUsage?
    let resourcePacks: [VolcResourcePack]?

    var name: String {
        displayName ?? model ?? "未知模型"
    }

    var remaining: Double {
        if let value = freeUsage?.remaining { return value }
        if let packs = resourcePacks {
            let freePacks = packs.filter { $0.type == "FreeInference" }
            let selected = freePacks.isEmpty ? packs : freePacks
            return selected.compactMap(\.remaining).reduce(0, +)
        }
        return 0
    }

    var total: Double {
        if let value = freeUsage?.total { return value }
        if let packs = resourcePacks {
            let freePacks = packs.filter { $0.type == "FreeInference" }
            let selected = freePacks.isEmpty ? packs : freePacks
            return selected.compactMap(\.total).reduce(0, +)
        }
        return 0
    }

    var isAvailable: Bool {
        state == nil || state == "Available"
    }
}

struct VolcUsage: Codable {
    let total: Double?
    let consumed: Double?
    let remaining: Double?
}

struct VolcResourcePack: Codable {
    let type: String?
    let total: Double?
    let consumed: Double?
    let remaining: Double?
    let syncTime: String?
}

struct VolcSummary {
    let totalRemaining: Double
    let totalQuota: Double
    let modelsWithQuota: Int
    let totalModels: Int
    let topModels: [VolcModelItem]
    let lastUpdated: Date?
}

// MARK: - Balance level / color

enum BalanceLevel {
    case unknown
    case low
    case warning
    case medium
    case healthy

    var color: NSColor {
        switch self {
        case .low:     return .systemRed
        case .warning: return .systemOrange
        case .medium:  return .systemYellow
        case .healthy: return .systemGreen
        case .unknown: return .secondaryLabelColor
        }
    }

    var label: String {
        switch self {
        case .low:     return "余额偏低"
        case .warning: return "余额一般"
        case .medium:  return "余额充足"
        case .healthy: return "余额充裕"
        case .unknown: return "未知"
        }
    }
}

struct ExternalQuotaSummary {
    let menuBarTitle: String
    let rows: [(String, String)]
    let fractionRemaining: Double?

    init(menuBarTitle: String, rows: [(String, String)], fractionRemaining: Double? = nil) {
        self.menuBarTitle = menuBarTitle
        self.rows = rows
        self.fractionRemaining = fractionRemaining
    }
}
