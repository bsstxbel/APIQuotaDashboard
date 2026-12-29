import Foundation

// MARK: - Codex Models

struct CodexUsageResponse: Codable {
    let planType: String?
    let rateLimit: CodexRateLimit?

    enum CodingKeys: String, CodingKey {
        case planType = "plan_type"
        case rateLimit = "rate_limit"
    }
}

struct CodexRateLimit: Codable {
    let allowed: Bool?
    let limitReached: Bool?
    let primaryWindow: CodexWindow?
    let secondaryWindow: CodexWindow?

    enum CodingKeys: String, CodingKey {
        case allowed
        case limitReached = "limit_reached"
        case primaryWindow = "primary_window"
        case secondaryWindow = "secondary_window"
    }
}

struct CodexWindow: Codable {
    let usedPercent: Double?
    let limitWindowSeconds: Int?
    let resetAfterSeconds: Int?
    let resetAt: TimeInterval?

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case limitWindowSeconds = "limit_window_seconds"
        case resetAfterSeconds = "reset_after_seconds"
        case resetAt = "reset_at"
    }

    var remainingPercent: Double? {
        guard let usedPercent, usedPercent >= 0 else { return nil }
        return max(0, 100 - usedPercent)
    }

    var resetDate: Date? {
        if let resetAt, resetAt > 0 { return Date(timeIntervalSince1970: resetAt) }
        guard let resetAfterSeconds, resetAfterSeconds >= 0 else { return nil }
        return Date().addingTimeInterval(Double(resetAfterSeconds))
    }

}

struct CodexSummary {
    let planType: String
    let weeklyRemaining: Double?
    let weeklyResetAt: Date?
    let fiveHourRemaining: Double?
    let fiveHourResetAt: Date?
    let limitReached: Bool
    let lastUpdated: Date?
}

// Keep a connection pool across polls, never cookies, credentials or HTTP responses.
// A changed proxy, account or retry gets a new connection with default TLS validation.
actor CodexConnection {
    private var current: URLSession?
    private var account: String?

    func session(for accountID: String, configuration: URLSessionConfiguration, reconnect: Bool) -> URLSession {
        if !reconnect, let current, account == accountID,
           NSDictionary(dictionary: current.configuration.connectionProxyDictionary ?? [:])
                .isEqual(to: configuration.connectionProxyDictionary ?? [:]) {
            return current
        }
        current?.finishTasksAndInvalidate()
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        current = session
        account = accountID
        return session
    }

    deinit { current?.invalidateAndCancel() }
}

extension CodexSummary {
    static func parse(_ data: Data) throws -> CodexSummary {
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(CodexUsageResponse.self, from: data)

        // Parse windows
        var weeklyRemaining: Double? = nil
        var weeklyResetAt: Date? = nil
        var fiveHourRemaining: Double? = nil
        var fiveHourResetAt: Date? = nil

        for window in [decoded.rateLimit?.primaryWindow, decoded.rateLimit?.secondaryWindow].compactMap({ $0 }) {
            guard let remaining = window.remainingPercent else { continue }
            switch window.limitWindowSeconds {
            case 604800:
                weeklyRemaining = remaining
                weeklyResetAt = window.resetDate
            case 18000:
                fiveHourRemaining = remaining
                fiveHourResetAt = window.resetDate
            default: continue
            }
        }

        guard weeklyRemaining != nil || fiveHourRemaining != nil else {
            throw NSError(domain: "APIQuotaDashboard.Query", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Codex 未返回可用的额度窗口"])
        }
        return CodexSummary(
            planType: decoded.planType ?? "unknown",
            weeklyRemaining: weeklyRemaining,
            weeklyResetAt: weeklyResetAt,
            fiveHourRemaining: fiveHourRemaining,
            fiveHourResetAt: fiveHourResetAt,
            limitReached: decoded.rateLimit?.limitReached ?? false,
            lastUpdated: Date()
        )
    }
}
