import Foundation

@main
struct SnapshotTests {
    static func main() throws {
        let now = Date()
        let start = now.addingTimeInterval(-240)
        let running = WidgetSnapshot(start: start, confirmed: now)
        let stopped = WidgetSnapshot(start: nil, confirmed: now)
        let proof = Calendar.autoupdatingCurrent.date(bySettingHour: 9, minute: 7, second: 5, of: now)!
        for (language, title, window, pending, off) in [
            ("zh-Hans", "上次在线", "悬浮窗", "待确认", "已关闭"),
            ("zh-Hant", "上次在線", "浮動視窗", "待確認", "已關閉"),
            ("en", "Last seen", "Overlay", "Unconfirmed", "Off")
        ] {
            let online = WidgetSnapshot.Status.running(start).controlLabel(proof: proof, language: language)
            precondition(online == (title, "09:07:05", "pip"))
            let offLabel = WidgetSnapshot.Status.stopped.controlLabel(proof: proof, language: language)
            precondition(offLabel == (window, off, "pip"))
            for status in [WidgetSnapshot.Status.unavailable, .stale, .running(start)] {
                let unknown = status.controlLabel(proof: nil, language: language)
                precondition(unknown == (window, pending, "clock.arrow.circlepath"))
            }
        }
        // A later reading is not a new response from the floating window.
        let latest = WidgetSnapshot(start: proof.addingTimeInterval(-60), confirmed: proof.addingTimeInterval(45),
                                    windowConfirmedAt: proof)
        let recent = WidgetSnapshot.status(latest, at: proof.addingTimeInterval(119), control: true)
        precondition(recent.controlLabel(proof: latest.proofDate, language: "zh-Hans").caption == "09:07:05")
        let deadline = WidgetSnapshot.status(latest, at: proof.addingTimeInterval(120), control: true)
        precondition(deadline.controlLabel(proof: latest.proofDate, language: "zh-Hans").caption == "待确认")
        precondition(WidgetSnapshot.Status.paused.controlLabel(proof: proof, language: "en").caption == "Paused")
        let restored = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(running))
        precondition(restored.launch == WidgetSnapshot.launchID)
        var legacy = running
        legacy.launch = nil
        let legacyData = try JSONEncoder().encode(legacy)
        let old = try JSONDecoder().decode(WidgetSnapshot.self, from: legacyData)
        precondition(old.launch == nil && old.launch != WidgetSnapshot.launchID)
        precondition(WidgetSnapshot.status(old, at: now) == .running(start))
        precondition(old.confirmedUptime == nil)
        var cold = running
        cold.confirmedUptime = ProcessInfo.processInfo.systemUptime + 90
        precondition(WidgetSnapshot.status(cold, at: now) == .stale)
        precondition(WidgetSnapshot.status(cold, at: now, control: true) == .stale)
        cold.confirmedUptime = ProcessInfo.processInfo.systemUptime - 119
        precondition(WidgetSnapshot.status(cold, at: now) == .running(start))
        cold.confirmedUptime = ProcessInfo.processInfo.systemUptime - 121
        precondition(WidgetSnapshot.status(cold, at: now) == .stale)
        cold.confirmedUptime = ProcessInfo.processInfo.systemUptime
        precondition(WidgetSnapshot.status(cold, at: now) == .running(start))
        precondition(WidgetSnapshot.status(cold, at: now.addingTimeInterval(120)) == .stale)
        precondition(old.displayedHz(at: now) == nil)
        var sampled = WidgetSnapshot(start: start, confirmed: now, hz: 120)
        let saved = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(sampled))
        precondition(saved.displayedHz(at: now) == 120)
        precondition(saved.displayedHz(at: now.addingTimeInterval(59.9)) == 120)
        precondition(saved.displayedHz(at: now.addingTimeInterval(60)) == nil)
        precondition(saved.displayedHz(at: saved.expires) == nil)
        sampled.suspended = true
        precondition(sampled.displayedHz(at: now) == nil)
        precondition(WidgetSnapshot(start: nil, confirmed: now, hz: 60).displayedHz(at: now) == nil)
        precondition(WidgetSnapshot(start: start, confirmed: now, hz: 0).displayedHz(at: now) == nil)
        var previous = running
        previous.launch = UUID()
        precondition(previous.previousSession && old.previousSession)
        precondition(!running.previousSession && !stopped.previousSession)
        let pending = running.pending(for: start)!
        precondition(pending.start == start && pending.confirmed == now)
        precondition(pending.pending(for: start) == nil)
        precondition(stopped.pending(for: start) == nil)
        precondition(previous.pending(for: start) == nil)
        precondition(running.pending(for: now) == nil)
        precondition(WidgetSnapshot.status(pending, at: now) == .stale)
        precondition(WidgetSnapshot.status(pending, at: now, control: true) == .stale)
        precondition(WidgetSnapshot.status(pending, at: running.widgetDeadline) == .stale)
        precondition(pending.displayedHz(at: now) == nil)
        precondition(WidgetSnapshot.status(running, at: now, control: true) == .running(start))
        precondition(WidgetSnapshot.status(restored, at: now) == .running(start))
        precondition(WidgetSnapshot.status(running, at: running.expires, control: true) == .stale)
        precondition(WidgetSnapshot.status(running, at: running.expires) == .stale)
        precondition(WidgetSnapshot.status(running, at: running.widgetDeadline) == .stale)
        let paused = WidgetSnapshot(start: start, confirmed: now, suspended: true)
        precondition(WidgetSnapshot.status(paused, at: now) == .paused)
        precondition(WidgetSnapshot.status(paused, at: paused.widgetDeadline) == .stale)
        precondition(WidgetSnapshot.status(stopped, at: running.expires) == .stopped)
        precondition(WidgetSnapshot.status(nil, at: now) == .unavailable)
        precondition(WidgetSnapshot.status(running, at: start) == .stale)
        precondition(WidgetSnapshot.status(running, at: now.addingTimeInterval(-5)) == .running(start))
        precondition(WidgetSnapshot.status(running, at: now.addingTimeInterval(-5.01)) == .stale)
        let futureStart = WidgetSnapshot(start: now.addingTimeInterval(1), confirmed: now)
        precondition(WidgetSnapshot.status(futureStart, at: now) == .stale)
        precondition(running.expires.timeIntervalSince(now) == 120)
        precondition(running.widgetDeadline.timeIntervalSince(now) == 120)
        let later = { (seconds: Double) in now.addingTimeInterval(seconds) }
        precondition(WidgetSnapshot.status(running, at: later(59), control: true) == .running(start))
        precondition(WidgetSnapshot.status(running, at: later(59.99)) == .running(start))
        precondition(WidgetSnapshot.status(running, at: later(179)) == .stale)
        precondition(WidgetSnapshot.status(running, at: later(299)) == .stale)
        for second in 0..<120 {
            let at = later(Double(second))
            for control in [false, true] {
                precondition(WidgetSnapshot.status(running, at: at, control: control) == .running(start))
                precondition(WidgetSnapshot.status(paused, at: at, control: control) == .paused)
                precondition(WidgetSnapshot.status(stopped, at: at, control: control) == .stopped)
            }
        }
        for (seconds, due) in [(120.0, 180.0), (155, 180), (179, 194), (180, 480), (300, 480), (479, 524), (480, 1380), (4167, 5067), (40861, 41761), (86400, 87300)] {
            let wake = later(seconds)
            for snapshot in [running, paused] {
                precondition(WidgetSnapshot.status(snapshot, at: wake) == .stale)
                precondition(WidgetSnapshot.status(snapshot, at: wake, control: true) == .stale)
                precondition(snapshot.timeline(at: wake).dates == [wake])
                precondition(snapshot.timeline(at: wake).reload == later(due))
            }
            precondition(WidgetSnapshot.status(stopped, at: wake) == .stopped)
            let fresh = WidgetSnapshot(start: start, confirmed: wake)
            precondition(WidgetSnapshot.status(fresh, at: wake) == .running(start))
            precondition(WidgetSnapshot.status(fresh, at: wake, control: true) == .running(start))
        }
        precondition(WidgetSnapshot.status(stopped, at: later(300)) == .stopped)
        precondition(WidgetSnapshot.status(WidgetSnapshot(start: start, confirmed: later(301)), at: later(301)) == .running(start))
        precondition(saved.timeline(at: now).dates == [now, later(60), later(120)])
        precondition(saved.timeline(at: later(60)).dates == [later(60), later(120)])
        precondition(running.timeline(at: now).reload == later(50))
        precondition(running.timeline(at: later(35)).reload == later(50))
        precondition(running.timeline(at: later(45)).reload == later(50))
        precondition(running.timeline(at: later(50)).reload == later(95))
        precondition(running.timeline(at: later(90)).reload == later(95))
        precondition(running.timeline(at: later(95)).reload == later(121))
        precondition(running.timeline(at: later(119)).dates == [later(119), later(120)])
        precondition(paused.timeline(at: now).reload == later(50))
        precondition(paused.timeline(at: now).dates == [now, later(120)])
        precondition(running.timeline(at: later(180)).dates == [later(180)])
        precondition(running.timeline(at: later(180)).reload == later(480))
        precondition(running.timeline(at: later(300)).dates == [later(300)])
        precondition(stopped.timeline(at: now).dates == [now])
        precondition(running.timeline(at: start).dates == [start])
        var recovery = WidgetRecovery()
        precondition(recovery.published(at: now, active: true) == nil)
        precondition(recovery.canRetry(at: later(3)) && !recovery.canRetry(at: later(60)))
        precondition(recovery.check(at: now, frame: true) == nil)
        recovery.pendingUnlock = true
        precondition(recovery.published(at: now, active: false) == nil)
        precondition(!recovery.canRetry(at: later(3)))
        precondition(recovery.check(at: now, frame: false) == .unlock)
        precondition(recovery.published(at: now, active: true) == .unlock)
        precondition(recovery.check(at: now.addingTimeInterval(3), frame: true) == nil)
        precondition(recovery.check(at: now.addingTimeInterval(18), frame: true) == .resumed)
        precondition(recovery.published(at: later(18), active: true) == nil)
        precondition(recovery.check(at: now.addingTimeInterval(48), frame: false) == nil)
        precondition(recovery.check(at: now.addingTimeInterval(63), frame: false) == .heartbeat)
        precondition(recovery.check(at: now.addingTimeInterval(78), frame: false) == .expired)
        precondition(recovery.check(at: start, frame: false) == .expired)
        // A sample beats the first frame, with and without the system unlock callback.
        precondition(recovery.published(at: later(4167), active: true) == .expired)
        precondition(recovery.canRetry(at: later(4170)))
        recovery.pendingUnlock = true
        precondition(recovery.published(at: later(4200), active: false) == nil)
        precondition(recovery.published(at: later(4201), active: true) == .unlock)
        precondition(recovery.check(at: later(4202), frame: true) == nil)
        precondition(recovery.canRetry(at: later(4204)))
        precondition(recovery.published(at: later(4204), active: true) == nil)
        recovery.pendingUnlock = true
        recovery.pendingStartupHandoff = true
        recovery.close()
        precondition(recovery.closed && !recovery.pendingUnlock && !recovery.pendingStartupHandoff)
        precondition(!recovery.canRetry(at: later(4207)))
        precondition(recovery.check(at: now.addingTimeInterval(200), frame: true) == nil)
        for (elapsed, raw, expected) in [(0, "0:00", "00:00:00"), (599, "9:59", "00:09:59"),
                                         (600, "10:00", "00:10:00"), (3599, "59:59", "00:59:59"),
                                         (3600, "1:00:00", "01:00:00"), (36000, "10:00:00", "10:00:00"),
                                         (3_599_999, "999:59:59", "999:59:59")] {
            precondition(WidgetSnapshot.timerPrefix(elapsed: Double(elapsed)) + raw == expected)
        }
        for seconds in [600, 3600, 36000] {
            let near = WidgetSnapshot(start: now.addingTimeInterval(5 - Double(seconds)), confirmed: now)
            precondition(near.timerBoundaries(after: now) == [now.addingTimeInterval(5)])
            precondition(near.timerBoundaries(after: now.addingTimeInterval(5)).isEmpty)
        }
        print("PASS: 120s status, 60s readings, stale through sleep, stopped, launch, retry, unlock and sample ordering, render recovery, unavailable, clock rollback, timer rollover")
    }
}
