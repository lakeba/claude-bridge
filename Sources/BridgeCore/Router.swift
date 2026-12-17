import Foundation

public enum RouteOutcome: Equatable, Sendable {
    /// Forward `text` to `destination`, saying it comes from `sender`.
    case deliver(destination: SessionRecord, sender: SessionRecord, text: String)
    /// Do not forward; tell the sender why.
    case reject(sender: SessionRecord, reason: String)
    /// Do not forward and do not answer (unknown sender, loops).
    case drop(reason: String)
    /// A reply to a message the user wrote from the menu bar: show it in the app.
    case toUser(sender: SessionRecord, text: String)
}

/// Decides where a message goes. Pure logic apart from the reply memory, so it is unit-tested.
public final class Router {
    private struct Pair { var socket: String; var expires: Date }
    private var partners: [String: Pair] = [:]
    /// Stands for the person using the app, as a conversation partner.
    public static let userAddress = "user:"

    public init() {}

    /// Remembers that the user wrote to `socket`, so its reply comes back to the app.
    public func noteUserMessage(to socket: String, config: BridgeConfig, now: Date = Date()) {
        partners[socket] = Pair(socket: Router.userAddress, expires: now.addingTimeInterval(config.replyMemoryHours * 3600))
    }

    /// `sessions` holds every live session in every enabled account (the bridge excluded).
    public func route(_ msg: InboundMessage, sessions: [SessionRecord], config: BridgeConfig,
                      bridgeSocket: String, now: Date = Date()) -> RouteOutcome {
        guard let src = msg.fromSocket else { return .drop(reason: "no sender address") }
        if src == bridgeSocket { return .drop(reason: "message from the bridge itself") }
        guard let sender = sessions.first(where: { $0.socketPath == src }) else {
            return .drop(reason: "sender is not a known session")
        }
        // A reply to the user needs no allow list: the user chose to write to this session.
        if Router.parseAddress(msg.text) == nil, let pair = partners[src], pair.socket == Router.userAddress, pair.expires > now {
            if msg.text.utf8.count > config.maxMessageBytes {
                return .reject(sender: sender, reason: "the message is larger than \(config.maxMessageBytes) bytes.")
            }
            return .toUser(sender: sender, text: msg.text)
        }
        guard config.isAllowed(sender) else {
            return .reject(sender: sender, reason: "\"\(sender.name)\" is not on the bridge's allow list. Allow it in the Claude Bridge menu.")
        }
        if msg.text.utf8.count > config.maxMessageBytes {
            return .reject(sender: sender, reason: "the message is larger than \(config.maxMessageBytes) bytes.")
        }

        let others = sessions.filter { $0.accountID != sender.accountID && $0.socketPath != nil }
        let destination: SessionRecord
        var text = msg.text

        if let (target, rest) = Router.parseAddress(msg.text) {
            // "@Name:" or "@account/Name:"
            var candidates = others.filter { $0.name == target.name }
            if let acc = target.account {
                candidates = candidates.filter {
                    config.account($0.accountID)?.label.caseInsensitiveCompare(acc) == .orderedSame
                }
            }
            if candidates.isEmpty {
                return .reject(sender: sender, reason: "no live session named \"\(target.display)\" in another account.")
            }
            let allowed = candidates.filter { config.isAllowed($0) }
            if allowed.isEmpty {
                return .reject(sender: sender, reason: "\"\(target.display)\" is not on the bridge's allow list.")
            }
            if allowed.count > 1 {
                let names = allowed.map { "@\(config.account($0.accountID)?.label ?? "?")/\($0.name):" }
                return .reject(sender: sender, reason: "\"\(target.name)\" is ambiguous. Use one of: \(names.joined(separator: ", ")).")
            }
            destination = allowed[0]
            text = rest
        } else {
            guard let pair = partners[src], pair.expires > now,
                  let dest = others.first(where: { $0.socketPath == pair.socket }) else {
                return .reject(sender: sender, reason: "start the message with \"@Session name:\" to say who it is for.")
            }
            guard config.isAllowed(dest) else {
                return .reject(sender: sender, reason: "\"\(dest.name)\" is no longer on the bridge's allow list.")
            }
            destination = dest
        }

        let expires = now.addingTimeInterval(config.replyMemoryHours * 3600)
        partners[src] = Pair(socket: destination.socketPath!, expires: expires)
        partners[destination.socketPath!] = Pair(socket: src, expires: expires)
        return .deliver(destination: destination, sender: sender, text: text)
    }

    public struct Address: Equatable {
        public var account: String?
        public var name: String
        public var display: String { account.map { "\($0)/\(name)" } ?? name }
    }

    /// Reads a leading `@Name:` or `@account/Name:`.
    public static func parseAddress(_ text: String) -> (Address, String)? {
        let re = try! NSRegularExpression(pattern: #"^\s*@([^:\n]+):[ \t]*\n?(.*)$"#, options: [.dotMatchesLineSeparators])
        guard let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let a = Range(m.range(at: 1), in: text), let b = Range(m.range(at: 2), in: text) else { return nil }
        let target = text[a].trimmingCharacters(in: .whitespaces)
        let rest = String(text[b])
        if let slash = target.firstIndex(of: "/") {
            let acc = String(target[..<slash]).trimmingCharacters(in: .whitespaces)
            let name = String(target[target.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            if !acc.isEmpty && !name.isEmpty { return (Address(account: acc, name: name), rest) }
        }
        return (Address(account: nil, name: target), rest)
    }

    public func forget(socket: String) { partners[socket] = nil }
}

/// Per-sender sliding window.
public final class RateLimiter {
    private var hits: [String: [Date]] = [:]
    public init() {}
    public func allow(_ key: String, perMinute: Int, now: Date = Date()) -> Bool {
        let recent = (hits[key] ?? []).filter { now.timeIntervalSince($0) < 60 }
        guard recent.count < perMinute else { hits[key] = recent; return false }
        hits[key] = recent + [now]
        return true
    }
}
