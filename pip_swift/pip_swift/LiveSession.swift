#if SELF_ISLAND
import ActivityKit
import UIKit

@available(iOS 16.1, *)
enum LiveSession {
    private static var session: Activity<MeterActivity>?
    private static var lastLog = Date.distantPast
    private static var lastNetworkSample: NetworkPoint?
    private static var networkCadence = LiveNetworkCadence()
    private static var networkUpdates = 0
    private static var networkChanges = 0
    private static var peakReadbackAge: TimeInterval = 0
    private static var lastMetric: LiveMetric?
    private(set) static var ending: Task<Void, Never>?
    private(set) static var delivery: Task<Void, Never>?
    private static var queued: (snapshot: MeterSnapshot, force: Bool)?
    static var activeID: String? { session?.id }

    private static func cancelDelivery() {
        delivery?.cancel()
        delivery = nil
        queued = nil
    }
    private static var pending: MeterSnapshot?

    @available(iOS 16.2, *)
    private static func content(_ snapshot: MeterSnapshot) -> ActivityContent<MeterSnapshot> {
        ActivityContent(state: snapshot, staleDate: snapshot.liveDeadline,
                        relevanceScore: snapshot.suspended && !snapshot.liveMetric.isNetwork ? 10 : 100)
    }

    private static func targets() -> [Activity<MeterActivity>] {
        var items = Activity<MeterActivity>.activities
        if let session, !items.contains(where: { $0.id == session.id }) { items.append(session) }
        return items.filter { $0.activityState != .ended && $0.activityState != .dismissed }
    }

    static func endOnExit(_ snapshot: MeterSnapshot) {
        cancelDelivery()
        // The main actor might not get another turn after scene disconnection.
        pending = nil
        let targets = targets()
        session = nil
        observer?.cancel()
        onStop = nil
        onReady = nil
        networkLocation = nil
        for item in targets {
            Task.detached(priority: .userInitiated) {
                if #available(iOS 16.2, *) {
                    await item.end(ActivityContent(state: snapshot, staleDate: nil), dismissalPolicy: .immediate)
                } else {
                    await item.end(using: snapshot, dismissalPolicy: .immediate)
                }
                Diagnostics.write("Live exit end returned state=\(item.activityState)")
            }
        }
    }

    private static var onStop: ((String?) -> Void)?
    private static var onReady: (() -> Void)?
    private static weak var networkLocation: LiveNetworkLocation?
    private static var observer: Task<Void, Never>?

    static func enable(location: LiveNetworkLocation, ready: @escaping () -> Void, _ stopped: @escaping (String?) -> Void) {
        networkLocation = location
        networkCadence = LiveNetworkCadence()
        lastNetworkSample = nil
        lastLog = .distantPast
        networkUpdates = 0
        networkChanges = 0
        peakReadbackAge = 0
        lastMetric = nil
        onStop = stopped
        onReady = ready
    }

    static func stop(_ error: String? = nil) {
        cancelDelivery()
        let notify = onStop
        networkLocation = nil
        onStop = nil
        onReady = nil
        observer?.cancel()
        observer = nil
        pending = nil
        let items = targets()
        session = nil
        notify?(error)
        guard !items.isEmpty, ending == nil else { return }
        let app = UIApplication.shared
        let token = app.beginBackgroundTask(withName: "End Live Activity")
        ending = Task { @MainActor in
            defer { if token != .invalid { app.endBackgroundTask(token) } }
            for item in items {
                if #available(iOS 16.2, *) {
                    await item.end(nil, dismissalPolicy: .immediate)
                } else {
                    await item.end(using: nil, dismissalPolicy: .immediate)
                }
                Diagnostics.write("Live end returned state=\(item.activityState)")
            }
            ending = nil
            let next = pending
            pending = nil
            if let next { sync(next) }
        }
    }

    // Activity lifetime belongs to the switch; started is only the current PiP timer.
    static func sync(_ input: MeterSnapshot, fromIntent: Bool = false, recovering: Bool = false) {
        guard onStop != nil else { return }
        var snapshot = input.activitySnapshot
        // Keep the hint out of persisted widget data. No permission lookup here.
        if snapshot.started == nil && snapshot.liveMetric.isNetwork {
            switch networkLocation?.state {
            case .denied: snapshot.networkHint = .denied
            case .off where networkLocation?.awaitingForeground == true:
                snapshot.networkHint = .resume
            case .off:
                // The very first foreground reading needs two counter samples.
                if snapshot.hasLiveValue || UIApplication.shared.applicationState != .active {
                    snapshot.networkHint = .disabled
                }
            case .waiting, .usingPiP, .failed: snapshot.networkHint = .resume
            default: snapshot.networkHint = nil
            }
        }
        if ending != nil {
            pending = snapshot
            return
        }
        if let item = session, item.activityState == .ended || item.activityState == .dismissed {
            if !fromIntent { stop(); return }
            cancelDelivery()
            observer?.cancel()
            session = nil
        }
        if let item = session {
            if recovering && !fromIntent && networkCadence.deferEmptyRecovery(snapshot) {
                Diagnostics.write("Live network recovery waiting for a fresh sample")
                return
            }
            // Never build a FIFO of stale samples while ActivityKit is busy.
            queued = (snapshot, fromIntent || queued?.force == true)
            guard delivery == nil else { return }
            delivery = Task { @MainActor in
                defer { if !Task.isCancelled { delivery = nil } }
                while !Task.isCancelled, session?.id == item.id, let next = queued {
                    queued = nil
                    await deliver(next.snapshot, to: item, force: next.force)
                }
            }
            return
        }
        guard fromIntent || UIApplication.shared.applicationState == .active else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            stop(MeterLanguage.text("请在系统设置中允许实时活动。"))
            return
        }
        do {
            let attributes = MeterActivity(started: Date())
            let item: Activity<MeterActivity>
            let existing = targets().first
            if let existing {
                item = existing
            } else if #available(iOS 16.2, *) {
                item = try Activity.request(attributes: attributes, content: content(snapshot))
            } else {
                item = try Activity.request(attributes: attributes, contentState: snapshot)
            }
            session = item
            if existing != nil { sync(input, fromIntent: fromIntent) }
            onReady?()
            onReady = nil
            Diagnostics.write("Live independent start id=\(item.id.prefix(8)) pip=\(snapshot.started != nil) metric=\(snapshot.liveMetric.rawValue)")
            observer = Task { @MainActor in
                for await state in item.activityStateUpdates {
                    guard !Task.isCancelled, session?.id == item.id else { return }
                    if state == .dismissed || state == .ended {
                        Diagnostics.write("Live system stop state=\(state)")
                        stop()
                        return
                    }
                }
            }
        } catch {
            Diagnostics.write("Live activity unavailable: \(error.localizedDescription)")
            stop(error.localizedDescription)
        }
    }

    @MainActor
    private static func deliver(_ snapshot: MeterSnapshot, to item: Activity<MeterActivity>, force: Bool) async {
        let deliveryAge: TimeInterval
        if !snapshot.liveMetric.isNetwork {
            deliveryAge = 0
        } else {
            let prior: MeterSnapshot
            if #available(iOS 16.2, *) { prior = item.content.state }
            else { prior = item.contentState }
            // A widget publish can be newer than the reading the island displays.
            deliveryAge = -(prior.liveSampleDate ?? prior.captured).timeIntervalSinceNow
        }
        guard networkCadence.shouldSend(snapshot, now: ProcessInfo.processInfo.systemUptime,
                                        deliveryAge: deliveryAge, force: force) else { return }
        if #available(iOS 16.2, *) {
            await item.update(content(snapshot))
        } else {
            await item.update(using: snapshot)
        }
        guard session?.id == item.id else { return }
        if lastMetric != snapshot.liveMetric {
            lastMetric = snapshot.liveMetric
            lastLog = .distantPast
            peakReadbackAge = 0
        }
        if snapshot.liveMetric.isNetwork, let point = snapshot.network?.last {
            guard point.date != lastNetworkSample?.date else { return }
            if let lastNetworkSample, point.up != lastNetworkSample.up || point.down != lastNetworkSample.down {
                networkChanges += 1
            }
            lastNetworkSample = point
            networkUpdates += 1
            peakReadbackAge = max(peakReadbackAge, deliveryAge)
            if networkUpdates <= 3 || Date().timeIntervalSince(lastLog) >= 15 {
                lastLog = Date()
                Diagnostics.write("Live network update id=\(item.id.prefix(8)) pip=\(snapshot.started != nil) state=\(item.activityState) sent=\(networkUpdates) changes=\(networkChanges) suspended=\(snapshot.suspended) priorContentAge=\(String(format: "%.1f", deliveryAge))s peakReadbackAge=\(String(format: "%.1f", peakReadbackAge))s")
                peakReadbackAge = 0
            }
        } else if Date().timeIntervalSince(lastLog) >= 30 {
            lastLog = Date()
            Diagnostics.write("Live update id=\(item.id.prefix(8)) pip=\(snapshot.started != nil) state=\(item.activityState) metric=\(snapshot.liveMetric.rawValue) hz=\(snapshot.hz.map(String.init) ?? "nil")")
        }
    }
}
#endif
