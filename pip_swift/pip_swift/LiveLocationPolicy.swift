#if SELF_ISLAND
import CoreLocation

// The saved opt-in is independent of the temporary foreground and PiP state.
struct LiveLocationPolicy {
    var eligible = false
    var foreground = false
    var hasPiP = false

    var canResumeAfterPiP: Bool { eligible && foreground && !hasPiP }

    func shouldRestore(optedIn: Bool, previous: Self) -> Bool {
        optedIn && eligible && foreground && (!previous.eligible || !previous.foreground)
    }

    enum Action: Equatable {
        case stop, authorize, denied, usePiP, waitForForeground, start, keep
    }

    static func needsInUseIndicator(_ authorization: CLAuthorizationStatus) -> Bool {
        authorization == .authorizedWhenInUse
    }

    func shouldRequestAlways(userInitiated: Bool, authorization: CLAuthorizationStatus) -> Bool {
        eligible && foreground && !hasPiP && userInitiated && authorization == .authorizedWhenInUse
    }

    func action(requested: Bool, running: Bool, authorization: CLAuthorizationStatus) -> Action {
        guard eligible, requested else { return .stop }
        switch authorization {
        case .denied, .restricted: return .denied
        case .notDetermined:
            if running { return .stop }
            return foreground ? .authorize : .waitForForeground
        case .authorizedAlways, .authorizedWhenInUse:
            if hasPiP { return .usePiP }
            if running { return .keep }
            return foreground ? .start : .waitForForeground
        @unknown default: return .denied
        }
    }
}
#endif
