import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Antigravity Data Models

public struct AntigravityQuotaBucket: Equatable, Sendable {
    public let bucketId: String
    public let displayName: String
    public let window: String?
    public let remainingFraction: Double?
    public let resetTime: Date?
    public let resetDescription: String?
    public let disabled: Bool

    public init(
        bucketId: String,
        displayName: String,
        window: String? = nil,
        remainingFraction: Double?,
        resetTime: Date? = nil,
        resetDescription: String? = nil,
        disabled: Bool = false
    ) {
        self.bucketId = bucketId
        self.displayName = displayName
        self.window = window
        self.remainingFraction = remainingFraction
        self.resetTime = resetTime
        self.resetDescription = resetDescription
        self.disabled = disabled
    }

    public var remainingPercent: Double? {
        guard let remainingFraction else { return nil }
        return max(0, min(100, remainingFraction * 100))
    }

    public var isFiveHour: Bool {
        if let window, window.lowercased() == "5h" || window.lowercased() == "session" {
            return true
        }
        let text = (bucketId + " " + displayName).lowercased()
        return text.contains("5h")
            || text.contains("5-hour")
            || text.contains("5 hour")
            || text.contains("five hour")
            || text.contains("five-hour")
            || text.contains("session")
    }

    public var isWeekly: Bool {
        if let window, window.lowercased() == "weekly" {
            return true
        }
        let text = (bucketId + " " + displayName).lowercased()
        return text.contains("weekly")
            || text.contains("week")
            || text.contains("7d")
            || text.contains("7-day")
    }
}

public struct AntigravityQuotaGroup: Equatable, Sendable {
    public let displayName: String
    public let description: String?
    public let buckets: [AntigravityQuotaBucket]

    public init(displayName: String, description: String? = nil, buckets: [AntigravityQuotaBucket]) {
        self.displayName = displayName
        self.description = description
        self.buckets = buckets
    }

    public var isGemini: Bool {
        displayName.lowercased().contains("gemini")
    }

    public var isClaudeOrGPT: Bool {
        let text = displayName.lowercased()
        return text.contains("claude") || text.contains("gpt")
    }
}

public struct AntigravityQuotaSummary: Equatable, Sendable {
    public let planName: String?
    public let userEmail: String?
    public let groups: [AntigravityQuotaGroup]
    public let geminiFiveHourRemaining: Double?
    public let geminiFiveHourResetAt: Date?
    public let geminiWeeklyRemaining: Double?
    public let geminiWeeklyResetAt: Date?
    public let claudeFiveHourRemaining: Double?
    public let claudeFiveHourResetAt: Date?
    public let claudeWeeklyRemaining: Double?
    public let claudeWeeklyResetAt: Date?
    public let limitReached: Bool
    public let lastUpdated: Date

    public init(
        planName: String?,
        userEmail: String? = nil,
        groups: [AntigravityQuotaGroup],
        geminiFiveHourRemaining: Double?,
        geminiFiveHourResetAt: Date?,
        geminiWeeklyRemaining: Double?,
        geminiWeeklyResetAt: Date?,
        claudeFiveHourRemaining: Double? = nil,
        claudeFiveHourResetAt: Date? = nil,
        claudeWeeklyRemaining: Double? = nil,
        claudeWeeklyResetAt: Date? = nil,
        limitReached: Bool = false,
        lastUpdated: Date = Date()
    ) {
        self.planName = planName
        self.userEmail = userEmail
        self.groups = groups
        self.geminiFiveHourRemaining = geminiFiveHourRemaining
        self.geminiFiveHourResetAt = geminiFiveHourResetAt
        self.geminiWeeklyRemaining = geminiWeeklyRemaining
        self.geminiWeeklyResetAt = geminiWeeklyResetAt
        self.claudeFiveHourRemaining = claudeFiveHourRemaining
        self.claudeFiveHourResetAt = claudeFiveHourResetAt
        self.claudeWeeklyRemaining = claudeWeeklyRemaining
        self.claudeWeeklyResetAt = claudeWeeklyResetAt
        self.limitReached = limitReached
        self.lastUpdated = lastUpdated
    }

    // Always display both periods from one model family.
    private var primary: (Double?, Date?, Double?, Date?) {
        if geminiFiveHourRemaining != nil || geminiWeeklyRemaining != nil {
            return (geminiFiveHourRemaining, geminiFiveHourResetAt, geminiWeeklyRemaining, geminiWeeklyResetAt)
        }
        if claudeFiveHourRemaining != nil || claudeWeeklyRemaining != nil {
            return (claudeFiveHourRemaining, claudeFiveHourResetAt, claudeWeeklyRemaining, claudeWeeklyResetAt)
        }
        for group in groups {
            let valid = group.buckets.filter { !$0.disabled && $0.remainingPercent != nil }
            let short = valid.first(where: { $0.isFiveHour })
            let week = valid.first(where: { $0.isWeekly })
            if short != nil || week != nil { return (short?.remainingPercent, short?.resetTime, week?.remainingPercent, week?.resetTime) }
        }
        return (nil, nil, nil, nil)
    }
    public var primaryFiveHourRemaining: Double? { primary.0 }
    public var primaryFiveHourResetAt: Date? { primary.1 }
    public var primaryWeeklyRemaining: Double? { primary.2 }
    public var primaryWeeklyResetAt: Date? { primary.3 }

    /// Primary display value on menu bar
    public var menuBarTitle: String {
        if let p5 = primaryFiveHourRemaining {
            return String(format: "%.0f%%", p5)
        } else if let pw = primaryWeeklyRemaining {
            return String(format: "%.0f%%", pw)
        }
        return "…"
    }

    /// Rows for dropdown menu inspection
    public var rows: [(String, String)] {
        var result: [(String, String)] = []
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"

        if let plan = planName, !plan.isEmpty {
            result.append(("订阅计划", plan))
        }
        if let email = userEmail, !email.isEmpty {
            result.append(("账号", email))
        }

        // Gemini Group
        if let p5 = geminiFiveHourRemaining {
            result.append(("Gemini 5小时剩余", String(format: "%.0f%%", p5)))
        }
        if let reset = geminiFiveHourResetAt {
            result.append(("Gemini 5h重置", dateFormatter.string(from: reset)))
        }
        if let pw = geminiWeeklyRemaining {
            result.append(("Gemini 每周剩余", String(format: "%.0f%%", pw)))
        }
        if let reset = geminiWeeklyResetAt {
            result.append(("Gemini 每周重置", dateFormatter.string(from: reset)))
        }

        // Claude / GPT Group (if available)
        if let c5 = claudeFiveHourRemaining {
            result.append(("Claude/GPT 5小时剩余", String(format: "%.0f%%", c5)))
        }
        if let reset = claudeFiveHourResetAt {
            result.append(("Claude/GPT 5h重置", dateFormatter.string(from: reset)))
        }
        if let cw = claudeWeeklyRemaining {
            result.append(("Claude/GPT 每周剩余", String(format: "%.0f%%", cw)))
        }
        if let reset = claudeWeeklyResetAt {
            result.append(("Claude/GPT 每周重置", dateFormatter.string(from: reset)))
        }

        // Other buckets if neither Gemini nor Claude matched
        if geminiFiveHourRemaining == nil && claudeFiveHourRemaining == nil {
            for group in groups {
                for bucket in group.buckets {
                    if let pct = bucket.remainingPercent {
                        let label = "\(group.displayName) \(bucket.displayName)"
                        result.append((label, String(format: "%.0f%%", pct)))
                    }
                    if let reset = bucket.resetTime {
                        let label = "\(group.displayName) 重置"
                        result.append((label, dateFormatter.string(from: reset)))
                    }
                }
            }
        }

        return result
    }
}

// MARK: - Errors

public enum AntigravityQuotaReadError: LocalizedError {
    case appNotInstalled
    case serverNotRunning
    case csrfTokenNotFound
    case portNotFound
    case probeFailed(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .appNotInstalled:
            return "未检测到 Antigravity 客户端或 agy CLI"
        case .serverNotRunning:
            return "Antigravity 语言服务未运行；请先打开 Antigravity 或运行 agy"
        case .csrfTokenNotFound:
            return "未获取到 Antigravity CSRF 令牌，请重启 Antigravity 后重试"
        case .portNotFound:
            return "未检测到 Antigravity 本地服务端口"
        case let .probeFailed(detail):
            return "连接 Antigravity 本地服务失败: \(detail)"
        case .invalidResponse:
            return "Antigravity 额度接口未返回可用数据"
        }
    }
}

// MARK: - Localhost Certificate Delegate

final class AntigravityLocalhostSessionDelegate: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let serverTrust = challenge.protectionSpace.serverTrust,
           ["127.0.0.1", "localhost"].contains(challenge.protectionSpace.host) {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

// MARK: - Reader

public enum AntigravityQuotaReader {
    private static let sessionDelegate = AntigravityLocalhostSessionDelegate()
    private static let localhostSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        return URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: nil)
    }()

    public static var isInstalled: Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/Antigravity.app",
            home + "/Applications/Antigravity.app",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            home + "/.local/bin/agy"
        ]
        return candidates.contains { fm.fileExists(atPath: $0) }
    }

    /// Fetches Antigravity quota snapshot from the local running language_server.
    public static func fetch(session: URLSession? = nil) async throws -> AntigravityQuotaSummary {
        guard isInstalled else {
            throw AntigravityQuotaReadError.appNotInstalled
        }

        // 1. Locate running language_server process
        let processInfo = try await Task.detached(priority: .userInitiated) {
            try findRunningServerProcess()
        }.value

        guard let pid = processInfo.pid else {
            throw AntigravityQuotaReadError.serverNotRunning
        }

        // 2. Discover candidate listening ports
        let ports = try await Task.detached(priority: .userInitiated) {
            try findListeningPorts(for: pid, extensionServerPort: processInfo.extensionServerPort)
        }.value

        guard !ports.isEmpty else {
            throw AntigravityQuotaReadError.portNotFound
        }

        let effectiveSession = session ?? localhostSession

        // 3. Probe and query quota
        var lastError: Error?
        for port in ports {
            do {
                return try await queryQuota(
                    port: port,
                    csrfToken: processInfo.csrfToken,
                    session: effectiveSession
                )
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw lastError
        }
        throw AntigravityQuotaReadError.probeFailed("所有端口均无有效响应")
    }

    // MARK: - Process Discovery

    private struct ServerProcessInfo {
        let pid: pid_t?
        let csrfToken: String?
        let extensionServerPort: Int?
    }

    private static func findRunningServerProcess() throws -> ServerProcessInfo {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-ax", "-o", "pid=,command="]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        try process.run()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard let output = String(data: data, encoding: .utf8) else {
            throw AntigravityQuotaReadError.serverNotRunning
        }

        var matchedPID: pid_t?
        var matchedCsrfToken: String?
        var matchedExtPort: Int?

        let lines = output.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            // Match language server related to Antigravity
            let lower = trimmed.lowercased()
            let isAntigravityServer = (lower.contains("language_server") || lower.contains("language-server"))
                && (lower.contains("antigravity") || lower.contains("agy"))

            if isAntigravityServer {
                let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                if let first = parts.first, let pid = pid_t(first) {
                    matchedPID = pid
                    let cmd = parts.count > 1 ? String(parts[1]) : ""

                    // Extract csrf token: --csrf_token <token> or --csrf_token=<token>
                    if let token = extractArgument(named: "--csrf_token", from: cmd) {
                        matchedCsrfToken = token
                    } else if let token = extractArgument(named: "--extension_server_csrf_token", from: cmd) {
                        matchedCsrfToken = token
                    }

                    // Extract extension server port if available
                    if let portStr = extractArgument(named: "--extension_server_port", from: cmd),
                       let p = Int(portStr) {
                        matchedExtPort = p
                    }
                    break
                }
            }
        }

        return ServerProcessInfo(
            pid: matchedPID,
            csrfToken: matchedCsrfToken,
            extensionServerPort: matchedExtPort
        )
    }

    private static func extractArgument(named name: String, from commandLine: String) -> String? {
        let patterns = [
            name + "=(.+?)(?:\\s+|$)",
            name + "\\s+([^\\s]+)"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: commandLine, range: NSRange(location: 0, length: commandLine.utf16.count)),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: commandLine) {
                return String(commandLine[r])
            }
        }
        return nil
    }

    // MARK: - Port Discovery

    private static func findListeningPorts(for pid: pid_t, extensionServerPort: Int?) throws -> [Int] {
        var ports: [Int] = []
        if let extensionServerPort, extensionServerPort > 0 {
            ports.append(extensionServerPort)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", "\(pid)"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        try process.run()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if let output = String(data: data, encoding: .utf8) {
            // Lines format: language_ 57611 bsstxbel 7u IPv4 ... TCP localhost:63445 (LISTEN)
            let regex = try? NSRegularExpression(pattern: #"(?::|localhost:)(\d+)\s+\(LISTEN\)"#)
            let nsOutput = output as NSString
            let matches = regex?.matches(in: output, range: NSRange(location: 0, length: output.utf16.count)) ?? []
            for match in matches {
                if match.numberOfRanges > 1 {
                    let portStr = nsOutput.substring(with: match.range(at: 1))
                    if let port = Int(portStr), !ports.contains(port) {
                        ports.append(port)
                    }
                }
            }
        }

        return ports
    }

    // MARK: - Query RPC

    private static func queryQuota(
        port: Int,
        csrfToken: String?,
        session: URLSession
    ) async throws -> AntigravityQuotaSummary {
        // 1. First try RetrieveUserQuotaSummary
        if let summaryURL = URL(string: "https://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary") {
            var request = URLRequest(url: summaryURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 3
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            if let csrfToken, !csrfToken.isEmpty {
                request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            }
            request.httpBody = Data("{}".utf8)

            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    return try parseQuotaSummaryResponse(data)
                }
            } catch {
                // Ignore and try GetUserStatus fallback
            }
        }

        // 2. Fallback to GetUserStatus
        if let statusURL = URL(string: "https://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/GetUserStatus") {
            var request = URLRequest(url: statusURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 3
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            if let csrfToken, !csrfToken.isEmpty {
                request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            }
            let body = #"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#
            request.httpBody = Data(body.utf8)

            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return try parseUserStatusResponse(data)
            }
        }

        throw AntigravityQuotaReadError.invalidResponse
    }

    // MARK: - Response Parsers

    public static func parseQuotaSummaryResponse(_ data: Data, now: Date = Date()) throws -> AntigravityQuotaSummary {
        guard let rawJson = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AntigravityQuotaReadError.invalidResponse
        }

        let json = (rawJson["response"] as? [String: Any]) ?? rawJson

        // User info if present
        let userStatus = (json["userStatus"] as? [String: Any]) ?? (rawJson["userStatus"] as? [String: Any])
        let userEmail = userStatus?["userEmail"] as? String
        let userTier = (userStatus?["userTier"] as? String) ?? (json["userTier"] as? String) ?? (rawJson["userTier"] as? String)

        // Find groups container: top-level "groups", or under "quotaSummary.groups"
        var rawGroups: [[String: Any]] = []
        if let g = json["groups"] as? [[String: Any]] {
            rawGroups = g
        } else if let qs = json["quotaSummary"] as? [String: Any], let g = qs["groups"] as? [[String: Any]] {
            rawGroups = g
        } else if let qs = rawJson["quotaSummary"] as? [String: Any], let g = qs["groups"] as? [[String: Any]] {
            rawGroups = g
        }

        guard !rawGroups.isEmpty else {
            // If groups is empty, try parsing as UserStatus fallback
            return try parseUserStatusResponse(data, now: now)
        }

        var parsedGroups: [AntigravityQuotaGroup] = []

        var gemini5h: Double?
        var gemini5hReset: Date?
        var geminiWeekly: Double?
        var geminiWeeklyReset: Date?

        var claude5h: Double?
        var claude5hReset: Date?
        var claudeWeekly: Double?
        var claudeWeeklyReset: Date?

        var anyLimitReached = false

        for rawGroup in rawGroups {
            let groupName = (rawGroup["displayName"] as? String) ?? "Quota"
            let desc = rawGroup["description"] as? String
            let rawBuckets = (rawGroup["buckets"] as? [[String: Any]]) ?? []

            var groupBuckets: [AntigravityQuotaBucket] = []

            for rawBucket in rawBuckets {
                let bucketId = (rawBucket["bucketId"] as? String) ?? ""
                let bucketName = (rawBucket["displayName"] as? String) ?? bucketId
                let window = rawBucket["window"] as? String
                let disabled = (rawBucket["disabled"] as? Bool) ?? false
                let resetDesc = rawBucket["resetDescription"] as? String

                // Remaining fraction can be direct or inside "remaining"
                var fraction: Double? = (rawBucket["remainingFraction"] as? NSNumber)?.doubleValue
                if fraction == nil, let rem = rawBucket["remaining"] as? [String: Any] {
                    fraction = (rem["remainingFraction"] as? NSNumber)?.doubleValue
                }

                // Reset time can be ISO string or epoch
                var resetTime: Date?
                if let resetStr = rawBucket["resetTime"] as? String {
                    resetTime = parseISO8601Date(resetStr)
                } else if let resetEpoch = (rawBucket["resetTime"] as? NSNumber)?.doubleValue {
                    resetTime = Date(timeIntervalSince1970: resetEpoch > 1e11 ? resetEpoch / 1000 : resetEpoch)
                }

                let bucket = AntigravityQuotaBucket(
                    bucketId: bucketId,
                    displayName: bucketName,
                    window: window,
                    remainingFraction: fraction,
                    resetTime: resetTime,
                    resetDescription: resetDesc,
                    disabled: disabled
                )
                groupBuckets.append(bucket)
                if disabled { continue }

                if fraction != nil && (fraction ?? 0) <= 0.001 {
                    anyLimitReached = true
                }

                let isGeminiGroup = groupName.lowercased().contains("gemini")
                let isClaudeOrGPTGroup = groupName.lowercased().contains("claude") || groupName.lowercased().contains("gpt")

                if bucket.isFiveHour {
                    if isGeminiGroup && gemini5h == nil {
                        gemini5h = bucket.remainingPercent
                        gemini5hReset = bucket.resetTime
                    } else if isClaudeOrGPTGroup && claude5h == nil {
                        claude5h = bucket.remainingPercent
                        claude5hReset = bucket.resetTime
                    }
                } else if bucket.isWeekly {
                    if isGeminiGroup && geminiWeekly == nil {
                        geminiWeekly = bucket.remainingPercent
                        geminiWeeklyReset = bucket.resetTime
                    } else if isClaudeOrGPTGroup && claudeWeekly == nil {
                        claudeWeekly = bucket.remainingPercent
                        claudeWeeklyReset = bucket.resetTime
                    }
                }
            }

            parsedGroups.append(AntigravityQuotaGroup(
                displayName: groupName,
                description: desc,
                buckets: groupBuckets
            ))
        }

        return AntigravityQuotaSummary(
            planName: userTier,
            userEmail: userEmail,
            groups: parsedGroups,
            geminiFiveHourRemaining: gemini5h,
            geminiFiveHourResetAt: gemini5hReset,
            geminiWeeklyRemaining: geminiWeekly,
            geminiWeeklyResetAt: geminiWeeklyReset,
            claudeFiveHourRemaining: claude5h,
            claudeFiveHourResetAt: claude5hReset,
            claudeWeeklyRemaining: claudeWeekly,
            claudeWeeklyResetAt: claudeWeeklyReset,
            limitReached: anyLimitReached,
            lastUpdated: now
        )
    }

    public static func parseUserStatusResponse(_ data: Data, now: Date = Date()) throws -> AntigravityQuotaSummary {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AntigravityQuotaReadError.invalidResponse
        }

        let userStatus = (json["userStatus"] as? [String: Any]) ?? json
        let userEmail = userStatus["userEmail"] as? String
        let userTier = userStatus["userTier"] as? String

        var buckets: [AntigravityQuotaBucket] = []
        var gemini5h: Double?
        var gemini5hReset: Date?
        var claude5h: Double?
        var claude5hReset: Date?

        if let cascade = userStatus["cascadeModelConfigData"] as? [String: Any],
           let clientModels = cascade["clientModelConfigs"] as? [String: Any] {
            for (modelKey, modelVal) in clientModels {
                guard let config = modelVal as? [String: Any],
                      let quota = config["quotaInfo"] as? [String: Any] else { continue }

                let fraction = quota["remainingFraction"] as? Double
                var resetTime: Date?
                if let resetStr = quota["resetTime"] as? String {
                    resetTime = parseISO8601Date(resetStr)
                }

                let bucket = AntigravityQuotaBucket(
                    bucketId: modelKey,
                    displayName: modelKey,
                    remainingFraction: fraction,
                    resetTime: resetTime,
                    disabled: false
                )
                buckets.append(bucket)

                let lowerKey = modelKey.lowercased()
                if lowerKey.contains("gemini") && gemini5h == nil {
                    gemini5h = bucket.remainingPercent
                    gemini5hReset = bucket.resetTime
                } else if (lowerKey.contains("claude") || lowerKey.contains("gpt")) && claude5h == nil {
                    claude5h = bucket.remainingPercent
                    claude5hReset = bucket.resetTime
                }
            }
        }

        // If no cascade config, check direct model quotas
        if buckets.isEmpty {
            throw AntigravityQuotaReadError.invalidResponse
        }

        let group = AntigravityQuotaGroup(displayName: "Models", buckets: buckets)
        return AntigravityQuotaSummary(
            planName: userTier,
            userEmail: userEmail,
            groups: [group],
            geminiFiveHourRemaining: gemini5h ?? buckets.first?.remainingPercent,
            geminiFiveHourResetAt: gemini5hReset ?? buckets.first?.resetTime,
            geminiWeeklyRemaining: nil,
            geminiWeeklyResetAt: nil,
            claudeFiveHourRemaining: claude5h,
            claudeFiveHourResetAt: claude5hReset,
            claudeWeeklyRemaining: nil,
            claudeWeeklyResetAt: nil,
            limitReached: (gemini5h ?? 100) <= 0.001,
            lastUpdated: now
        )
    }

    private static func parseISO8601Date(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) { return date }

        let customFormatter = DateFormatter()
        customFormatter.locale = Locale(identifier: "en_US_POSIX")
        for format in [
            "yyyy-MM-dd'T'HH:mm:ssZZZZZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSSZZZZZ",
            "yyyy-MM-dd HH:mm:ss"
        ] {
            customFormatter.dateFormat = format
            if let date = customFormatter.date(from: string) { return date }
        }
        return nil
    }
}
