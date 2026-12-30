import CoreLocation

@main
enum LocationTests {
    static func main() {
        let idle = LiveLocationPolicy()
        let foreground = LiveLocationPolicy(eligible: true, foreground: true)
        let background = LiveLocationPolicy(eligible: true, foreground: false)
        let overlay = LiveLocationPolicy(eligible: true, foreground: true, hasPiP: true)
        precondition(!foreground.shouldRestore(optedIn: false, previous: background))
        precondition(foreground.shouldRestore(optedIn: true, previous: background))
        precondition(!background.shouldRestore(optedIn: true, previous: foreground))
        precondition(!idle.shouldRestore(optedIn: true, previous: foreground))
        precondition(!foreground.shouldRequestAlways(userInitiated: false, authorization: .authorizedWhenInUse))
        precondition(foreground.shouldRequestAlways(userInitiated: true, authorization: .authorizedWhenInUse))
        precondition(foreground.action(requested: true, running: false, authorization: .notDetermined) == .authorize)
        precondition(background.action(requested: true, running: false, authorization: .notDetermined) == .waitForForeground)
        for status in [CLAuthorizationStatus.denied, .restricted] {
            precondition(overlay.action(requested: true, running: false, authorization: status) == .denied)
            precondition(background.action(requested: true, running: true, authorization: status) == .denied)
        }
        for status in [CLAuthorizationStatus.authorizedAlways, .authorizedWhenInUse] {
            precondition(idle.action(requested: true, running: true, authorization: status) == .stop)
            precondition(foreground.action(requested: false, running: true, authorization: status) == .stop)
            precondition(foreground.action(requested: true, running: false, authorization: status) == .start)
            precondition(overlay.action(requested: true, running: true, authorization: status) == .usePiP)
            precondition(background.action(requested: true, running: false, authorization: status) == .waitForForeground)
            precondition(background.action(requested: true, running: true, authorization: status) == .keep)
        }
        print("PASS: opt-in, authorization, revocation and PiP handoff policy")
    }
}
