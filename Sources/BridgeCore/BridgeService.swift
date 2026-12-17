import Foundation
import Darwin

public enum BridgeStatus: Equatable, Sendable {
    case starting
    case disabled
    case waiting(String)
    case running
    case paused(String)
    case failed(String)

    public var title: String {
        switch self {
        case .starting: return "Starting…"
        case .disabled: return "Off"
        case .waiting: return "Waiting"
        case .running: return "Running"
        case .paused: return "Paused"
        case .failed: return "Error"
        }
    }

    public var detail: String? {
        switch self {
        case .waiting(let s), .paused(let s), .failed(let s): return s
        default: return nil
        }
    }
}

public struct BridgeEvent: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable { case forwarded, rejected, dropped, sent, received, info, warning, error }
    public let id = UUID()
    public let date: Date
    public let kind: Kind
    public let text: String
}

/// A reply a session sent to the user (to a message written from the menu bar).
public struct InboxMessage: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let date: Date
    public let from: String
    public let account: String
    public let text: String
}

public struct BridgeSnapshot: Sendable, Equatable {
    public var inbox: [InboxMessage] = []
    /// Versions the compatibility check trusted on its own; the app saves them.
    public var autoTrusted: [String] = []
    public var status: BridgeStatus = .starting
    public var sessions: [SessionRecord] = []
    public var events: [BridgeEvent] = []
    public var forwarded = 0
    public var rejected = 0
    public var untrustedVersions: [String] = []
    public var socketPath: String?
    public var joinedAccounts: [String] = []
    public init() {}
}

/// Runs the bridge: registers it as a peer in every enabled account, listens on its socket,
/// and forwards messages between accounts. All state lives on one serial queue.
public final class BridgeService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ClaudeBridge.service")
    private var config: BridgeConfig
    private let onChange: @Sendable (BridgeSnapshot) -> Void
    private let log = EventLog()
    private let router = Router()
    private let limiter = RateLimiter()
    private var snapshot = BridgeSnapshot()
    private var listener: UnixSocketListener?
    private var timer: DispatchSourceTimer?
    private var registered: [String: (account: AccountConfig, name: String)] = [:]
    private var sessionIDs: [String: String] = [:]
    private let pid = getpid()
    private let startedAt = Date()
    private lazy var procStart = Registry.procStartUTC(pid)
    private var cleanedStale = false

    public init(config: BridgeConfig, onChange: @escaping @Sendable (BridgeSnapshot) -> Void) {
        self.config = config
        self.onChange = onChange
    }

    public var logFileURL: URL { log.fileURL }

    public func start() {
        queue.async { [self] in
            note(.info, "Claude Bridge started (pid \(pid)).")
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 15)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    public func update(config: BridgeConfig) {
        queue.async { [self] in
            if config.bridgeName != self.config.bridgeName { cleanedStale = false }
            self.config = config
            tick()
        }
    }

    public func refresh() { queue.async { [self] in tick() } }

    /// Removes the bridge's registry entries and socket. Safe to call more than once.
    public func shutdown() {
        queue.sync { [self] in
            timer?.cancel()
            timer = nil
            teardown()
        }
    }

    // MARK: - Periodic work

    private func tick() {
        let accounts = config.accounts.filter { $0.enabled && FileManager.default.fileExists(atPath: $0.sessionsDir) }
        if !cleanedStale {
            for a in config.accounts { Registry.removeStaleBridgeEntries(a, bridgeNames: [config.bridgeName]) }
            cleanedStale = true
        }
        let sessions = liveSessions(accounts)
        snapshot.sessions = sessions

        autoTrustCompatible(sessions)
        let untrusted = Set(sessions.compactMap { s -> String? in
            if let v = s.version, !config.trustedVersions.contains(v) { return v }
            if let p = s.peerProtocol, !config.supportedPeerProtocols.contains(p) { return "peer protocol \(p)" }
            return nil
        })
        snapshot.untrustedVersions = untrusted.sorted()

        var isDir: ObjCBool = false
        if !config.enabled {
            teardown(); set(.disabled)
        } else if accounts.count < 2 {
            teardown(); set(.waiting("The bridge needs at least two enabled accounts."))
        } else if !FileManager.default.fileExists(atPath: config.socketDir, isDirectory: &isDir) || !isDir.boolValue {
            teardown(); set(.waiting("Waiting for Claude Code to create \(config.socketDir)."))
        } else if config.pauseOnUnknownVersion && !untrusted.isEmpty {
            if case .paused = snapshot.status {} else {
                note(.warning, "Paused: untrusted Claude Code version \(snapshot.untrustedVersions.joined(separator: ", ")).")
            }
            teardown(); set(.paused("Claude Code \(snapshot.untrustedVersions.joined(separator: ", ")) has not been tested with the bridge."))
        } else {
            do {
                try ensureListening()
                try register(accounts)
                set(.running)
            } catch {
                note(.error, "\(error)")
                teardown(); set(.failed("\(error)"))
            }
        }
        publish()
    }

    /// Live sessions, without bridge entries (this one or another copy of the app).
    private func liveSessions(_ accounts: [AccountConfig]) -> [SessionRecord] {
        accounts.flatMap { Registry.scan($0, excludingPID: pid) }.filter { $0.name != config.bridgeName || !Registry.isBridgeProcess($0.pid) }
    }

    /// A new Claude Code version is trusted when every live session running it keeps the
    /// same peer protocol, has every registry field the bridge uses, and its inbox answers.
    private func autoTrustCompatible(_ sessions: [SessionRecord]) {
        guard config.autoTrustCompatibleVersions else { return }
        let byVersion = Dictionary(grouping: sessions.filter { $0.version != nil && !config.trustedVersions.contains($0.version!) },
                                   by: { $0.version! })
        for (version, group) in byVersion {
            let ok = group.allSatisfy { s in
                s.hasRequiredFields && config.supportedPeerProtocols.contains(s.peerProtocol ?? -1)
                    && s.socketPath.map(UnixSocketClient.probe) == true
            }
            if ok {
                config.trustedVersions.append(version)
                snapshot.autoTrusted.append(version)
                note(.info, "Claude Code \(version) passed the compatibility check and is now trusted.")
            } else {
                note(.warning, "Claude Code \(version) did not pass the compatibility check.")
            }
        }
    }

    /// Sends a message written by the user to any live session. Its reply comes back to the app.
    public func sendFromUser(to destination: SessionRecord, text: String, completion: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            guard let bridgeSocket = listener?.path else { completion("The bridge is not running."); return }
            guard let sock = destination.socketPath else { completion("That session has no inbox."); return }
            let body = "[from the user, via Claude Bridge] \(text)\n\n(To answer, send your reply to \"\(config.bridgeName)\".)"
            do {
                try UnixSocketClient.send([PeerMessage.envelope(fromSocket: bridgeSocket, fromName: config.bridgeName,
                                                                text: body, hopChain: PeerMessage.hopID)], to: sock)
                router.noteUserMessage(to: sock, config: config)
                note(.sent, "You → \(destination.name) (\(config.account(destination.accountID)?.label ?? "?")), \(text.utf8.count) bytes",
                     text: config.logMessageText ? text : nil)
                publish()
                completion(nil)
            } catch {
                completion("Could not reach \"\(destination.name)\": \(error)")
            }
        }
    }

    private func ensureListening() throws {
        guard listener == nil else { return }
        let path = (config.socketDir as NSString).appendingPathComponent("\(pid).sock")
        let l = try UnixSocketListener(path: path, maxLineBytes: max(config.maxMessageBytes * 2, 256_000))
        l.start { [weak self] line in self?.queue.async { self?.handle(line) } }
        listener = l
        snapshot.socketPath = path
        note(.info, "Listening on \(path).")
    }

    private func register(_ accounts: [AccountConfig]) throws {
        guard let socketPath = listener?.path else { return }
        let wanted = Set(accounts.map(\.id))
        for (id, entry) in registered where !wanted.contains(id) {
            Registry.removeEntry(entry.account, pid: pid)
            registered[id] = nil
            note(.info, "Left \(entry.account.label).")
        }
        for a in accounts {
            let sid = sessionIDs[a.id] ?? UUID().uuidString.lowercased()
            sessionIDs[a.id] = sid
            try Registry.writeEntry(a, name: config.bridgeName, pid: pid, sessionID: sid, procStart: procStart,
                                    startedAt: startedAt, socketPath: socketPath,
                                    version: config.trustedVersions.last ?? "2.1.347",
                                    cwd: ConfigStore.directory.path)
            if registered[a.id] == nil { note(.info, "Joined \(a.label) as \"\(config.bridgeName)\".") }
            registered[a.id] = (a, config.bridgeName)
        }
        snapshot.joinedAccounts = accounts.map(\.label)
    }

    private func teardown() {
        for (_, entry) in registered { Registry.removeEntry(entry.account, pid: pid) }
        if !registered.isEmpty { note(.info, "Left all accounts.") }
        registered = [:]
        snapshot.joinedAccounts = []
        if let l = listener { l.stop(); listener = nil; snapshot.socketPath = nil }
    }

    // MARK: - Messages

    private func handle(_ line: Data) {
        guard let bridgeSocket = listener?.path, let msg = PeerMessage.parse(line) else { return }
        guard let hop = PeerMessage.nextHopChain(msg.hopChain) else {
            drop("a message that already went through the bridge (loop)"); return
        }
        let key = msg.fromSocket ?? "unknown"
        guard limiter.allow(key, perMinute: config.maxMessagesPerMinute) else {
            drop("rate limit reached for \(key)"); return
        }
        // Rescan so a session started seconds ago is routable.
        snapshot.sessions = liveSessions(config.accounts.filter { $0.enabled })

        switch router.route(msg, sessions: snapshot.sessions, config: config, bridgeSocket: bridgeSocket) {
        case .deliver(let dest, let sender, let text):
            let from = config.account(sender.accountID)?.label ?? "another account"
            let to = config.account(dest.accountID)?.label ?? "?"
            let body = "[from \"\(sender.name)\" in \(from)] \(text)"
            do {
                try UnixSocketClient.send([PeerMessage.envelope(fromSocket: bridgeSocket, fromName: config.bridgeName,
                                                                text: body, hopChain: hop)], to: dest.socketPath!)
                snapshot.forwarded += 1
                note(.forwarded, "\(sender.name) (\(from)) → \(dest.name) (\(to)), \(text.utf8.count) bytes",
                     text: config.logMessageText ? text : nil)
            } catch {
                reject(sender, "could not reach \"\(dest.name)\": \(error)", hop: hop, bridgeSocket: bridgeSocket)
            }
        case .reject(let sender, let reason):
            reject(sender, reason, hop: hop, bridgeSocket: bridgeSocket)
        case .drop(let reason):
            drop(reason)
        case .toUser(let sender, let text):
            let account = config.account(sender.accountID)?.label ?? "?"
            snapshot.inbox.insert(InboxMessage(date: Date(), from: sender.name, account: account, text: text), at: 0)
            if snapshot.inbox.count > 100 { snapshot.inbox.removeLast() }
            note(.received, "\(sender.name) (\(account)) → you, \(text.utf8.count) bytes", text: config.logMessageText ? text : nil)
        }
        publish()
    }

    private func reject(_ sender: SessionRecord, _ reason: String, hop: String, bridgeSocket: String) {
        snapshot.rejected += 1
        note(.rejected, "From \(sender.name): \(reason)")
        guard let sock = sender.socketPath else { return }
        let text = "[Claude Bridge] Not delivered: \(reason)"
        try? UnixSocketClient.send([PeerMessage.envelope(fromSocket: bridgeSocket, fromName: config.bridgeName,
                                                         text: text, hopChain: hop)], to: sock)
    }

    private func drop(_ reason: String) {
        note(.dropped, "Dropped \(reason).")
        publish()
    }

    // MARK: - State

    private func set(_ status: BridgeStatus) { snapshot.status = status }

    private func note(_ kind: BridgeEvent.Kind, _ text: String, text body: String? = nil) {
        let e = BridgeEvent(date: Date(), kind: kind, text: text)
        snapshot.events.insert(e, at: 0)
        if snapshot.events.count > 200 { snapshot.events.removeLast(snapshot.events.count - 200) }
        log.write(e, body: body)
    }

    private func publish() { onChange(snapshot) }
}

/// Append-only log with a single rotation at 1 MB.
final class EventLog {
    let fileURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/ClaudeBridge/bridge.log")
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    func write(_ e: BridgeEvent, body: String?) {
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? Int, size > 1_000_000 {
            let old = fileURL.appendingPathExtension("1")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: fileURL, to: old)
        }
        var line = "\(formatter.string(from: e.date)) [\(e.kind.rawValue)] \(e.text)\n"
        if let body { line += "    text: \(body.replacingOccurrences(of: "\n", with: "\n    "))\n" }
        if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: fileURL) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        }
    }
}
