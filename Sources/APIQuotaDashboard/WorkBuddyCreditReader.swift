import Foundation

/// WorkBuddy（腾讯 Copilot 计费体系）积分包。
///
/// 官方接口 `POST /billing/meter/get-user-resource-summary` 返回的
/// `data.Packages[]` 使用大写驼峰字段名（`CycleTotalCapacity` 等），
/// 因此这里统一按字符串键解析，并兼容小驼峰写法。
struct WorkBuddyCreditPackage: Equatable {
    let code: String
    let unit: String
    let total: Double
    let remaining: Double
    let used: Double

    var usedFraction: Double? {
        guard total > 0 else { return nil }
        return max(0, min(1, used / total))
    }
}

/// WorkBuddy 账户积分概览。
struct WorkBuddyCreditSummary: Equatable {
    let packages: [WorkBuddyCreditPackage]
    let isPaidUser: Bool
    let isProtectedPriceUser: Bool

    var totalCredits: Double {
        packages.reduce(0) { $0 + max(0, $1.total) }
    }

    var remainingCredits: Double {
        packages.reduce(0) { $0 + max(0, $1.remaining) }
    }

    var usedCredits: Double {
        packages.reduce(0) { $0 + max(0, $1.used) }
    }

    var unit: String {
        packages.first(where: { !$0.unit.isEmpty })?.unit ?? "credits"
    }

    var fractionRemaining: Double? {
        guard totalCredits > 0 else { return nil }
        return max(0, min(1, remainingCredits / totalCredits))
    }

    /// 菜单栏标题：优先显示剩余积分。
    var menuBarTitle: String {
        Self.compactNumber(remainingCredits)
    }

    var rows: [(String, String)] {
        var result: [(String, String)] = []
        result.append((
            "剩余积分",
            "\(Self.preciseNumber(remainingCredits)) / \(Self.preciseNumber(totalCredits)) \(unit)"
        ))

        for (index, package) in packages.prefix(6).enumerated() {
            let name = packages.count > 1 ? "积分包 \(index + 1)" : "积分包"
            result.append((
                name,
                "\(Self.preciseNumber(package.remaining)) / \(Self.preciseNumber(package.total)) \(package.unit)"
            ))
        }

        if usedCredits > 0 {
            result.append(("本期已用", Self.preciseNumber(usedCredits) + " " + unit))
        }

        let plan = isPaidUser ? "付费用户" : "免费用户"
        result.append(("账户类型", plan))
        return result
    }

    /// 菜单栏用紧凑写法，避免占用过宽。
    static func compactNumber(_ value: Double) -> String {
        let magnitude = abs(value)
        if magnitude >= 100_000_000 { return String(format: "%.1f亿", value / 100_000_000) }
        if magnitude >= 10_000 { return String(format: "%.1f万", value / 10_000) }
        if value == value.rounded() { return String(format: "%.0f", value) }
        return String(format: "%.1f", value)
    }

    /// 明细行保留两位小数，便于核对积分消耗。
    static func preciseNumber(_ value: Double) -> String {
        if value == value.rounded() { return String(format: "%.0f", value) }
        return String(format: "%.2f", value)
    }
}

enum WorkBuddyCreditError: LocalizedError {
    case clientNotInstalled
    case notLoggedIn
    case sessionExpired
    case unsupportedEndpoint(String)
    case requestFailed(Int, String?)
    case apiError(Int, String?)

    var errorDescription: String? {
        switch self {
        case .clientNotInstalled:
            return "未找到本机 WorkBuddy 客户端数据目录"
        case .notLoggedIn:
            return "本机 WorkBuddy 客户端尚未登录，请先在客户端完成登录"
        case .sessionExpired:
            return "本机 WorkBuddy 登录状态已过期，请在客户端重新登录"
        case .unsupportedEndpoint(let host):
            return "会话中的服务地址不受支持：\(host)"
        case .requestFailed(let status, let detail):
            if let detail, !detail.isEmpty { return "查询失败（HTTP \(status)）：\(detail)" }
            return "查询失败（HTTP \(status)）"
        case .apiError(let code, let message):
            return "WorkBuddy 返回错误 \(code)：\(message ?? "未知原因")"
        }
    }
}

/// 读取本机 WorkBuddy 桌面客户端登录态并查询账户积分。
///
/// 设计原则与项目内其它“复用本机登录态”的提供方一致：
/// - 只读取客户端在共享目录中保存的会话文件；
/// - 只向后端发一次只读请求（`get-user-resource-summary`）；
/// - 会话内容不写入配置、日志、诊断或发布包。
enum WorkBuddyCreditReader {
    /// 客户端共享数据目录：`~/Library/Application Support/CodeBuddyExtension/Data/Public/auth`
    static var authDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CodeBuddyExtension", isDirectory: true)
            .appendingPathComponent("Data/Public/auth", isDirectory: true)
    }

    /// 优先使用桌面端会话，其次回退到该目录下任意可用的会话文件。
    static var sessionFileURL: URL? {
        let fm = FileManager.default
        let directory = authDirectory
        let preferred = directory.appendingPathComponent("workbuddy-desktop.info")
        if fm.fileExists(atPath: preferred.path) { return preferred }

        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return nil }

        let candidates = entries
            .filter { $0.pathExtension == "info" }
            .filter { !$0.lastPathComponent.lowercased().contains("logout") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return candidates.first
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: authDirectory.path)
    }

    static var hasLocalSession: Bool {
        sessionFileURL != nil
    }

    /// 解析后的会话凭据（仅在内存中使用，不落盘、不写日志）。
    struct Session {
        let accessToken: String
        let userId: String
        let domain: String
        let expiresAt: Date?
    }

    static func loadSession(from url: URL) throws -> Session {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WorkBuddyCreditError.notLoggedIn
        }

        let account = root["account"] as? [String: Any] ?? [:]
        let auth = root["auth"] as? [String: Any] ?? [:]

        let token = (auth["accessToken"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let userId = (account["uid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty, !userId.isEmpty else {
            throw WorkBuddyCreditError.notLoggedIn
        }

        let domain = (auth["domain"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let expiresAt = sessionExpiry(auth)

        if let expiresAt, expiresAt.timeIntervalSinceNow < 0 {
            throw WorkBuddyCreditError.sessionExpired
        }

        return Session(
            accessToken: token,
            userId: userId,
            domain: domain.isEmpty ? "copilot.tencent.com" : domain,
            expiresAt: expiresAt
        )
    }

    /// `expiresAt` 在不同版本中可能是秒级或毫秒级时间戳。
    private static func sessionExpiry(_ auth: [String: Any]) -> Date? {
        guard let raw = auth["expiresAt"] as? Double, raw > 0 else { return nil }
        let seconds = raw > 10_000_000_000 ? raw / 1_000 : raw
        return Date(timeIntervalSince1970: seconds)
    }

    static func summaryURL(for domain: String) throws -> URL {
        let host = normalizedHost(domain)
        guard isTrustedHost(host) else {
            throw WorkBuddyCreditError.unsupportedEndpoint(host)
        }
        guard let url = URL(string: "https://\(host)/billing/meter/get-user-resource-summary") else {
            throw WorkBuddyCreditError.unsupportedEndpoint(host)
        }
        return url
    }

    private static func normalizedHost(_ domain: String) -> String {
        var host = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://"] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
        }
        host = host.split(separator: "/").first.map(String.init) ?? host
        return host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    /// 仅允许腾讯官方域名，避免被会话文件内容带偏到任意主机。
    private static func isTrustedHost(_ host: String) -> Bool {
        ["tencent.com", "workbuddy.cn", "codebuddy.cn"].contains { suffix in
            host == suffix || host.hasSuffix("." + suffix)
        }
    }

    static func request(for session: Session, url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + session.accessToken, forHTTPHeaderField: "Authorization")
        request.setValue(session.userId, forHTTPHeaderField: "X-User-Id")
        request.setValue(session.domain, forHTTPHeaderField: "X-Domain")
        // 后端前置校验会拒绝缺少 User-Agent（或使用 Python-urllib 之类脚本默认 UA）
        // 的请求，返回 10085「请求不合法」；因此显式携带应用标识。
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        // 与客户端一致地携带产品标识；实测非必需，但保持与官方请求形态一致。
        request.setValue("WorkBuddy", forHTTPHeaderField: "X-Product")
        request.setValue(UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                         forHTTPHeaderField: "X-Request-ID")
        return request
    }

    /// 用于通过后端前置校验的应用标识（非脚本默认 UA 即可通过）。
    static let userAgent = "APIQuotaDashboard/1.0 (macOS)"

    static func fetch(send: QuotaTransport) async throws -> WorkBuddyCreditSummary {
        guard let fileURL = sessionFileURL else {
            throw isInstalled ? WorkBuddyCreditError.notLoggedIn : WorkBuddyCreditError.clientNotInstalled
        }
        let session = try loadSession(from: fileURL)
        let url = try summaryURL(for: session.domain)

        let (data, response) = try await send(request(for: session, url: url))
        guard let http = response as? HTTPURLResponse else {
            throw WorkBuddyCreditError.requestFailed(-1, nil)
        }
        if http.statusCode == 401 {
            throw WorkBuddyCreditError.sessionExpired
        }
        return try parse(data: data, statusCode: http.statusCode)
    }

    static func parse(data: Data, statusCode: Int = 200) throws -> WorkBuddyCreditSummary {
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WorkBuddyCreditError.requestFailed(statusCode, nil)
        }

        let code = intValue(envelope["code"]) ?? 0
        guard code == 0 else {
            if code == 401 || code == 403 { throw WorkBuddyCreditError.sessionExpired }
            throw WorkBuddyCreditError.apiError(code, envelope["msg"] as? String)
        }
        guard statusCode == 200 else {
            throw WorkBuddyCreditError.requestFailed(statusCode, envelope["msg"] as? String)
        }
        guard let payload = envelope["data"] as? [String: Any] else {
            throw WorkBuddyCreditError.requestFailed(statusCode, "响应缺少 data 字段")
        }

        let rawPackages = (payload["Packages"] ?? payload["packages"]) as? [[String: Any]] ?? []
        let packages = rawPackages.compactMap { item -> WorkBuddyCreditPackage? in
            let total = numberValue(item["CycleTotalCapacity"] ?? item["cycleTotalCapacity"]) ?? 0
            let remaining = numberValue(item["CycleRemainCapacity"] ?? item["cycleRemainCapacity"]) ?? 0
            let used = numberValue(item["CycleUsedCapacity"] ?? item["cycleUsedCapacity"]) ?? 0
            guard total > 0 || remaining > 0 || used > 0 else { return nil }
            return WorkBuddyCreditPackage(
                code: (item["PackageCode"] ?? item["packageCode"]) as? String ?? "",
                unit: (item["CapacityUnit"] ?? item["capacityUnit"]) as? String ?? "credits",
                total: total,
                remaining: remaining,
                used: used
            )
        }

        return WorkBuddyCreditSummary(
            packages: packages,
            isPaidUser: boolValue(payload["IsPaidUser"] ?? payload["isPaidUser"]) ?? false,
            isProtectedPriceUser: boolValue(payload["IsProtectedPriceUser"] ?? payload["isProtectedPriceUser"]) ?? false
        )
    }

    private static func numberValue(_ value: Any?) -> Double? {
        switch value {
        case let double as Double: return double
        case let int as Int: return Double(int)
        case let string as String: return Double(string)
        default: return nil
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let int as Int: return int
        case let double as Double: return Int(double)
        case let string as String: return Int(string)
        default: return nil
        }
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool: return bool
        case let int as Int: return int != 0
        default: return nil
        }
    }
}
