import Foundation
import CryptoKit
import UserNotifications

struct Reading: Codable, Equatable {
    let time: Date
    let value: Double
    var reset: Date?
    var expiry: Date?
    var capacity: Double?

    func crossed(_ old: Reading) -> Bool {
        if let end = old.reset, old.time < end, time >= end { return true }
        if let end = old.expiry, old.time < end, time >= end { return true }
        if let a = old.reset, let b = reset, abs(a.timeIntervalSince(b)) > 120 { return true }
        return old.capacity != capacity
    }
    func spent(after old: Reading) -> Double {
        guard !crossed(old), time > old.time, time.timeIntervalSince(old.time) <= 3600 else { return 0 }
        return max(0, old.value - value)
    }
}

struct UsageTrack: Codable {
    var title: String
    var unit: String
    var points: [Reading] = []
    var reportUpdated: Date?
    var enabled = false
    var threshold = 10.0
    var lead = 10
    var warned = Set<String>()
    var latest: Reading? { points.last }
    var spentUnit: String { unit == "%" ? "个百分点" : unit }

    struct Forecast {
        let speed: Double
        let recent: Double
        let baseline: Double?
        let mode: String
        let matches: Int
        let followUp: Double?
    }

    func rate(now: Date) -> Double? { forecast(now: now)?.speed }

    func forecast(now: Date, calendar: Calendar = .current) -> Forecast? {
        guard reportUpdated == nil, let end = latest, end.value > 0, (0..<900).contains(now.timeIntervalSince(end.time)),
              (end.reset ?? .distantFuture) > now, (end.expiry ?? .distantFuture) > now else { return nil }
        func continuous(_ a: Reading, _ b: Reading) -> Bool {
            let gap = b.time.timeIntervalSince(a.time)
            return gap > 0 && gap <= 900 && !b.crossed(a) && b.value <= a.value && a.capacity == end.capacity
        }

        // Split intervals at the quarter-hour boundary so refresh frequency has little influence.
        var recent = 0.0, earlier = 0.0, largest = 0.0, span = 0.0
        var drops = 0
        for i in points.indices.dropFirst().reversed() {
            let a = points[i-1], b = points[i]
            guard continuous(a,b), span < 7200 else { break }
            let seconds = b.time.timeIntervalSince(a.time)
            let used = a.value - b.value
            let part = used * min(seconds, max(0, 900 - span)) / seconds
            recent += part
            largest = max(largest, part)
            earlier += used * min(seconds,7200 - span) / seconds - part
            if used > 0 { drops += 1 }
            span += seconds
        }
        guard span >= 900, drops >= 2 else { return nil }
        let base = span >= 1800 ? earlier * 3600 / (min(span,7200) - 900) : nil
        let fast = recent * 4
        let spike = base.map { fast > 2.5 * $0 } ?? false
        let concentrated = recent > 0 && largest >= recent * 0.7
        let mode = spike ? (concentrated ? "单次突增" : "持续加速") :
            (fast < (base ?? 0) * 0.4 ? "用量回落" : "近期趋势")
        let weight = spike && concentrated ? 0.2 : 0.6
        var speed = base.map { weight * fast + (1 - weight) * $0 } ?? ((recent + earlier) * 3600 / span)
        guard speed > 0, speed.isFinite else { return nil }

        // Match independent historical episodes. Only use outcomes observed before the live window.
        var candidates: [(distance: Double, rate: Double)] = []
        if recent > 0 {
            let hour = calendar.component(.hour, from:end.time)
            var start = 0, finish = 0, peakIndex = 0
            var next = Date.distantPast
            var validFrom = 0
            for i in points.indices.dropFirst() {
                let anchor = points[i]
                if end.time.timeIntervalSince(anchor.time) < 9000 { break }
                if !continuous(points[i-1],anchor) { validFrom = i; peakIndex = i; continue }
                start = max(start,validFrom)
                while anchor.time.timeIntervalSince(points[start].time) > 1050 { start += 1 }
                if peakIndex <= start {
                    peakIndex = i
                    if start < i {
                        for j in (start+1)...i where points[j-1].value - points[j].value > points[peakIndex-1].value - points[peakIndex].value { peakIndex = j }
                    }
                } else if points[i-1].value - anchor.value > points[peakIndex-1].value - points[peakIndex].value { peakIndex = i }
                let duration = anchor.time.timeIntervalSince(points[start].time)
                guard anchor.time >= next, duration >= 750 else { continue }
                let used = points[start].value - anchor.value
                let ratio = used * 900 / duration / recent
                guard (0.5...2).contains(ratio),
                      ((points[peakIndex-1].value - points[peakIndex].value) >= used * 0.7) == concentrated else { continue }
                finish = max(finish,i)
                while finish + 1 < points.count && points[finish].time.timeIntervalSince(anchor.time) < 1800 { finish += 1 }
                let horizon = points[finish].time.timeIntervalSince(anchor.time)
                guard (1800...2100).contains(horizon),
                      (i..<finish).allSatisfy({ continuous(points[$0],points[$0+1]) }) else { continue }
                let delta = abs(calendar.component(.hour,from:anchor.time) - hour)
                let distance = abs(log2(ratio)) + Double(min(delta,24-delta)) / 24
                candidates.append((distance, (anchor.value - points[finish].value) * 3600 / horizon))
                next = points[finish].time.addingTimeInterval(1050)
            }
        }
        let rates = candidates.sorted { $0.distance < $1.distance }.prefix(9).map(\.rate).sorted()
        var typical: Double?
        if rates.count >= 3 {
            let median = (rates[(rates.count-1)/2] + rates[rates.count/2]) / 2
            typical = median
            let influence = min(0.6, Double(rates.count) * 0.1)
            speed = speed * (1-influence) + min(median, speed * 3) * influence
        }
        return Forecast(speed:speed,recent:fast,baseline:base,mode:mode,matches:rates.count,followUp:typical)
    }

    func totals(from start: Date, hourly: Bool, calendar: Calendar = .current) -> [Date: Double] {
        var result: [Date: Double] = [:]
        for (old, p) in zip(points, points.dropFirst()) where p.time >= start {
            let date = calendar.dateInterval(of: hourly ? .hour : .day, for: p.time)!.start
            result[date, default: 0] += p.spent(after: old)
        }
        return result
    }

    mutating func record(_ p: Reading) -> [String] {
        guard p.value.isFinite, p.time > (latest?.time ?? .distantPast) else { return [] }
        let old = latest
        var events: [String] = []
        if let previous = old, p.crossed(previous) {
            warned.remove("soon")
            warned.remove("risk")
            warned.remove("low")
            if let reset = previous.reset, previous.time < reset, reset <= p.time,
               p.time.timeIntervalSince(reset) < 1800, p.value > previous.value {
                events.append("额度已恢复至 " + amount(p.value) + unit)
            }
        }
        if old?.reset != p.reset, old?.reset == nil { warned.remove("soon"); warned.remove("risk") }
        if old?.expiry != p.expiry { warned.remove("expiry") }
        if let previous = old, p.value > previous.value { warned.remove("risk") }
        if let previous = old, p.value == previous.value, !p.crossed(previous),
           p.time.timeIntervalSince(previous.time) < 600, points.count >= 2,
           points[points.count-2].value == p.value,
           p.time.timeIntervalSince(points[points.count-2].time) < 600,
           !previous.crossed(points[points.count-2]) { points.removeLast() }
        points.append(p)
        guard enabled else { return [] }
        if p.value > threshold { warned.remove("low") }
        else if warned.insert("low").inserted { events.append("剩余 " + amount(p.value) + unit + "，已达提醒阈值") }
        if let reset = p.reset, reset > p.time {
            let left = reset.timeIntervalSince(p.time)
            if left <= Double(lead * 60), warned.insert("soon").inserted {
                events.append("约 \(Int(ceil(left / 60))) 分钟后重置")
            }
            if let speed = rate(now: p.time), p.value / speed * 3600 < left, p.value > threshold,
               warned.insert("risk").inserted { events.append("按近期速度，额度可能在重置前用尽") }
        }
        if let expiry = p.expiry, expiry > p.time, expiry.timeIntervalSince(p.time) <= 259200,
           warned.insert("expiry").inserted {
            events.append("资源包将于 " + expiry.formatted(date: .abbreviated, time: .shortened) + " 到期")
        }
        return events
    }

    func amount(_ x: Double) -> String { x.formatted(.number.precision(.fractionLength(0...3))) }

    func csv(from start: Date, until end: Date = .distantFuture) -> String {
        let f = ISO8601DateFormatter()
        if reportUpdated != nil {
            let rows = points.filter { $0.time >= start && $0.time < end }.map { f.string(from:$0.time) + "," + String($0.value) + "," + unit }
            return (["\u{feff}统计日UTC,用量,单位"] + rows).joined(separator:"\r\n")
        }
        var lines = ["时间UTC,剩余额度,单位,观察消耗,消耗单位,重置UTC,到期UTC"]
        for (i,p) in points.enumerated() where p.time >= start && p.time < end {
            let used = i > 0 ? String(p.spent(after: points[i-1])) : ""
            lines.append([f.string(from:p.time),String(p.value),unit,used,spentUnit,
                          p.reset.map(f.string(from:)) ?? "",p.expiry.map(f.string(from:)) ?? ""].joined(separator:","))
        }
        return "\u{feff}" + lines.joined(separator:"\r\n")
    }
}

struct UsageMetric {
    let label: String
    let unit: String
    let value: Double
    var reset: Date?
    var expiry: Date?
    var capacity: Double?
    var dailyReport: [Date:Double]?
    init(_ label: String, _ unit: String, _ value: Double, reset: Date? = nil, expiry: Date? = nil, capacity: Double? = nil, dailyReport: [Date:Double]? = nil) {
        self.dailyReport = dailyReport
        self.label = label
        self.unit = unit
        self.value = value
        self.reset = reset
        self.expiry = expiry
        self.capacity = capacity
    }
}

final class UsageHistory: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    struct Archive: Codable {
        var tracks: [String:UsageTrack] = [:]
        var days = 90
    }
    @Published private(set) var archive = Archive()
    @Published var notice = ""
    @Published var current: [String] = []
    private let url: URL
    // Runtime-only association. A saved track alone does not establish local availability.
    @Published private(set) var live: [String:[String]] = [:]
    func invalidate(_ source:String) { if live[source] != nil { live[source] = nil } }
    func visibleSources(_ enabled:[String]) -> [String] {
        enabled.filter { source in live[source]?.contains { archive.tracks[$0]?.latest != nil } == true }
    }
    private let writer = DispatchQueue(label:"dashboard.history", qos:.utility)
    private var damaged = false
    init(directory: URL) {
        url = directory.appendingPathComponent("usage-v1.json")
        super.init()
        if FileManager.default.fileExists(atPath:url.path) {
            do { archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf:url)) }
            catch { damaged = true; notice = "历史文件读取失败，已保留原件并暂停记录。" }
        }
        if Bundle.main.bundleIdentifier == "com.bsstxbel.api-quota-dashboard.v3" {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner,.list])
    }

    static func identity(_ value: String) -> String {
        SHA256.hash(data:Data(value.utf8)).prefix(16).map { String(format:"%02x",$0) }.joined()
    }

    func record(provider: Provider, account: String, metrics: [UsageMetric], now: Date, primary: Bool = true) {
        record(source:provider.rawValue,name:provider.displayName,account:account,metrics:metrics,now:now,primary:primary)
    }

    func record(source:String,name:String,account:String,metrics:[UsageMetric],now:Date,primary:Bool) {
        guard !damaged else { return }
        var ids: [String] = []
        var changed = false
        for m in metrics where m.value.isFinite {
            let id = Self.identity(source + "|" + account + "|" + m.label + "|" + m.unit)
            ids.append(id)
            let title = name + " · " + m.label
            var track = archive.tracks[id] ?? UsageTrack(title:title,unit:m.unit,threshold:m.unit == "%" ? 10 : 5)
            track.title = title
            if let daily = m.dailyReport {
                var days = Dictionary(uniqueKeysWithValues:track.points.map { ($0.time,$0.value) })
                for (day,value) in daily where value.isFinite && day <= now { days[day] = value }
                track.points = days.map { Reading(time:$0.key,value:$0.value) }.sorted { $0.time < $1.time }
                track.reportUpdated = now
                changed = true
                archive.tracks[id] = track
                continue
            }
            let old = track.latest
            let events = track.record(Reading(time:now,value:m.value,reset:m.reset,expiry:m.expiry,capacity:m.capacity))
            if !events.isEmpty {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = events.joined(separator:"。")
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil)) { [weak self] error in
                    if error != nil { DispatchQueue.main.async { self?.notice = "通知发送失败，请在系统设置中检查通知权限。" } }
                }
            }
            if old?.value != m.value || old?.capacity != m.capacity || old?.expiry != m.expiry || (old.map { track.latest?.crossed($0) == true } ?? false) || !events.isEmpty ||
                now.timeIntervalSince(lastWrite) >= 600 { changed = true }
            archive.tracks[id] = track
        }
        if primary && current != ids { current = ids }
        let visible = zip(ids,metrics.filter { $0.value.isFinite }).compactMap { id, metric in
            metric.label.replacingOccurrences(of:" ",with:"").hasSuffix("5小时") || metric.label == "5h" ? nil : id
        }
        if live[source] != visible { live[source] = visible }
        if changed { save() }
    }

    private var lastWrite = Date.distantPast
    func configure(_ id:String, enabled:Bool, threshold:Double, lead:Int) {
        guard var t = archive.tracks[id] else { return }
        if t.enabled != enabled { t.warned.removeAll() }
        if t.threshold != threshold { t.warned.remove("low") }
        t.enabled = enabled
        t.threshold = threshold
        t.lead = lead
        archive.tracks[id] = t
        save()
    }
    func clear() {
        archive.tracks.removeAll()
        current = []
        live = [:]
        damaged = false
        notice = ""
        save()
        writer.sync {}
    }
    func retain(_ days:Int) { archive.days = days; save() }
    func flush() { save(); writer.sync {} }
    private func save() {
        guard !damaged else { return }
        lastWrite = Date()
        let cutoff = lastWrite.addingTimeInterval(-Double(archive.days)*86400)
        for id in Array(archive.tracks.keys) {
            if let track = archive.tracks[id], let first = track.points.first, first.time < cutoff {
                archive.tracks[id]?.points.removeAll { $0.time < cutoff }
                if archive.tracks[id]?.points.isEmpty == true { archive.tracks[id] = nil }
            }
        }
        let snapshot = archive
        let destination = url
        writer.async { [weak self] in
            do {
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to:destination,options:.atomic)
                try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
            } catch {
                DispatchQueue.main.async { self?.notice = "历史记录保存失败，请检查磁盘和目录权限。" }
            }
        }
    }
}
