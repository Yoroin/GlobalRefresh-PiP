import Foundation

@main
struct HistoryTest {
    static func main() {
        let id = UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        let history = SessionArchive(defaults: defaults)
        let now = Date()
        func recovered(_ checkpoint: TimeInterval?, _ heartbeat: TimeInterval?) -> TimeInterval {
            let end = SessionArchive.interruptedEnd(
                start: now, detectedAt: now.addingTimeInterval(400),
                checkpoint: checkpoint.map(now.addingTimeInterval),
                heartbeat: heartbeat.map(now.addingTimeInterval)
            )
            return end.timeIntervalSince(now)
        }
        precondition(recovered(nil, nil) == 0)
        precondition(recovered(0, -30) == 0, "Do not reuse a previous session")
        precondition(recovered(0, 4) == 4, "The initial timestamp must not hide a later heartbeat")
        precondition(recovered(60, 45) == 60 && recovered(45, 60) == 60)
        precondition(recovered(5, 500) == 5 && recovered(550, 500) == 0, "Reject future timestamps")
        precondition(recovered(1, nil) == 1, "Keep short confirmed runs")
        for i in 1...103 {
            let start = now.addingTimeInterval(Double(i) * 100)
            history.begin(route: "VideoCall")
            history.finish(start: start, end: start.addingTimeInterval(5), interrupted: false, estimated: false)
        }
        precondition(history.entries.count == 100 && history.entries.first?.duration == 5)
        let last = history.entries[0]
        precondition(last.route == "VideoCall" && last.start > history.entries[1].start)
        history.finish(start: last.start, end: now, interrupted: true, estimated: true)
        let reopened = SessionArchive(defaults: defaults)
        precondition(reopened.entries.count == 100 && reopened.entries[0].duration == 0)
        precondition(reopened.entries[0].estimated && reopened.entries[0].interrupted)
        precondition(!reopened.entries[0].hasElapsedTime)
        reopened.begin(route: "VideoCall")
        reopened.finish(start: now, end: now.addingTimeInterval(0.4), interrupted: false, estimated: false)
        precondition(history.entries[0].duration == 0 && history.entries[0].hasElapsedTime)
        precondition(!history.entries[1].hasElapsedTime && history.entries[2].duration == 5)
        reopened.clear()
        precondition(history.entries.isEmpty)
        print("PASS: bounded session history, missing end, short run, latest valid checkpoint and heartbeat")
    }
}
