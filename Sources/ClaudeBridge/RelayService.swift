import Foundation
import AppKit
import CryptoKit
import BridgeCore

/// Pairing with other Macs and bringing sessions between them, through the Supabase relay.
/// Everything sent is locked with the pair key on this Mac.
@MainActor
@Observable
final class RelayService {
    // Office side: an invite in progress.
    enum InviteState: Equatable {
        case none, creating
        case waiting(link: String, expires: Date)
        case askAllow(claimer: String)
        case showCode(String, claimer: String)
        case done(String)
        case failed(String)
    }
    // Home side: joining through a link.
    enum JoinState: Equatable {
        case none, loading
        case enterCode(peer: String, triesLeft: Int, error: String?)
        case pairing
        case done(String)
        case failed(String)
    }
    struct Transfer: Identifiable, Equatable {
        var id: String
        var title: String
        var peer: String
        var steps: [String] = []
        var current: String?
        var fraction: Double?
        var error: String?
        var finished = false
    }

    var paired: [PairedMac] = PairedMacsStore.load()
    var online: [String: Date] = [:]            // peer id → last seen
    var remoteSessions: [String: [RemoteSession]] = [:]   // pair id → sessions
    var remoteInfo: [String: SessionPackage.ProjectInfo] = [:]   // session id → project info
    var remoteTokens: [String: Int] = [:]
    var invite: InviteState = .none
    var join: JoinState = .none
    var transfers: [Transfer] = []
    var lastError: String?
    var allowPeerToBringDefault = true

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var client: RelayClient?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var inviteSecret: Data?
    @ObservationIgnored private var inviteID: String?
    @ObservationIgnored private var inviteKey: SymmetricKey?
    @ObservationIgnored private var inviteClaimer: (id: String, name: String)?
    @ObservationIgnored private var joinCtx: (id: String, inviter: String, name: String, key: SymmetricKey, code: String)?
    @ObservationIgnored private var lastPresence = Date.distantPast
    @ObservationIgnored private var keychainOK = false
    /// Home side: what to do with each transfer once it's ready (destination folder, profile).
    @ObservationIgnored private var incoming: [String: (pairID: String, dest: String, profile: String, remote: RemoteSession)] = [:]

    var isConfigured: Bool { Backend.hasRelay }
    static var thisMacName: String { Host.current().localizedName ?? "This Mac" }

    init() {
        if let url = Backend.url, let key = Backend.anonKey { client = RelayClient(baseURL: url, anonKey: key) }
    }

    func start() {
        guard client != nil, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(self?.busy == true ? 2 : 5))
            }
        }
    }

    private var busy: Bool {
        invite != .none || join != .none || transfers.contains { !$0.finished }
    }

    private func tick() async {
        guard let c = client else { return }
        if !keychainOK { keychainOK = RelayKeychain.isAvailable() }
        guard keychainOK else {
            lastError = LoginKeychain.exists
                ? "Claude Bridge can't reach your keychain, where this Mac's pairing identity is kept. Quit it and open it again from Applications."
                : "Claude Bridge can't find your login keychain, where this Mac's pairing identity is kept."
            return
        }
        do {
            if Date().timeIntervalSince(lastPresence) > 30 {
                lastPresence = Date()
                try await c.registerDevice(name: Self.thisMacName, publicKey: RelayCrypto.publicKeyString(RelayCrypto.identityKey()),
                                           appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                await syncPairs()
            }
            if case .waiting = invite { await checkInvite() }
            if case .showCode = invite { await checkInvite() }
            guard !paired.isEmpty else { return }
            for m in try await c.receive() { await handle(m.pairID, m.sender, m.body) }
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
    }

    /// Drops pairs the other Mac revoked, and refreshes who's online.
    private func syncPairs() async {
        guard let c = client, !paired.isEmpty else { return }
        if let rows = try? await c.pairs() {
            let live = Set(rows.compactMap { $0["id"] as? String })
            for p in paired where !live.contains(p.pairID) { PairedMacsStore.remove(p.pairID) }
            paired = PairedMacsStore.load()
        }
        if let peers = try? await c.peers() {
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            for p in peers {
                guard let id = p["id"] as? String, let s = p["last_seen"] as? String else { continue }
                online[id] = f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
            }
        }
    }

    func isOnline(_ m: PairedMac) -> Bool { (online[m.peerID].map { Date().timeIntervalSince($0) < 90 }) ?? false }

    // MARK: - Invite (the Mac that has the sessions)

    func createInvite() {
        guard let c = client else { invite = .failed(RelayError.notConfigured.description); return }
        invite = .creating
        start()
        Task {
            do {
                let me = RelayCrypto.identityKey()
                try await c.registerDevice(name: Self.thisMacName, publicKey: RelayCrypto.publicKeyString(me), appVersion: "")
                let id = RelayCrypto.newSecret().prefix(9).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
                let secret = RelayCrypto.newSecret()
                let expires = Date().addingTimeInterval(15 * 60)
                try await c.createInvite(id: id, name: Self.thisMacName, publicKey: RelayCrypto.publicKeyString(me), expires: expires)
                inviteID = id; inviteSecret = secret
                invite = .waiting(link: Self.link(id: id, secret: secret), expires: expires)
            } catch { invite = .failed(Self.friendly(error)) }
        }
    }

    /// What to show for a relay error: the plain-language ones as they are, server errors briefly.
    static func friendly(_ error: Error) -> String {
        if case RelayError.http(let code, _) = error {
            return "The relay couldn't make the invite (error \(code)). Try again in a moment; if it keeps failing, use Doctor → Copy Report and open an issue."
        }
        return "\(error)"
    }

    static func link(id: String, secret: Data) -> String {
        let s = secret.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        if let base = Bundle.main.infoDictionary?["PairingPageURL"] as? String, !base.isEmpty { return "\(base)#\(id).\(s)" }
        return "claudebridge://pair/\(id)#\(s)"
    }

    static func decodeSecret(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }

    private func checkInvite() async {
        guard let c = client, let id = inviteID, let secret = inviteSecret else { return }
        guard let row = try? await c.invite(id) else { return }
        let status = row["status"] as? String
        if case .waiting(_, let exp) = invite {
            if exp < Date() { invite = .failed("The invite expired. Make a new one."); return }
            guard status == "claimed", let key = row["claimer_key"] as? String, let proof = row["proof"] as? String,
                  let claimer = row["claimer"] as? String else { return }
            guard RelayCrypto.checkProof(proof, secret: secret, claimerKey: key) else {
                try? await c.setInviteStatus(id, "burned")
                invite = .failed("A Mac without the link tried to use this invite, so it was cancelled. Make a new one.")
                return
            }
            inviteKey = try? RelayCrypto.pairKey(mine: RelayCrypto.identityKey(), theirs: key, secret: secret)
            inviteClaimer = (claimer, row["claimer_name"] as? String ?? "Another Mac")
            invite = .askAllow(claimer: inviteClaimer!.name)
            NSApp.activate(ignoringOtherApps: true)
        } else if case .showCode(_, let name) = invite, status == "paired", let pairID = row["pair_id"] as? String,
                  let claimer = inviteClaimer, let key = inviteKey {
            PairedMacsStore.add(PairedMac(pairID: pairID, peerID: claimer.id, peerName: claimer.name, allowPeerToBring: allowPeerToBringDefault), key: key)
            paired = PairedMacsStore.load()
            try? await c.deleteInvite(id)
            invite = .done(name)
            resetInvite(keepState: true)
        }
    }

    func allow(_ yes: Bool) {
        guard let c = client, let id = inviteID else { return }
        Task {
            if yes, let key = inviteKey, let name = inviteClaimer?.name {
                try? await c.setInviteStatus(id, "allowed")
                invite = .showCode(RelayCrypto.pairingCode(key), claimer: name)
            } else {
                try? await c.setInviteStatus(id, "burned")
                invite = .failed("Not allowed. Nothing was saved.")
                resetInvite(keepState: true)
            }
        }
    }

    func cancelInvite() {
        if let id = inviteID, let c = client { Task { try? await c.setInviteStatus(id, "burned") } }
        resetInvite(keepState: false)
    }

    private func resetInvite(keepState: Bool) {
        inviteID = nil; inviteSecret = nil; inviteKey = nil; inviteClaimer = nil
        if !keepState { invite = .none }
    }

    // MARK: - Join (the Mac that opened the link)

    /// claudebridge://pair/<id>#<secret>, or <pairing page>#<id>.<secret>
    func handle(url: URL) -> Bool {
        var id: String?, secret: String?
        if url.scheme == "claudebridge", url.host == "pair" {
            id = url.pathComponents.dropFirst().first; secret = url.fragment
        } else if let f = url.fragment, let dot = f.firstIndex(of: ".") {
            id = String(f[..<dot]); secret = String(f[f.index(after: dot)...])
        }
        guard let id, let s = secret.flatMap(Self.decodeSecret) else { return false }
        startJoin(id: id, secret: s)
        return true
    }

    func startJoin(id: String, secret: Data) {
        guard let c = client else { join = .failed(RelayError.notConfigured.description); return }
        join = .loading
        start()
        Task {
            do {
                let me = RelayCrypto.identityKey()
                let myKey = RelayCrypto.publicKeyString(me)
                try await c.registerDevice(name: Self.thisMacName, publicKey: myKey, appVersion: "")
                guard let row = (try await c.rpc("get_invite", ["invite_id": id]) as? [[String: Any]])?.first,
                      let inviter = row["inviter"] as? String, let theirKey = row["inviter_key"] as? String,
                      let name = row["inviter_name"] as? String else { join = .failed(RelayError.expired.description); return }
                guard try await c.rpc("claim_invite", ["invite_id": id, "key": myKey, "name": Self.thisMacName,
                                                       "proof": RelayCrypto.proof(secret: secret, claimerKey: myKey)]) as? Bool == true
                else { join = .failed(RelayError.expired.description); return }
                let key = try RelayCrypto.pairKey(mine: me, theirs: theirKey, secret: secret)
                joinCtx = (id, inviter, name, key, RelayCrypto.pairingCode(key))
                join = .enterCode(peer: name, triesLeft: 3, error: nil)
            } catch { join = .failed("\(error)") }
        }
    }

    func enter(code: String) {
        guard let c = client, let ctx = joinCtx, case .enterCode(let peer, let tries, _) = join else { return }
        guard code == ctx.code else {
            if tries <= 1 {
                Task { try? await c.rpc("burn_invite", ["invite_id": ctx.id]) }
                join = .failed("Wrong code three times, so the invite stopped working. Nothing was saved. Make a new invite on \(peer).")
                joinCtx = nil
            } else {
                join = .enterCode(peer: peer, triesLeft: tries - 1, error: "That's not the code on \(peer).")
            }
            return
        }
        join = .pairing
        Task {
            for _ in 0..<60 {
                if let pairID = try? await c.rpc("complete_pairing", ["invite_id": ctx.id]) as? String {
                    PairedMacsStore.add(PairedMac(pairID: pairID, peerID: ctx.inviter, peerName: ctx.name, allowPeerToBring: false), key: ctx.key)
                    paired = PairedMacsStore.load()
                    join = .done(ctx.name)
                    joinCtx = nil
                    lastPresence = .distantPast
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
            join = .failed("\(peer) didn't finish the pairing. Click Allow there, then try again with a new invite.")
        }
    }

    func cancelJoin() { joinCtx = nil; join = .none }

    // MARK: - Pairs

    func unpair(_ m: PairedMac) {
        if let c = client { Task { try? await c.revokePair(m.pairID) } }
        PairedMacsStore.remove(m.pairID)
        paired = PairedMacsStore.load()
        remoteSessions[m.pairID] = nil
    }

    func setAllowPeerToBring(_ m: PairedMac, _ on: Bool) {
        var all = PairedMacsStore.load()
        if let i = all.firstIndex(where: { $0.pairID == m.pairID }) { all[i].allowPeerToBring = on }
        PairedMacsStore.save(all)
        paired = all
    }

    // MARK: - Messages

    private func send(_ msg: RelayMessage, to m: PairedMac) async {
        guard let c = client, let key = m.key, let me = try? await c.myDeviceID(),
              let body = try? msg.sealed(with: key, sender: me) else { return }
        try? await c.send(pairID: m.pairID, to: m.peerID, body: body)
    }

    func refreshRemoteSessions() {
        Task { for m in paired { await send(RelayMessage(.list), to: m) } }
    }

    func requestInfo(_ s: RemoteSession, from m: PairedMac) {
        var msg = RelayMessage(.info); msg.session = s.cliSessionId
        Task { await send(msg, to: m) }
    }

    private func handle(_ pairID: String, _ sender: String, _ body: String) async {
        guard let m = paired.first(where: { $0.pairID == pairID && $0.peerID == sender }), let key = m.key,
              let msg = try? RelayMessage.open(body, key: key, sender: sender) else { return }
        switch msg.kind {
        case .list:
            var reply = RelayMessage(.sessions); reply.items = localSessions()
            await send(reply, to: m)
        case .sessions:
            remoteSessions[pairID] = msg.items ?? []
        case .info:
            guard let id = msg.session, let c = localCandidate(id) else { return }
            var reply = RelayMessage(.infoReply); reply.session = id
            reply.project = await Task.detached { SessionPackage.projectInfo(c.cwd) }.value
            if let p = c.profile, let rs = model?.usageRecords(session: id, in: p), let e = SessionMover.firstReplyCost(rs) { reply.tokens = e.tokens }
            await send(reply, to: m)
        case .infoReply:
            if let id = msg.session { remoteInfo[id] = msg.project; remoteTokens[id] = msg.tokens }
        case .bring:
            await sendSession(msg, to: m)
        case .progress:
            if let t = msg.transfer, let text = msg.text { update(t) { $0.steps.append(text) } }
        case .ready:
            if let t = msg.transfer { await receive(t, pieces: msg.pieces ?? 0, size: msg.size ?? 0, from: m) }
        case .received:
            if let t = msg.transfer { await finishSent(t, pair: m) }
        case .failed:
            if let t = msg.transfer { update(t) { $0.error = msg.text ?? "It failed on \(m.peerName)."; $0.finished = true; $0.current = nil } }
        }
    }

    private func update(_ id: String, _ f: (inout Transfer) -> Void) {
        if let i = transfers.firstIndex(where: { $0.id == id }) { f(&transfers[i]) }
    }

    // MARK: - This Mac's sessions, for the other Mac

    struct LocalCandidate { var cliSessionId: String; var title: String; var cwd: String; var history: String; var appRecord: String?; var profile: ClaudeProfile? }

    private func localCandidates() -> [LocalCandidate] {
        guard let model else { return [] }
        var out: [LocalCandidate] = []
        for p in model.profiles where p.code != nil {
            for c in model.moveCandidates(from: p) {
                guard let h = SessionMover.historyFile(cliSessionId: c.cliSessionId, in: p.code!.configDir) else { continue }
                out.append(LocalCandidate(cliSessionId: c.cliSessionId, title: c.title, cwd: c.cwd, history: h, appRecord: c.appRecord, profile: p))
            }
        }
        return out
    }

    private func localCandidate(_ id: String) -> LocalCandidate? { localCandidates().first { $0.cliSessionId == id } }

    private func localSessions() -> [RemoteSession] {
        guard let model else { return [] }
        // Newest first across every profile, so no profile is crowded out.
        let all = localCandidates().map { c -> RemoteSession in
            let live = c.profile.flatMap { model.liveSession(c.cliSessionId, in: $0) }
            return RemoteSession(cliSessionId: c.cliSessionId, title: c.title, cwd: c.cwd, profile: c.profile?.displayName ?? "",
                                 state: live == nil ? "inactive" : (live?.status == "busy" ? "busy" : "running"),
                                 lastActivity: SessionMover.modified(c.history), remoteControl: false)
        }
        let active = all.filter { $0.state != "inactive" }
        let inactive = all.filter { $0.state == "inactive" }.sorted { $0.lastActivity > $1.lastActivity }
        return active + inactive.prefix(max(0, 80 - active.count))
    }

    // MARK: - Sending (the Mac that has the session)

    private func sendSession(_ req: RelayMessage, to m: PairedMac) async {
        guard let t = req.transfer, let id = req.session else { return }
        func progress(_ text: String) async { var p = RelayMessage(.progress); p.transfer = t; p.text = text; await send(p, to: m) }
        func fail(_ text: String) async { var p = RelayMessage(.failed); p.transfer = t; p.text = text; await send(p, to: m) }
        guard m.allowPeerToBring else { await fail("\(Self.thisMacName) doesn't let \(m.peerName) bring sessions without asking. Turn it on there in Settings → Paired Macs."); return }
        guard let c = client, let key = m.key, let cand = localCandidate(id) else { await fail("That session isn't on \(Self.thisMacName) any more."); return }

        // Never cut a reply off: wait until it's idle (up to 30 minutes).
        var waited = false
        for _ in 0..<360 {
            guard let p = cand.profile, model?.liveSession(id, in: p)?.status == "busy" else { break }
            if !waited { await progress("\(Self.thisMacName): waiting until it's idle"); waited = true }
            try? await Task.sleep(for: .seconds(5))
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeBridge-transfers")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let name = Self.thisMacName
        let archive: URL
        do {
            archive = try await Task.detached {
                try SessionPackage.pack(cliSessionId: id, title: cand.title, history: cand.history, cwd: cand.cwd, sourceName: name,
                                        includeProject: req.includeProject ?? true, includeSecrets: req.includeSecrets ?? false, into: scratch)
            }.value
        } catch { await fail("Packing failed on \(name): \(error)"); return }
        defer { try? FileManager.default.removeItem(at: archive) }

        if req.stopOriginal ?? true, let p = cand.profile {
            if let live = model?.liveSession(id, in: p) { kill(live.pid, SIGTERM) }
            if let rec = cand.appRecord { PendingArchives.add(profileID: p.id, recordPath: rec) }
            await progress("\(name): stopped it there")
        }
        guard let data = try? Data(contentsOf: archive) else { await fail("Couldn't read the package on \(name)."); return }
        let pieces = SessionPackage.pieces(of: data)
        await progress("Packed and locked: \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)) in \(pieces.count) piece\(pieces.count == 1 ? "" : "s")")
        do {
            for (i, piece) in pieces.enumerated() {
                let box = try RelayCrypto.seal(piece, key: key, context: "\(t)/\(i)")
                try await c.upload("\(m.pairID)/\(t)/\(i)", box)
            }
        } catch { await fail("Upload failed on \(name): \(error)"); return }
        var ready = RelayMessage(.ready); ready.transfer = t; ready.pieces = pieces.count; ready.size = data.count
        await send(ready, to: m)
        model?.notify(title: "\"\(cand.title)\" is going to \(m.peerName)", body: req.stopOriginal ?? true ? "Stopped here. It leaves Claude's sidebar when Claude next closes." : "The copy here was kept.")
    }

    private func finishSent(_ t: String, pair m: PairedMac) async {
        guard let c = client else { return }
        try? await c.removeFiles((0..<64).map { "\(m.pairID)/\(t)/\($0)" })
    }

    // MARK: - Receiving (the Mac you're at)

    /// Asks the other Mac for a session. `dest` is where the project goes, `profile` which Claude continues it.
    func bring(_ s: RemoteSession, from m: PairedMac, includeProject: Bool, includeSecrets: Bool, stopOriginal: Bool, dest: String, profile: ClaudeProfile) -> String {
        let t = UUID().uuidString.lowercased()
        transfers.append(Transfer(id: t, title: s.title, peer: m.peerName, current: "Asking \(m.peerName)…"))
        incoming[t] = (m.pairID, dest, profile.id, s)
        var msg = RelayMessage(.bring)
        msg.transfer = t; msg.session = s.cliSessionId
        msg.includeProject = includeProject; msg.includeSecrets = includeSecrets; msg.stopOriginal = stopOriginal
        Task { await send(msg, to: m) }
        return t
    }

    private func receive(_ t: String, pieces: Int, size: Int, from m: PairedMac) async {
        guard let c = client, let key = m.key, let job = incoming[t], let model,
              let profile = model.profiles.first(where: { $0.id == job.profile }), let code = profile.code?.configDir else { return }
        var data = Data()
        do {
            for i in 0..<pieces {
                update(t) { $0.current = "Receiving \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"; $0.fraction = size > 0 ? Double(data.count) / Double(size) : nil }
                let box = try await c.download("\(m.pairID)/\(t)/\(i)")
                data.append(try RelayCrypto.open(box, key: key, context: "\(t)/\(i)"))
            }
        } catch {
            update(t) { $0.error = "Download failed: \(error)"; $0.finished = true; $0.current = nil }
            return
        }
        update(t) { $0.steps.append("Received \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)), unlocked"); $0.current = "Unpacking"; $0.fraction = nil }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeBridge-transfers")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let file = scratch.appendingPathComponent("in-\(t).tar.gz")
        let peer = m.peerName, dest = job.dest
        do {
            try data.write(to: file)
            let result = try await Task.detached { () throws -> SessionPackage.Result in
                defer { try? FileManager.default.removeItem(at: file) }
                let (manifest, work) = try SessionPackage.readManifest(file, scratch: scratch)
                return try SessionPackage.unpack(work, manifest: manifest, projectPath: dest, codeFolder: code, peerName: peer)
            }.value
            update(t) { $0.steps.append("Project \(result.note.isEmpty ? "ready" : result.note)") }
            // Shown in the chosen profile's Claude: through its resume link while it runs, else by a record.
            if let app = model.instances.first(where: { $0.profileID == profile.id })?.appPath {
                SessionMover.addToRunningApp(at: app, cliSessionId: result.manifest.cliSessionId)
                update(t) { $0.steps.append("Opened in Claude \(profile.displayName)") }
            } else if profile.desktop != nil, SessionMover.addRecord(cliSessionId: result.manifest.cliSessionId, history: result.historyPath,
                                                                   title: result.manifest.title, to: profile) != nil {
                update(t) { $0.steps.append("In Claude \(profile.displayName)'s sidebar when you open it") }
            } else {
                try? ProfileManager.openTerminal(profile, resume: result.manifest.cliSessionId, in: result.projectPath)
                update(t) { $0.steps.append("Opened in Terminal as \(profile.displayName)") }
            }
            model.movedFrom[result.manifest.cliSessionId] = peer
            update(t) { $0.finished = true; $0.current = nil }
            var done = RelayMessage(.received); done.transfer = t
            await send(done, to: m)
            model.notify(title: "\"\(result.manifest.title)\" is here", body: "From \(peer), \(result.note.isEmpty ? "ready" : result.note).")
            model.refreshProfiles()
        } catch {
            update(t) { $0.error = "\(error)"; $0.finished = true; $0.current = nil }
            var f = RelayMessage(.failed); f.transfer = t; f.text = "Unpacking failed on \(Self.thisMacName): \(error)"
            await send(f, to: m)
        }
        incoming[t] = nil
    }
}
