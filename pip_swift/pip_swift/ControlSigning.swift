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

        var mismatched: Bool {
            guard let id = applicationID, !bundleID.isEmpty else { return false }
            guard let firstDot = id.firstIndex(of: ".") else { return true }
            return firstDot == id.startIndex || id.contains("*") || id[id.index(after: firstDot)...] != bundleID
        }
    }

    static func check(host: Identity, widget: Identity) -> Self {
        if host.mismatched { return .hostMismatch }
        if widget.mismatched { return .widgetMismatch }
        if let a = host.team, let b = widget.team, !a.isEmpty, !b.isEmpty, a != b { return .differentTeams }
        guard host.applicationID != nil, widget.applicationID != nil,
              !host.bundleID.isEmpty, !widget.bundleID.isEmpty else { return .unknown }
        return .matching
    }

    // Cache once per process. A re-sign or installation always creates a new process.
    static let current: Self = inspect(bundle: Bundle.main)

    static func inspect(bundle: Bundle) -> Self {
        let isWidget = bundle.bundleURL.pathExtension == "appex"
        let hostURL = isWidget ? bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent() : bundle.bundleURL
        let widgetURL = isWidget ? bundle.bundleURL : hostURL.appendingPathComponent("PlugIns/RefreshWidget.appex")
        if !isWidget && !FileManager.default.fileExists(atPath: widgetURL.path) { return .noWidget }
        return check(host: identity(Bundle(url: hostURL)), widget: identity(Bundle(url: widgetURL)))
    }

    private static func identity(_ bundle: Bundle?) -> Identity {
        let values = bundle?.executableURL.flatMap { try? entitlements(in: $0) }
        return Identity(bundleID: bundle?.bundleIdentifier ?? "",
                        applicationID: values?["application-identifier"] as? String,
                        team: values?["com.apple.developer.team-identifier"] as? String)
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

private extension Data {
    func nativeWord(_ offset: Int) -> UInt32 {
        var word: UInt32 = 0
        _ = Swift.withUnsafeMutableBytes(of: &word) { copyBytes(to: $0, from: offset ..< offset + 4) }
        return word
    }
}
