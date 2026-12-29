import SwiftUI
import UserNotifications
import UniformTypeIdentifiers

struct UsageView: View {
    @ObservedObject var history: UsageHistory
    let sources: [String]
    let names: [String:String]
    let preferred: String
    @State private var platform = ""
    @State private var selection = ""
    @State private var viewed: Date?
    @State private var clearing = false
    @State private var shortening = false
    private var tracks: [String: UsageTrack] { history.archive.tracks }
    private var available: [String] { history.visibleSources(sources) }
    private var source: String {
        if available.contains(platform) { return platform }
        return available.contains(preferred) ? preferred : available.first ?? ""
    }
    private var keys: [String] { history.live[source] ?? [] }
    private var key: String { keys.contains(selection) ? selection : keys.first ?? "" }
    private var period: DateInterval {
        var calendar = Calendar(identifier:.gregorian)
        if tracks[key]?.reportUpdated != nil { calendar.timeZone = TimeZone(secondsFromGMT:0)! }
        return calendar.dateInterval(of:.month, for:viewed ?? Date())!
    }

    @State private var alerts = false
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Menu {
                    ForEach(available,id:\.self) { id in
                        Button {
                            platform = id; selection = ""; viewed = nil
                        } label: {
                            if id == source { Label(names[id] ?? id,systemImage:"checkmark") }
                            else { Text(names[id] ?? id) }
                        }
                    }
                } label: {
                    HStack(spacing:6) {
                        Text(names[source] ?? "选择平台").font(.headline).lineLimit(1)
                        Image(systemName:"chevron.up.chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).disabled(available.isEmpty)
                if keys.count > 1 {
                    Picker("指标",selection:Binding(get:{key},set:{ selection = $0; viewed = nil })) {
                        ForEach(keys,id:\.self) { id in
                            Text(String((tracks[id]?.title ?? "").dropFirst((names[source]?.count ?? 0) + 3))).tag(id)
                        }
                    }.labelsHidden().frame(maxWidth:160)
                } else if let title = tracks[key]?.title {
                    Text(String(title.dropFirst((names[source]?.count ?? 0) + 3))).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let t = tracks[key], t.reportUpdated == nil {
                    Button { alerts.toggle() } label: {
                        Label("提醒",systemImage:t.enabled ? "bell.fill" : "bell")
                    }.buttonStyle(.plain).popover(isPresented:$alerts,arrowEdge:.bottom) {
                        AlertOptions(history:history,id:key,track:t).id(key).frame(width:540).padding(20)
                    }
                }
                Menu {
                    Button("导出所选日期所在月 CSV…") { export() }.disabled(tracks[key] == nil)
                    Picker("记录保留时间",selection:Binding(get:{history.archive.days},set:{ d in
                        if d < history.archive.days { shortening = true } else { history.retain(d) }
                    })) { Text("30 天").tag(30); Text("90 天").tag(90) }
                    Divider()
                    Button("清空记录…") { clearing = true }
                } label: {
                    Image(systemName:"ellipsis.circle").font(.system(size:16))
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("导出与管理历史记录")
            }.frame(height:24)
            if let t = tracks[key], let end = t.latest {
                TimelineView(.periodic(from:.now, by:60)) { context in
                    UsageSummary(track:t,end:end,now:context.date,viewed:$viewed,retention:history.archive.days).id(key)
                }
            } else {
                Spacer()
                Image(systemName:"calendar").font(.system(size:32)).foregroundStyle(.secondary)
                Text("暂无可统计的用量").font(.title2).padding(.vertical,8)
                Text("已启用的平台成功返回可统计数据后会自动显示。").foregroundStyle(.secondary)
                Spacer()
            }
            if !history.notice.isEmpty { Text(history.notice).foregroundColor(.orange) }
        }
        .onChange(of:key) { _ in viewed = nil; alerts = false }
        .padding(.horizontal,24).padding(.vertical,16)
        .frame(minWidth:464,idealWidth:488,maxWidth:620,minHeight:570,idealHeight:586,maxHeight:820)
        .background(Color(nsColor:.textBackgroundColor))
        .alert("清空全部历史及提醒设置？",isPresented:$clearing) {
            Button("取消",role:.cancel) {}
            Button("清空",role:.destructive) { selection = ""; viewed = nil; history.clear() }
        } message: { Text("此操作无法撤销。下次刷新成功后重新记录。") }
        .alert("删除 30 天以前的记录？",isPresented:$shortening) {
            Button("取消",role:.cancel) {}
            Button("保留 30 天",role:.destructive) { viewed = nil; history.retain(30) }
        }
    }

    private func export() {
        guard let t = tracks[key] else { return }
        let interval = period
        let format = DateFormatter()
        if t.reportUpdated != nil { format.timeZone = TimeZone(secondsFromGMT:0) }
        format.dateFormat = "yyyy-MM"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = (names[source] == nil || Provider(rawValue:source) == nil ? "用量" : t.title.replacingOccurrences(of:"/",with:"-")) + "-" + format.string(from:interval.start) + ".csv"
        if panel.runModal() == .OK, let url = panel.url {
            do { try t.csv(from:interval.start,until:interval.end).write(to:url,atomically:true,encoding:.utf8) }
            catch { history.notice = "导出失败，请选择可写目录。" }
        }
    }
}

struct UsageGrid {
    let dates: [Date]
    let daily: [Date:Double]
    let first: Date
    let today: Date
    let peak: Double
    let weeks: Int

    init(track:UsageTrack, now:Date, retention:Int, calendar:Calendar) {
        let last = calendar.startOfDay(for:now)
        today = last
        let cutoff = calendar.startOfDay(for:now.addingTimeInterval(-Double(retention)*86400))
        first = cutoff
        let offset = (calendar.component(.weekday,from:cutoff) + 5) % 7
        let count = calendar.dateComponents([.day],from:cutoff,to:last).day! + offset + 1
        weeks = (count + 6) / 7
        dates = (0..<(weeks*7)).map { calendar.date(byAdding:.day,value:$0-offset,to:cutoff)! }
        var totals: [Date:Double] = [:]
        for (i,p) in track.points.enumerated() where p.time >= cutoff && p.time <= now {
            let day = calendar.startOfDay(for:p.time)
            totals[day,default:0] += track.reportUpdated != nil ? p.value : (i == 0 ? 0 : p.spent(after:track.points[i-1]))
        }
        daily = totals
        peak = totals.values.max() ?? 0
    }
    func level(_ day:Date) -> Int {
        guard let amount = daily[day] else { return -1 }
        return amount > 0 ? min(5,max(1,Int(ceil(amount / peak * 5)))) : 0
    }
}

private struct UsageSummary: View {
    let track: UsageTrack
    let end: Reading
    let now: Date
    @Binding var viewed: Date?
    let retention: Int
    @Environment(\.colorScheme) private var scheme
    private var calendar: Calendar {
        var calendar = Calendar(identifier:.gregorian)
        if track.reportUpdated != nil { calendar.timeZone = TimeZone(secondsFromGMT:0)! }
        return calendar
    }
    private var ink: Color { QuotaTheme.ink(scheme) }
    private var tones: [Color] {
        let codes = scheme == .dark ? [0x263544,0x274865,0x295A85,0x326EA3,0x69B5F8,0x9BDBFF]
                                    : [0xEDF7FF,0xD5EDFF,0xB2DDFF,0x8DC7FF,0x68AEFB,0x4E97EF]
        return codes.map { n in Color(red:Double(n >> 16)/255,green:Double(n >> 8 & 255)/255,blue:Double(n & 255)/255) }
    }
    private func label(_ date:Date) -> String {
        "\(calendar.component(.month,from:date)) 月 \(calendar.component(.day,from:date)) 日"
    }
    @State private var explaining = false

    private func cell(_ date:Date, grid:UsageGrid, selected:Date, side:CGFloat) -> some View {
        let level = grid.level(date)
        let active = date == selected
        let text = grid.daily[date].map { track.amount($0) + track.spentUnit } ?? "无记录"
        let shape = RoundedRectangle(cornerRadius:4,style:.continuous)
        return Button { viewed = date } label: {
            shape.fill(level >= 0 ? tones[level] : Color.primary.opacity(0.065))
                .frame(width:side,height:side)
                .overlay(shape.inset(by:-1.5).stroke(active ? ink : .clear,lineWidth:1.5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label(date) + " · " + text)
            .accessibilityLabel(label(date) + "，" + text).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func heatmap(_ grid:UsageGrid, selected:Date) -> some View {
        GeometryReader { geo in
            let side = floor(min((geo.size.height - 50) / 7, (geo.size.width - 30) / CGFloat(grid.weeks) - 5, 27))
            HStack(alignment:.bottom,spacing:5) {
                VStack(spacing:5) {
                    ForEach(["一","二","三","四","五","六","日"],id:\.self) { day in
                        Text(day).frame(width:20,height:side)
                    }
                }
                ForEach(0..<grid.weeks,id:\.self) { week in
                    let start = grid.dates[week * 7]
                    VStack(spacing:5) {
                        Color.clear.frame(width:side,height:16).overlay {
                            if calendar.component(.day,from:start) <= 7 || week == 0 && calendar.component(.day,from:start) <= 18 {
                                Text("\(calendar.component(.month,from:start))月").fixedSize()
                            }
                        }
                        ForEach(0..<7,id:\.self) { row in
                            let day = grid.dates[week * 7 + row]
                            if day >= grid.first && day <= grid.today {
                                cell(day,grid:grid,selected:selected,side:side)
                            } else { Color.clear.frame(width:side,height:side) }
                        }
                    }
                }
            }.font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
        }.frame(minHeight:195,maxHeight:245)
    }

    private func hourly(_ day:Date) -> some View {
        let stop = calendar.date(byAdding:.day,value:1,to:day)!
        var hours = [Int:Double]()
        for (i,p) in track.points.enumerated() where p.time >= day && p.time < stop {
            hours[calendar.component(.hour,from:p.time),default:0] += i == 0 ? 0 : p.spent(after:track.points[i-1])
        }
        let peak = hours.values.max() ?? 0
        return HStack(alignment:.bottom,spacing:4) {
            ForEach(0..<24,id:\.self) { hour in
                let value = hours[hour] ?? 0
                VStack(spacing:5) {
                    RoundedRectangle(cornerRadius:3)
                        .fill(hours[hour] == nil ? Color.primary.opacity(0.08) : tones[value > 0 ? 5 : 2])
                        .frame(height:peak > 0 ? max(4,48 * value / peak) : 4)
                    Text(hour % 6 == 0 || hour == 23 ? String(format:"%02d",hour) : " ")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize()
                }.frame(maxWidth:.infinity).contentShape(Rectangle())
                    .help("\(hour) 时 · " + (hours[hour].map { track.amount($0) + track.spentUnit } ?? "无记录"))
            }
        }.frame(height:70,alignment:.bottom)
    }

    private func estimate(_ result:UsageTrack.Forecast?) -> String {
        let limit = min(end.reset ?? .distantFuture,end.expiry ?? .distantFuture)
        if now.timeIntervalSince(end.time) >= 900 || limit <= now { return "等待刷新" }
        if end.value <= 0 { return "已用尽" }
        guard let result else { return "样本不足" }
        let hours = end.value / result.speed
        if limit != .distantFuture && hours * 3600 >= limit.timeIntervalSince(now) {
            return limit == end.reset ? "可用至重置" : "先到期"
        }
        if hours > 720 { return "超过 30 天" }
        if hours < 1 { return "约 \(Int(ceil(hours * 60))) 分钟" }
        return "约 " + hours.formatted(.number.precision(.fractionLength(1))) + " 小时"
    }

    private func explanation(_ result:UsageTrack.Forecast?) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text("额度预测 · " + estimate(result)).font(.headline)
            if let r = result {
                Text(r.mode + " · 预计每小时消耗 " + track.amount(r.speed) + track.spentUnit).foregroundColor(ink)
                Text("近 15 分钟折合每小时 " + track.amount(r.recent) + track.spentUnit +
                     (r.baseline.map { "，此前每小时 " + track.amount($0) + track.spentUnit } ?? ""))
                if let typical = r.followUp {
                    Text("参考 \(r.matches) 段相似记录，随后半小时的消耗速度中位数为每小时 " + track.amount(typical) + track.spentUnit + "。")
                } else {
                    Text("相似记录 \(r.matches) 段，未满 3 段，仅按近期趋势估算。")
                }
                Text("比较近两小时内的用量变化，降低单次突增的影响。历史对照优先选取消耗量、集中程度和时段相近的记录。")
            } else {
                Text("需在同一额度周期内连续观察至少 15 分钟，记录到至少两次下降。充值、重置或采样间隔超过 15 分钟后重新观察。")
            }
            Text("基于本机采样，实际可用时间取决于后续使用情况。").foregroundStyle(.secondary)
        }.frame(width:310,alignment:.leading).fixedSize(horizontal:false,vertical:true).padding(18)
    }

    var body: some View {
        let grid = UsageGrid(track:track,now:now,retention:retention,calendar:calendar)
        let selection = viewed.flatMap { $0 >= grid.first && $0 <= grid.today ? $0 : nil } ?? grid.today
        let result = track.forecast(now:now)
        VStack(spacing:0) {
            HStack {
                Text("用量历史").font(.title.bold())
                Spacer()
                Text(label(grid.first) + " – " + label(grid.today)).foregroundStyle(.secondary)
                Button("今天") { viewed = nil }.disabled(viewed == nil)
            }.padding(.top,18)
            HStack(spacing:4) {
                Text("累计消耗")
                Text(track.amount(grid.daily.values.reduce(0,+)) + " " + track.spentUnit).foregroundColor(ink).bold()
                Spacer()
                Text("少")
                ForEach(0..<6,id:\.self) { i in
                    RoundedRectangle(cornerRadius:3).fill(tones[i]).frame(width:12,height:12)
                }
                Text("多")
            }.foregroundStyle(.secondary).font(.callout).padding(.top,8)
            heatmap(grid,selected:selection).padding(.vertical,10)
            Divider()
            HStack {
                Text(String(calendar.component(.year,from:selection)) + " 年 " + label(selection)).bold()
                Spacer()
                Text(grid.daily[selection].map { "消耗 " + track.amount($0) + " " + track.spentUnit } ?? "无记录").foregroundColor(ink).bold()
            }.padding(.vertical,12)
            if track.reportUpdated == nil {
                hourly(selection)
            } else {
                Text("平台按 UTC 日提供用量，不含小时分布和剩余额度。").foregroundStyle(.secondary)
            }
            Spacer(minLength:10)
            Divider()
            if track.reportUpdated == nil {
            HStack(spacing:5) {
                Text("当前剩余").foregroundStyle(.secondary)
                Text(track.amount(end.value) + track.unit).bold()
                Spacer()
                Button { explaining.toggle() } label: {
                    HStack(spacing:6) {
                        Text("预计可用").foregroundStyle(.secondary)
                        Text(estimate(result)).bold()
                        Image(systemName:"questionmark.circle").foregroundColor(ink).font(.system(size:16))
                    }.frame(height:30).contentShape(Rectangle())
                }.buttonStyle(.plain).help("查看预测依据").popover(isPresented:$explaining) { explanation(result) }
            }.lineLimit(1).minimumScaleFactor(0.75).monospacedDigit().padding(.top,8)
            }
            let updated = track.reportUpdated ?? end.time
            Text("更新 " + updated.formatted(date:Calendar.current.isDate(updated,inSameDayAs:now) ? .omitted : .abbreviated,time:.shortened))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}

private struct AlertOptions: View {
    @ObservedObject var history: UsageHistory
    let id:String
    let track:UsageTrack
    @State private var limit:String = ""
    @State private var lead = 10
    @State private var message = ""
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Toggle("额度提醒",isOn:Binding(get:{track.enabled},set:{ apply($0) })).toggleStyle(.switch)
                Spacer()
                Text("剩余不高于")
                TextField("阈值",text:$limit).frame(width:70)
                Text(track.unit)
                if track.latest?.reset != nil {
                    Picker("重置前",selection:$lead) {
                        ForEach([5,10,15,30,60],id:\.self) { Text("\($0) 分钟").tag($0) }
                    }.fixedSize()
                }
                Button("应用") { apply(true) }.disabled(!track.enabled)
            }
            Text(message.isEmpty ? "仅在当前平台刷新时检查低额度、预计提前用尽、重置及资源包到期。" : message)
                .font(.caption).foregroundStyle(.secondary)
        }.onAppear {
            limit = String(track.threshold)
            lead = track.lead
        }
    }
    private func apply(_ enabled:Bool) {
        guard !enabled || (Double(limit).map { $0.isFinite && $0 >= 0 && (track.unit != "%" || $0 <= 100) } == true)
        else { message = "请输入有效的非负阈值，百分比上限为 100。"; return }
        let threshold = enabled ? Double(limit)! : track.threshold
        if !enabled {
            let n = Double(limit)
            let valid = n.map { $0.isFinite && $0 >= 0 && (track.unit != "%" || $0 <= 100) } ?? false
            history.configure(id,enabled:false,threshold:valid ? n! : threshold,lead:lead)
            message = "提醒已关闭"
            return
        }
        let key = id, minutes = lead
        UNUserNotificationCenter.current().requestAuthorization(options:[.alert]) { granted,_ in
            DispatchQueue.main.async {
                history.configure(key,enabled:granted,threshold:threshold,lead:minutes)
                message = granted ? "设置已保存，下次刷新开始检查。" : "请在系统设置的「通知」中允许余刻发送通知。"
            }
        }
    }
}
