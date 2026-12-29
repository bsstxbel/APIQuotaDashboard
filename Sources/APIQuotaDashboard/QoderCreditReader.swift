import Foundation
import Security
import CommonCrypto

/// Qoder（Qoder CN 桌面客户端）账户积分额度。
///
/// 取数链路已用本机真实客户端与真实请求验证（2026-09-24）：
/// - 会话文件：`~/Library/Application Support/com.qodercn.app.stable/auth.v1.dat`，
///   采用 Electron safeStorage（Chromium macOS 传统 CBC 方案）加密；
/// - 主口令：登录钥匙串条目 `Qoder CN App Safe Storage / Qoder CN App Key`（24 字节）；
/// - 布局：密文 = 文件去掉 `v10` 前缀后的全部字节，
///   密钥 = PBKDF2-HMAC-SHA1(口令, salt="saltysalt", 1003 次, 16 字节)，IV = 16 个 0x20，
///   明文即 JSON（无 SHA-256 前缀）：`{schemaVersion, token, refreshToken, expiresAt, user{…}}`；
/// - 额度接口：`GET https://openapi.qoder.com.cn/sash/api/v2/me/usage`，
///   请求头 `Authorization: Bearer <token>`、`Accept: application/json`、
///   `Cosy-ClientType: 10`、`User-Agent: Qoder`，返回
///   `{displayMode, qoderUsage:{userType, usageType, expiresAt, isQuotaExceeded,
///   totalUsagePercentage, userQuota{}, addOnQuota{}, …}}`，各额度对象自带 `remaining`。
///
/// 企业版返回 `displayMode: "enterprise"`，只有跳转链接、没有积分数值，需要单独兜底。

/// 一个额度分桶（订阅额度 / 加量包 / 组织资源包 / 专属资源包）。
struct QoderQuotaBucket: Equatable {
    let label: String
    let total: Double
    let used: Double
    let remaining: Double
    let unit: String
    let expiresAt: Date?

    var fractionRemaining: Double? {
        guard total > 0 else { return nil }
        return max(0, min(1, remaining / total))
    }
}

/// Qoder 账户额度概览。
struct QoderCreditSummary: Equatable {
    let buckets: [QoderQuotaBucket]
    let userType: String?
    let isQuotaExceeded: Bool
    let isEnterprise: Bool
    let detailURL: URL?
    let renewsAt: Date?

    var totalCredits: Double {
        buckets.reduce(0) { $0 + max(0, $1.total) }
    }

    var remainingCredits: Double {
        buckets.reduce(0) { $0 + max(0, $1.remaining) }
    }

    var usedCredits: Double {
        buckets.reduce(0) { $0 + max(0, $1.used) }
    }

    var unit: String {
        buckets.first(where: { !$0.unit.isEmpty })?.unit ?? "credits"
    }

    /// 主订阅额度桶；只有加量包时退化为第一个非空桶。
    var primaryBucket: QoderQuotaBucket? {
        buckets.first(where: { $0.label == QoderCreditSummary.subscriptionLabel })
            ?? buckets.first(where: { $0.total > 0 })
            ?? buckets.first
    }

    static let subscriptionLabel = "订阅额度"

    var fractionRemaining: Double? {
        guard totalCredits > 0 else { return primaryBucket?.fractionRemaining }
        return max(0, min(1, remainingCredits / totalCredits))
    }

    /// 菜单栏标题：全部额度桶的剩余积分合计。
    var menuBarTitle: String {
        if isEnterprise { return "企业版" }
        guard !buckets.isEmpty else { return "—" }
        if isQuotaExceeded { return "0" }
        return QoderCreditSummary.compactNumber(remainingCredits)
    }

    var rows: [(String, String)] {
        var result: [(String, String)] = []

        if isEnterprise {
            result.append(("账户类型", "企业版：席位额度由管理员在控制台分配"))
            if let detailURL {
                result.append(("用量详情", detailURL.absoluteString))
            }
            return result
        }

        result.append((
            "剩余积分",
            "\(Self.preciseNumber(remainingCredits)) / \(Self.preciseNumber(totalCredits)) \(unit)"
        ))

        for bucket in buckets.prefix(6) {
            result.append((
                bucket.label,
                "\(Self.preciseNumber(bucket.remaining)) / \(Self.preciseNumber(bucket.total)) \(bucket.unit)"
            ))
        }

        if usedCredits > 0 {
            result.append(("本期已用", Self.preciseNumber(usedCredits) + " " + unit))
        }
        if isQuotaExceeded {
            result.append(("额度状态", "本期额度已用尽"))
        }
        if let renewsAt {
            result.append(("续期日期", Self.dateFormatter.string(from: renewsAt)))
        }
        for bucket in buckets where bucket.expiresAt != nil && bucket.expiresAt != renewsAt {
            result.append(("\(bucket.label)到期", Self.dateFormatter.string(from: bucket.expiresAt!)))
        }
        if let plan = QoderCreditReader.planLabel(for: userType) {
            result.append(("套餐类型", plan))
        }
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

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

enum QoderCreditError: LocalizedError {
    case clientNotInstalled
    case notLoggedIn
    case sessionExpired
    case keychainUnavailable(Int)
    case decryptFailed
    case unsupportedEndpoint(String)
    case requestFailed(Int, String?)
    case apiError(Int, String?)

    var errorDescription: String? {
        switch self {
        case .clientNotInstalled:
            return "未找到本机 Qoder 客户端数据目录，请先安装并登录 Qoder"
        case .notLoggedIn:
            return "本机 Qoder 客户端尚未登录，请先在客户端完成登录"
        case .sessionExpired:
            return "本机 Qoder 登录状态已过期，请在客户端重新登录"
        case .keychainUnavailable(let status):
            if status == Int(errSecInteractionNotAllowed) || status == Int(errSecAuthFailed) {
                return "系统钥匙串当前不可访问（状态码 \(status)）：请在前台启动本软件并在弹窗中选择「始终允许」"
            }
            return "读取 Qoder 登录钥匙串失败（状态码 \(status)）：请在系统弹窗中选择「始终允许」"
        case .decryptFailed:
            return "无法解密本机 Qoder 登录会话，客户端加密格式可能已更新"
        case .unsupportedEndpoint(let host):
            return "Qoder 服务地址不受支持：\(host)"
        case .requestFailed(let status, let detail):
            if let detail, !detail.isEmpty { return "查询失败（HTTP \(status)）：\(detail)" }
            return "查询失败（HTTP \(status)）"
        case .apiError(let code, let message):
            return "Qoder 返回错误 \(code)：\(message ?? "未知原因")"
        }
    }
}

/// 读取本机 Qoder 桌面客户端登录态并查询账户积分额度。
///
/// 设计原则与项目内其它「复用本机登录态」的提供方一致：
/// - 只读取客户端自己保存的会话文件与钥匙串条目；
/// - 只向后端发一次只读请求（`/sash/api/v2/me/usage`）；
/// - 会话内容、派生密钥与令牌只在内存中使用，不写入配置、日志、诊断或发布包；
/// - 会话文件中还包含手机号等账号信息，本软件一概不读取、不展示。
enum QoderCreditReader {
    static let apiHost = "openapi.qoder.com.cn"
    static let usagePath = "/sash/api/v2/me/usage"
    static let userAgent = "Qoder"

    /// 客户端 userData 目录名（取自 `product.json` 的 `dataDirectoryName`）。
    /// CN 版与国际版目录名不同，按顺序探测第一个存在的。
    static let dataDirectoryNames = [
        "com.qodercn.app.stable", "com.qodercn.app", "QoderCN", "Qoder"
    ]

    /// Chromium/Electron 在 macOS 上保存会话的文件名。
    static let sessionFileName = "auth.v1.dat"

    /// safeStorage 主口令所在钥匙串条目（服务名, 账户名），按顺序探测。
    static let keychainItems = [
        ("Qoder CN App Safe Storage", "Qoder CN App Key"),
        ("Qoder CN App Safe Storage", "Qoder CN App"),
        ("Qoder Safe Storage", "Qoder Key")
    ]

    /// Chromium 在 macOS 上的固定派生参数。
    static let keySalt = "saltysalt"
    static let keyIterations = 1003
    static let keyLength = 16

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private static var librarySupport: URL {
        home.appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    /// 已安装的 Qoder 客户端数据目录。
    static var dataDirectory: URL? {
        let fm = FileManager.default
        return dataDirectoryNames
            .map { librarySupport.appendingPathComponent($0, isDirectory: true) }
            .first { fm.fileExists(atPath: $0.appendingPathComponent(sessionFileName).path) }
    }

    static var sessionFileURL: URL? {
        dataDirectory?.appendingPathComponent(sessionFileName)
    }

    static var isInstalled: Bool {
        dataDirectory != nil
    }

    /// 只判断密文头，不触发钥匙串弹窗（设置页与启动时都会调用）。
    static var hasLocalSession: Bool {
        guard let url = sessionFileURL, let data = try? Data(contentsOf: url) else { return false }
        return rawLooksLikeSession(data)
    }

    /// 不解密，只判断密文头是否为受支持的 `v10` 布局。
    static func rawLooksLikeSession(_ data: Data) -> Bool {
        data.count > 20 && Array(data.prefix(3)) == Array("v10".utf8)
    }

    // MARK: - 会话解密

    /// 解析后的会话凭据（仅在内存中使用，不落盘、不写日志）。
    struct Session {
        let accessToken: String
        let expiresAt: Date?
    }

    /// 由钥匙串口令派生 safeStorage 主密钥（PBKDF2-HMAC-SHA1，1003 轮，16 字节）。
    static func derivedKey(fromPassphrase passphrase: Data) -> Data {
        var output = Data(count: keyLength)
        let status = passphrase.withUnsafeBytes { passwordPtr in
            saltData.withUnsafeBytes { saltPtr in
                output.withUnsafeMutableBytes { outPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordPtr.baseAddress?.assumingMemoryBound(to: Int8.self), passphrase.count,
                        saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), saltPtr.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                        UInt32(keyIterations),
                        outPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), keyLength
                    )
                }
            }
        }
        return status == kCCSuccess ? output : Data()
    }

    static let saltData = Data(keySalt.utf8)

    /// Chromium macOS 固定 IV：16 个空格。
    static let legacyIV = Data(repeating: 0x20, count: 16)

    /// 从密文还原会话。`passphrase` 为钥匙串里的 safeStorage 口令。
    static func session(fromCiphertext data: Data, passphrase: Data) throws -> Session {
        guard rawLooksLikeSession(data) else { throw QoderCreditError.decryptFailed }
        let key = derivedKey(fromPassphrase: passphrase)
        guard !key.isEmpty else { throw QoderCreditError.keychainUnavailable(-1) }

        let cipherText = data.subdata(in: 3..<data.count)
        var plain = AESCCBCryptor.decrypt(key: key, iv: legacyIV, cipher: cipherText)
        if let decoded = plain, jsonObject(from: decoded) == nil {
            plain = nil
        }

        // 兜底：Chromium 若切换到「IV 前置」布局（v10 + 16 字节随机 IV），再试一次。
        if plain == nil, data.count > 19 + 16 {
            let nonce = data.subdata(in: 3..<19)
            if let retry = AESCCBCryptor.decrypt(key: key, iv: nonce,
                                                 cipher: data.subdata(in: 19..<data.count)),
               jsonObject(from: retry) != nil {
                plain = retry
            }
        }
        guard let plain else { throw QoderCreditError.decryptFailed }

        if let object = jsonObject(from: plain), let session = session(from: object) {
            return session
        }
        // 少数实现会在明文中前置 32 字节校验哈希。
        if plain.count > 32,
           let object = jsonObject(from: plain.subdata(in: 32..<plain.count)),
           let session = session(from: object) {
            return session
        }
        throw QoderCreditError.notLoggedIn
    }

    private static func jsonObject(from data: Data) -> [String: Any]? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        // 填充残留会让整段 UTF-8 解码失败，先清洗再试。
        guard let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else { return nil }
        let cleaned = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}\0 \n\r\t"))
        guard let trimmedData = cleaned.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: trimmedData) as? [String: Any]
    }

    private static func session(from object: [String: Any]) -> Session? {
        let token = ((object["token"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        return Session(accessToken: token, expiresAt: dateValue(object["expiresAt"] ?? object["expire_time"]))
    }

    /// 读取钥匙串中的 safeStorage 主口令。仅返回口令本身，调用方不落盘。
    static func loadKeychainPassphrase() throws -> Data {
        var lastStatus = OSStatus(errSecItemNotFound)
        for (service, account) in keychainItems {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecSuccess, let data = item as? Data, !data.isEmpty {
                return data
            }
            if status == errSecInteractionNotAllowed || status == errSecAuthFailed {
                throw QoderCreditError.keychainUnavailable(Int(status))
            }
            lastStatus = status
        }
        // 条目不存在通常意味着客户端从未登录过。
        if lastStatus == errSecItemNotFound { throw QoderCreditError.notLoggedIn }
        throw QoderCreditError.keychainUnavailable(Int(lastStatus))
    }

    // MARK: - 时间/数值解析

    /// `expiresAt` 在不同接口里可能是 ISO8601 字符串、秒级或毫秒级时间戳。
    static func dateValue(_ value: Any?) -> Date? {
        switch value {
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let timestamp = Double(trimmed) { return epochDate(timestamp) }
            return isoDate(trimmed)
        case let number as NSNumber:
            return epochDate(number.doubleValue)
        default:
            return nil
        }
    }

    private static func epochDate(_ value: Double) -> Date? {
        guard value > 0 else { return nil }
        // 与客户端一致：小于 1e10 视为秒，否则视为毫秒。
        let seconds = value < 10_000_000_000 ? value : value / 1_000
        return Date(timeIntervalSince1970: seconds)
    }

    static func isoDate(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        let dateOnly = ISO8601DateFormatter()
        dateOnly.formatOptions = [.withFullDate]
        for formatter in [withFraction, plain, dateOnly] {
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// 套餐标识 → 中文标签。未识别的标识原样展示，避免新版本上线后显示为空。
    static func planLabel(for userType: String?) -> String? {
        guard let raw = userType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "free", "personal_free": return "免费版"
        case "personal_pro_trial", "personal_professional_trial": return "专业版试用"
        case "pro", "pro_trial", "personal_pro", "personal_professional": return "专业版"
        case "personal_max", "max": return "高级版"
        case "ultra": return "Ultra 版"
        case "team", "teams", "organization", "enterprise": return "企业/团队版"
        default: return raw
        }
    }

    // MARK: - 请求

    static func usageURL(host: String = apiHost) throws -> URL {
        let normalized = normalizedHost(host)
        guard isTrustedHost(normalized),
              let url = URL(string: "https://\(normalized)\(usagePath)") else {
            throw QoderCreditError.unsupportedEndpoint(host)
        }
        return url
    }

    static func normalizedHost(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        value = value.split(separator: "/").first.map(String.init) ?? value
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    /// 仅允许 Qoder 官方域名，避免被外部输入带偏到任意主机。
    static func isTrustedHost(_ host: String) -> Bool {
        ["qoder.com.cn", "qoder.cn", "qoder.com", "qoder.sh"].contains { suffix in
            host == suffix || host.hasSuffix("." + suffix)
        }
    }

    static func request(for session: Session, url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + session.accessToken, forHTTPHeaderField: "Authorization")
        // 客户端拦截器固定携带这两个头，保持与官方请求形态一致。
        request.setValue("10", forHTTPHeaderField: "Cosy-ClientType")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    static func fetch(send: QuotaTransport) async throws -> QoderCreditSummary {
        guard let fileURL = sessionFileURL else { throw QoderCreditError.clientNotInstalled }
        let ciphertext: Data
        do {
            ciphertext = try Data(contentsOf: fileURL)
        } catch {
            throw QoderCreditError.notLoggedIn
        }
        let passphrase = try loadKeychainPassphrase()
        let session = try self.session(fromCiphertext: ciphertext, passphrase: passphrase)
        if let expiresAt = session.expiresAt, expiresAt.timeIntervalSinceNow < 0 {
            throw QoderCreditError.sessionExpired
        }
        let url = try usageURL()

        let (data, response) = try await send(request(for: session, url: url))
        guard let http = response as? HTTPURLResponse else {
            throw QoderCreditError.requestFailed(-1, nil)
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw QoderCreditError.sessionExpired
        }
        return try parse(data: data, statusCode: http.statusCode)
    }

    // MARK: - 响应解析

    /// 解析 `/sash/api/v2/me/usage` 响应。
    static func parse(data: Data, statusCode: Int = 200) throws -> QoderCreditSummary {
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QoderCreditError.requestFailed(statusCode, nil)
        }

        // 网关错误形态 `{code, message}`；正常形态没有 code，或为 0/200。
        if let code = intValue(envelope["code"]), code != 0 && code != 200 {
            if code == 401 || code == 403 { throw QoderCreditError.sessionExpired }
            throw QoderCreditError.apiError(code, textValue(envelope["message"] ?? envelope["msg"]))
        }
        guard statusCode == 200 else {
            throw QoderCreditError.requestFailed(
                statusCode, textValue(envelope["message"] ?? envelope["msg"] ?? envelope["error"])
            )
        }

        // 个别版本会把业务对象再包一层 `data`。
        let body = (envelope["data"] as? [String: Any]) ?? envelope
        let displayMode = (textValue(body["displayMode"] ?? body["display_mode"]) ?? "").lowercased()

        if displayMode == "enterprise" {
            let enterprise = (body["enterpriseUsage"] ?? body["enterprise_usage"]) as? [String: Any] ?? [:]
            return QoderCreditSummary(
                buckets: [],
                userType: textValue(enterprise["userType"] ?? enterprise["user_type"] ?? body["userType"]),
                isQuotaExceeded: false,
                isEnterprise: true,
                detailURL: httpsURL(enterprise["detailUrl"] ?? enterprise["detail_url"]),
                renewsAt: nil
            )
        }

        guard let usage = (body["qoderUsage"] ?? body["qoder_usage"] ?? body) as? [String: Any] else {
            throw QoderCreditError.requestFailed(statusCode, "响应缺少 qoderUsage 字段")
        }

        var buckets: [QoderQuotaBucket] = []
        func appendBucket(_ object: Any?, label: String) {
            guard let object = object as? [String: Any] else { return }
            let total = numberValue(object["total"] ?? object["Total"]) ?? 0
            let used = numberValue(object["used"] ?? object["Used"]) ?? 0
            // 服务端自带 remaining；缺失时按 total-used 兜底。
            let remaining = numberValue(object["remaining"] ?? object["Remaining"])
                ?? max(0, total - used)
            guard total > 0 || remaining > 0 || used > 0 else { return }
            buckets.append(QoderQuotaBucket(
                label: label,
                total: total,
                used: used,
                remaining: max(0, remaining),
                unit: textValue(object["unit"]) ?? "credits",
                expiresAt: dateValue(object["expiresAt"] ?? object["expires_at"])
            ))
        }

        appendBucket(usage["userQuota"] ?? usage["user_quota"], label: QoderCreditSummary.subscriptionLabel)
        appendBucket(usage["addOnQuota"] ?? usage["add_on_quota"], label: "加量包")
        appendBucket(usage["orgResourcePackage"] ?? usage["org_resource_package"], label: "组织资源包")
        let packages = (usage["dedicatedResourcePackages"] ?? usage["dedicated_resource_packages"])
            as? [[String: Any]] ?? []
        for (index, package) in packages.prefix(6).enumerated() {
            appendBucket(package, label: textValue(package["name"]) ?? "资源包 \(index + 1)")
        }

        let exceeded = boolValue(usage["isQuotaExceeded"] ?? usage["is_quota_exceeded"]) ?? false
        let renewsAt = dateValue(usage["expiresAt"] ?? usage["expires_at"])

        if buckets.isEmpty, !exceeded {
            // 没有任何额度数值：按企业/未知形态兜底，避免菜单栏显示成空。
            return QoderCreditSummary(
                buckets: [],
                userType: textValue(usage["userType"] ?? usage["user_type"]),
                isQuotaExceeded: false,
                isEnterprise: displayMode == "enterprise",
                detailURL: httpsURL(usage["detailUrl"] ?? usage["detail_url"] ?? usage["upgradeUrl"]),
                renewsAt: renewsAt
            )
        }

        return QoderCreditSummary(
            buckets: buckets,
            userType: textValue(usage["userType"] ?? usage["user_type"]),
            isQuotaExceeded: exceeded,
            isEnterprise: displayMode == "enterprise",
            detailURL: httpsURL(usage["upgradeUrl"] ?? usage["upgrade_url"]),
            renewsAt: renewsAt
        )
    }

    private static func numberValue(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: return number.doubleValue
        case let string as String: return Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber: return Int(truncating: number)
        case let string as String: return Int(string)
        default: return nil
        }
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool: return bool
        case let number as NSNumber: return number.int64Value != 0
        case let string as String:
            switch string.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    private static func textValue(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    private static func httpsURL(_ value: Any?) -> URL? {
        guard let text = textValue(value), let url = URL(string: text), url.scheme == "https" else {
            return nil
        }
        return url
    }
}

/// AES-128/192/256-CBC + PKCS7；Chromium 在 macOS 上用同一套原语加解密会话。
enum AESCCBCryptor {
    static func decrypt(key: Data, iv: Data, cipher: Data) -> Data? {
        crypt(operation: CCOperation(kCCDecrypt), key: key, iv: iv, input: cipher)
    }

    /// 供单元测试构造与真实客户端一致的密文。
    static func encrypt(key: Data, iv: Data, plain: Data) -> Data? {
        crypt(operation: CCOperation(kCCEncrypt), key: key, iv: iv, input: plain)
    }

    private static func crypt(operation: CCOperation, key: Data, iv: Data, input: Data) -> Data? {
        guard !key.isEmpty, iv.count == 16, !input.isEmpty else { return nil }
        var length = 0
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let status: Int32 = output.withUnsafeMutableBytes { outputPtr in
            key.withUnsafeBytes { keyPtr in
                iv.withUnsafeBytes { ivPtr in
                    input.withUnsafeBytes { inputPtr in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, keyPtr.count,
                            ivPtr.baseAddress,
                            inputPtr.baseAddress, inputPtr.count,
                            outputPtr.baseAddress, outputPtr.count,
                            &length
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess, length > 0 else { return nil }
        output.removeSubrange(length..<output.count)
        return output
    }
}
