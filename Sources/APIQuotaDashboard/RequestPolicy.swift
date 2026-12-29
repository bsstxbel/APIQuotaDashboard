import Foundation

typealias QuotaTransport = (URLRequest) async throws -> (Data, URLResponse)

extension BalanceService {
    actor Cooldowns {
        private var entries: [String: (until: Date, failures: Int, code: Int)] = [:]

        func active(_ scope: String, now: Date) -> (Date, Int)? {
            guard let entry = entries[scope], now < entry.until else { return nil }
            return (entry.until, entry.code)
        }

        func clear(_ scope: String) { entries[scope] = nil }

        func record(_ scope: String, code: Int, header: String?, now: Date) -> Date {
            entries = entries.filter { $0.value.until > now.addingTimeInterval(-3600) }
            let failures = min(5, (entries[scope]?.failures ?? 0) + 1)
            var delay = min(300, 30 << (failures - 1))
            if let value = header?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if let seconds = Int(value), seconds >= 0 {
                    delay = min(seconds, 253402300799)
                } else {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.timeZone = TimeZone(secondsFromGMT: 0)
                    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
                    if let date = formatter.date(from: value) {
                        delay = max(0, Int(ceil(date.timeIntervalSince(now))))
                    }
                }
            }
            let until = max(entries[scope]?.until ?? now, now.addingTimeInterval(Double(delay)))
            entries[scope] = (until, failures, code)
            return until
        }
    }

    private static func cooldownError(_ code: Int, until: Date) -> HTTPFailure {
        let time = DateFormatter.localizedString(from: until,
            dateStyle: Calendar.current.isDateInToday(until) ? .none : .short, timeStyle: .medium)
        let reason = code == 429 ? "请求受限" : "服务繁忙"
        return HTTPFailure(code: code, message: reason + "，" + time + " 后可刷新", retryAt: until)
    }

    struct HTTPFailure: LocalizedError {
        let code: Int
        let message: String
        var errorDescription: String? { message }
        var retryAt: Date? = nil
        var retryable: Bool { code == 429 || (500...599).contains(code) }
    }

    // Retry reads once. Allow one more handshake after a generic TLS interruption,
    // but never retry certificate, login, permission or cancellation errors.
    static func requestWithRetry(
        cooldowns: Cooldowns = Cooldowns(), scope: String = "",
        passClientErrors: Bool = false,
        now: () -> Date = Date.init,
        pause: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
        send: (Int) async throws -> (Data, URLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                if let (until, code) = await cooldowns.active(scope, now: now()) {
                    throw cooldownError(code, until: until)
                }
                try Task.checkCancellation()
                let (data, response) = try await send(attempt)
                guard let http = response as? HTTPURLResponse else {
                    throw HTTPFailure(code: 0, message: "服务器返回了无效响应")
                }
                try Task.checkCancellation()
                if (200..<300).contains(http.statusCode) {
                    await cooldowns.clear(scope)
                    return (data, http)
                }
                if passClientErrors && (400..<500).contains(http.statusCode) && http.statusCode != 429 {
                    return (data, http)
                }
                let header = http.value(forHTTPHeaderField: "Retry-After")
                if http.statusCode == 429 || (http.statusCode == 503 && header != nil) {
                    let until = await cooldowns.record(scope, code: http.statusCode, header: header, now: now())
                    throw cooldownError(http.statusCode, until: until)
                }
                throw HTTPFailure(code: http.statusCode, message: httpErrorMessage(statusCode: http.statusCode, data: data))
            } catch {
                try Task.checkCancellation()
                if (error as? HTTPFailure)?.retryAt != nil { throw error }
                let retryable = isTransientNetworkError(error) || (error as? HTTPFailure)?.retryable == true
                let maxRetries = (error as? URLError)?.code == .secureConnectionFailed ? 2 : 1
                guard retryable, attempt < maxRetries else { throw error }
                try await pause(attempt == 0 ? 650_000_000 : 1_600_000_000)
                attempt += 1
            }
        }
    }

    static func isProxyFailure(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == "kCFErrorDomainCFNetwork", [306, 310].contains(e.code) { return true }
        guard let cause = e.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return cause.domain == "kCFErrorDomainCFNetwork" && [306, 310].contains(cause.code)
    }

    static func message(for error: Error) -> String {
        if isProxyFailure(error) { return "代理连接失败，请检查代理服务。连接恢复后将自动刷新" }
        if (error as? URLError)?.code == .notConnectedToInternet { return "网络已断开，联网后将自动刷新" }
        return sanitizedErrorMessage(error.localizedDescription)
    }

    static func isTransientNetworkError(_ error: Error) -> Bool {
        if isProxyFailure(error) { return true }
        guard let error = error as? URLError else { return false }
        return [
            .secureConnectionFailed, .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
            .dnsLookupFailed, .notConnectedToInternet, .internationalRoamingOff,
            .callIsActive, .dataNotAllowed
        ].contains(error.code)
    }

    static func httpErrorMessage(statusCode: Int, data: Data) -> String {
        let detail = apiErrorDetail(from: data)
        let headline: String
        switch statusCode {
        case 401: headline = "凭证无效或已过期"
        case 403: headline = "凭证权限不足"
        case 404: headline = "额度接口不存在或已变更"
        case 429: headline = "请求过于频繁，请稍后重试"
        case 500..<600: headline = "服务暂时不可用"
        default: headline = "请求失败（HTTP \(statusCode)）"
        }
        guard let detail, !detail.isEmpty else { return headline }
        return headline + "：" + sanitizedErrorMessage(detail)
    }

    private static func apiErrorDetail(from data: Data) -> String? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let root = object as? [String: Any] {
            if let error = root["error"] as? [String: Any] {
                return error["message"] as? String ?? error["msg"] as? String
            }
            return root["message"] as? String ?? root["msg"] as? String
        }
        return nil
    }

    static func sanitizedErrorMessage(_ rawMessage: String) -> String {
        var message = rawMessage
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let patterns = [
            "(?i)(bearer\\s+)[^\\s,;\\\"]+",
            "(?i)\\b(sk(?:-[a-z0-9]+)?-[a-z0-9_-]{8,})\\b",
            "(?i)(api[_ -]?key|authorization)([\\\"']?\\s*[:=]\\s*[\\\"']?)[^\\s,;\\\"'}]+"
        ]
        for (index, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(message.startIndex..<message.endIndex, in: message)
            let replacement = index == 0 ? "$1[已隐藏]" : (index == 1 ? "[密钥已隐藏]" : "$1$2[已隐藏]")
            message = regex.stringByReplacingMatches(in: message, range: range, withTemplate: replacement)
        }
        message = message.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
        return String(message.prefix(240))
    }
}
