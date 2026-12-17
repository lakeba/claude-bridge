import Foundation

/// Tidies a Claude for Mac's Code sidebar: finds sessions nobody will reopen, and archives them
/// (or moves them to the Trash). Like any change to the app's session records, this only sticks
/// while that app is closed, so it's done right away when the app is closed, and otherwise queued.
public enum SessionCleanup {
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case broken, empty, oldScheduledRuns, unused
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .broken: return "Broken entries"
            case .empty: return "Empty sessions"
            case .oldScheduledRuns: return "Old scheduled-task runs"
            case .unused: return "Sessions not used lately"
            }
        }
    }

    public struct Options: Sendable {
        public var unusedDays = 30
        /// Sessions younger than this are never "empty" (they may be about to be used).
        public var emptyGrace: TimeInterval = 3600
        public init() {}
    }

    public struct Plan: Sendable {
        public var byKind: [Kind: [SessionMover.AppSession]] = [:]
        public var total: Int { byKind.values.reduce(0) { $0 + $1.count } }
        public init() {}
    }

    /// Sorts a profile's sessions into what can go. Never picks a running, starred or allowed session,
    /// nor the latest run of each scheduled task. Each session lands in one kind, in the order of `Kind`.
    public static func plan(_ sessions: [SessionMover.AppSession], codeFolder: String?, running: Set<String>,
                            allowedNames: Set<String>, options: Options = Options(), now: Date = Date()) -> Plan {
        let candidates = sessions.filter { !running.contains($0.cliSessionId) && !$0.isStarred && !allowedNames.contains($0.title) }
        let latestRun = Dictionary(grouping: sessions.filter(\.isScheduledRun), by: { $0.scheduledTaskId! })
            .compactMapValues { $0.max { $0.lastActivity < $1.lastActivity }?.cliSessionId }
        let latest = Set(latestRun.values)
        let cutoff = now.addingTimeInterval(-Double(options.unusedDays) * 86_400)
        var plan = Plan()
        for s in candidates {
            let kind: Kind?
            if let code = codeFolder, SessionMover.historyFile(cliSessionId: s.cliSessionId, in: code) == nil {
                kind = .broken
            } else if s.isScheduledRun {
                kind = latest.contains(s.cliSessionId) ? nil : .oldScheduledRuns
            } else if s.completedTurns == 0, now.timeIntervalSince(s.created ?? s.lastActivity) > options.emptyGrace {
                kind = .empty
            } else if s.lastActivity < cutoff {
                kind = .unused
            } else {
                kind = nil
            }
            if let kind { plan.byKind[kind, default: []].append(s) }
        }
        for k in plan.byKind.keys { plan.byKind[k]!.sort { $0.lastActivity > $1.lastActivity } }
        return plan
    }

    /// Archives (or deletes) sessions now. Only call while the profile's Claude for Mac is closed.
    @discardableResult
    public static func apply(_ sessions: [SessionMover.AppSession], delete: Bool, codeFolder: String?) -> Int {
        var done = 0
        for s in sessions {
            do {
                if delete { try SessionMover.trash(recordAt: s.path, cliSessionId: s.cliSessionId, codeFolder: codeFolder) }
                else { try SessionMover.archive(recordAt: s.path) }
                done += 1
            } catch { continue }
        }
        return done
    }

    /// Queues them for when the profile's Claude for Mac next closes.
    public static func queue(_ sessions: [SessionMover.AppSession], profileID: String, delete: Bool, codeFolder: String?) {
        for s in sessions {
            PendingArchives.add(profileID: profileID, recordPath: s.path, delete: delete, cliSessionId: s.cliSessionId, codeFolder: codeFolder)
        }
    }
}
