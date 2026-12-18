import Foundation
import AppKit
import AuthenticationServices
import CryptoKit
import Security
import BridgeCore

/// Where the account backend lives. Set `SupabaseURL` and `SupabaseAnonKey` in Info.plist
/// (the anon key is public by design; row-level security protects the data). While they are
/// empty, accounts are off and every feature is available.
enum Backend {
    /// Info.plist values; CLAUDE_BRIDGE_SUPABASE_URL / _ANON_KEY override them (development, local Supabase).
    static var url: URL? {
        value("SupabaseURL", env: "CLAUDE_BRIDGE_SUPABASE_URL").flatMap(URL.init(string:))
    }
    static var anonKey: String? { value("SupabaseAnonKey", env: "CLAUDE_BRIDGE_SUPABASE_ANON_KEY") }

    private static func value(_ key: String, env: String) -> String? {
        if let v = ProcessInfo.processInfo.environment[env], !v.isEmpty { return v }
        return (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    /// The relay between paired Macs needs only the project.
    static var hasRelay: Bool { url != nil && anonKey != nil }
    /// Sign-in also needs its providers set up, so it has its own switch (Info.plist SupabaseSignIn).
    static var isConfigured: Bool { hasRelay && (Bundle.main.object(forInfoDictionaryKey: "SupabaseSignIn") as? Bool ?? false) }
    static let callbackScheme = "claudebridge"
    static let redirect = "claudebridge://auth-callback"
}

/// The signed-in Claude Bridge user (not the Claude account: this is the app's own account).
struct BridgeUser: Codable, Equatable {
    var id: String
    var email: String?
    var name: String?
    var avatarURL: URL?
}

@MainActor
@Observable
final class AccountService: NSObject {
    enum State: Equatable { case signedOut, signingIn, signedIn(BridgeUser), failed(String) }

    var state: State = .signedOut
    var avatar: NSImage?

    var user: BridgeUser? { if case .signedIn(let u) = state { return u }; return nil }


    @ObservationIgnored private var accessToken: String?
    @ObservationIgnored private var accessExpiry = Date.distantPast
    @ObservationIgnored private var authSession: ASWebAuthenticationSession?
    @ObservationIgnored private var timer: Timer?

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "cachedUser"), let u = try? JSONDecoder().decode(BridgeUser.self, from: data) {
            state = .signedIn(u)
        }
    }

    func start() {
        guard Backend.isConfigured else { return }
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    // MARK: - Sign in (browser, PKCE)

    enum Provider: String { case apple, google }

    func signIn(with provider: Provider) {
        guard let base = Backend.url, Backend.anonKey != nil else { return }
        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(url: base.appendingPathComponent("auth/v1/authorize"), resolvingAgainstBaseURL: false)!
        c.queryItems = [
            .init(name: "provider", value: provider.rawValue),
            .init(name: "redirect_to", value: Backend.redirect),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "s256"),
        ]
        state = .signingIn
        let session = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: Backend.callbackScheme) { [weak self] url, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    self.state = cancelled ? .signedOut : .failed(error.localizedDescription)
                    return
                }
                guard let url, let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "code" })?.value else {
                    self.state = .failed("Sign-in did not return a code.")
                    return
                }
                await self.exchange(code: code, verifier: verifier)
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        activateApp()
        session.start()
    }

    private func exchange(code: String, verifier: String) async {
        do {
            let r = try await authRequest("token?grant_type=pkce", body: ["auth_code": code, "code_verifier": verifier])
            try await adopt(r)
            await recordThisMac()
        } catch {
            state = .failed("\(error.localizedDescription)")
        }
    }

    func signOut() {
        let token = accessToken
        Task {
            if let token { _ = try? await self.request("auth/v1/logout", method: "POST", token: token, body: nil) }
        }
        Keychain.delete("refresh_token")
        accessToken = nil
        accessExpiry = .distantPast
        UserDefaults.standard.removeObject(forKey: "cachedUser")
        avatar = nil
        state = .signedOut
    }

    // MARK: - Session

    /// Renews the session if needed and records this Mac.
    func refresh() async {
        guard Backend.isConfigured, Keychain.read("refresh_token") != nil else {
            if case .signedIn = state, Keychain.read("refresh_token") == nil { state = .signedOut }
            return
        }
        do {
            _ = try await validToken()
            await recordThisMac()
        } catch {
            // Offline: keep the cached user.
        }
    }

    /// Records this Mac (app and macOS version) for the signed-in user.
    func recordThisMac() async {
        guard let token = try? await validToken(), let user else { return }
        await recordDevice(token: token, userID: user.id)
    }

    private func recordDevice(token: String, userID: String) async {
        let info = ProcessInfo.processInfo
        let body: [String: Any] = [
            "user_id": userID, "device_id": Self.deviceID,
            "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
            "os_version": info.operatingSystemVersionString, "last_seen": ISO8601DateFormatter().string(from: Date()),
        ]
        _ = try? await request("rest/v1/devices?on_conflict=user_id,device_id", method: "POST", token: token, body: body,
                               extraHeaders: ["Prefer": "resolution=merge-duplicates"])
    }

    private func validToken() async throws -> String {
        if let t = accessToken, accessExpiry > Date().addingTimeInterval(60) { return t }
        guard let refresh = Keychain.read("refresh_token") else { throw AccountError("Not signed in.") }
        let r = try await authRequest("token?grant_type=refresh_token", body: ["refresh_token": refresh])
        try await adopt(r)
        return accessToken!
    }

    private func adopt(_ data: Data) async throws {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String, let refresh = obj["refresh_token"] as? String,
              let u = obj["user"] as? [String: Any], let id = u["id"] as? String else {
            throw AccountError("Unexpected answer from the sign-in server.")
        }
        accessToken = access
        accessExpiry = Date().addingTimeInterval(TimeInterval((obj["expires_in"] as? Int) ?? 3600))
        Keychain.write("refresh_token", refresh)
        let meta = u["user_metadata"] as? [String: Any] ?? [:]
        let user = BridgeUser(id: id, email: u["email"] as? String,
                              name: (meta["full_name"] ?? meta["name"]) as? String,
                              avatarURL: ((meta["avatar_url"] ?? meta["picture"]) as? String).flatMap(URL.init(string:)))
        state = .signedIn(user)
        if let enc = try? JSONEncoder().encode(user) { UserDefaults.standard.set(enc, forKey: "cachedUser") }
        if let url = user.avatarURL, avatar == nil,
           let (img, _) = try? await URLSession.shared.data(from: url) { avatar = NSImage(data: img) }
    }

    // MARK: - HTTP

    private func authRequest(_ path: String, body: [String: Any]) async throws -> Data {
        try await request("auth/v1/\(path)", method: "POST", token: nil, body: body)
    }

    private func request(_ path: String, method: String, token: String?, body: [String: Any]?,
                         extraHeaders: [String: String] = [:]) async throws -> Data {
        guard let base = Backend.url, let key = Backend.anonKey,
              let url = URL(string: path, relativeTo: base.appendingPathComponent("/")) else { throw AccountError("Accounts are not set up.") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(token ?? key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap {
                ($0["error_description"] ?? $0["msg"] ?? $0["message"] ?? $0["error"]) as? String
            }
            throw AccountError(msg ?? "Server error \(code).")
        }
        return data
    }

    // MARK: - Helpers

    static var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: "deviceID")
        return id
    }

    static func randomURLSafe(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URL
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}

extension AccountService: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
    }
}

struct AccountError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The app's own secrets (the account's refresh token) in the login Keychain.
enum Keychain {
    static let service = "Claude Bridge account"

    static func write(_ account: String, _ value: String) {
        delete(account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        guard LoginKeychain.exists else { return }
        SecItemAdd(LoginKeychain.forAdd(q) as CFDictionary, nil)
    }

    static func read(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(LoginKeychain.forSearch(q) as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(LoginKeychain.forSearch(q) as CFDictionary)
    }
}
