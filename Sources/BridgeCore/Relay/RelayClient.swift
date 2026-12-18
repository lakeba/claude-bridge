import Foundation

/// Talks to the Supabase relay over HTTPS: anonymous sign-in, tables, functions and storage.
/// No SDK: a handful of REST calls.
public actor RelayClient {
    public let baseURL: URL
    let anonKey: String
    let session: URLSession
    private var accessToken: String?
    private var tokenExpiry = Date.distantPast
    public private(set) var deviceID: String?

    public init(baseURL: URL, anonKey: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.anonKey = anonKey
        self.session = session
    }

    // MARK: Sign-in

    /// A valid access token, signing in anonymously the first time (the session is kept in the Keychain).
    func token() async throws -> String {
        if let t = accessToken, tokenExpiry > Date().addingTimeInterval(60) { return t }
        // One sign-in at a time: the actor lets other calls in while this one waits on the
        // network, and two first-time sign-ups would make this Mac two different devices.
        if let pending = signingIn { return try await pending.value }
        let task = Task { () throws -> String in
            if let refresh = RelayKeychain.read("refresh-token"),
               let data = try? await authCall("token?grant_type=refresh_token", ["refresh_token": refresh]) {
                try adopt(data)
            } else {
                try adopt(try await authCall("signup", [:]))
            }
            guard let t = accessToken else { throw RelayError.badResponse }
            return t
        }
        signingIn = task
        defer { signingIn = nil }
        return try await task.value
    }
    private var signingIn: Task<String, Error>?

    private func authCall(_ path: String, _ body: [String: Any]) async throws -> Data {
        var r = URLRequest(url: URL(string: "auth/v1/\(path)", relativeTo: baseURL)!)
        r.httpMethod = "POST"
        r.setValue(anonKey, forHTTPHeaderField: "apikey")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw RelayError.http(code, String(decoding: data.prefix(300), as: UTF8.self)) }
        return data
    }

    private func adopt(_ data: Data) throws {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = o["access_token"] as? String, let refresh = o["refresh_token"] as? String,
              let user = o["user"] as? [String: Any], let id = user["id"] as? String else { throw RelayError.badResponse }
        accessToken = access
        tokenExpiry = Date().addingTimeInterval((o["expires_in"] as? Double) ?? 3600)
        deviceID = id
        RelayKeychain.write("refresh-token", refresh)
    }

    public func myDeviceID() async throws -> String {
        _ = try await token()
        guard let id = deviceID else { throw RelayError.badResponse }
        return id
    }

    // MARK: REST

    @discardableResult
    func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Any? = nil,
              prefer: String? = nil, raw: Data? = nil, contentType: String = "application/json") async throws -> Data {
        var c = URLComponents(url: URL(string: path, relativeTo: baseURL)!, resolvingAgainstBaseURL: true)!
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.timeoutInterval = 120
        r.setValue(anonKey, forHTTPHeaderField: "apikey")
        r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        if let prefer { r.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if let raw { r.httpBody = raw; r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        else if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if code == 404 { throw RelayError.notFound }
            throw RelayError.http(code, String(decoding: data.prefix(300), as: UTF8.self))
        }
        return data
    }

    func json(_ data: Data) throws -> Any { data.isEmpty ? [] : try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }

    public func rpc(_ name: String, _ params: [String: Any]) async throws -> Any {
        try json(try await call("POST", "rest/v1/rpc/\(name)", body: params))
    }

    // MARK: Device

    public func registerDevice(name: String, publicKey: String, appVersion: String) async throws {
        let id = try await myDeviceID()
        try await call("POST", "rest/v1/relay_devices", query: [.init(name: "on_conflict", value: "id")],
                       body: ["id": id, "name": name, "public_key": publicKey, "app_version": appVersion, "last_seen": ISO8601DateFormatter().string(from: Date())],
                       prefer: "resolution=merge-duplicates")
    }

    /// Paired devices' names and last seen.
    public func peers() async throws -> [[String: Any]] {
        (try json(try await call("GET", "rest/v1/relay_devices", query: [.init(name: "select", value: "id,name,last_seen,app_version")])) as? [[String: Any]]) ?? []
    }

    // MARK: Invites

    public func createInvite(id: String, name: String, publicKey: String, expires: Date) async throws {
        try await call("POST", "rest/v1/invites", body: ["id": id, "inviter_name": name, "inviter_key": publicKey,
                                                          "expires_at": ISO8601DateFormatter().string(from: expires)])
    }

    public func invite(_ id: String) async throws -> [String: Any]? {
        let rows = try json(try await call("GET", "rest/v1/invites", query: [.init(name: "id", value: "eq.\(id)")])) as? [[String: Any]]
        return rows?.first
    }

    public func setInviteStatus(_ id: String, _ status: String) async throws {
        try await call("PATCH", "rest/v1/invites", query: [.init(name: "id", value: "eq.\(id)")], body: ["status": status])
    }

    public func deleteInvite(_ id: String) async throws {
        try await call("DELETE", "rest/v1/invites", query: [.init(name: "id", value: "eq.\(id)")])
    }

    // MARK: Pairs

    public func pairs() async throws -> [[String: Any]] {
        (try json(try await call("GET", "rest/v1/pairs", query: [.init(name: "revoked_at", value: "is.null")])) as? [[String: Any]]) ?? []
    }

    public func revokePair(_ id: String) async throws {
        try await call("PATCH", "rest/v1/pairs", query: [.init(name: "id", value: "eq.\(id)")],
                       body: ["revoked_at": ISO8601DateFormatter().string(from: Date())])
    }

    // MARK: Messages

    public func send(pairID: String, to recipient: String, body: String) async throws {
        try await call("POST", "rest/v1/messages", body: ["pair_id": pairID, "recipient": recipient, "body": body])
    }

    /// New messages for this device, oldest first; they're deleted once read.
    public func receive() async throws -> [(id: Int, pairID: String, sender: String, body: String)] {
        let me = try await myDeviceID()
        let rows = (try json(try await call("GET", "rest/v1/messages", query: [.init(name: "recipient", value: "eq.\(me)"), .init(name: "order", value: "id")])) as? [[String: Any]]) ?? []
        let out = rows.compactMap { r -> (Int, String, String, String)? in
            guard let id = (r["id"] as? NSNumber)?.intValue, let p = r["pair_id"] as? String,
                  let s = r["sender"] as? String, let b = r["body"] as? String else { return nil }
            return (id, p, s, b)
        }
        if let last = out.last?.0 {
            try? await call("DELETE", "rest/v1/messages", query: [.init(name: "recipient", value: "eq.\(me)"), .init(name: "id", value: "lte.\(last)")])
        }
        return out.map { (id: $0.0, pairID: $0.1, sender: $0.2, body: $0.3) }
    }

    // MARK: Storage

    public func upload(_ path: String, _ data: Data) async throws {
        try await call("POST", "storage/v1/object/transfers/\(path)", prefer: nil, raw: data, contentType: "application/octet-stream")
    }

    public func download(_ path: String) async throws -> Data {
        try await call("GET", "storage/v1/object/transfers/\(path)")
    }

    public func removeFiles(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await call("DELETE", "storage/v1/object/transfers", body: ["prefixes": paths])
    }
}
