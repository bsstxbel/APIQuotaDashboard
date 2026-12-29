import SwiftUI
import UniformTypeIdentifiers

enum QuotaTheme {
    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red:0.49,green:0.79,blue:1) : Color(red:0.10,green:0.40,blue:0.76)
    }

    static func bar(_ scheme: ColorScheme) -> LinearGradient {
        let colors = scheme == .dark
            ? [Color(red:0.36,green:0.64,blue:1), Color(red:0.47,green:0.84,blue:1)]
            : [Color(red:0.24,green:0.55,blue:0.99), Color(red:0.32,green:0.77,blue:1)]
        return LinearGradient(colors:colors,startPoint:.leading,endPoint:.trailing)
    }
}

enum Panel: String, CaseIterable {
    case home = "额度总览", usage = "用量与提醒", health = "平台健康"
    case platforms = "平台选择", accounts = "账号管理", custom = "自定义平台"
    case general = "通用设置", plans = "配置方案", updates = "软件更新"
    var symbol: String {
        switch self {
        case .home: return "chart.pie"
        case .usage: return "chart.bar"
        case .health: return "waveform.path.ecg"
        case .platforms: return "square.stack.3d.up"
        case .accounts: return "person.2"
        case .custom: return "plus.app"
        case .general: return "gearshape"
        case .plans: return "slider.horizontal.3"
        case .updates: return "arrow.down.circle"
        }
    }
}

final class DashboardWindow: NSWindowController, NSWindowDelegate {
    let model: BoardModel
    init(_ service: BalanceService, _ releases: Releases) {
        model = BoardModel(service)
        let window = NSWindow(contentViewController:NSHostingController(rootView:Dashboard(model:model,releases:releases)))
        window.styleMask = [.titled,.closable,.miniaturizable,.resizable]
        window.title = "余刻"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width:960,height:680))
        window.contentMinSize = NSSize(width:824,height:652)
        window.center()
        window.setFrameAutosaveName("QuotaWorkspace")
        super.init(window:window)
        window.delegate = self
    }
    required init?(coder:NSCoder) { nil }
    func present(_ page: Panel) {
        model.page = page
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        model.start()
    }
    func windowWillClose(_ notification: Notification) { model.stop() }
    func windowDidMiniaturize(_ notification: Notification) { model.stop() }
    func windowDidDeminiaturize(_ notification: Notification) { model.start() }
}

private struct SettingsPage: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private extension View {
    func surface() -> some View {
        self.padding(18).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).stroke(.primary.opacity(0.075),lineWidth:1))
    }
}

struct BrandMark: View {
    let id: String
    static let marks: [String:NSImage] = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        var images: [String:NSImage] = [:]
        for p in Provider.allCases {
            guard let file = bundle.url(forResource:p.rawValue,withExtension:"png",subdirectory:"BrandMarks"),
                  let image = NSImage(contentsOf:file) else { continue }
            image.isTemplate = true
            images[p.rawValue] = image
        }
        return images
    }()
    var body: some View {
        Group {
            if let mark = Self.marks[id] {
                Image(nsImage:mark).renderingMode(.template).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName:"square.stack.3d.up").resizable().scaledToFit()
            }
        }.frame(width:19,height:19).foregroundStyle(.primary).accessibilityHidden(true)
    }
}

private struct Dashboard: View {
    @ObservedObject var model: BoardModel
    @ObservedObject var releases: Releases
    @Environment(\.colorScheme) private var scheme
    @AppStorage("overviewSort") private var sort = 0
    @State private var editor: Endpoint?
    @State private var removal: Endpoint?
    @State private var plan: DisplayPlan?
    private var accent: Color { QuotaTheme.ink(scheme) }
    private var ids: [String] {
        let all = model.ids
        if sort == 3 || sort == 4 {
            let now = Date()
            let values = model.states.compactMapValues { $0.lowest(at:now,interval:model.main.refreshIntervalSeconds) }
            return all.sorted { a,b in
                switch (values[a],values[b]) {
                case let (x?,y?): return sort == 3 ? x < y : x > y
                case (_?,nil): return true
                case (nil,_?): return false
                case (nil,nil): return model.states[a]?.checks.last?.error == nil && model.states[b]?.checks.last?.error != nil
                }
            }
        }
        if sort == 1 { return all.sorted { model.title($0).localizedStandardCompare(model.title($1)) == .orderedAscending } }
        if sort == 2 { return all.sorted { (model.states[$0]?.checks.last?.error != nil) && model.states[$1]?.checks.last?.error == nil } }
        return all.sorted { $0 == model.main.provider.rawValue && $1 != $0 }
    }

    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:8) {
                    Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:38,height:38)
                    Text("余刻").font(.system(size:18,weight:.semibold))
                }.padding(.leading,5).padding(.bottom,6)
                group("概览",[.home,.usage,.health])
                group("平台",[.platforms,.accounts,.custom])
                group("偏好",[.general,.plans,.updates])
                Spacer()
                Text("版本  " + Releases.local).font(.callout).foregroundStyle(.secondary).padding(.leading,13)
            }.padding(.horizontal,12).padding(.vertical,20).frame(width:177)
                .background(accent.opacity(0.045)).background(Color(nsColor:.windowBackgroundColor))
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:12) {
                    Text(model.page.rawValue).font(.system(size:20,weight:.semibold))
                    Spacer()
                    if model.page == .home || model.page == .health {
                        Picker("排序",selection:$sort) {
                            Text("默认排序").tag(0)
                            Text("余量从低到高").tag(3)
                            Text("余量从高到低").tag(4)
                            Text("按名称").tag(1)
                            Text("异常优先").tag(2)
                        }.labelsHidden().frame(width:130)
                        Button { model.refresh() } label: { Label("全部刷新",systemImage:"arrow.clockwise") }
                            .keyboardShortcut("r").disabled(ids.allSatisfy { model.states[$0]?.busy == true })
                    }
                    if model.page == .custom {
                        Button { editor = Endpoint() } label: { Label("添加平台",systemImage:"plus") }.buttonStyle(.borderedProminent)
                    }
                }.frame(height:61).padding(.horizontal,28)
                content.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }.background(Color(nsColor:.windowBackgroundColor))
        }.tint(accent).frame(minWidth:824,minHeight:652)
        .onChange(of:model.page) { _ in model.start() }
        .sheet(item:$editor) { EndpointForm(model:model,endpoint:$0) }
        .alert("移除自定义平台？",isPresented:Binding(get:{ removal != nil },set:{ if !$0 { removal = nil } }),presenting:removal) { e in
            Button("移除",role:.destructive) { do { try model.save(e,token:"",delete:true) } catch { model.notice = error.localizedDescription } }
            Button("取消",role:.cancel) {}
        } message: { e in Text("同时删除「\(e.name)」的钥匙串密钥。") }
        .alert("应用配置方案？",isPresented:Binding(get:{ plan != nil },set:{ if !$0 { plan = nil } }),presenting:plan) { p in
            Button("应用") {
                do { try model.apply(p); model.page = .home }
                catch { model.notice = error.localizedDescription }
            }
            Button("取消",role:.cancel) {}
        } message: { p in
            Text(p.platforms.map(\.displayName).joined(separator:"、") + "\n菜单栏显示 \(p.selected.displayName)，每 \(Int(p.interval)) 秒刷新。将覆盖当前显示与刷新设置。")
        }
        .alert("配置方案与平台",isPresented:Binding(get:{ !model.notice.isEmpty },set:{ if !$0 { model.notice = "" } })) { Button("好") {} } message: { Text(model.notice) }
    }

    func group(_ label: String,_ pages:[Panel]) -> some View {
        Text(label).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary).padding(.leading,13).padding(.top,18).padding(.bottom,6)
            .modifier(GroupLinks(pages:pages,selection:$model.page,accent:accent,hasUpdate:releases.update != nil))
    }

    @ViewBuilder var content: some View {
        switch model.page {
        case .usage: UsageView(history:model.main.history,sources:model.ids,names:Dictionary(uniqueKeysWithValues:Set(model.ids).map { ($0,model.title($0)) }),preferred:model.main.provider.rawValue).frame(maxWidth:.infinity)
        case .general,.accounts,.platforms:
            SettingsPage(view:model.settingsView(model.page)).id(model.page)
                .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:14))
                .padding(.horizontal,26).padding(.bottom,24)
        default:
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    switch model.page {
                    case .home,.health:
                        HStack(spacing:8) {
                            let failed = ids.filter { model.states[$0]?.checks.last?.error != nil }.count
                            let busy = ids.filter { model.states[$0]?.busy == true }.count
                            Text(model.page == .health ? "本次运行 · 各平台最近 30 次查询" : "\(ids.count) 个平台")
                            if model.page == .home {
                                let updated = ids.filter { id in
                                    guard let s = model.states[id], s.updated != nil, !s.busy, s.checks.last?.error == nil else { return false }
                                    return !s.stale(at:Date(),interval:model.main.refreshIntervalSeconds)
                                }.count
                                Text("·  \(updated) 个已更新")
                            }
                            if busy > 0 { Text("·  \(busy) 个查询中") }
                            if failed > 0 { Text("·  \(failed) 个异常").foregroundStyle(.orange) }
                            if model.page == .home {
                                let seconds = Int(model.main.refreshIntervalSeconds)
                                Text(seconds % 60 == 0 ? "·  每 \(seconds/60) 分钟刷新" : "·  每 \(seconds) 秒刷新")
                            }
                            Spacer()
                            Button("管理平台") { model.page = .platforms }.buttonStyle(.link)
                        }.foregroundStyle(.secondary)
                        ForEach(ids,id:\.self) { id in
                            platform(id,model.states[id] ?? ReadingState())
                        }
                    case .custom: custom
                    case .plans: plans
                    case .updates: updates
                    default: EmptyView()
                    }
                }.padding(.horizontal,28).padding(.bottom,24).padding(.top,3)
            }.id(model.page)
        }
    }

    func platform(_ id:String,_ state:ReadingState) -> some View {
        let active = id == model.main.provider.rawValue
        let error = state.checks.last?.error
        let stale = state.stale(at:Date(),interval:model.main.refreshIntervalSeconds)
        return VStack(alignment:.leading,spacing:10) {
            HStack(spacing:10) {
                BrandMark(id:id).frame(width:19,height:19)
                Text(model.title(id)).font(.system(size:15,weight:.semibold)).lineLimit(1).help(model.title(id))
                if active { Label("菜单栏",systemImage:"menubar.rectangle").font(.callout).foregroundStyle(accent) }
                Spacer()
                if state.busy { ProgressView().controlSize(.small) }
                else if let date = state.updated ?? state.checks.last(where:{ $0.error == nil })?.when {
                    Text((error != nil ? (state.updated == nil ? "上次成功  " : "缓存  ") : stale ? "已过期  " : "更新于  ") + date.formatted(date:Calendar.current.isDateInToday(date) ? .omitted : .abbreviated,time:.shortened))
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                if !state.busy, error == nil, let last = state.checks.last, model.page == .home {
                    Text("·  \(last.ms) ms").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                Button { model.refreshOne(id) } label: { Image(systemName:"arrow.clockwise").frame(width:24,height:22) }
                    .buttonStyle(.plain).disabled(state.busy).help("刷新 " + model.title(id))
                if let url = Provider(rawValue:id)?.dashboardURL {
                    Button { NSWorkspace.shared.open(url) } label: { Image(systemName:"arrow.up.right.square").frame(width:22,height:22) }
                        .buttonStyle(.plain).help("打开官方控制台")
                }
                if !active, let provider = Provider(rawValue:id) {
                    Button { model.main.setProvider(provider) } label: { Image(systemName:"pin").frame(width:22,height:22) }
                        .buttonStyle(.plain).help("设为菜单栏平台")
                }
            }
            if model.page == .health {
                HStack(spacing:20) {
                    metric("成功率",state.rate)
                    metric("最近耗时",state.checks.last.map { "\($0.ms) ms" } ?? "—")
                    metric("最近成功",state.checks.last(where:{ $0.error == nil })?.when.formatted(.dateTime.month(.twoDigits).day().hour().minute()) ?? "—")
                    VStack(alignment:.leading,spacing:6) {
                        Text("最近 \(min(state.checks.count,12)) 次").foregroundStyle(.secondary)
                        HStack(spacing:3) {
                            ForEach(Array(state.checks.suffix(12).enumerated()),id:\.offset) { _,check in
                                Image(systemName:check.error == nil ? "circle.fill" : "xmark.circle.fill").font(.system(size:9))
                                    .foregroundStyle(check.error == nil ? accent : Color.orange)
                                    .help(check.when.formatted() + " · \(check.ms) ms · " + (check.error ?? "成功"))
                            }
                        }.frame(height:20)
                    }
                }
                if error == nil, let last = state.checks.last(where:{ $0.error != nil }) {
                    Text("上次异常  " + last.when.formatted() + "  " + (last.error ?? "")).foregroundStyle(.secondary)
                }
            } else if !state.rows.isEmpty {
                OverviewMetrics(state:state, history:model.main.history, accent:accent, cached:error != nil || stale)
            } else if error == nil { Text(state.busy ? "正在读取额度…" : "暂无额度数据").foregroundStyle(.secondary) }
            if let error {
                HStack {
                    Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange)
                    Text(error).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button("检查配置") {
                        if let e = model.endpoints.first(where:{ $0.key == id }) { editor = e }
                        else { model.page = .accounts }
                    }
                }
            }
        }.padding(.horizontal,15).padding(.vertical,12)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).stroke(.primary.opacity(0.075)))
    }

    func metric(_ title:String,_ value:String,highlight:Bool = false) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).foregroundStyle(.secondary)
            Text(value).font(.system(size:value.count > 9 || title.contains("重置") ? 14 : 20,weight:.medium,design:.rounded))
                .monospacedDigit().foregroundStyle(highlight ? accent : .primary).textSelection(.enabled)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder var custom: some View {
        if model.endpoints.isEmpty {
            VStack(spacing:14) {
                Image(systemName:"network").font(.system(size:38)).foregroundStyle(accent)
                Text("接入其他额度接口").font(.title3.bold())
                Text("支持 HTTPS GET 查询，按 JSON 字段读取余额。密钥保存在本机钥匙串。").foregroundStyle(.secondary)
                Button("添加自定义平台") { editor = Endpoint() }
            }.padding(.vertical,60).frame(maxWidth:.infinity).surface()
        }
        ForEach(model.endpoints) { e in
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    Text(e.name).font(.headline)
                    Text((URL(string:e.address)?.host ?? "")+"  ·  "+e.path).foregroundStyle(.secondary)
                }
                Spacer()
                Button("编辑") { editor = e }
                Button("移除",role:.destructive) { removal = e }
            }.surface()
        }
    }

    var plans: some View {
        VStack(alignment:.leading,spacing:18) {
            Text("当前方案").font(.title3.bold())
            LabeledContent("内置平台",value:model.main.enabledProviders.map(\.displayName).joined(separator:"、"))
            Divider()
            LabeledContent("菜单栏",value:model.main.provider.displayName)
            LabeledContent("图标样式",value:model.main.iconAppearance.displayName + " · " + model.main.menuBarDisplayMode.displayName)
            LabeledContent("限额显示",value:model.main.menuBarQuotaDisplayMode.displayName)
            LabeledContent("刷新间隔",value:"\(Int(model.main.refreshIntervalSeconds)) 秒")
            Text("包含平台选择、菜单栏样式、图标和刷新设置。账号、密钥、代理、自定义接口和用量记录仅保留在本机。")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("修改设置") { model.page = .general }
                Spacer()
                Button("导出方案…") { transfer(export:true) }.buttonStyle(.borderedProminent)
                Button("导入方案…") { transfer(export:false) }
            }
        }.surface()
    }

    func transfer(export: Bool) {
        let panel: NSSavePanel = export ? NSSavePanel() : NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if export { panel.nameFieldStringValue = "余刻方案.json" }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if export {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
                try encoder.encode(DisplayPlan(model.main)).write(to:url,options:.atomic)
                model.notice = "已导出到 " + url.lastPathComponent
            } else {
                guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) < 65536 else { throw BoardError("文件过大") }
                let p = try JSONDecoder().decode(DisplayPlan.self,from:Data(contentsOf:url))
                try p.validate()
                plan = p
            }
        } catch { model.notice = export ? "写入失败，请检查目标文件夹权限。" : "无法导入，请选择有效的余刻方案文件。" }
    }

    var updates: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:14) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:58,height:58)
                VStack(alignment:.leading,spacing:5) {
                    Text("余刻  " + Releases.local).font(.title3.bold())
                    Text(releases.status).foregroundStyle(.secondary)
                }
                Spacer()
                Button("检查更新") { releases.check() }.disabled(releases.busy)
            }
            Divider()
            Toggle("每天自动检查 GitHub 发布版本",isOn:$releases.automatic)
            if let release = releases.update {
                Text(release.body ?? "在发布页查看更新内容。").textSelection(.enabled)
                if let asset = release.package {
                    Button("下载并校验安装包") { releases.download(asset) }.disabled(releases.busy).buttonStyle(.borderedProminent)
                }
                Button("打开新版发布页") {
                    NSWorkspace.shared.open(URL(string:Releases.site+"tag/"+release.tag_name)!)
                }
                Text("下载 ZIP 并核对发布页校验值，退出看板后将解压的应用拖入“应用程序”。").foregroundStyle(.secondary)
            } else {
                Link("查看发布记录",destination:URL(string:Releases.site)!)
            }
        }.surface()
    }
}

private struct GroupLinks: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    private var iconColor: Color {
        scheme == .dark ? Color(red:0.44,green:0.74,blue:1) : Color(red:0.21,green:0.54,blue:0.92)
    }

    let pages:[Panel]
    @Binding var selection:Panel
    let accent:Color
    let hasUpdate:Bool
    func body(content:Content) -> some View {
        content
        ForEach(pages,id:\.self) { p in
            Button { selection = p } label: {
                HStack(spacing:10) {
                    Image(systemName:p.symbol)
                        .symbolVariant(selection == p ? .fill : .none)
                        .font(.system(size:16,weight:.medium))
                        .foregroundStyle(selection == p ? accent : iconColor)
                        .frame(width:22)
                    Text(p.rawValue).font(.system(size:14,weight:selection == p ? .semibold : .regular))
                    Spacer()
                    if hasUpdate && p == .updates { Circle().fill(accent).frame(width:7,height:7) }
                }.padding(.horizontal,12).frame(height:38).contentShape(Rectangle())
                    .foregroundStyle(selection == p ? accent : .primary)
                    .background(selection == p ? accent.opacity(scheme == .dark ? 0.17 : 0.11) : .clear,in:RoundedRectangle(cornerRadius:10))
                    .padding(.vertical,1)
            }.buttonStyle(.plain)
        }
    }
}

private struct EndpointForm: View {
    let model: BoardModel
    @State var endpoint: Endpoint
    @State private var token = ""
    @State private var result = ""
    @State private var testing = false
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text("自定义平台").font(.title2.bold())
            Form {
                TextField("平台名称",text:$endpoint.name)
                TextField("HTTPS 地址",text:$endpoint.address,prompt:Text("https://example.com/api/balance"))
                TextField("JSON 路径",text:$endpoint.path)
                TextField("单位",text:$endpoint.unit)
                Picker("认证方式",selection:$endpoint.auth) {
                    ForEach(["Bearer","X-API-Key","无"],id:\.self) { Text($0) }
                }
                if endpoint.auth != "无" {
                    SecureField("密钥",text:$token,prompt:Text("保留原地址时可留空沿用"))
                }
            }.disabled(testing)
            Text("仅向可信接口发送 GET 请求。地址中请勿包含密钥。数组示例为 data.0.balance。").foregroundStyle(.secondary)
            if !result.isEmpty { Text(result) }
            HStack {
                Button(testing ? "测试中…" : "测试连接") {
                    testing = true
                    Task { @MainActor in
                        defer { testing = false }
                        do { result = "余额  " + (try await endpoint.fetch(model.main.sessionConfiguration(),cooldowns:.init(),input:token).text) }
                        catch { result = BalanceService.sanitizedErrorMessage(error.localizedDescription) }
                    }
                }.disabled(testing)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try model.save(endpoint,token:token); dismiss() }
                    catch { result = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(testing)
            }
        }.padding(28).frame(width:500)
    }
}

private struct OverviewMetrics: View {
    let state: ReadingState
    @ObservedObject var history: UsageHistory
    let accent: Color
    let cached: Bool
    @Environment(\.colorScheme) private var scheme
    private var quiet: Color { .primary.opacity(scheme == .dark ? 0.70 : 0.63) }
    private var warm: Color { scheme == .dark ? .orange : Color(red:0.71,green:0.31,blue:0.025) }

    var body: some View {
        TimelineView(.everyMinute) { clock in
            let now = clock.date
            let levels = state.rows.filter { ReadingState.percent($0) != nil }
            let plain = state.rows.filter { ReadingState.percent($0) == nil }
            VStack(alignment:.leading,spacing:12) {
                ForEach(0..<((levels.count+1)/2),id:\.self) { pair in
                    HStack(spacing:18) {
                        level(levels[pair*2],now:now)
                        if pair*2+1 < levels.count {
                            Divider().frame(height:state.resets.isEmpty ? 34 : 58)
                            level(levels[pair*2+1],now:now)
                        }
                    }
                }
                if !plain.isEmpty {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:132),spacing:10,alignment:.topLeading)],alignment:.leading,spacing:10) {
                        ForEach(plain.indices,id:\.self) { i in
                            field(plain[i].0,plain[i].1,highlight:i == 0 && levels.isEmpty && !cached)
                        }
                        if let id = state.balanceTrackID, let track = history.archive.tracks[id] {
                            let start = Calendar.current.startOfDay(for:now)
                            let amount = track.totals(from:start,hourly:false)[start]
                            let enough = zip(track.points,track.points.dropFirst()).contains { previous,current in
                                current.time >= start && current.time.timeIntervalSince(previous.time) <= 3600 && !current.crossed(previous)
                            }
                            field("今日消耗",enough ? (track.unit == "USD" ? "$" : "¥") + String(format:"%.2f",amount ?? 0) : "—",highlight:false)
                                .help("根据本机今日余额采样估算，可能遗漏采样间变化")
                        }
                    }
                }
            }
        }
    }

    private func field(_ label:String,_ value:String,highlight:Bool) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.system(size:12)).foregroundColor(quiet)
            Text(value).font(.system(size:value.count > 12 ? 14 : 17,weight:.semibold,design:.rounded))
                .monospacedDigit().foregroundColor(highlight ? accent : .primary).textSelection(.enabled)
        }
    }

    private func level(_ row:(String,String),now:Date) -> some View {
        let n = ReadingState.percent(row) ?? 0
        let reset = state.resets[row.0]
        let inactive = cached || (reset.map { $0 <= now } ?? false)
        let tone:Color = inactive ? .secondary : n <= 10 ? .red : n <= 25 ? warm : accent
        return VStack(spacing:6) {
            HStack(alignment:.firstTextBaseline,spacing:7) {
                Text(row.0).font(.system(size:13,weight:.medium))
                Spacer()
                Text(row.1).font(.system(size:18,weight:.semibold,design:.rounded)).monospacedDigit().foregroundColor(tone).textSelection(.enabled)
            }
            GeometryReader { g in
                ZStack(alignment:.leading) {
                    Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.13 : 0.08))
                    Capsule().fill(inactive || n <= 25 ? AnyShapeStyle(tone) : AnyShapeStyle(QuotaTheme.bar(scheme))).frame(width:g.size.width*n/100)
                }
            }.frame(height:5).accessibilityHidden(true)
            if let reset {
                let day = Calendar.current.isDate(reset,inSameDayAs:now) ? "今天" : reset.formatted(.dateTime.month(.twoDigits).day())
                HStack(spacing:4) {
                    Image(systemName:"clock").font(.system(size:11))
                    Text(day + " " + reset.formatted(date:.omitted,time:.shortened) + " 重置")
                    Spacer(minLength:4)
                    Text(ReadingState.countdown(to:reset,now:now))
                }.font(.system(size:12)).monospacedDigit().foregroundColor(quiet)
            }
        }
    }
}
