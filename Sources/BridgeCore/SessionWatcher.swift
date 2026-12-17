import Foundation

/// Turns the session registry's status changes into events worth a notification:
/// a session that worked a while and is now idle, or one that now waits for you.
public struct SessionWatcher {
    public enum Kind: String, Sendable { case finished, needsAnswer }
    public struct Event: Sendable {
        public var kind: Kind; public var session: SessionRecord; public var workedFor: TimeInterval
        public init(kind: Kind, session: SessionRecord, workedFor: TimeInterval) { self.kind = kind; self.session = session; self.workedFor = workedFor }
    }

    /// Quick replies stay quiet.
    public var minimumWork: TimeInterval = 30
    private var seen: [String: (status: String, busySince: Date?)] = [:]

    public init() {}

    public mutating func update(_ sessions: [SessionRecord], now: Date = Date()) -> [Event] {
        var events: [Event] = []
        var next: [String: (status: String, busySince: Date?)] = [:]
        for s in sessions {
            let status = s.status ?? "idle"
            let prev = seen[s.id]
            let busySince = status == "busy" ? (prev?.status == "busy" ? prev?.busySince : now) : nil
            next[s.id] = (status, busySince)
            guard let prev, prev.status != status else { continue }
            if status == "idle", prev.status == "busy", let since = prev.busySince, now.timeIntervalSince(since) >= minimumWork {
                events.append(Event(kind: .finished, session: s, workedFor: now.timeIntervalSince(since)))
            } else if status != "idle", status != "busy" {
                events.append(Event(kind: .needsAnswer, session: s, workedFor: prev.busySince.map { now.timeIntervalSince($0) } ?? 0))
            }
        }
        seen = next
        return events
    }
}
