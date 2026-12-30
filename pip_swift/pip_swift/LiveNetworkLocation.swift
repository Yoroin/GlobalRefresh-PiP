#if SELF_ISLAND
import CoreLocation
import Combine
import UIKit

// Own only the optional location session. Network samples and ActivityKit updates
// are scheduled independently, even if the device never moves.
final class LiveNetworkLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum State {
        case off, requesting, running, usingPiP, waiting, denied, failed

        var enabled: Bool {
            switch self {
            case .running, .usingPiP, .waiting, .failed: return true
            case .off, .requesting, .denied: return false
            }
        }
    }

    @Published private(set) var state = State.off
    @Published private(set) var eligible = false
    @Published var showSettings = false
    private static let optInKey = "meter.live.backgroundSpeedOptIn"
    private var optedIn: Bool {
        get { UserDefaults.standard.bool(forKey: Self.optInKey) }
        set {
            if newValue { UserDefaults.standard.set(true, forKey: Self.optInKey) }
            else { UserDefaults.standard.removeObject(forKey: Self.optInKey) }
        }
    }
    var awaitingForeground: Bool { optedIn && !policy.foreground }
    private var policy = LiveLocationPolicy()
    private var manager: CLLocationManager?
    private var pendingAuthorization = false
    private var upgradeRequestedByUser = false
    private var returningFromSettings = false
    private var backgroundReported = false
    private var runningGrant: CLAuthorizationStatus?

    func update(eligible: Bool, foreground: Bool, hasPiP: Bool) {
        let previous = policy
        policy = LiveLocationPolicy(eligible: eligible, foreground: foreground, hasPiP: hasPiP)
        if self.eligible != eligible { self.eligible = eligible }
        guard eligible else { stop(); return }
        // PiP hands the location client back, so a permission change in Settings
        // has no delegate to notify until we recheck on foreground entry.
        if manager == nil && policy.shouldRestore(optedIn: returningFromSettings || optedIn, previous: previous) {
            returningFromSettings = false
            enable(userInitiated: false)
        } else if manager == nil, state == .denied, foreground, !previous.foreground {
            // A denial detaches the delegate. A later grant clears the warning, not the opt-out.
            let permission = CLLocationManager().authorizationStatus
            if permission == .authorizedAlways || permission == .authorizedWhenInUse {
                stop()
            }
        } else if manager == nil && (state == .usingPiP || state == .waiting) {
            if hasPiP {
                if state != .usingPiP { state = .usingPiP }
            } else if policy.canResumeAfterPiP {
                enable(userInitiated: false)
            } else if state != .waiting {
                state = .waiting
            }
        } else {
            reconcile()
        }
    }

    func setEnabled(_ enabled: Bool) {
        if enabled { enable(userInitiated: true) }
        else { stop(forget: true) }
    }

    func openSettings() {
        guard eligible, let url = URL(string: UIApplication.openSettingsURLString) else { return }
        returningFromSettings = true
        UIApplication.shared.open(url) { [weak self] opened in
            if !opened { self?.returningFromSettings = false }
        }
    }

    private func enable(userInitiated: Bool) {
        guard eligible, policy.foreground, manager == nil else { return }
        let client = CLLocationManager()
        if !userInitiated && client.authorizationStatus == .notDetermined {
            stop(forget: true)
            return
        }
        manager = client
        upgradeRequestedByUser = userInitiated
        if !state.enabled { state = .requesting }
        client.delegate = self
        reconcile()
        if userInitiated && state == .denied { showSettings = true }
    }

    // Stopping a session or leaving the network metric isn't a user opt-out.
    func stop(forget: Bool = false) {
        if forget { optedIn = false }
        returningFromSettings = false
        if showSettings { showSettings = false }
        guard manager != nil || state != .off else { return }
        releaseManager(reason: "off")
        state = .off
    }

    private func reconcile() {
        guard let client = manager else { return }
        // Only a tap in Settings can initiate the second prompt. A declined
        // upgrade may not call the delegate; keep When In Use working.
        if policy.shouldRequestAlways(userInitiated: upgradeRequestedByUser, authorization: client.authorizationStatus) {
            upgradeRequestedByUser = false
            client.requestAlwaysAuthorization()
        } else if client.authorizationStatus == .authorizedAlways {
            upgradeRequestedByUser = false
        }
        switch policy.action(requested: state == .requesting || state.enabled, running: state == .running,
                             authorization: client.authorizationStatus) {
        case .stop:
            stop(forget: client.authorizationStatus == .notDetermined)
        case .denied:
            stop(forget: true)
            state = .denied
            Diagnostics.write("Live network location not authorized")
        case .authorize:
            guard state == .requesting else { stop(forget: true); return }
            guard !pendingAuthorization else { return }
            pendingAuthorization = true
            client.requestWhenInUseAuthorization()
        case .usePiP:
            // Keep the user's opt-in, not an idle Core Location client.
            if !optedIn { optedIn = true }
            releaseManager(reason: "pip")
            if state != .usingPiP { state = .usingPiP }
        case .waitForForeground:
            if !pendingAuthorization && state != .waiting { state = .waiting }
        case .start:
            if !optedIn { optedIn = true }
            pendingAuthorization = false
            backgroundReported = false
            runningGrant = client.authorizationStatus
            client.desiredAccuracy = kCLLocationAccuracyReduced
            client.showsBackgroundLocationIndicator = LiveLocationPolicy.needsInUseIndicator(client.authorizationStatus)
            client.allowsBackgroundLocationUpdates = true
            client.pausesLocationUpdatesAutomatically = false
            state = .running
            client.startUpdatingLocation()
            Diagnostics.write("Live network location started always=\(client.authorizationStatus == .authorizedAlways) indicatorRequested=\(client.showsBackgroundLocationIndicator)")
        case .keep:
            let grant = client.authorizationStatus
            if runningGrant == .authorizedAlways, grant == .authorizedWhenInUse, !policy.foreground {
                // The old session can fail with .denied after a downgrade. Observe further
                // permission changes, but start no updates until the next foreground check.
                releaseManager(reason: "foregroundRequired")
                state = .waiting
                let observer = CLLocationManager()
                manager = observer
                observer.delegate = self
                return
            }
            runningGrant = grant
            let indicator = LiveLocationPolicy.needsInUseIndicator(grant)
            if client.showsBackgroundLocationIndicator != indicator {
                client.showsBackgroundLocationIndicator = indicator
                Diagnostics.write("Live network location authorization changed always=\(client.authorizationStatus == .authorizedAlways)")
            }
        }
    }

    private func releaseManager(reason: String) {
        guard let client = manager else { return }
        client.delegate = nil
        manager = nil
        runningGrant = nil
        pendingAuthorization = false
        upgradeRequestedByUser = false
        client.stopUpdatingLocation()
        client.allowsBackgroundLocationUpdates = false
        client.showsBackgroundLocationIndicator = false
        Diagnostics.write("Live network location stopped reason=\(reason) clientDetached=true")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager else { return }
        if manager.authorizationStatus != .notDetermined { pendingAuthorization = false }
        reconcile()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, state == .running, !backgroundReported,
              UIApplication.shared.applicationState == .background else { return }
        backgroundReported = true
        Diagnostics.write("Live network location first background callback")
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager, state == .running else { return }
        if (error as? CLError)?.code == .locationUnknown { return }
        let denied = (error as? CLError)?.code == .denied
        stop(forget: denied)
        state = denied ? .denied : .failed
        Diagnostics.write("Live network location error code=\((error as NSError).code)")
    }
}
#endif
