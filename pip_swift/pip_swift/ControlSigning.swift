import Foundation
import MachO

// These are local compatibility hints, never a security or ownership check.
// Only reject a known mismatch. A missing/unsupported signature is not evidence.
enum ControlSigning: String {
    case matching, unknown, hostMismatch, widgetMismatch, differentTeams, noWidget

    var allowsControl: Bool {
        switch self {
        case .matching, .unknown: return true
        case .hostMismatch, .widgetMismatch, .differentTeams, .noWidget: return false
        }
    }

    struct Identity {
        let bundleID: String
        let applicationID: String?
        let team: String?
        var keychainGroups: [String] = []
        var appGroups: [String] = []

        var mismatched: Bool {
            guard let id = applicationID, !bundleID.isEmpty else { return false }
            guard let firstDot = id.firstIndex(of: ".") else { return true }
            return firstDot == id.startIndex || id.contains("*") || id[id.index(after: firstDot)...] != bundleID
        }
    }

    static func check(host: Identity, widget: Identity) -> Self {
        if host.mismatched { return .hostMismatch }
        if widget.mismatched { return .widgetMismatch }
        if !host.bundleID.isEmpty, !widget.bundleID.isEmpty,
           !widget.bundleID.hasPrefix(host.bundleID + ".") { return .widgetMismatch }
        if let a = host.team, let b = widget.team, !a.isEmpty, !b.isEmpty, a != b { return .differentTeams }
        guard host.applicationID != nil, widget.applicationID != nil,
              !host.bundleID.isEmpty, !widget.bundleID.isEmpty else { return .unknown }
        return .matching
    }

    // SecItemAdd omits the group. It writes to the first keychain group, or
    // the application identifier when no explicit keychain groups are present.
    static func canShare(host: Identity, widget: Identity) -> Bool? {
        guard let hostID = host.applicationID, let widgetID = widget.applicationID,
              !hostID.isEmpty, !widgetID.isEmpty, !host.mismatched, !widget.mismatched else { return nil }
        let group = host.keychainGroups.first ?? hostID
        let readable = widget.keychainGroups + [widgetID] + widget.appGroups
        guard !group.isEmpty, !group.contains("*"), !readable.contains(where: { $0.contains("*") }) else { return nil }
        return readable.contains(group)
    }

    // Cache once per process. A re-sign or installation always creates a new process.
    static let report = inspectBundle(.main)
    static var current: Self { report.signing }

    static func inspect(bundle: Bundle) -> Self {
        inspectBundle(bundle).signing
    }

    static func inspectBundle(_ bundle: Bundle) -> (signing: Self, sharing: Bool?) {
        let isWidget = bundle.bundleURL.pathExtension == "appex"
        let hostURL = isWidget ? bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent() : bundle.bundleURL
        let widgetURL = isWidget ? bundle.bundleURL : hostURL.appendingPathComponent("PlugIns/RefreshWidget.appex")
        guard let ext = Bundle(url: widgetURL), let file = ext.executableURL,
              FileManager.default.fileExists(atPath: file.path),
              let point = ext.object(forInfoDictionaryKey: "NSExtension") as? [String: Any],
              point["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension"
        else { return (.noWidget, nil) }
        let host = identity(Bundle(url: hostURL)), widget = identity(ext)
        return (check(host: host, widget: widget), canShare(host: host, widget: widget))
    }

    private static func identity(_ bundle: Bundle?) -> Identity {
        let values = bundle?.executableURL.flatMap { try? entitlements(in: $0) }
        return Identity(bundleID: bundle?.bundleIdentifier ?? "",
                        applicationID: values?["application-identifier"] as? String,
                        team: values?["com.apple.developer.team-identifier"] as? String,
                        keychainGroups: values?["keychain-access-groups"] as? [String] ?? [],
                        appGroups: values?["com.apple.security.application-groups"] as? [String] ?? [])
    }

    // The provisioning profile is an allowlist and can legitimately contain '*'.
    // Read only the signed entitlements slot of our two thin 64-bit binaries.
    // Never search the executable for a string: debug strings can contain the same keys.
    static func entitlements(in url: URL) throws -> [String: Any]? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let headerSize = MemoryLayout<mach_header_64>.size
        guard let header = try file.read(upToCount: headerSize),
              header.count == headerSize, header.nativeWord(0) == MH_MAGIC_64 else { return nil }
        let count = header.nativeWord(16), size = header.nativeWord(20)
        guard count > 0, size <= 1_048_576, count <= size / 8,
              let commands = try file.read(upToCount: Int(size)), commands.count == size else { return nil }
        var offset = 0
        for _ in 0..<count {
            guard offset <= commands.count - 8 else { return nil }
            let length = Int(commands.nativeWord(offset + 4))
            guard length >= 8, length <= commands.count - offset else { return nil }
            if commands.nativeWord(offset) == LC_CODE_SIGNATURE {
                guard length >= 16 else { return nil }
                let start = commands.nativeWord(offset + 8), bytes = commands.nativeWord(offset + 12)
                guard start >= headerSize + Int(size), bytes >= 12, bytes <= 4_194_304 else { return nil }
                try file.seek(toOffset: UInt64(start))
                guard let signature = try file.read(upToCount: Int(bytes)), signature.count == bytes else { return nil }
                return signingProperties(in: signature)
            }
            offset += length
        }
        return nil
    }

    static func signingProperties(in data: Data) -> [String: Any]? {
        func word(_ offset: Int) -> Int { Int(UInt32(bigEndian: data.nativeWord(offset))) }
        guard data.count >= 12, word(0) == 0xfade0cc0 else { return nil }
        let size = word(4), count = word(8)
        guard size >= 12, size <= data.count, count <= min(128, (size - 12) / 8) else { return nil }
        for slot in 0..<count where word(12 + slot * 8) == 5 {
            let pos = word(16 + slot * 8)
            guard pos >= 12 + count * 8, pos <= size - 8, word(pos) == 0xfade7171 else { return nil }
            let length = word(pos + 4)
            guard length > 8, length <= min(131_072, size - pos) else { return nil }
            let plist = data.subdata(in: pos + 8 ..< pos + length)
            return (try? PropertyListSerialization.propertyList(from: plist, format: nil)) as? [String: Any]
        }
        return nil
    }
}

#if !SELF_WIDGET
struct WidgetReadiness {
    enum Status: Equatable {
        case checking, ready, added, refreshOnly, needsIOS18, disabled, limited, unknown, unknownSigning
        case afterAdding, tapRefresh, waiting, verified, mismatchedGroup, writeFailed(Int32)
    }

    let signing: ControlSigning
    let canShare: Bool?
    let supportsControls: Bool
    let widgetAdded: Bool?
    let controlAdded: Bool?
    let refreshAdded: Bool?
    let verified: Bool
    let checking: Bool
    let writeError: Int32

    var hasReader: Bool {
        widgetAdded == true || (supportsControls && signing.allowsControl && controlAdded == true)
    }

    private func availability(added: Bool?, refreshOnly: Bool = false) -> Status {
        guard signing != .noWidget else { return .disabled }
        if writeError != 0 || (!verified && canShare == false) { return .limited }
        if added == true { return .added }
        if refreshOnly { return .refreshOnly }
        guard added != nil else { return checking ? .checking : .unknown }
        return .ready
    }

    var widgets: Status { availability(added: widgetAdded) }
    var controls: Status {
        guard supportsControls else { return .needsIOS18 }
        guard signing.allowsControl else { return .disabled }
        // Only ControlWidgets have a signing gate in RefreshShortcuts.
        let status = availability(added: controlAdded, refreshOnly: refreshAdded == true)
        guard status == .ready else { return status }
        return signing == .matching && canShare == true ? .ready : .unknownSigning
    }

    var sharing: Status {
        if signing == .noWidget { return .disabled }
        if writeError != 0 { return .writeFailed(writeError) }
        if verified { return .verified }
        if canShare == false { return .mismatchedGroup }
        if checking { return .checking }
        if hasReader { return .waiting }
        if refreshAdded == true { return .tapRefresh }
        if widgetAdded == nil || (supportsControls && signing.allowsControl && controlAdded == nil) { return .unknown }
        return .afterAdding
    }
}
#endif

private extension Data {
    func nativeWord(_ offset: Int) -> UInt32 {
        var word: UInt32 = 0
        _ = Swift.withUnsafeMutableBytes(of: &word) { copyBytes(to: $0, from: offset ..< offset + 4) }
        return word
    }
}
