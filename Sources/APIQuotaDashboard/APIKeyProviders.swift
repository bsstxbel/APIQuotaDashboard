import Foundation

extension BalanceService {
    func fetchKimi() async {
        guard let key = await credential(for: .kimi),
              let url = URL(string: "https://api.moonshot.cn/v1/users/me/balance") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        do {
            let (data, _) = try await performRequest(request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = root["data"] as? [String: Any],
                  let available = number(values["available_balance"]) else {
                throw queryError("Kimi 返回数据缺少可用余额")
            }
            let cash = number(values["cash_balance"]) ?? 0
            let voucher = number(values["voucher_balance"]) ?? 0
            await setExternalSummary(
                title: String(format: "%.2f", available),
                rows: [
                    ("可用余额", String(format: "¥%.2f", available)),
                    ("现金余额", String(format: "¥%.2f", cash)),
                    ("代金券余额", String(format: "¥%.2f", voucher))
                ], metric: UsageMetric("余额", "CNY", available)
            )
        } catch { await setExternalError(.kimi, error) }
    }

    func fetchQwen() async {
        guard let key = await credential(for: .qwen) else { return }
        let workspace = qwenWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard Self.validWorkspace(workspace) != nil else {
            await reportMissingWorkspace()
            return
        }
        guard let url = URL(string: "https://\(workspace).cn-beijing.maas.aliyuncs.com/api/v1/models/limits?page_no=1&page_size=100") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        do {
            let (data, _) = try await performRequest(request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let output = root["output"] as? [String: Any],
                  let quotas = output["quotas"] as? [[String: Any]] else {
                throw queryError("通义千问返回数据缺少模型限额")
            }
            var rows: [(String, String)] = [("可查询模型", "\(quotas.count) 个")]
            for quota in quotas.prefix(7) {
                let model = quota["model"] as? String ?? "未知模型"
                let limit = quota["workspace_limit"] as? [String: Any]
                    ?? quota["model_limit"] as? [String: Any]
                if let usage = number(limit?["usage_limit"]) {
                    rows.append((model, formatTokens(usage) + " tokens"))
                } else if let requestLimit = number(limit?["request_limit"]) {
                    rows.append((model, String(format: "%.0f 次/周期", requestLimit)))
                }
            }
            await setExternalSummary(title: "\(quotas.count)模", rows: rows)
        } catch { await setExternalError(.qwen, error) }
    }

    func fetchMiniMax() async {
        guard let key = await credential(for: .minimax),
              let url = URL(string: "https://www.minimaxi.com/v1/token_plan/remains") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        do {
            let (data, _) = try await performRequest(request)
            let object = try JSONSerialization.jsonObject(with: data)
            guard let values = Self.planBalances(object), let first = values.first else {
                throw queryError("MiniMax 未返回有效套餐余量，请检查凭证和套餐")
            }
            let amount = Double(first.1)
            let metric = amount.map { UsageMetric("套餐余量", "次", $0) }
            await setExternalSummary(title: first.1, rows: Array(values.prefix(8)), metric: metric)
        } catch { await setExternalError(.minimax, error) }
    }

    func fetchClaude() async {
        guard let key = await credential(for: .claude) else { return }
        let formatter = ISO8601DateFormatter()
        let ending = Date()
        let starting = Calendar.current.date(byAdding: .day, value: -7, to: ending) ?? ending
        var components = URLComponents(string: "https://api.anthropic.com/v1/organizations/usage_report/messages")
        components?.queryItems = [
            URLQueryItem(name: "starting_at", value: formatter.string(from: starting)),
            URLQueryItem(name: "ending_at", value: formatter.string(from: ending)),
            URLQueryItem(name: "bucket_width", value: "1d")
        ]
        guard let url = components?.url else { return }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.timeoutInterval = 20
        do {
            let buckets = try await usagePages(request)
            let total = try Self.claudeTokens(buckets)
            let rows: [(String, String)] = [
                ("统计范围", "最近 7 天组织 API 用量"),
                ("Token 合计", formatTokens(total))
            ]
            var days = [Date:Double]()
            for bucket in buckets {
                if let day = Self.reportDay(bucket) { days[day,default:0] += try Self.claudeTokens([bucket]) }
            }
            await setExternalSummary(title: formatTokens(total), rows: rows,
                metric:days.isEmpty ? nil : UsageMetric("每日用量","Token",total,dailyReport:days))
        } catch { await setExternalError(.claude, error) }
    }

    func fetchOpenAI() async {
        guard let key = await credential(for: .openai) else { return }
        let startTime = Int(Date().addingTimeInterval(-30 * 24 * 60 * 60).timeIntervalSince1970)
        var components = URLComponents(string: "https://api.openai.com/v1/organization/costs")
        components?.queryItems = [
            URLQueryItem(name: "start_time", value: String(startTime)),
            URLQueryItem(name: "bucket_width", value: "1d"),
            URLQueryItem(name: "limit", value: "30")
        ]
        guard let url = components?.url else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        do {
            let buckets = try await usagePages(request)
            var days = [Date:Double]()
            var costsByCurrency: [String: Double] = [:]
            for bucket in buckets {
                let day = Self.reportDay(bucket)
                if let day { days[day,default:0] += 0 }
                guard let results = bucket["results"] as? [[String: Any]] else { throw queryError("成本明细不完整") }
                for result in results {
                    guard let amount = result["amount"] as? [String: Any],
                          let value = number(amount["value"]) else { throw queryError("成本金额缺失") }
                    let currency = (amount["currency"] as? String ?? "usd").uppercased()
                    costsByCurrency[currency, default: 0] += value
                    if let day { days[day,default:0] += value }
                }
            }
            guard costsByCurrency.count <= 1 else { throw queryError("成本包含多种货币，无法直接合计") }
            let currency = costsByCurrency.keys.first ?? "USD"
            let total = costsByCurrency[currency] ?? 0
            let symbol = self.symbol(for: currency)
            await setExternalSummary(
                title: symbol + String(format: "%.2f", total),
                rows: [
                    ("最近 30 天成本", symbol + String(format: "%.2f", total)),
                    ("统计天数", "\(buckets.count) 天"),
                    ("接口口径", "组织 Costs API")
                ], metric:days.isEmpty ? nil : UsageMetric("每日成本",currency,total,dailyReport:days)
            )
        } catch { await setExternalError(.openai, error) }
    }

    func fetchOpenRouter() async {
        guard let key = await credential(for: .openrouter),
              let url = URL(string: "https://openrouter.ai/api/v1/credits") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        do {
            let (data, _) = try await performRequest(request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = root["data"] as? [String: Any],
                  let total = number(values["total_credits"]),
                  let usage = number(values["total_usage"]) else {
                throw queryError("OpenRouter 返回数据缺少额度信息")
            }
            let remaining = max(0, total - usage)
            await setExternalSummary(
                title: "$" + String(format: "%.2f", remaining),
                rows: [
                    ("剩余额度", "$" + String(format: "%.2f", remaining)),
                    ("已购额度", "$" + String(format: "%.2f", total)),
                    ("累计用量", "$" + String(format: "%.2f", usage))
                ],
                fractionRemaining: total > 0 ? remaining / total : nil,
                metric: UsageMetric("余额", "USD", remaining, capacity: total)
            )
        } catch { await setExternalError(.openrouter, error) }
    }

    func fetchSiliconFlow() async {
        guard let key = await credential(for: .siliconflow),
              let url = URL(string: "https://api.siliconflow.cn/v1/user/info") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        do {
            let (data, _) = try await performRequest(request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = root["data"] as? [String: Any],
                  let total = number(values["totalBalance"] ?? values["total_balance"] ?? values["balance"]) else {
                throw queryError("硅基流动返回数据缺少账户余额")
            }
            let gift = number(values["balance"]) ?? 0
            let charged = number(values["chargeBalance"] ?? values["charge_balance"]) ?? max(0, total - gift)
            await setExternalSummary(
                title: "¥" + String(format: "%.2f", total),
                rows: [
                    ("总余额", "¥" + String(format: "%.2f", total)),
                    ("充值余额", "¥" + String(format: "%.2f", charged)),
                    ("赠送余额", "¥" + String(format: "%.2f", gift))
                ], metric: UsageMetric("余额", "CNY", total)
            )
        } catch { await setExternalError(.siliconflow, error) }
    }

    private func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }

    private func usagePages(_ original: URLRequest) async throws -> [[String: Any]] {
        var request = original
        var seen = Set<String>()
        var buckets = [[String: Any]]()
        while true {
            let (data, _) = try await performRequest(request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let page = root["data"] as? [[String: Any]] else { throw queryError("统计数据缺失") }
            buckets += page
            guard root["has_more"] as? Bool == true || root["next_page"] as? String != nil else { return buckets }
            guard let cursor = root["next_page"] as? String, !cursor.isEmpty,
                  seen.count < 50, seen.insert(cursor).inserted,
                  let url = original.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else { throw queryError("统计分页不完整") }
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "page", value: cursor)]
            guard let next = parts.url else { throw queryError("统计分页异常") }
            request.url = next
        }
    }

    static func reportDay(_ bucket:[String:Any]) -> Date? {
        let date: Date
        if let seconds = bucket["start_time"] as? NSNumber {
            date = Date(timeIntervalSince1970:seconds.doubleValue)
        } else if let iso = bucket["starting_at"] as? String {
            let parser = ISO8601DateFormatter()
            parser.formatOptions.insert(.withFractionalSeconds)
            guard let parsed = parser.date(from:iso) ?? ISO8601DateFormatter().date(from:iso) else { return nil }
            date = parsed
        } else { return nil }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        return calendar.startOfDay(for:date)
    }

    static func claudeTokens(_ buckets: [[String: Any]]) throws -> Double {
        var sum = 0.0
        for bucket in buckets {
            guard let rows = bucket["results"] as? [[String: Any]] else { throw CocoaError(.coderReadCorrupt) }
            for row in rows {
                func value(_ name: String) -> Double? { (row[name] as? NSNumber)?.doubleValue }
                if let total = value("total_tokens") { sum += total; continue }
                guard let output = value("output_tokens") else { throw CocoaError(.coderReadCorrupt) }
                sum += output
                if let input = value("uncached_input_tokens") {
                    sum += input
                    sum += value("cache_read_input_tokens") ?? 0
                    let cache = row["cache_creation"] as? [String: Any]
                    let created = ["ephemeral_5m_input_tokens", "ephemeral_1h_input_tokens"]
                        .compactMap { (cache?[$0] as? NSNumber)?.doubleValue }.reduce(0, +)
                    sum += value("cache_creation_input_tokens") ?? created
                } else if let input = value("input_tokens") { sum += input }
                else { throw CocoaError(.coderReadCorrupt) }
            }
        }
        return sum
    }

    static func planBalances(_ object: Any) -> [(String, String)]? {
        guard let root = object as? [String: Any], root["error"] == nil || root["error"] is NSNull else { return nil }
        for status in [root["base_resp"], root["status"], root].compactMap({ $0 as? [String: Any] }) {
            if let code = status["status_code"] ?? status["code"], !["0", "200"].contains(String(describing: code)) { return nil }
        }
        let body = root["data"] as? [String: Any] ?? root
        let models = body["model_remains"] as? [[String: Any]] ?? [body]
        var result = [(String, String)]()
        for model in models {
            let name = model["model_name"] as? String ?? "套餐"
            for (field, label) in [("current_interval_remaining_count", "当前周期"), ("current_weekly_remaining_count", "本周"),
                                   ("remaining_count", "剩余"), ("remaining", "剩余"), ("remain", "剩余")] {
                if let raw = model[field], let n = Double(String(describing: raw)), n.isFinite, n >= 0 {
                    result.append((name + " " + label, String(describing: raw)))
                }
            }
        }
        return result.isEmpty ? nil : result
    }
}
