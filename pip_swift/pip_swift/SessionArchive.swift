import Foundation

struct SessionArchive {
    struct Entry: Codable, Identifiable {
        let start: Date
        let end: Date
        let route: String
        let interrupted: Bool
        let estimated: Bool
        var id: Date { start }
        // An interrupted run may have only its initial heartbeat.
        var hasElapsedTime: Bool { end > start }
        var duration: Int { Int(end.timeIntervalSince(start)) }
    }

    static let shared = SessionArchive(defaults: .standard)
    static let changed = Notification.Name("SessionArchiveChanged")
    private let key = "pip.self.history.v1"
    private let routeKey = "pip.self.startRoute"
    let defaults: UserDefaults

    var entries: [Entry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    func begin(route: String) { defaults.set(route, forKey: routeKey) }
    func clear() { defaults.removeObject(forKey: key) }

    // Neither the previous run nor the time we reopen the app proves PiP was still active.
    static func interruptedEnd(start: Date, detectedAt: Date, checkpoint: Date?, heartbeat: Date?) -> Date {
        var end = start
        for case let time? in [checkpoint, heartbeat] where time > end && !(detectedAt < time) {
            end = time
        }
        return end
    }

    func finish(start: Date, end: Date, interrupted: Bool, estimated: Bool) {
        let entry = Entry(start: start, end: max(start, end),
                          route: defaults.string(forKey: routeKey) ?? "PiP",
                          interrupted: interrupted, estimated: estimated)
        let records = [entry] + entries.filter { $0.start != start }.prefix(99)
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: key)
            defaults.removeObject(forKey: routeKey)
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
}
