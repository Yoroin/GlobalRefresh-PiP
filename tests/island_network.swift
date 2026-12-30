import Foundation

// Compile for the iOS simulator with -D SELF_ISLAND -D SELF_WIDGET, IslandModel and LiveNetworkCadence.
@main
enum IslandNetworkTests {
    static func main() {
        let now = Date()
        var pacing = LiveNetworkCadence()
        func send(_ t: Double, _ bytes: Int, lag: Double = 1, suspended: Bool = false,
                  metric: LiveMetric = .network) -> Bool {
            let sample = NetworkPoint(date: now.addingTimeInterval(t), up: bytes, down: 200)
            let state = MeterSnapshot(started: now, suspended: suspended,
                                      captured: sample.date, network: [sample], metric: metric)
            return pacing.shouldSend(state, now: t, deliveryAge: lag)
        }
        precondition(send(0, 1000))
        precondition(!send(1, 2000))
        precondition(send(2, 3000))
        precondition(!send(7, 3001)) // New timestamp, identical visible value.
        precondition(send(14, 3001, lag: 12))
        precondition(send(18, 5000, lag: 6))
        precondition(send(20, 6000, lag: 8))
        precondition(!send(21, 8000, lag: 16))
        precondition(send(22, 8000, lag: 17))
        precondition(send(23, 8000, suspended: true))
        precondition(send(23.1, 9000, metric: .clock))
        precondition(send(23.2, 10000))
        precondition(send(26.2, 12000))
        precondition(send(26.3, 12000, metric: .simpleNetwork))
        precondition(!send(29.3, 12200, metric: .simpleNetwork))
        precondition(send(29.4, 12800, metric: .simpleNetwork))
        precondition(send(29.5, 12800, metric: .network))
        for metric in [LiveMetric.network, .simpleNetwork] {
            var cadence = LiveNetworkCadence()
            func check(_ t: Double, _ up: Int, age: Double = 1, replay: Double? = nil,
                       pip: Bool = false, force: Bool = false) -> Bool {
                let point = NetworkPoint(date: now.addingTimeInterval(replay ?? t), up: up, down: 0)
                let state = MeterSnapshot(started: pip ? now : nil, captured: now.addingTimeInterval(t),
                                          network: [point], metric: metric)
                return cadence.shouldSend(state, now: t, deliveryAge: age, force: force)
            }

            // A fresh reading every second, plus a repeated widget publish.
            for pip in [false, true] {
                cadence = LiveNetworkCadence()
                var sent = [0]
                precondition(check(0, 0, pip: pip))
                for second in 1...900 {
                    let elapsed = second - sent.last!
                    if check(Double(second), second * 1000, age: Double(elapsed), pip: pip) {
                        precondition(elapsed == 2)
                        sent.append(second)
                        precondition(!check(Double(second), second * 1000, age: Double(elapsed), pip: pip))
                    }
                }
                precondition(sent.count == 451)
                precondition(check(920, 8000, age: 20, pip: pip))
                precondition(check(922, 16000, age: 2, pip: pip))

                // Reproduce late readbacks, including alternating 8 s and 16 s.
                // A late acknowledgement must never lengthen the normal interval.
                cadence = LiveNetworkCadence()
                let ages: [Double] = [2, 4, 6, 14, 16, 8, 16, 8, 17, 8, 30, 60]
                for second in 0...900 {
                    let age = ages[(second / 2) % ages.count]
                    let sent = check(Double(second), second * 1000, age: age, pip: pip)
                    precondition(sent == second.isMultiple(of: 2))
                }
            }

            cadence = LiveNetworkCadence()
            precondition(check(114, 9000))
            precondition(check(116, 10000, age: 3))
            precondition(!check(119, 10000, age: 16))
            precondition(check(124, 10000, age: 21)) // Heartbeat before stale expiry.
            precondition(!check(136, 10000, age: 12, replay: 124))
            precondition(check(136, 10000, age: 12))
            precondition(check(136, 10000, pip: true)) // Both handoffs bypass throttling.
            precondition(!check(142, 10000, age: 19, pip: true))
            precondition(check(148, 10000, pip: true))
            precondition(check(148, 10000))
            precondition(check(148, 10000, force: true))

            cadence = LiveNetworkCadence()
            precondition(check(0, 7000))
            precondition(!check(1.8, 8000))
            precondition(check(1.9, 8000))
            for second in 1...180 {
                let elapsed = Double((second - 1) % 12 + 1)
                precondition(check(1.9 + Double(second), 8000, age: elapsed) == (second % 12 == 0))
            }
            cadence = LiveNetworkCadence()
            precondition(check(0, 1_100_000))
            precondition(check(3, 1_300_000) == (metric == .network))
            precondition(check(12, 1_600_000))
            // Repeated readings can refresh a nearly stale standalone activity sooner.
            cadence = LiveNetworkCadence()
            precondition(check(0, 1000))
            precondition(!check(5, 1000, age: 23))
            precondition(check(6, 1000, age: 24))
            precondition(check(8, 3000, age: 26))

            // An intentionally replayed widget sample may be much older than
            // its submission. It should not look like a delivery backlog.
            cadence = LiveNetworkCadence()
            precondition(check(20, 1000, replay: 0))
            precondition(check(23, 2000, age: 23))

            var recovery = LiveNetworkCadence()
            let reading = NetworkPoint(date: now, up: 7000, down: 0)
            var support = LiveNetworkCadence()
            var solo = MeterSnapshot(captured: now, network: [reading], metric: metric, language: "zh-Hans")
            precondition(solo.networkHelp(stale: false) == nil)
            precondition(solo.networkHelp(stale: true)?.title == "暂未收到新的网速数据")
            precondition(support.shouldSend(solo, now: 0, deliveryAge: 0))
            let hints: [(MeterSnapshot.NetworkHint, String)] = [
                (.disabled, "悬浮窗和后台网速均未开启"), (.denied, "未开启悬浮窗，定位未授权"), (.resume, "后台网速等待恢复")
            ]
            for (hint, title) in hints {
                solo.networkHint = hint
                precondition(solo.networkHelp(stale: false) == nil)
                precondition(solo.networkHelp(stale: true)?.title == title)
                precondition(support.shouldSend(solo, now: 0.25, deliveryAge: 0))
                precondition(!support.shouldSend(solo, now: 0.5, deliveryAge: 0))
                precondition(solo.liveDeadline == now.addingTimeInterval(30))
            }
            solo.network = nil
            precondition(solo.networkHelp(stale: false)?.title == "后台网速等待恢复")
            solo.started = now
            precondition(solo.networkHelp(stale: true) == nil)
            solo.started = nil
            solo.metric = .refresh
            precondition(solo.networkHelp(stale: true) == nil)
            var snapshot = MeterSnapshot(started: now, captured: now, network: [reading], metric: metric)
            precondition(recovery.shouldSend(snapshot, now: 0, deliveryAge: 0))
            precondition(!recovery.deferEmptyRecovery(snapshot))
            snapshot.captured = now.addingTimeInterval(20)
            let empty = snapshot.activitySnapshot
            precondition(!empty.hasLiveValue)
            var differentWindow = empty
            differentWindow.started = nil
            precondition(!recovery.deferEmptyRecovery(differentWindow))
            precondition(recovery.deferEmptyRecovery(empty))
            var noReading = recovery
            precondition(!noReading.deferEmptyRecovery(empty))
            precondition(noReading.shouldSend(empty, now: 3, deliveryAge: 23))
            precondition(!noReading.shouldSend(empty, now: 4, deliveryAge: 24))
            snapshot.network = [NetworkPoint(date: snapshot.captured, up: 7000, down: 0)]
            precondition(recovery.shouldSend(snapshot.activitySnapshot, now: 1, deliveryAge: 21))
        }
        print("PASS: network pacing, PiP handoff and fresh samples after unlocking")
    }
}
