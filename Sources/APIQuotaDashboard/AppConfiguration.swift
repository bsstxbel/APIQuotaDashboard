import Foundation
import CFNetwork

// MARK: - App Config

struct AppConfig: Codable {
    var provider: Provider
    var apiKey: String?
    var codexProxy: String?
    struct Scale: Codable {
        var previous: Double
        var peak: Double?
    }
    var scales: [String: Scale]?
    var adaptive: Bool?
    var deepSeekLastBalance: Double?
    var deepSeekScaleMax: Double?
    var refreshIntervalSeconds: Double?
    var enabledProviders: [Provider]?
    var selectedDeepSeekAccount: String?
    var useSystemProxy: Bool?
    var iconAppearance: IconAppearance?
    var autoDiscoverProviders: Bool?
    var qwenWorkspaceID: String?
    var providerCatalogVersion: Int?
    var geminiLoginConfirmed: Bool?
    var menuBarDisplayMode: MenuBarDisplayMode?
    var menuBarQuotaDisplayMode: MenuBarQuotaDisplayMode?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case provider, scales, adaptive
        case apiKey = "api_key"
        case codexProxy = "codex_proxy"
        case deepSeekLastBalance = "deepseek_last_balance"
        case deepSeekScaleMax = "deepseek_scale_max"
        case refreshIntervalSeconds = "refresh_interval_seconds"
        case enabledProviders = "enabled_providers"
        case selectedDeepSeekAccount = "selected_deepseek_account"
        case useSystemProxy = "use_system_proxy"
        case iconAppearance = "icon_appearance"
        case autoDiscoverProviders = "auto_discover_providers"
        case qwenWorkspaceID = "qwen_workspace_id"
        case providerCatalogVersion = "provider_catalog_version"
        case geminiLoginConfirmed = "gemini_login_confirmed"
        case menuBarDisplayMode = "menu_bar_display_mode"
        case menuBarQuotaDisplayMode = "menu_bar_quota_display_mode"
    }

    static func load(from url: URL) -> AppConfig {
        if let data = try? Data(contentsOf: url),
           var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let list = dict["enabled_providers"] as? [String] {
                dict["enabled_providers"] = list.filter { Provider(rawValue: $0) != nil }
            }
            if Provider(rawValue: dict["provider"] as? String ?? "") == nil {
                dict["provider"] = (dict["enabled_providers"] as? [String])?.first ?? "deepseek"
            }
            // Recover valid fields individually when an older version cannot decode an option.
            for _ in 0...dict.count {
                do {
                    return try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: dict))
                } catch {
                    let context: DecodingError.Context
                    switch error {
                    case DecodingError.dataCorrupted(let c), DecodingError.typeMismatch(_, let c),
                         DecodingError.keyNotFound(_, let c), DecodingError.valueNotFound(_, let c): context = c
                    default: return defaults()
                    }
                    guard let key = context.codingPath.first?.stringValue, key != "provider",
                          dict.removeValue(forKey: key) != nil else { break }
                }
            }
        }
        return defaults()
    }

    private static func defaults() -> AppConfig {
        return AppConfig(
            provider: .deepseek,
            apiKey: nil,
            codexProxy: nil,
            deepSeekLastBalance: nil,
            deepSeekScaleMax: nil,
            refreshIntervalSeconds: nil,
            enabledProviders: nil,
            selectedDeepSeekAccount: nil,
            useSystemProxy: nil,
            iconAppearance: nil,
            autoDiscoverProviders: nil
            , qwenWorkspaceID: nil
            , providerCatalogVersion: nil
            , geminiLoginConfirmed: nil
            , menuBarDisplayMode: nil
            , menuBarQuotaDisplayMode: nil
        )
    }

    @discardableResult
    func save(to url: URL) -> Bool {
        do {
            var fields: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: url.path) {
                let raw = try Data(contentsOf: url)
                guard let existing = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                fields = existing
                for key in CodingKeys.allCases { fields[key.rawValue] = nil }
            }
            let encoded = try JSONEncoder().encode(self)
            let values = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
            fields.merge(values) { _, new in new }
            let data = try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            NotificationCenter.default.post(name: Self.saveFailed, object: nil)
            return false
        }
    }
    static let saveFailed = Notification.Name("QuotaConfigSaveFailed")

}

// MARK: - Proxy helper

struct ProxySettings {
    let host: String
    let port: Int
    let type: String // "socks5" or "http"

    static func parse(_ url: String) -> ProxySettings? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "socks5://" + trimmed
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              ["socks5", "http", "https"].contains(scheme),
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              let port = components.port,
              (1...65_535).contains(port),
              components.user == nil,
              components.password == nil,
              (components.path.isEmpty || components.path == "/"),
              components.query == nil,
              components.fragment == nil else { return nil }
        return ProxySettings(host: host, port: port, type: scheme == "socks5" ? "socks5" : "http")
    }

    var connectionProxyDictionary: [String: Any] {
        if type == "socks5" {
            return [
                "SOCKSEnable": 1,
                "SOCKSProxy": host,
                "SOCKSPort": port
            ]
        } else {
            return [
                "HTTPEnable": 1,
                "HTTPProxy": host,
                "HTTPPort": port,
                "HTTPSEnable": 1,
                "HTTPSProxy": host,
                "HTTPSPort": port
            ]
        }
    }
}
