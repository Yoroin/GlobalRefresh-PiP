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

        func signed(_ name: String, _ groups: [String] = []) -> ID {
            ID(bundleID: name, applicationID: "EXAMPLE123." + name, team: "A", keychainGroups: groups)
        }
        let renamed = "QA12345678." + bundle
        precondition(ControlSigning.check(host: signed(renamed), widget: widget) == .widgetMismatch)
        precondition(ControlSigning.check(host: host, widget: signed(bundle + "2.widget")) == .widgetMismatch)
        precondition(ControlSigning.check(host: signed(renamed), widget: signed(renamed + ".widget")) == .matching)
        let common = "EXAMPLE123.common"
        precondition(ControlSigning.canShare(host: host, widget: widget) == false)
        precondition(ControlSigning.canShare(host: unknown, widget: widget) == nil)
        precondition(ControlSigning.canShare(host: host, widget: signed(widgetID, [host.applicationID!])) == true)
        let shared = signed(widgetID, ["EXAMPLE123.other", common])
        precondition(ControlSigning.canShare(host: signed(bundle, [common]), widget: shared) == true)
        precondition(ControlSigning.canShare(host: signed(bundle, ["EXAMPLE123.private", common]), widget: shared) == false)
        precondition(ControlSigning.canShare(host: signed(bundle, ["EXAMPLE123.*"]), widget: shared) == nil)
        print("PASS: re-signed parent prefix, synchronized rename, first write group and extension read groups")

        func state(_ signing: ControlSigning = .matching, group: Bool? = true, ios18: Bool = true,
                   home: Bool? = false, toggle: Bool? = false, refresh: Bool? = false,
                   verified: Bool = false, checking: Bool = false, error: Int32 = 0) -> WidgetReadiness {
            WidgetReadiness(signing: signing, canShare: group, supportsControls: ios18,
                            widgetAdded: home, controlAdded: toggle, refreshAdded: refresh,
                            verified: verified, checking: checking, writeError: error)
        }
        let empty = state()
        precondition(!empty.hasReader && empty.widgets == .ready && empty.controls == .ready && empty.sharing == .afterAdding)
        let manual = state(refresh: true)
        precondition(!manual.hasReader && manual.controls == .refreshOnly && manual.sharing == .tapRefresh)
        precondition(state(home: true).widgets == .added && state(home: true).controls == .ready)
        precondition(state(toggle: true).controls == .added && state(toggle: true).widgets == .ready)
        precondition(state(toggle: true).hasReader && state(toggle: true).sharing == .waiting)
        precondition(state(home: true, checking: true).sharing == .checking)
        precondition(state(home: true, verified: true).sharing == .verified)
        precondition(state(ios18: false).controls == .needsIOS18)
        precondition(state(.widgetMismatch, home: true).controls == .disabled)
        precondition(state(.widgetMismatch, home: true, verified: true).widgets == .added)
        precondition(state(.noWidget).widgets == .disabled && state(.noWidget).controls == .disabled)
        precondition(state(group: false).widgets == .limited && state(group: false).sharing == .mismatchedGroup)
        precondition(state(.unknown, group: nil).controls == .unknownSigning)
        precondition(state(.unknown, group: nil, home: true, verified: true).controls == .unknownSigning)
        for signing in [ControlSigning.matching, .unknown, .hostMismatch, .widgetMismatch, .differentTeams] {
            let candidate = state(signing, group: nil)
            precondition(candidate.widgets == .ready && candidate.sharing == .afterAdding)
            precondition(candidate.controls == (signing.allowsControl ? .unknownSigning : .disabled))
            precondition(state(signing, group: nil, home: true).widgets == .added)
            precondition(state(signing, group: nil, home: nil, checking: true).widgets == .checking)
            precondition(state(signing, group: nil, home: nil).widgets == .unknown)
            precondition(state(signing, group: nil, error: -34018).widgets == .limited)
        }
        precondition(state(.unknown, group: nil, ios18: false).widgets == .ready)
        precondition(state(.unknown, group: nil, toggle: true).widgets == .ready)
        precondition(state(.unknown, group: nil, refresh: true).controls == .refreshOnly)
        print("PASS: widget availability is independent of the control signing gate")
        precondition(state(home: nil, toggle: nil).sharing == .unknown)
        precondition(state(verified: true, error: -34018).sharing == .writeFailed(-34018))
        print("PASS: missing, addable, refresh-only, installed, waiting, verified, blocked, unknown and write error")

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
            precondition(ControlSigning.inspectBundle(app).sharing == true && ControlSigning.inspectBundle(ext).sharing == true)
        }
    }
}
