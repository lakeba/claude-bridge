import Foundation
import CryptoKit

/// A Mac this one is paired with. The pair key lives in the Keychain, never in this file.
public struct PairedMac: Codable, Identifiable, Hashable, Sendable {
    public var id: String { pairID }
    public var pairID: String
    public var peerID: String
    public var peerName: String
    /// The other Mac may bring sessions from this one without asking here.
    public var allowPeerToBring: Bool
    public var pairedAt: Date

    public init(pairID: String, peerID: String, peerName: String, allowPeerToBring: Bool, pairedAt: Date = Date()) {
        self.pairID = pairID; self.peerID = peerID; self.peerName = peerName
        self.allowPeerToBring = allowPeerToBring; self.pairedAt = pairedAt
    }

    public var key: SymmetricKey? { RelayKeychain.read("pair-\(pairID)").flatMap(RelayCrypto.key) }
}

public enum PairedMacsStore {
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ClaudeBridge/paired-macs.json")
    }

    public static func load() -> [PairedMac] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([PairedMac].self, from: d)) ?? []
    }

    public static func save(_ macs: [PairedMac]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
        if let d = try? enc.encode(macs) { try? d.write(to: url, options: .atomic) }
    }

    public static func add(_ mac: PairedMac, key: SymmetricKey) {
        RelayKeychain.write("pair-\(mac.pairID)", RelayCrypto.keyString(key))
        save(load().filter { $0.pairID != mac.pairID } + [mac])
    }

    public static func remove(_ pairID: String) {
        RelayKeychain.delete("pair-\(pairID)")
        save(load().filter { $0.pairID != pairID })
    }
}

/// What two paired Claude Bridges say to each other. Sent locked with the pair key.
public struct RelayMessage: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case list, sessions, info, infoReply, bring, progress, ready, received, failed }
    public var kind: Kind
    public var transfer: String?
    public var session: String?
    public var text: String?
    public var items: [RemoteSession]?
    public var project: SessionPackage.ProjectInfo?
    public var includeProject: Bool?
    public var includeSecrets: Bool?
    public var stopOriginal: Bool?
    public var pieces: Int?
    public var size: Int?
    public var tokens: Int?

    public init(_ kind: Kind) { self.kind = kind }

    public func sealed(with key: SymmetricKey, sender: String) throws -> String {
        try RelayCrypto.seal(JSONEncoder().encode(self), key: key, context: "message|\(sender)").base64EncodedString()
    }

    public static func open(_ body: String, key: SymmetricKey, sender: String) throws -> RelayMessage {
        guard let d = Data(base64Encoded: body) else { throw RelayError.badResponse }
        return try JSONDecoder().decode(RelayMessage.self, from: RelayCrypto.open(d, key: key, context: "message|\(sender)"))
    }
}

/// A session on the other Mac, as its Claude Bridge describes it.
public struct RemoteSession: Codable, Identifiable, Hashable, Sendable {
    public var id: String { cliSessionId }
    public var cliSessionId: String
    public var title: String
    public var cwd: String
    public var profile: String
    /// running (idle), busy, or inactive (in Claude's sidebar, not running)
    public var state: String
    public var lastActivity: Date
    public var remoteControl: Bool

    public init(cliSessionId: String, title: String, cwd: String, profile: String, state: String, lastActivity: Date, remoteControl: Bool) {
        self.cliSessionId = cliSessionId; self.title = title; self.cwd = cwd; self.profile = profile
        self.state = state; self.lastActivity = lastActivity; self.remoteControl = remoteControl
    }
}
