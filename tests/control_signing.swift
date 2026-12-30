import Foundation

@main
struct ControlSigningTests {
    static func main() throws {
        typealias ID = ControlSigning.Identity
        let bundle = "com.yoroin.globalrefresh"
        let widgetID = bundle + ".widget"
        let host = ID(bundleID: bundle, applicationID: "EXAMPLE123." + bundle, team: "A")
        let widget = ID(bundleID: widgetID, applicationID: "EXAMPLE123." + widgetID, team: "A")
        precondition(ControlSigning.check(host: host, widget: widget) == .matching)
        precondition(ControlSigning.matching.allowsControl)
        for value in ["EXAMPLE123.com.example.*", "EXAMPLE123.*", "EXAMPLE123.com.wrong", "", "EXAMPLE123." + widgetID] {
            let mismatch = ID(bundleID: bundle, applicationID: value, team: "A")
            precondition(ControlSigning.check(host: mismatch, widget: widget) == .hostMismatch)
        }
        let inherited = ID(bundleID: widgetID, applicationID: host.applicationID, team: "A")
        precondition(ControlSigning.check(host: host, widget: inherited) == .widgetMismatch)
        let other = ID(bundleID: widgetID, applicationID: "EXAMPLE456." + widgetID, team: "B")
        precondition(ControlSigning.check(host: host, widget: other) == .differentTeams)
        let unknown = ID(bundleID: bundle, applicationID: nil, team: nil)
        precondition(ControlSigning.check(host: unknown, widget: widget) == .unknown)
        precondition(ControlSigning.unknown.allowsControl)
        precondition(ControlSigning.check(host: unknown, widget: inherited) == .widgetMismatch)
        for blocked in [ControlSigning.hostMismatch, .widgetMismatch, .differentTeams, .noWidget] {
            precondition(!blocked.allowsControl)
        }
        print("PASS: exact identifiers, wildcard host, wrong extension, mismatched team, missing and unreadable signatures")

        let header: [UInt32] = [0xfade0cc0, 28, 1, 5, 20, 0xfade7171, 8]
        let invalid = header.map { $0.bigEndian }.withUnsafeBytes { Data($0) }
        for end in 0...invalid.count {
            precondition(ControlSigning.signingProperties(in: invalid.prefix(end)) == nil)
        }
        for start in stride(from: 4, to: 28, by: 4) {
            var bad = invalid
            bad.replaceSubrange(start..<(start + 4), with: [255, 255, 255, 255])
            precondition(ControlSigning.signingProperties(in: bad) == nil)
        }
        print("PASS: short data, invalid counts, lengths and offsets")
        for path in CommandLine.arguments.dropFirst() {
            guard let app = Bundle(path: path),
                  let ext = Bundle(path: path + "/PlugIns/RefreshWidget.appex") else { fatalError("Missing target") }
            let status = ControlSigning.inspect(bundle: app)
            let widgetStatus = ControlSigning.inspect(bundle: ext)
            print("Package:", app.object(forInfoDictionaryKey: "CFBundleVersion") ?? "", status.rawValue, widgetStatus.rawValue)
            precondition(status == .matching && widgetStatus == .matching)
        }
    }
}
