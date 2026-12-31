import Foundation

@main
struct ChannelTests {
    static let widgets = AppUpdateChecker.installedPackage == .widget
    static let base = "https://github.com/Yoroin/GlobalRefresh-PiP/releases/tag/"

    static func item(_ tag: String, _ filename: String, prerelease: Bool, state: String = "uploaded",
                     draft: Bool = false) -> [String: Any] {
        ["tag_name": tag, "html_url": base + tag, "draft": draft, "prerelease": prerelease,
         "body": "## 更新内容\n\n- 例子\n\n## 自签说明\n\n- 不显示在弹窗",
         "assets": [["name": filename, "state": state]]]
    }

    static func select(_ items: [[String: Any]], beta: Bool, local: String = "1.1.3",
                       build: String = "2026123014") throws -> AppUpdateInfo? {
        let data = try JSONSerialization.data(withJSONObject: items)
        return try AppUpdateChecker.availableUpdate(from: data, includePrereleases: beta,
                                                    localVersion: local, localBuild: build)
    }

    static func shared(_ plainBuild: String, _ widgetBuild: String, ascii: Bool = false) -> [String: Any] {
        let standard = "GlobalRefresh_1.1.3_\(plainBuild)_普通版.ipa"
        let widget = "GlobalRefresh_1.1.3_\(widgetBuild)_组件版.ipa"
        var result = item("v1.1.3", standard, prerelease: false)
        result["body"] = "## 更新内容\n\n- 公共\n\n**需要安装组件版（较为繁琐）**\n\n- 组件\n\n<details open>\n- 安装条件\n</details>"
        result["assets"] = [
            ["name": ascii ? "GlobalRefresh_1.1.3_\(widgetBuild)_widgets.ipa" : widget, "state": "uploaded", "label": widget],
            ["name": "SHA256SUMS", "state": "uploaded"],
            ["name": ascii ? "GlobalRefresh_1.1.3_\(plainBuild)_standard.ipa" : standard, "state": "uploaded", "label": standard]
        ]
        return result
    }

    static func sharedUpdates(beta: Bool) throws {
        let old = "2026123104", new = "2026123105"
        for ascii in [false, true] {
            for (normal, widget) in [(old, old), (new, old), (old, new), (new, new)] {
                var combined = shared(normal, widget, ascii: ascii)
                for _ in 0..<2 {
                    let result = try select([combined], beta: beta, build: old)
                    if (widgets ? widget : normal) == old {
                        precondition(result == nil)
                    } else {
                        precondition(result?.build == Int(new))
                        precondition(result?.package == (widgets ? .widget : .standard))
                        precondition(result?.releaseURL.absoluteString == base + "v1.1.3")
                        precondition(result?.releaseNotes == ["公共", "需要安装组件版（较为繁琐）", "组件"])
                        precondition(result?.cloudDriveURL.absoluteString == "https://pan.quark.cn/s/566f43fc44bb")
                    }
                    combined["assets"] = Array((combined["assets"] as! [[String: String]]).reversed())
                }
            }
        }
        for transport in ["widgets", "standard"] {
            for label in ["GlobalRefresh_1.1.3_\(old)_普通版.ipa", "GlobalRefresh_1.1.3_\(old)_组件版.ipa",
                          "GlobalRefresh_1.1.3_\(new)_" + (transport == "widgets" ? "普通版" : "组件版") + ".ipa", ""] {
                var wrong = shared(new, new)
                wrong["assets"] = [["name": "GlobalRefresh_1.1.3_\(new)_\(transport).ipa", "state": "uploaded", "label": label]]
                let mismatch = try select([wrong], beta: beta)
                precondition(mismatch == nil)
            }
        }
    }

    static func migration() {
        let name = "qa.gr.skip." + UUID().uuidString
        let prefs = UserDefaults(suiteName: name)!
        defer { prefs.removePersistentDomain(forName: name) }
        let key = AppUpdateChecker.skippedVersionKey
        let legacy = "globalRefresh.updateCheck.skippedVersion"
        let other = legacy + (widgets ? ".standard" : ".widgets")
        precondition(key == legacy + (widgets ? ".widgets" : ".standard"))
        prefs.set("other", forKey: other)
        prefs.set("old", forKey: legacy)
        AppUpdateChecker.migrateSkippedVersion(in: prefs)
        precondition(prefs.string(forKey: key) == "old" && prefs.object(forKey: legacy) == nil)
        prefs.set("new", forKey: key)
        prefs.set("old", forKey: legacy)
        AppUpdateChecker.migrateSkippedVersion(in: prefs)
        precondition(prefs.string(forKey: key) == "new" && prefs.object(forKey: legacy) == nil)
        precondition(prefs.string(forKey: other) == "other")
    }

    static func main() throws {
        migration()
        let original = shared("2026123106", "2026123106", ascii: true)
        var supplemented = original
        supplemented["assets"] = (original["assets"] as! [[String: String]]) + [[
            "name": "GlobalRefresh_1.1.3fix_2027010109_widgets.ipa",
            "label": "GlobalRefresh_1.1.3fix_2027010109_组件版.ipa", "state": "uploaded"
        ]]
        let standard114 = ["name": "GlobalRefresh_1.1.4_2027010202_standard.ipa",
                           "label": "GlobalRefresh_1.1.4_2027010202_普通版.ipa", "state": "uploaded"]
        let widget114 = ["name": "GlobalRefresh_1.1.4_2027010201_widgets.ipa",
                         "label": "GlobalRefresh_1.1.4_2027010201_组件版.ipa", "state": "uploaded"]
        for beta in [false, true] {
            let same = try select([supplemented], beta: beta, build: "2026123106")
            precondition(same == nil)
            for assets in [[standard114], [widget114], [standard114, widget114], [widget114, standard114]] {
                var next = item("v1.1.4", "", prerelease: false)
                next["assets"] = assets
                for rows in [[supplemented, next], [next, supplemented]] {
                    let result = try select(rows, beta: beta, local: "1.1.3fix", build: "2027010109")
                    if assets.contains(widgets ? widget114 : standard114) {
                        precondition(result?.version == "1.1.4" && result?.build == (widgets ? 2027010201 : 2027010202))
                        precondition(result?.package == AppUpdateChecker.installedPackage)
                    } else {
                        precondition(result == nil)
                    }
                }
            }
        }
        print("PASS: v1.1.3 supplement ignored; 1.1.3fix to v1.1.4, single and paired assets, beta on/off")
        let standard = "GlobalRefresh_1.1.3_2026123105_普通版.ipa"
        let widget = "GlobalRefresh_1.1.3_2026123105_组件版.ipa"
        let regular = item("v1.1.3", standard, prerelease: false)
        let preview = item("v1.1.4beta1", "GlobalRefresh_1.1.4beta1_2027010101_普通版.ipa", prerelease: true)
        let retired = item("widgets-v2.0.0", "GlobalRefresh_2.0.0_2027010101_组件版.ipa", prerelease: true)
        let future = item("v1.1.4", "GlobalRefresh_1.1.4_2027010102_普通版.ipa", prerelease: false)
        var foreign = regular
        foreign["html_url"] = "https://example.com/releases/tag/v1.1.3"
        let invalid = [foreign, item("v1.1.3", "GlobalRefresh_1.1.3_2026123105_unsigned.ipa", prerelease: false),
                       item("v1.1.3", widget, prerelease: false, state: "new"),
                       item("v1.1.3", standard, prerelease: false, draft: true),
                       item("v1.1.3", standard.replacingOccurrences(of: "3105", with: "315"), prerelease: false),
                       item("v1.1.3", "全局高刷_1.1.3_26.12.31_组件版（自签要求较高）.ipa", prerelease: false),
                       item("v1.1.4", standard, prerelease: false), retired]
        for beta in [false, true] {
            try sharedUpdates(beta: beta)
            precondition(AppUpdateChecker.releasesAPI.path.hasSuffix("/releases"))
            for file in [standard, widget] {
                let only = item("v1.1.3", file, prerelease: false)
                let answer = try select([only], beta: beta, local: "1.1.2")
                if widgets != (file == widget) {
                    precondition(answer == nil)
                    continue
                }
                precondition(answer?.build == 2026123105 && answer?.releaseNotes == ["例子"])
                precondition(answer?.package == (file == standard ? .standard : .widget))
                precondition(answer?.downloadHint.contains(widgets ? "组件版" : "普通版") == true)
                for local in ["2026123105", "2026123106"] {
                    let update = try select([only], beta: beta, build: local)
                    precondition(update == nil)
                }
            }
            for row in invalid {
                let result = try select([row], beta: beta, local: "1.1.2")
                precondition(result == nil)
            }
        }
        for list in [[retired, preview, future, regular], [regular, future, preview, retired]] {
            let result = try select(list, beta: true)
            precondition(widgets ? result == nil : result?.version == "1.1.4")
        }
        let enabled = try select([preview, regular], beta: true)
        let disabled = try select([preview], beta: false)
        let none = try select([], beta: true)
        precondition(widgets ? enabled == nil : enabled?.version == "1.1.4beta1")
        precondition(disabled == nil && none == nil)
        let suffix = widgets ? "组件版" : "普通版"
        let other = widgets ? "普通版" : "组件版"
        let fix = item("v1.1.3fix", "GlobalRefresh_1.1.3fix_2027010102_\(suffix).ipa", prerelease: false)
        let newer = item("v1.1.4", "GlobalRefresh_1.1.4_2027010201_\(other).ipa", prerelease: false)
        let betaOnly = item("v1.1.5beta1", "GlobalRefresh_1.1.5beta1_2027010301_\(suffix).ipa", prerelease: true)
        for rows in [[newer, fix, betaOnly], [betaOnly, fix, newer]] {
            let stable = try select(rows, beta: false, build: "2026123106")
            let beta = try select(rows, beta: true, build: "2026123106")
            let installed = try select(rows, beta: false, local: "1.1.3fix", build: "2027010102")
            precondition(stable?.version == "1.1.3fix" && stable?.build == 2027010102)
            precondition(beta?.version == "1.1.5beta1" && installed == nil)
        }
        print("PASS: \(widgets ? "widget" : "standard") isolated assets, mixed releases, fix, labels, beta opt-in, skips")
    }
}
