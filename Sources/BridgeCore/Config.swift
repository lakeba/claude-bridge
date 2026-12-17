import Foundation

/// Bridge settings for one Claude Code configuration directory (one Claude account).
/// Accounts are discovered from the default `~/.claude` and from profiles; this struct
/// only keeps what the user decided about each of them.
public struct AccountConfig: Codable, Identifiable, Hashable, Sendable {
    /// The account's session registry (absolute path); also its stable identity.
    public var sessionsDir: String
    /// Human label shown in the menu, e.g. "Default" or "personal".
    public var label: String
    /// Session names in this account allowed to use the bridge (to send and to receive).
    public var allowedSessions: [String]
    /// Whether the bridge joins this account at all.
    public var enabled: Bool

    public var id: String { sessionsDir }

    public init(sessionsDir: String, label: String, allowedSessions: [String] = [], enabled: Bool = true) {
        self.sessionsDir = sessionsDir
        self.label = label
        self.allowedSessions = allowedSessions
        self.enabled = enabled
    }
}

public struct BridgeConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    /// The name the bridge uses in every account's `/list-agents`.
    public var bridgeName: String = "Claude Bridge"
    public var accounts: [AccountConfig] = []
    /// Where Claude Code keeps its session sockets. The bridge never creates it.
    public var socketDir: String = "/tmp/cc-socks"
    /// Peer protocol versions the bridge knows how to speak.
    public var supportedPeerProtocols: [Int] = [1]
    /// Claude Code versions confirmed to work with the bridge.
    public var trustedVersions: [String] = ["2.1.347"]
    /// Unregister and stop forwarding when a live session runs an untrusted version.
    public var pauseOnUnknownVersion: Bool = true
    /// Trust a new Claude Code version by itself when its sessions pass the compatibility check
    /// (same peer protocol, every registry field present, inbox socket answering).
    public var autoTrustCompatibleVersions: Bool = true
    public var maxMessagesPerMinute: Int = 10
    public var maxMessageBytes: Int = 64_000
    /// How long a conversation pair is remembered, so replies need no `@Name:`.
    public var replyMemoryHours: Double = 24
    /// Write message text to the log file. Off by default: only metadata is logged.
    public var logMessageText: Bool = false

    public init() {}

    public func account(_ id: String) -> AccountConfig? { accounts.first { $0.id == id } }

    public func isAllowed(_ session: SessionRecord) -> Bool {
        guard let a = account(session.accountID), a.enabled else { return false }
        return a.allowedSessions.contains(session.name)
    }

    /// Adds settings for newly discovered accounts and refreshes labels. Settings of
    /// accounts that disappeared are kept, so a profile that comes back keeps its allow list.
    public mutating func merge(discovered: [(sessionsDir: String, label: String)]) -> Bool {
        var changed = false
        for d in discovered {
            if let i = accounts.firstIndex(where: { $0.sessionsDir == d.sessionsDir }) {
                if accounts[i].label != d.label { accounts[i].label = d.label; changed = true }
            } else {
                accounts.append(AccountConfig(sessionsDir: d.sessionsDir, label: d.label))
                changed = true
            }
        }
        return changed
    }

    // Tolerate files written by older versions: missing keys take defaults.
    public init(from decoder: Decoder) throws {
        let d = BridgeConfig()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        bridgeName = try c.decodeIfPresent(String.self, forKey: .bridgeName) ?? d.bridgeName
        accounts = try c.decodeIfPresent([AccountConfig].self, forKey: .accounts) ?? d.accounts
        socketDir = try c.decodeIfPresent(String.self, forKey: .socketDir) ?? d.socketDir
        supportedPeerProtocols = try c.decodeIfPresent([Int].self, forKey: .supportedPeerProtocols) ?? d.supportedPeerProtocols
        trustedVersions = try c.decodeIfPresent([String].self, forKey: .trustedVersions) ?? d.trustedVersions
        pauseOnUnknownVersion = try c.decodeIfPresent(Bool.self, forKey: .pauseOnUnknownVersion) ?? d.pauseOnUnknownVersion
        autoTrustCompatibleVersions = try c.decodeIfPresent(Bool.self, forKey: .autoTrustCompatibleVersions) ?? d.autoTrustCompatibleVersions
        maxMessagesPerMinute = try c.decodeIfPresent(Int.self, forKey: .maxMessagesPerMinute) ?? d.maxMessagesPerMinute
        maxMessageBytes = try c.decodeIfPresent(Int.self, forKey: .maxMessageBytes) ?? d.maxMessageBytes
        replyMemoryHours = try c.decodeIfPresent(Double.self, forKey: .replyMemoryHours) ?? d.replyMemoryHours
        logMessageText = try c.decodeIfPresent(Bool.self, forKey: .logMessageText) ?? d.logMessageText
    }
}

public enum ConfigStore {
    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClaudeBridge", isDirectory: true)
    }
    public static var fileURL: URL { directory.appendingPathComponent("config.json") }

    public static func load() -> BridgeConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let config = try? JSONDecoder().decode(BridgeConfig.self, from: data) else {
            return BridgeConfig()
        }
        return config
    }

    public static func save(_ config: BridgeConfig) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(config).write(to: fileURL, options: .atomic)
    }
}
