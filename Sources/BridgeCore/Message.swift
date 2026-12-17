import Foundation

/// One inbound line on the bridge's socket, reduced to what routing needs.
public struct InboundMessage: Equatable, Sendable {
    /// The sender's socket path (from the envelope's `"from": "uds:<path>"`).
    public var fromSocket: String?
    /// The message text, without the `<cross-session-message>` wrapper.
    public var text: String
    /// The wrapper's `hop-chain` attribute, if any.
    public var hopChain: String?
}

public enum PeerMessage {
    /// A fixed id for this bridge in `hop-chain`, so a message that already went through it is dropped.
    public static let hopID = "cb1d9e00"

    /// Parses one JSON line. Returns nil for lines that are not user messages (auth, pings, unknown).
    public static func parse(_ line: Data) -> InboundMessage? {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              (obj["type"] as? String) == "user" else { return nil }
        let message = obj["message"] as? [String: Any]
        var content = ""
        if let s = message?["content"] as? String {
            content = s
        } else if let blocks = message?["content"] as? [[String: Any]] {
            content = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        var from = obj["from"] as? String
        let (body, attrs) = unwrap(content)
        if from == nil { from = attrs["from"] }
        let socket = from.flatMap { $0.hasPrefix("uds:") ? String($0.dropFirst(4)) : nil }
        return InboundMessage(fromSocket: socket, text: body, hopChain: attrs["hop-chain"])
    }

    /// Splits `<cross-session-message a="b" ...>\nbody\n</cross-session-message>` into body and attributes.
    public static func unwrap(_ content: String) -> (String, [String: String]) {
        let pattern = #"^\s*<cross-session-message([^>]*)>\n?(.*?)\n?</cross-session-message>\s*$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let m = re.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)),
              let attrRange = Range(m.range(at: 1), in: content),
              let bodyRange = Range(m.range(at: 2), in: content) else {
            return (content.trimmingCharacters(in: .whitespacesAndNewlines), [:])
        }
        var attrs: [String: String] = [:]
        let attrRe = try! NSRegularExpression(pattern: #"([a-zA-Z-]+)="([^"]*)""#)
        let attrText = String(content[attrRange])
        for a in attrRe.matches(in: attrText, range: NSRange(attrText.startIndex..., in: attrText)) {
            if let k = Range(a.range(at: 1), in: attrText), let v = Range(a.range(at: 2), in: attrText) {
                attrs[String(attrText[k])] = unescape(String(attrText[v]))
            }
        }
        return (String(content[bodyRange]), attrs)
    }

    /// Builds the envelope Claude Code itself sends between sessions.
    public static func envelope(fromSocket: String, fromName: String, text: String, hopChain: String?) -> Data {
        let addr = "uds:" + fromSocket
        let hop = hopChain.map { " hop-chain=\"\(escape($0))\"" } ?? ""
        let content = "<cross-session-message from=\"\(escape(addr))\" from-name=\"\(escape(fromName))\" from-mode=\"prompting\"\(hop)>\n"
            + neutralize(text) + "\n</cross-session-message>"
        let obj: [String: Any] = [
            "msgV": 1, "msg_id": UUID().uuidString.lowercased(), "type": "user", "priority": "next",
            "from": addr, "message": ["role": "user", "content": content],
        ]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data()
    }

    /// The hop chain to send on: the incoming chain plus this bridge's id.
    /// Returns nil when the message already went through this bridge (a loop).
    public static func nextHopChain(_ incoming: String?) -> String? {
        let chain = incoming ?? ""
        if chain.contains(hopID) || chain.count > 96 { return nil }
        return chain + hopID
    }

    /// Text that contains the wrapper tags must not be able to close or open one.
    static func neutralize(_ s: String) -> String {
        s.replacingOccurrences(of: "</cross-session-message", with: "<\\/cross-session-message")
         .replacingOccurrences(of: "<cross-session-message", with: "<\\cross-session-message")
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"")
         .replacingOccurrences(of: "&lt;", with: "<")
         .replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&amp;", with: "&")
    }
}
