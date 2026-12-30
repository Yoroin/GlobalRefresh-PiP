//
//  PiPShortcutIntents.swift
//  pip_swift
//

import Foundation
import AppIntents

enum PiPShortcutAction: String {
    case startFloatingWindow
    case hideFloatingWindow
    case startAndHideFloatingWindow
    case toggleHiddenWindow
}

enum PiPShortcutFeatureAccess {
    static let enabledKey = "pip.shortcut.featureEnabled.v1"
    private static let pendingBlockedNoticeKey = "pip.shortcut.pendingBlockedNotice.v1"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func setEnabled(_ enabled: Bool) {
        let defaults = UserDefaults.standard
        defaults.set(enabled, forKey: enabledKey)
        if !enabled {
            PiPShortcutActionCenter.discardPendingAction(reason: "shortcut features disabled")
        }
        defaults.synchronize()
        PiPShortcutRuntimeRegistration.refreshProviderIfAvailable()
    }

    static func recordBlockedAttempt() {
        UserDefaults.standard.set(true, forKey: pendingBlockedNoticeKey)
    }

    static func consumeBlockedAttempt() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: pendingBlockedNoticeKey) else { return false }
        defaults.removeObject(forKey: pendingBlockedNoticeKey)
        return true
    }
}

enum PiPShortcutInstallLinks {
    // Fill these after sharing the matching shortcuts from the Shortcuts app.
    // Example: "https://www.icloud.com/shortcuts/xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
    private static let startAndHideICloudLink = "https://www.icloud.com/shortcuts/5101796358454ce8a5fadc0c41cf51c7"
    private static let startICloudLink = "https://www.icloud.com/shortcuts/52566891402d4028b6c2ce511ab4eb6b"
    private static let hideICloudLink = "https://www.icloud.com/shortcuts/cc90abcb853a43e9be3db938e030a6eb"

    static let primaryScheme = "globalrefresh"

    static var hasRegisteredScheme: Bool {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return types.contains {
            ($0["CFBundleURLSchemes"] as? [String] ?? []).contains { $0.lowercased() == primaryScheme }
        }
    }

    static var installableActions: [PiPShortcutAction] {
        [.startAndHideFloatingWindow]
    }

    static func fallbackURLString(for action: PiPShortcutAction) -> String {
        "\(primaryScheme)://\(urlPath(for: action))"
    }

    static func fallbackURL(for action: PiPShortcutAction) -> URL {
        URL(string: fallbackURLString(for: action))!
    }

    static func iCloudURL(for action: PiPShortcutAction) -> URL? {
        let value: String
        switch action {
        case .startFloatingWindow:
            value = startICloudLink
        case .hideFloatingWindow:
            value = hideICloudLink
        case .startAndHideFloatingWindow:
            value = startAndHideICloudLink
        case .toggleHiddenWindow:
            return nil
        }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    private static func urlPath(for action: PiPShortcutAction) -> String {
        switch action {
        case .startFloatingWindow:
            return "start"
        case .hideFloatingWindow:
            return "hide"
        case .startAndHideFloatingWindow:
            return "startandhide"
        case .toggleHiddenWindow:
            return "togglehidden"
        }
    }
}

enum PiPShortcutActionCenter {
    static let didRequestActionNotification = Notification.Name("pip.shortcutAction.requested")
    static let darwinNotificationName = "test.kaifa2.pip.shortcutAction.requested"

    private static let pendingActionKey = "pip.shortcutAction.pending"
    private static let pendingActionTimestampKey = "pip.shortcutAction.pendingTimestamp"
    private static let pendingActionMaximumAge: TimeInterval = 120
    private static let supportedURLSchemes: Set<String> = ["globalrefresh", "quanjiagaoshua", "pipshortcut"]

    @discardableResult
    static func request(_ action: PiPShortcutAction) -> Bool {
        guard PiPShortcutFeatureAccess.isEnabled else {
            PiPShortcutFeatureAccess.recordBlockedAttempt()
            AppDebugLogger.log("Shortcut action blocked because shortcut features are disabled: \(action.rawValue)")
            return false
        }
        UserDefaults.standard.set(action.rawValue, forKey: pendingActionKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: pendingActionTimestampKey)
        UserDefaults.standard.synchronize()
        AppDebugLogger.log("Shortcut intent requested: \(action.rawValue)")
        NotificationCenter.default.post(name: didRequestActionNotification, object: action.rawValue)
        postDarwinNotification()
        return true
    }

    static var hasPendingAction: Bool {
        guard PiPShortcutFeatureAccess.isEnabled else { return false }
        let defaults = UserDefaults.standard
        defaults.synchronize()
        guard let rawValue = defaults.string(forKey: pendingActionKey) else { return false }
        return PiPShortcutAction(rawValue: rawValue) != nil
    }

    static var pendingAction: PiPShortcutAction? {
        guard PiPShortcutFeatureAccess.isEnabled else { return nil }
        let defaults = UserDefaults.standard
        defaults.synchronize()
        guard let rawValue = validPendingActionRawValue(defaults: defaults, shouldRemoveExpired: true) else { return nil }
        return PiPShortcutAction(rawValue: rawValue)
    }

    static func notifyPendingActionIfNeeded() {
        guard PiPShortcutFeatureAccess.isEnabled else { return }
        let defaults = UserDefaults.standard
        defaults.synchronize()
        guard let rawValue = validPendingActionRawValue(defaults: defaults, shouldRemoveExpired: true) else { return }
        NotificationCenter.default.post(name: didRequestActionNotification, object: rawValue)
    }

    static func consumePendingAction() -> PiPShortcutAction? {
        guard PiPShortcutFeatureAccess.isEnabled else {
            discardPendingAction(reason: "shortcut features disabled before consumption")
            return nil
        }
        let defaults = UserDefaults.standard
        defaults.synchronize()
        guard
            let rawValue = validPendingActionRawValue(defaults: defaults, shouldRemoveExpired: true),
            let action = PiPShortcutAction(rawValue: rawValue)
        else {
            return nil
        }
        defaults.removeObject(forKey: pendingActionKey)
        defaults.removeObject(forKey: pendingActionTimestampKey)
        defaults.synchronize()
        return action
    }

    private static func validPendingActionRawValue(defaults: UserDefaults, shouldRemoveExpired: Bool) -> String? {
        guard let rawValue = defaults.string(forKey: pendingActionKey) else { return nil }
        let timestamp = defaults.double(forKey: pendingActionTimestampKey)
        guard timestamp > 0 else {
            discardPendingAction(defaults: defaults, reason: "missing timestamp", shouldRemove: shouldRemoveExpired)
            return nil
        }

        let age = Date().timeIntervalSince1970 - timestamp
        let maximumAge = rawValue == PiPShortcutAction.toggleHiddenWindow.rawValue ? 5 : pendingActionMaximumAge
        guard age >= 0, age <= maximumAge else {
            discardPendingAction(defaults: defaults, reason: "expired age=\(String(format: "%.1f", age))s", shouldRemove: shouldRemoveExpired)
            return nil
        }
        return rawValue
    }

    private static func discardPendingAction(defaults: UserDefaults, reason: String, shouldRemove: Bool) {
        AppDebugLogger.log("Shortcut pending action discarded: \(reason)")
        guard shouldRemove else { return }
        defaults.removeObject(forKey: pendingActionKey)
        defaults.removeObject(forKey: pendingActionTimestampKey)
        defaults.synchronize()
    }

    static func discardPendingAction(reason: String) {
        discardPendingAction(defaults: .standard, reason: reason, shouldRemove: true)
    }

    @discardableResult
    static func request(from url: URL) -> Bool {
        guard
            let scheme = url.scheme?.lowercased(),
            supportedURLSchemes.contains(scheme),
            let action = action(from: url)
        else {
            AppDebugLogger.log("Shortcut URL ignored: unsupported or ambiguous format")
            return false
        }

        return request(action)
    }

    private static func action(from url: URL) -> PiPShortcutAction? {
        guard url.absoluteString.utf8.count <= 1024,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil else { return nil }
        var route = ([parts.host].compactMap { $0 }.filter { !$0.isEmpty }
            + parts.percentEncodedPath.split(separator: "/").map(String.init)).map { $0.lowercased() }
        if route.first == "shortcut" { route.removeFirst() }
        let token: String
        if parts.percentEncodedQuery != nil {
            guard route.isEmpty, let items = parts.queryItems, items.count == 1,
                  ["intent", "action"].contains(items[0].name.lowercased()),
                  let value = items[0].value else { return nil }
            token = value
        } else {
            guard route.count == 1 else { return nil }
            token = route[0]
        }
        if url.absoluteString.lowercased() == PiPShortcutInstallLinks.fallbackURLString(for: .toggleHiddenWindow) {
            return .toggleHiddenWindow
        }
        switch normalizedActionToken(token) {
            case "start", "open", "enable", "openfloatingwindow", "startfloatingwindow":
                return .startFloatingWindow
            case "hide", "hidden", "shrink", "hidefloatingwindow", "shrinkfloatingwindow":
                return .hideFloatingWindow
            case "starthide", "startandhide", "openhide", "openandhide", "startandhidefloatingwindow", "openandhidefloatingwindow":
                return .startAndHideFloatingWindow
            default:
                return nil
        }
    }

    private static func normalizedActionToken(_ token: String) -> String {
        token
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    private static func postDarwinNotification() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(rawValue: darwinNotificationName as CFString),
            nil,
            nil,
            true
        )
    }
}

@available(iOS 26.0, *)
public struct StartFloatingWindowIntent: AppIntent {
    public static var title: LocalizedStringResource = "打开悬浮窗"
    public static var description = IntentDescription("打开全局高刷悬浮窗")
    public static var openAppWhenRun: Bool = true
    // Preserve existing saved shortcuts without offering duplicate actions for new ones.
    public static var isDiscoverable: Bool { false }
    public static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    public static var supportedModes: IntentModes {
        .foreground(.immediate)
    }

    public init() {}

    public func perform() async throws -> some IntentResult {
        PiPShortcutActionCenter.request(.startFloatingWindow)
        return .result()
    }
}

@available(iOS 26.0, *)
public struct HideFloatingWindowIntent: AppIntent {
    public static var title: LocalizedStringResource = "一键0.1pt"
    public static var description = IntentDescription("将悬浮窗缩小到0.1pt；iOS27默认方案的仅PiP模式支持未开启时直接启动")
    public static var openAppWhenRun: Bool = true
    public static var isDiscoverable: Bool { false }
    public static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    public static var supportedModes: IntentModes {
        .foreground(.immediate)
    }

    public init() {}

    public func perform() async throws -> some IntentResult {
        PiPShortcutActionCenter.request(.hideFloatingWindow)
        return .result()
    }
}

@available(iOS 26.0, *)
public struct StartAndHideFloatingWindowIntent: AppIntent {
    public static var title: LocalizedStringResource = "打开并一键0.1pt"
    public static var description = IntentDescription("默认VideoCall与仅PiP模式直接以0.1pt启动；已开启时调整至0.1pt，其他模式保留兼容流程")
    public static var openAppWhenRun: Bool = true
    public static var isDiscoverable: Bool { PiPShortcutFeatureAccess.isEnabled }
    public static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    public static var supportedModes: IntentModes {
        .foreground(.immediate)
    }

    public init() {}

    public func perform() async throws -> some IntentResult {
        PiPShortcutActionCenter.request(.startAndHideFloatingWindow)
        return .result()
    }
}

@available(iOS 26.0, *)
public struct AppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartAndHideFloatingWindowIntent(),
            phrases: [
                "\(.applicationName) 打开并一键0.1pt",
                "\(.applicationName) 打开并隐藏悬浮窗"
            ],
            shortTitle: "打开并一键0.1pt",
            systemImageName: "pip.remove"
        )

    }

    public static var shortcutTileColor: ShortcutTileColor = .blue
}

enum PiPShortcutRuntimeRegistration {
    static func warmUpProviderIfAvailable() {
        refreshProviderIfAvailable()
    }

    static func refreshProviderIfAvailable() {
        guard #available(iOS 26.0, *) else { return }
        _ = AppShortcuts.appShortcuts.count
        AppShortcuts.updateAppShortcutParameters()
    }
}
