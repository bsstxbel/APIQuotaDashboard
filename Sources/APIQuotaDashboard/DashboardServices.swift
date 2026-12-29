import AppKit
import Combine
import CryptoKit
import UniformTypeIdentifiers

struct BoardError: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct DisplayPlan: Codable {
    var format = 1
    var platforms: [Provider]
    var selected: Provider
    var interval: Double
    var adaptive: Bool
    var icon: IconAppearance
    var layout: MenuBarDisplayMode
    var period: MenuBarQuotaDisplayMode

    init(_ service: BalanceService) {
        platforms = service.enabledProviders
        selected = service.provider
        interval = service.refreshIntervalSeconds
        adaptive = service.adaptive
        icon = service.iconAppearance
        layout = service.menuBarDisplayMode
        period = service.menuBarQuotaDisplayMode
    }

    func validate() throws {
        guard format == 1, platforms.contains(selected), platforms.allSatisfy(\.supportsQuotaQuery),
              Set(platforms).count == platforms.count, (5...86400).contains(interval) else {
            throw BoardError("配置版本、平台列表或刷新间隔无效")
        }
    }
}

private final class FixedEndpoint: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct Endpoint: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var address = ""
    var path = "data.balance"
    var unit = "元"
    var auth = "Bearer"
    var key: String { id.uuidString }
    // Bind secrets to their destination. Editing an address never transfers a key.
    var vault: String { "com.bsstxbel.api-quota-dashboard.custom." + address }
    func validate() throws -> URL {
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.count <= 40,
              !path.isEmpty, unit.count <= 12, ["Bearer","X-API-Key","无"].contains(auth),
              let u = URL(string: address), u.scheme == "https", u.host?.isEmpty == false,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else {
            throw BoardError("请填写名称、字段路径和不含账号、参数或片段的 HTTPS 地址")
        }
        return u
    }

    func parse(_ data: Data) throws -> String { format(try number(data)) }
    func number(_ data: Data) throws -> Double {
        let invalid = BoardError("未找到数值，请检查 JSON 字段路径")
        guard data.count <= 2_000_000, var item = try? JSONSerialization.jsonObject(with:data) else { throw invalid }
        for part in path.components(separatedBy: ".") {
            if let value = (item as? [String:Any])?[part] { item = value }
            else if let array = item as? [Any], let i = Int(part), array.indices.contains(i) { item = array[i] }
            else { throw invalid }
        }
        guard CFGetTypeID(item as CFTypeRef) != CFBooleanGetTypeID(),
              let value = Double(String(describing:item)), value.isFinite else { throw invalid }
        return value
    }
    func format(_ value:Double) -> String {
        return value.formatted(.number.precision(.fractionLength(0...8))) + (unit.isEmpty ? "" : " " + unit)
    }

    func fetch(_ config: URLSessionConfiguration, cooldowns: BalanceService.Cooldowns, input: String = "") async throws -> (text:String,value:Double,account:String) {
        var account = "public"
        var req = URLRequest(url: try validate(), timeoutInterval: 18)
        if auth != "无" {
            guard let token = input.isEmpty ? DeepSeekKeychain.apiKey(account:key,service:vault) : input,
                  !token.isEmpty, token.rangeOfCharacter(from:.newlines) == nil else { throw BoardError("请填写密钥") }
            account = UsageHistory.identity(token)
            if auth == "Bearer" { req.setValue("Bearer " + token, forHTTPHeaderField:"Authorization") }
            else { req.setValue(token,forHTTPHeaderField:"X-API-Key") }
        }
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration:config,delegate:FixedEndpoint(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (data,_) = try await BalanceService.requestWithRetry(cooldowns:cooldowns,scope:key) { _ in
            try await session.data(for:req)
        }
        let value = try number(data)
        return (format(value),value,UsageHistory.identity(address + "|" + path + "|" + account))
    }
}

struct Check {
    var when = Date()
    var ms: Int
    var error: String?
}

struct ReadingState {
    var rows: [(String,String)] = []
    var updated: Date?
    var started: Date?
    var checks: [Check] = []
    var busy = false
    var resets: [String: Date] = [:]
    var balanceTrackID: String?

    static func percent(_ row: (String,String)) -> Double? {
        guard !["已用","消耗","使用率","占用"].contains(where:row.0.contains),
              row.1.hasSuffix("%"), let n = Double(row.1.dropLast().trimmingCharacters(in:.whitespaces)),
              (0...100).contains(n) else { return nil }
        return n
    }
    func stale(at now:Date, interval:Double) -> Bool {
        guard let updated else { return false }
        return now.timeIntervalSince(updated) > max(300,interval * 3) ||
            resets.values.contains { $0 > updated && $0 <= now }
    }
    func lowest(at now:Date, interval:Double) -> Double? {
        guard updated != nil, checks.last?.error == nil, !stale(at:now,interval:interval) else { return nil }
        return rows.compactMap(Self.percent).min()
    }
    static func countdown(to date:Date, now:Date) -> String {
        guard date > now else { return "已到重置时间" }
        let minutes = Int(ceil(date.timeIntervalSince(now)/60))
        let parts = [(minutes/1440,"天"),(minutes/60%24,"小时"),(minutes%60,"分")]
        return "还有 " + parts.filter { $0.0 > 0 }.map { String($0.0)+" "+$0.1 }.joined(separator:" ")
    }
    var rate: String {
        guard !checks.isEmpty else { return "—" }
        return String(format:"%.0f%%",100 * Double(checks.filter { $0.error == nil }.count) / Double(checks.count))
    }
    mutating func finish(_ error: String?) {
        guard busy, let started else { return }
        busy = false
        checks = Array(checks.suffix(29)) + [Check(ms:max(0,Int(-started.timeIntervalSinceNow * 1000)),error:error)]
    }
}

final class BoardModel: ObservableObject {
    let main: BalanceService
    @Published var page: Panel = .home
    @Published var states: [String:ReadingState] = [:]
    @Published private(set) var endpoints: [Endpoint] = []
    @Published var notice = ""
    private var workers: [Provider:BalanceService] = [:]
    private let cooldowns = BalanceService.Cooldowns()
    private var timer: Timer?
    private var settings: SettingsWindowController?
    private let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".api-quota-dashboard/endpoints.json")
    private var damaged = false

    init(_ main: BalanceService) {
        self.main = main
        main.invalidateReading = { [weak self] p in
            self?.main.history.invalidate(p.rawValue)
            self?.workers[p] = nil
            self?.states[p.rawValue] = nil
        }
        if FileManager.default.fileExists(atPath:file.path) {
            do { endpoints = try JSONDecoder().decode([Endpoint].self,from:Data(contentsOf:file)) }
            catch { damaged = true; notice = "自定义平台文件读取失败，已停止写入以保护原文件。" }
        }
        changed()
    }
    func settingsView(_ panel: Panel) -> NSView {
        if settings == nil { settings = SettingsWindowController(service:main) }
        return settings!.pages[panel]!
    }
    func apply(_ plan: DisplayPlan) throws {
        try main.importPlan(plan)
        settings = nil
        workers.removeAll()
        states = states.filter { Provider(rawValue:$0.key) == nil }
        changed()
    }
    var ids: [String] { main.enabledProviders.map(\.rawValue) + endpoints.map(\.key) }
    func title(_ id: String) -> String {
        Provider(rawValue:id)?.displayName ?? endpoints.first { $0.key == id }?.name ?? ""
    }
    func changed() {
        settings?.syncMenuBarQuotaDisplayMode()
        workers = workers.filter { main.enabledProviders.contains($0.key) && $0.key != main.provider }
        states = states.filter { ids.contains($0.key) }
        // Switching the active platform cancels its old request without a completion.
        for p in main.enabledProviders where p != main.provider && workers[p] == nil && states[p.rawValue]?.busy == true {
            states[p.rawValue]?.busy = false
            states[p.rawValue]?.started = nil
        }
        read(main)
    }
    private func read(_ s: BalanceService) {
        let key = s.provider.rawValue
        var state = states[key] ?? ReadingState()
        guard let attempt = s.lastAttempted else { return }
        if state.started != attempt { state.busy = true; state.started = attempt }
        if s.isRefreshing && s.lastUpdated == nil { state.rows = []; state.updated = nil }
        if !s.isRefreshing && state.busy {
            if s !== main, s.errorMessage == nil, let date = s.lastUpdated {
                s.recordUsage(at:date)
            }
            if s.errorMessage != nil && !s.showingCachedReading { main.history.invalidate(key) }
            state.rows = s.currentSummaryRows
            state.resets = [:]
            state.balanceTrackID = s.balanceTrackID
            if let c = s.codexSummary {
                state.resets["每周剩余"] = c.weeklyResetAt
                state.resets["5 小时剩余"] = c.fiveHourResetAt
            }
            if let d = s.doubaoSummary {
                state.resets["5 小时剩余"] = d.shortReset
                state.resets["近 7 天剩余"] = d.weekReset
                if d.shortReset != nil {
                    state.rows.removeAll { $0.0 == "5h 重置" }
                }
            }
            if let a = s.antigravitySummary {
                state.rows.removeAll { $0.0 == "账号" }
                for (name,date) in [("Gemini 5小时",a.geminiFiveHourResetAt),("Gemini 每周",a.geminiWeeklyResetAt),
                                    ("Claude/GPT 5小时",a.claudeFiveHourResetAt),("Claude/GPT 每周",a.claudeWeeklyResetAt)] {
                    let label = name + "剩余"
                    if let date, state.rows.contains(where:{ $0.0 == label }) {
                        state.resets[label] = date
                        state.rows.removeAll { $0.0 == name.replacingOccurrences(of:"小时",with:"h") + "重置" }
                    }
                }
            }
            if let raw = s.volcPlanSummary?.primaryPeriod?.resetAt {
                state.resets["订阅剩余"] = ISO8601DateFormatter().date(from:raw)
            }
            state.updated = s.lastUpdated
            state.finish(s.errorMessage.map(BalanceService.sanitizedErrorMessage))
        }
        states[key] = state
    }
    func stop() { timer?.invalidate(); timer = nil }
    func start() {
        stop()
        guard page == .home || page == .health || page == .usage else { return }
        refresh(dueOnly:true)
        timer = Timer.scheduledTimer(withTimeInterval:5,repeats:true) { [weak self] _ in self?.refresh(dueOnly:true) }
    }
    func refresh(dueOnly: Bool = false) {
        for id in ids {
            if dueOnly {
                if id == main.provider.rawValue { continue }
                if let start = states[id]?.started, -start.timeIntervalSinceNow < main.refreshIntervalSeconds { continue }
            }
            refreshOne(id)
        }
    }
    func refreshOne(_ id: String) {
        guard states[id]?.busy != true else { return }
        if let p = Provider(rawValue:id) {
            if p == main.provider { if !main.isRefreshing { main.refresh() }; return }
            let worker = workers[p] ?? BalanceService(mirroring:main,provider:p)
            workers[p] = worker
            worker.onUpdate = { [weak self, weak worker] in
                guard let self, let worker, self.workers[p] === worker else { return }
                self.read(worker)
            }
            worker.refresh()
        } else if let e = endpoints.first(where:{ $0.key == id }) {
            let start = Date()
            states[id,default:ReadingState()].started = start
            states[id]?.busy = true
            Task { @MainActor in
                var value: (text:String,value:Double,account:String)?
                var failure: String?
                do { value = try await e.fetch(main.sessionConfiguration(),cooldowns:cooldowns) }
                catch { failure = BalanceService.sanitizedErrorMessage(error.localizedDescription) }
                guard var state = states[id], state.started == start else { return }
                if let value {
                    let now = Date()
                    state.rows = [("余额",value.text)]; state.updated = now
                    main.history.record(source:id,name:e.name,account:value.account,
                                        metrics:[UsageMetric("余额",e.unit,value.value)],now:now,primary:false)
                }
                state.finish(failure)
                states[id] = state
            }
        }
    }
    func save(_ e: Endpoint, token: String, delete: Bool = false) throws {
        guard !damaged else { throw BoardError("请先恢复自定义平台配置文件") }
        let prior = endpoints.first { $0.id == e.id }
        var next = endpoints.filter { $0.id != e.id }
        if !delete {
            _ = try e.validate()
            guard !ids.contains(where:{ $0 != e.key && title($0).caseInsensitiveCompare(e.name) == .orderedSame }) else { throw BoardError("平台名称已使用") }
            if e.auth != "无" && token.isEmpty && (prior?.address != e.address || prior?.auth == "无") {
                throw BoardError("新增或更改接口地址时需要填写密钥")
            }
            next.append(e)
        }
        let data = try JSONEncoder().encode(next)
        let previous = try? Data(contentsOf:file)
        try data.write(to:file,options:.atomic)
        do {
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
            if !delete && e.auth != "无" && !token.isEmpty {
                guard DeepSeekKeychain.save(account:e.key,apiKey:token,service:e.vault) else { throw BoardError("无法保存至钥匙串") }
            }
            if let prior, prior.auth != "无", delete || e.auth == "无" || e.address != prior.address {
                guard DeepSeekKeychain.delete(account:prior.key,service:prior.vault) else { throw BoardError("无法移除旧密钥") }
            }
        } catch {
            if let previous { try previous.write(to:file,options:.atomic) }
            else { try FileManager.default.removeItem(at:file) }
            throw error
        }
        main.history.invalidate(e.key)
        endpoints = next
        states[e.key] = nil
        if !delete { refreshOne(e.key) }
    }
}

final class Releases: ObservableObject {
    static let site = "https://github.com/bsstxbel/APIQuotaDashboard/releases/"
    static let local = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "2.7.0"
    struct Asset: Decodable {
        let name: String
        let browser_download_url: String
        var digest: String?
        func matches(_ data: Data) -> Bool {
            digest == "sha256:" + SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        }
    }
    struct Release: Decodable {
        let tag_name: String
        var body: String?
        var assets: [Asset]?
        var package: Asset? {
            assets?.first { asset in
                asset.name.range(of:"^APIQuotaDashboard-[a-zA-Z0-9.-]+[.]zip$",options:.regularExpression) != nil &&
                asset.browser_download_url == Releases.site + "download/" + tag_name + "/" + asset.name &&
                asset.digest?.hasPrefix("sha256:") == true
            }
        }
    }
    @Published var busy = false
    @Published var status = "尚未检查"
    @Published var update: Release?
    @Published var automatic = !UserDefaults.standard.bool(forKey:"disableChecks") {
        didSet { UserDefaults.standard.set(!automatic,forKey:"disableChecks"); checkIfDue() }
    }
    private var timer: Timer?
    func start() {
        if let tag = UserDefaults.standard.string(forKey:"publicTag"), Self.valid(tag) {
            show(Release(tag_name:tag))
        }
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval:3600,repeats:true) { [weak self] _ in self?.checkIfDue() }
    }
    private func checkIfDue() {
        guard automatic, Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey:"lastReleaseCheck") >= 86400 else { return }
        check()
    }
    private static func valid(_ tag: String) -> Bool {
        tag.range(of:"^v?[0-9]+[.][0-9]+[.][0-9]+$",options:.regularExpression) != nil
    }
    private func show(_ info: Release) {
        update = Self.newer(info.tag_name,than:Self.local) ? info : nil
        status = update == nil ? "没有更新的版本 · 公开版 " + info.tag_name : "发现新版 " + info.tag_name
    }
    func download(_ asset: Asset) {
        guard let url = URL(string:asset.browser_download_url), update?.package?.browser_download_url == asset.browser_download_url else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.zip]
        save.nameFieldStringValue = asset.name
        guard save.runModal() == .OK, let target = save.url else { return }
        busy = true
        status = "正在下载并校验…"
        Task { @MainActor in
            defer { busy = false }
            do {
                let (temp,response) = try await URLSession.shared.download(from:url)
                guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else { throw BoardError("下载失败") }
                let data = try Data(contentsOf:temp,options:.mappedIfSafe)
                guard asset.matches(data) else { status = "校验失败，未保存安装包"; return }
                try data.write(to:target,options:.atomic)
                NSWorkspace.shared.activateFileViewerSelecting([target])
                status = "SHA-256 校验通过，已在访达中显示"
            } catch { status = "下载或写入失败，可从发布页重试" }
        }
    }
    static func newer(_ tag: String, than local: String) -> Bool {
        guard valid(tag) else { return false }
        return tag.trimmingCharacters(in:CharacterSet(charactersIn:"v")).compare(local,options:.numeric) == .orderedDescending
    }
    func check() {
        guard !busy else { return }
        busy = true
        status = "正在检查…"
        Task { @MainActor in
            defer { busy = false }
            let session = URLSession(configuration:.ephemeral)
            defer { session.invalidateAndCancel() }
            do {
                let info: Release
                do {
                    let api = URL(string:"https://api.github.com/repos/bsstxbel/APIQuotaDashboard/releases/latest")!
                    let (data,_) = try await session.data(for:URLRequest(url:api,timeoutInterval:12))
                    info = try JSONDecoder().decode(Release.self,from:data)
                } catch {
                    var request = URLRequest(url:URL(string:Self.site+"latest")!,timeoutInterval:15)
                    request.httpMethod = "HEAD"
                    let (_,res) = try await session.data(for:request)
                    guard let url = res.url, url.absoluteString.hasPrefix(Self.site+"tag/"),
                          (res as? HTTPURLResponse)?.statusCode == 200 else { throw BoardError("无法获取发布信息") }
                    info = Release(tag_name:url.lastPathComponent)
                }
                guard Self.valid(info.tag_name) else { throw BoardError("版本号无效") }
                show(info)
                UserDefaults.standard.set(Date().timeIntervalSince1970,forKey:"lastReleaseCheck")
                UserDefaults.standard.set(info.tag_name,forKey:"publicTag")
            } catch { status = "检查失败，请稍后重试或打开发布页" }
        }
    }
}
