#if SELF_WIDGET || SELF_ISLAND
import ActivityKit
import Foundation

enum MeterLanguage {
    static var preference: String {
        #if SELF_WIDGET
        return Locale.preferredLanguages.first ?? "en"
        #else
        return L10n.currentLanguage.rawValue
        #endif
    }

    static func text(_ key: String, language: String? = nil) -> String {
        if (language ?? preference).hasPrefix("zh") { return key }
        return translations[key] ?? key
    }

    private static let translations = [
        "刷新率": "Refresh rate",
        "上下行网速": "Network speed",
        "网速": "Network",
        "网速简约版": "Compact network speed",
        "时分秒": "Clock",
        "时分秒 + 毫秒": "Clock with milliseconds",
        "上传速度": "Upload",
        "下载速度": "Download",
        "运行中": "Running",
        "待确认": "Unconfirmed",
        "待更新": "Stale",
        "未开启悬浮窗，定位未授权": "Overlay off, no location access",
        "开启悬浮窗，或允许定位后开启「后台网速」。": "Start the overlay, or allow location and enable Background Speed.",
        "悬浮窗和后台网速均未开启": "Overlay and Background Speed are off",
        "开启悬浮窗，或在 App 内开启「后台网速」。": "Start the overlay or enable Background Speed in the app.",
        "后台网速等待恢复": "Background Speed is paused",
        "请回到 App 恢复网速采样。": "Open the app to resume sampling.",
        "暂未收到新的网速数据": "No recent speed data",
        "请回到 App 检查「后台网速」。": "Check Background Speed in the app.",
        "已暂停": "Paused",
        "最近采样": "Latest sample",
        "暂无采样": "No samples",
        "更新于 %@": "Updated %@",
        "开始于 %@": "Started %@",
        "请在系统设置中允许实时活动。": "Allow Live Activities in Settings.",
        "无法更新灵动岛，请检查系统实时活动权限。": "Unable to update the Dynamic Island. Check Live Activities in Settings."
    ]
}

enum LiveMetric: String, Codable, CaseIterable {
    case refresh = "刷新率"
    case network = "上下行网速"
    case simpleNetwork = "网速简约版"
    case clock = "时分秒"
    case millisecondClock = "时分秒 + 毫秒"

    var isRefresh: Bool { self == .refresh }
    var isNetwork: Bool { self == .network || self == .simpleNetwork }
    var isClock: Bool { self == .clock || self == .millisecondClock }
    static var choices: [Self] {
        if #available(iOS 18, *) { return allCases }
        return allCases.filter { $0 != .millisecondClock }
    }
    var displayName: String { MeterLanguage.text(rawValue) }
    static var preference: Self {
        Self(saved: UserDefaults.standard.string(forKey: "meter.liveMetric") ?? "")
    }

    init(saved value: String) {
        switch value {
        case "上传速度", "下载速度": self = .network
        case "简约网速": self = .simpleNetwork
        case "时分秒·毫秒": self = .clock
        default: self = Self(rawValue: value) ?? .refresh
        }
    }

    init(from decoder: Decoder) throws {
        self.init(saved: try decoder.singleValueContainer().decode(String.self))
    }
}

struct LiveSpeed: Equatable {
    let unit: String
    let digits: String

    init(_ bytesPerSecond: Int, simple: Bool = false) {
        var value = Double(max(0, bytesPerSecond)) / 1000
        if simple {
            let megabytes = value >= 999.5
            unit = megabytes ? "m" : "k"
            digits = String(Int((megabytes ? value / 1000 : value).rounded()))
            return
        }
        var label = "KB/s"
        for next in ["MB/s", "GB/s"] where value >= 999.5 {
            value /= 1000
            label = next
        }
        unit = label
        digits = String(format: value < 10 && value >= 0.05 ? "%.1f" : "%.0f", value)
    }
}

struct NetworkPoint: Codable, Hashable {
    let date: Date
    let up: Int
    let down: Int
}

struct MeterSnapshot: Codable, Hashable {
    var started: Date?
    var suspended = false
    var captured = Date()
    var rates: [Int] = []
    var rateCaptured: Date?
    var network: [NetworkPoint]?
    var metric: LiveMetric?
    var language: String? = MeterLanguage.preference
    // Only LiveSession supplies this optional hint; older activities have none.
    enum NetworkHint: String, Codable { case disabled, denied, resume }
    var networkHint: NetworkHint?

    func networkHelp(stale: Bool) -> (title: String, detail: String)? {
        guard started == nil, liveMetric.isNetwork, stale || !hasLiveValue else { return nil }
        let message: (String, String)
        switch networkHint {
        case .denied: message = ("未开启悬浮窗，定位未授权", "开启悬浮窗，或允许定位后开启「后台网速」。")
        case .disabled: message = ("悬浮窗和后台网速均未开启", "开启悬浮窗，或在 App 内开启「后台网速」。")
        case .resume: message = ("后台网速等待恢复", "请回到 App 恢复网速采样。")
        case nil:
            guard stale else { return nil }
            message = ("暂未收到新的网速数据", "请回到 App 检查「后台网速」。")
        }
        return (MeterLanguage.text(message.0, language: language), MeterLanguage.text(message.1, language: language))
    }

    var liveMetric: LiveMetric { metric ?? .refresh }
    var hasLiveValue: Bool {
        switch liveMetric {
        case .clock, .millisecondClock: return true
        case .network, .simpleNetwork: return network?.last != nil
        case .refresh: return hz != nil
        }
    }
    var liveSampleDate: Date? {
        switch liveMetric {
        case .clock, .millisecondClock: return nil
        case .network, .simpleNetwork: return network?.last?.date
        case .refresh: return hz == nil ? nil : (rateCaptured ?? captured)
        }
    }
    var liveSymbol: String {
        if started != nil { return "pip" }
        if liveMetric.isClock { return "clock" }
        return liveMetric.isNetwork ? "arrow.up.arrow.down" : "waveform.path.ecg"
    }
    // A standalone activity keeps one timestamped sample after the app is suspended.
    var activitySnapshot: Self {
        var value = self
        value.rates = Array(rates.suffix(1))
        value.network = network?.suffix(1).filter { started == nil || $0.date.timeIntervalSince(captured) >= -3 }
        return value
    }
    var liveStatus: String {
        if started == nil { return MeterLanguage.text(liveMetric.rawValue, language: language) }
        if expired { return MeterLanguage.text("待确认", language: language) }
        return suspended ? MeterLanguage.text("已暂停", language: language) : MeterLanguage.text("运行中", language: language)
    }
    var hz: Int? { rates.last }
    var refreshText: String {
        guard let hz else { return "—" }
        return "\(hz) Hz"
    }
    var deadline: Date { captured.addingTimeInterval(60) }
    static let standaloneNetworkLifetime: TimeInterval = 30
    // Standalone speed updates refresh at least every 12 s while the sampler runs.
    // A scene/widget publish must not extend the lifetime of an old network reading.
    var liveDeadline: Date? {
        if started != nil { return deadline }
        guard liveMetric.isNetwork else { return nil }
        return network?.last?.date.addingTimeInterval(Self.standaloneNetworkLifetime)
    }
    var expired: Bool { started != nil && Date().timeIntervalSince(deadline) >= 0 }
}

@available(iOS 16.1, *)
struct MeterActivity: ActivityAttributes {
    typealias ContentState = MeterSnapshot
    let started: Date
}
#endif
