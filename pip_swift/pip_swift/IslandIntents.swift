#if SELF_ISLAND
import AppIntents
import Foundation

enum IslandAction { case start, refresh, stop }

struct IslandActionError: LocalizedError {
    var errorDescription: String? { MeterLanguage.text("无法更新灵动岛，请检查系统实时活动权限。") }
}

@available(iOS 17.0, *)
struct StartIslandIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "开启灵动岛"
    static let description = IntentDescription("按当前显示设置开启灵动岛，不启动悬浮窗。")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IslandActions.run(.start)
        return .result()
    }
}

@available(iOS 17.0, *)
struct RefreshIslandIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "刷新灵动岛"
    static let description = IntentDescription("更新灵动岛数据，未开启时自动开启。")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IslandActions.run(.refresh)
        return .result()
    }
}

@available(iOS 17.0, *)
struct StopIslandIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "关闭灵动岛"
    static let description = IntentDescription("结束当前灵动岛，不关闭悬浮窗。")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IslandActions.run(.stop)
        return .result()
    }
}
#endif
