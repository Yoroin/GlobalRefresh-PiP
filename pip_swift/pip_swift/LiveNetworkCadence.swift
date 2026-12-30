#if SELF_ISLAND
import Foundation

// Samples keep their one-second cadence. Only coalesce the ActivityKit output,
// including incidental publishes from the widget and scene lifecycle.
struct LiveNetworkCadence {
    private var previous: MeterSnapshot?
    private var sentAt = -Double.infinity

    private static let normal: TimeInterval = 2
    private static let heartbeat: TimeInterval = 12

    private func sameContext(as next: MeterSnapshot) -> Bool {
        guard let previous, previous.liveMetric == next.liveMetric,
              previous.started == next.started, previous.suspended == next.suspended,
              previous.language == next.language, previous.networkHint == next.networkHint else { return false }
        return true
    }

    // Defer only the empty unlock publish, not the widget write or its 3 s retry.
    // The first real reading must pass even if its displayed digits haven't changed.
    mutating func deferEmptyRecovery(_ next: MeterSnapshot) -> Bool {
        guard next.started != nil, next.liveMetric.isNetwork, !next.hasLiveValue,
              sameContext(as: next), previous?.network?.last != nil else { return false }
        previous = nil
        return true
    }

    mutating func shouldSend(_ next: MeterSnapshot, now: TimeInterval, deliveryAge: TimeInterval,
                             force: Bool = false) -> Bool {
        guard next.liveMetric.isNetwork else {
            self = Self()
            return true
        }
        let elapsed = now - sentAt
        let continuing = !force && sameContext(as: next)
        if continuing {
            // Scene changes can replay a reading. Replays cannot extend its life.
            guard previous?.network?.last != next.network?.last else { return false }
        }
        if continuing, let last = previous?.network?.last, let sample = next.network?.last {
            let simple = next.liveMetric == .simpleNetwork
            let unchanged = LiveSpeed(last.up, simple: simple) == LiveSpeed(sample.up, simple: simple)
                && LiveSpeed(last.down, simple: simple) == LiveSpeed(sample.down, simple: simple)
            // A delayed readback can expedite a heartbeat, never delay a changed value.
            let nearExpiry = next.started == nil
                && deliveryAge + Self.heartbeat >= MeterSnapshot.standaloneNetworkLifetime
            let interval = unchanged ? (nearExpiry ? Self.heartbeat / 2 : Self.heartbeat) : Self.normal
            guard elapsed + 0.15 >= interval else { return false }
        }
        previous = next
        sentAt = now
        return true
    }
}
#endif
